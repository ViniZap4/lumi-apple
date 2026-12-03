import Foundation

// Scrum helpers (SPEC-PROJECTS §4 "Scrum helpers"; web
// `lib/projects/ceremonies.ts`): the default ceremony templates shipped in
// `Modelos/Projeto/`, the Daily block per responsável and the sprint
// review's "Entregue" list. The client renders, then creates the note with
// `note.create {path, text}`. Plus the generic "visão de tabela"
// (`lumi-view: table`, §4.5; web `table-view-model.ts`).

public enum ProjectCeremonies {
    public static let templateDir = "Modelos/Projeto"

    public static let daily = """
    # Daily {{date:DD/MM/YYYY}} · {{project}}

    Sprint: {{sprint}}

    <!-- lumi:daily -->

    ## Anotações

    -

    """

    public static let planning = """
    # Planejamento · {{sprint}}

    Data: {{date:DD/MM/YYYY}} · Projeto: {{project}}

    ## Objetivo do sprint

    -

    ## Capacidade

    | Pessoa | Dias | Pontos |
    | --- | --- | --- |
    |  |  |  |

    ## Itens selecionados

    - [ ]

    ## Riscos e dependências

    -

    """

    public static let review = """
    # Revisão e retro · {{sprint}}

    Data: {{date:DD/MM/YYYY}} · Projeto: {{project}}

    ## Entregue

    <!-- lumi:sprint-done -->

    ## O que foi bem

    -

    ## O que melhorar

    -

    ## Ações

    - [ ]

    """

    /// The default templates, path → text (in creation order).
    public static var defaultTemplates: [(path: String, text: String)] {
        [("\(templateDir)/Daily.md", daily), ("\(templateDir)/Planejamento.md", planning), ("\(templateDir)/Revisão.md", review)]
    }

    static let months = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro",
                         "novembro", "dezembro"]

    /// The SPEC-TEMPLATES date subset the ceremony notes use.
    public static func formatDate(_ iso: String, _ fmt: String) -> String {
        guard iso.count >= 10 else { return iso }
        let a = Array(iso)
        let y = String(a[0...3]), m = String(a[5...6]), d = String(a[8...9])
        let re = try! NSRegularExpression(pattern: #"\[([^\]]*)\]|YYYY|YY|MMMM|MM|M|DD|D"#)
        let ns = fmt as NSString
        var out = ""
        var last = 0
        for match in re.matches(in: fmt, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let tok = ns.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound {
                out += ns.substring(with: match.range(at: 1))
            } else {
                switch tok {
                case "YYYY": out += y
                case "YY": out += String(y.suffix(2))
                case "MMMM": out += months[(Int(m) ?? 1) - 1]
                case "MM": out += m
                case "M": out += String(Int(m) ?? 1)
                case "DD": out += d
                case "D": out += String(Int(d) ?? 1)
                default: out += tok
                }
            }
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// Renders {{title}}, {{date}}, {{date:FMT}}, {{project}}, {{sprint}}.
    public static func render(_ tpl: String, title: String = "", date: String, project: String, sprint: String) -> String {
        let re = try! NSRegularExpression(pattern: #"\{\{([a-z]+)(?::([^{}\n]*))?\}\}"#)
        let ns = tpl as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: tpl, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let all = ns.substring(with: m.range)
            let name = ns.substring(with: m.range(at: 1))
            let fmt: String? = m.range(at: 2).location == NSNotFound ? nil : ns.substring(with: m.range(at: 2))
            switch name {
            case "title": out += fmt == nil ? title : all
            case "date": out += fmt.map { formatDate(date, $0) } ?? date
            case "project": out += fmt == nil ? project : all
            case "sprint": out += fmt == nil ? sprint : all
            default: out += all
            }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func rel(from: String, to: String) -> String {
        let a = from.split(separator: "/", omittingEmptySubsequences: false).dropLast().map(String.init)
        let b = to.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < a.count, i < b.count - 1, a[i] == b[i] { i += 1 }
        return (Array(repeating: "..", count: a.count - i) + b[i...]).joined(separator: "/")
    }

    /// A link from note `from` to issue `i` (angle brackets: spaces).
    public static func link(from: String, to i: PMIssue, wiki: Bool = false) -> String {
        if wiki { return "[[\(ProjectPaths.name(i.path))]]" }
        return "[\(i.label)](<\(rel(from: from, to: i.path))>)"
    }

    /// The per-responsável Daily block for the current sprint's issues.
    public static func dailyBlock(note: String, issues: [PMIssue], today: String, blocked: Set<String> = [], wiki: Bool = false) -> String {
        if issues.isEmpty { return "_Nenhuma issue no sprint atual._" }
        let none = "Sem responsável"
        var by: [String: [PMIssue]] = [:]
        for i in issues { by[i.assignee.map { "@" + $0 } ?? none, default: []].append(i) }
        let names = by.keys.sorted { a, b in
            if a == none { return false }
            if b == none { return true }
            return a.compare(b, locale: Locale(identifier: "pt_BR")) == .orderedAscending
        }
        var out: [String] = []
        for who in names {
            let xs = by[who]!
            let done = xs.filter(\.done), open = xs.filter { !$0.done }
            let stuck = open.filter { blocked.contains($0.path) || ($0.due.map { $0 < today } ?? false) }
            out += ["## \(who)", "", "### Ontem", ""]
            out += done.isEmpty ? ["- "] : done.map { "- [x] " + link(from: note, to: $0, wiki: wiki) }
            out += ["", "### Hoje", ""]
            out += open.isEmpty ? ["- "] : open.map { "- [ ] " + link(from: note, to: $0, wiki: wiki) + ($0.lane.map { " · \($0)" } ?? "") }
            out += ["", "### Bloqueios", ""]
            out += stuck.isEmpty ? ["- "] : stuck.map { i in
                "- [!] " + link(from: note, to: i, wiki: wiki) + (i.due.map { $0 < today ? " · prazo \($0)" : "" } ?? "")
            }
            out.append("")
        }
        var s = out.joined(separator: "\n")
        while s.last?.isWhitespace == true { s.removeLast() }
        return s
    }

    /// The sprint review's "Entregue" list.
    public static func doneBlock(note: String, issues: [PMIssue], wiki: Bool = false) -> String {
        let done = issues.filter(\.done)
        if done.isEmpty { return "_Nada concluído neste sprint._" }
        let total = PMFormat.round2(done.reduce(0) { $0 + $1.est })
        return (done.map { "- [x] " + link(from: note, to: $0, wiki: wiki) + " · " + PMFormat.est($0.est) }
            + ["", "Total entregue: " + PMFormat.est(total)]).joined(separator: "\n")
    }

    /// Replaces a marker line (or appends the block when absent).
    public static func fill(_ text: String, marker: String, block: String) -> String {
        let line = "<!-- \(marker) -->"
        if let r = text.range(of: line) { return text.replacingCharacters(in: r, with: block) }
        var t = text
        while t.last?.isWhitespace == true { t.removeLast() }
        return t + "\n\n" + block + "\n"
    }
}

// MARK: - Table view (lumi-view: table)

public struct TableViewDef: Equatable, Sendable {
    public var folder: String
    public var columns: [String]

    public static let defaultColumns = ["title", "status", "tags", "updated_at"]

    /// Whether a frontmatter declares the table view.
    public static func isTable(_ fm: JV?) -> Bool {
        guard let v = fm?["lumi-view"], v.isStr else { return false }
        return v.s.str.trimmingCharacters(in: .whitespaces).lowercased() == "table"
    }

    /// The definition of a table note (columns validated, at most 16).
    public static func from(_ fm: JV?, notePath: String) -> TableViewDef {
        var cols: [String] = []
        if let raw = fm?["columns"] {
            if raw.isArr { cols = raw.arr.map { ($0.isStr ? $0.s.str : $0.description).trimmingCharacters(in: .whitespaces) } }
            else if raw.isStr { cols = raw.s.str.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        }
        var seen = Set<String>()
        cols = cols.filter { c in
            c.range(of: #"^[A-Za-z0-9_.-]{1,64}$"#, options: .regularExpression) != nil && seen.insert(c).inserted
        }
        cols = Array(cols.prefix(16))
        if cols.isEmpty { cols = defaultColumns }
        var folder = PlanCards.dirOf(notePath)
        if let f = fm?["folder"], f.isStr {
            let s = f.s.str.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty, !s.contains("..") { folder = s.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        }
        return TableViewDef(folder: folder, columns: cols)
    }

    /// The notes the table lists (markdown under the folder, not itself).
    public func sources(_ paths: [String], selfPath: String) -> [String] {
        let pre = folder.isEmpty ? "" : folder + "/"
        return paths.filter { $0 != selfPath && $0.hasPrefix(pre) && $0.lowercased().hasSuffix(".md") }
            .sorted { $0.compare($1, options: [.numeric], locale: Locale(identifier: "pt_BR")) == .orderedAscending }
    }

    /// A frontmatter value as cell text: lists joined, links by label.
    public static func cell(_ v: JV?) -> String {
        guard let v, !v.isNull else { return "" }
        if v.isArr { return v.arr.map { cell($0) }.filter { !$0.isEmpty }.joined(separator: ", ") }
        if v.isObj { return v.description }
        let s: String = v.isStr ? v.s.str : v.isBool ? (v.b ? "true" : "false") : PMFormat.est(v.n)
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        if let m = trimmed.firstMatch(of: /^\[([^\]]*)\]\([^)]*\)$/) { return String(m.1) }
        if let m = trimmed.firstMatch(of: /^\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\]$/) {
            if let label = m.2 { return String(label) }
            return String(m.1.split(separator: "/").last ?? m.1)
        }
        return s
    }

    public static func label(_ c: String) -> String {
        let l = ["title": "Título", "status": "Status", "assignee": "Responsável", "est": "Est", "due": "Prazo", "start": "Início",
                 "target": "Alvo", "priority": "Prioridade", "labels": "Rótulos", "tags": "Tags", "epic": "Épico", "milestone": "Marco",
                 "sprint": "Sprint", "owner": "Dono", "updated_at": "Atualizada", "name": "Nome", "path": "Caminho"]
        return l[c] ?? c
    }
}

public struct TableViewRow: Equatable, Sendable, Identifiable {
    public var path: String
    public var cells: [String: String]
    public var id: String { path }

    /// One row: `title` falls back to the file name; `path` / `name` are
    /// virtual; `updated_at` falls back to the listing's date.
    public static func make(path: String, frontmatter fm: JV?, columns: [String], updatedAt: String? = nil, title: String? = nil) -> TableViewRow {
        let name = ProjectPaths.name(path)
        var cells: [String: String] = [:]
        for c in columns {
            if let v = fm?[GS(c)] {
                cells[c] = TableViewDef.cell(v)
                continue
            }
            switch c {
            case "title": cells[c] = title ?? name
            case "name": cells[c] = name
            case "path": cells[c] = path
            case "updated_at": cells[c] = updatedAt.map { String($0.prefix(10)) } ?? ""
            default: cells[c] = ""
            }
        }
        return TableViewRow(path: path, cells: cells)
    }

    /// Sort by a column (numeric-aware, empty last), ties by path.
    public static func sort(_ rows: [TableViewRow], by col: String, ascending: Bool) -> [TableViewRow] {
        rows.sorted { a, b in
            let x = a.cells[col] ?? "", y = b.cells[col] ?? ""
            if x.isEmpty != y.isEmpty { return !x.isEmpty }
            let r = x.compare(y, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: Locale(identifier: "pt_BR"))
            if r != .orderedSame { return ascending ? r == .orderedAscending : r == .orderedDescending }
            return a.path < b.path
        }
    }
}
