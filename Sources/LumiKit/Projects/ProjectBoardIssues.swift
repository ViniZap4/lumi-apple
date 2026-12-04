import Foundation

// Project boards (projects v2 §2): every card of a backlog / sprint board
// is an issue note, and its chips come from the issue's frontmatter. Pure
// helpers (web-client lib/projects/board-issues.ts): which issue a card
// links, the card text the board shows (the card's own tokens win; the
// issue fills the rest) and the cards that are not issues yet ("Converter
// cartões em issues").

public enum ProjectBoardIssues {
    /// The book path a link on `fromPath` points at ("" when it is not a
    /// note link).
    public static func resolve(_ fromPath: String, _ href: String) -> String {
        var h = href.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("<"), h.hasSuffix(">") { h = String(h.dropFirst().dropLast()) }
        guard !h.isEmpty, !h.hasPrefix("#"), h.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) == nil else { return "" }
        if let hash = h.firstIndex(of: "#") { h = String(h[..<hash]) }
        h = h.removingPercentEncoding ?? h
        var base: [String] = h.hasPrefix("/") ? [] : fromPath.split(separator: "/", omittingEmptySubsequences: false).dropLast().map(String.init)
        for seg in h.drop(while: { $0 == "/" }).split(separator: "/") {
            if seg == ".." { _ = base.popLast() } else if seg != "." && !seg.isEmpty { base.append(String(seg)) }
        }
        return base.filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// The issue a card stands for: the first link on its first line that
    /// resolves to one of `issues` (SPEC-PROJECTS §1).
    public static func issue(ofCard text: String, board: String, issues: [String: PMIssue]) -> PMIssue? {
        guard !issues.isEmpty else { return nil }
        let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        let md = first.range(of: #"\[[^\]]*\]\((<[^>]+>|[^)\s]+)\)"#, options: .regularExpression)
        let wk = first.range(of: #"\[\[([^\]|#]+)(#[^\]|]*)?(\|[^\]]*)?\]\]"#, options: .regularExpression)
        var order: [(Range<String.Index>, Bool)] = []
        if let md { order.append((md, true)) }
        if let wk { order.append((wk, false)) }
        order.sort { $0.0.lowerBound < $1.0.lowerBound }
        for (r, isMD) in order {
            let s = String(first[r])
            if isMD {
                guard let open = s.range(of: "](") else { continue }
                let href = String(s[open.upperBound...].dropLast())
                let p = resolve(board, href)
                if let hit = issues[p] ?? issues[p + ".md"] { return hit }
            } else {
                var t = String(s.dropFirst(2).dropLast(2))
                if let cut = t.firstIndex(where: { $0 == "|" || $0 == "#" }) { t = String(t[..<cut]) }
                t = t.trimmingCharacters(in: .whitespaces)
                if t.hasSuffix(".md") { t = String(t.dropLast(3)) }
                let low = t.lowercased()
                for path in issues.keys.sorted() {
                    let lp = path.lowercased()
                    let stem = (NSString(string: path).lastPathComponent as NSString).deletingPathExtension.lowercased()
                    if lp == low + ".md" || lp.hasSuffix("/" + low + ".md") || stem == low { return issues[path] }
                }
            }
        }
        return nil
    }

    /// The card text the board renders for an issue card: its own first
    /// line plus canonical tokens for the issue fields it does not carry
    /// (inline tokens on legacy cards win). Never written back.
    public static func displayText(_ cardText: String, issue: PMIssue?) -> String {
        guard let iss = issue else { return cardText }
        let nl = cardText.firstIndex(of: "\n")
        let line = nl.map { String(cardText[..<$0]) } ?? cardText
        let rest = nl.map { String(cardText[$0...]) } ?? ""
        let toks = Ops.parseTokens(GS(line))
        let have = Set(toks.map(\.field.str))
        let tags = Set(toks.filter { $0.field.str == "tag" }.map(\.value.str))
        var add: [String] = []
        if let d = iss.due, !d.isEmpty, !have.contains("due") { add.append("@{\(d)}") }
        if let s = iss.start, !s.isEmpty, !line.contains("🛫") { add.append("🛫 \(s)") }
        if let p = iss.priority, p.range(of: #"^p[1-3]$"#, options: .regularExpression) != nil, !have.contains("priority") { add.append("#\(p)") }
        if let a = iss.assignee?.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")), !a.isEmpty, !have.contains("assignee"),
           a.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil {
            add.append("@\(a)")
        }
        if iss.est != 1, iss.est > 0, !have.contains("est") { add.append("[est:: \(PMFormat.est(iss.est))]") }
        for l in iss.labels where !tags.contains(l) && l.range(of: #"^[\p{L}\p{N}_/-]+$"#, options: .regularExpression) != nil {
            add.append("#\(l)")
        }
        guard !add.isEmpty else { return cardText }
        // Before a trailing ^id (it must stay the last token).
        if let m = line.range(of: #"[ \t]\^[A-Za-z0-9-]+[ \t]*$"#, options: .regularExpression) {
            return String(line[..<m.lowerBound]) + " " + add.joined(separator: " ") + String(line[m]) + rest
        }
        return line + " " + add.joined(separator: " ") + rest
    }

    /// The issue key shown on a card (`APP-7`).
    public static func key(_ iss: PMIssue) -> String? {
        if let k = iss.key, !k.isEmpty { return k }
        let name = NSString(string: iss.path).lastPathComponent
        guard let r = name.range(of: #"^[A-Z][A-Z0-9]{1,9}-\d+"#, options: .regularExpression) else { return nil }
        return String(name[r])
    }

    /// Cards of a project board that are not issues yet (lane, index).
    public static func nonIssueCards(_ board: KanbanBoard, path: String, issues: [String: PMIssue]) -> [(lane: Int, index: Int)] {
        var out: [(Int, Int)] = []
        for (li, l) in board.lanes.enumerated() {
            for (ci, c) in l.cards.enumerated()
            where !c.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && issue(ofCard: c.text, board: path, issues: issues) == nil {
                out.append((li, ci))
            }
        }
        return out
    }

    /// `card.promote` args for every card that is not an issue yet (one
    /// batch = one changeset). Addresses are taken on the current text.
    public static func promoteCalls(text: String, board path: String, issues: [String: PMIssue]) -> [JV] {
        let b = Kanban.parse(text)
        return nonIssueCards(b, path: path, issues: issues).compactMap { li, ci in
            OpsLive.cardAddress(text, lane: li, index: ci).map { JV.obj(["board": .str(GS(path)), "card": $0]) }
        }
    }
}

// MARK: - Verbs on the project tabs

/// `x` / `dd` / `.` on the project tabs (web lib/projects/actions.ts):
/// one op per verb.
public enum ProjectVerb: String, Sendable {
    case toggle, archive
}

/// The thing under the cursor of a project tab.
public struct ProjectItem: Equatable, Sendable {
    public enum Kind: String, Sendable { case issue, card, milestone, epic }
    public var kind: Kind
    /// The note (issue, milestone, epic).
    public var path: String?
    /// A plain card: its board and address.
    public var board: String?
    public var addr: JV?
    public var done: Bool
    public var label: String

    public init(kind: Kind, path: String? = nil, board: String? = nil, addr: JV? = nil, done: Bool, label: String) {
        self.kind = kind
        self.path = path
        self.board = board
        self.addr = addr
        self.done = done
        self.label = label
    }

    public static func == (a: ProjectItem, b: ProjectItem) -> Bool {
        a.kind == b.kind && a.path == b.path && a.board == b.board && a.done == b.done && a.label == b.label
    }
}

/// One op a verb runs: multi (`issue.set`) or on a note (`card.toggle`,
/// `card.archive`, `note.meta.set`).
public struct ProjectVerbCall: Equatable, Sendable {
    public var op: String
    /// The note a single-note op runs on (nil: a multi op).
    public var note: String?
    public var args: JV

    public init(op: String, note: String? = nil, args: JV) {
        self.op = op
        self.note = note
        self.args = args
    }

    public static func == (a: ProjectVerbCall, b: ProjectVerbCall) -> Bool {
        a.op == b.op && a.note == b.note && a.args.jsonEqual(b.args)
    }
}

public enum ProjectVerbs {
    /// Workflow statuses (project.md `workflow`, else the defaults): the
    /// first lane opens, the last closes.
    public static func workflow(_ fm: JV?) -> (open: String, close: String) {
        let w = (fm?.pmArray("workflow") ?? []).compactMap { $0.isStr ? $0.s.str : nil }.filter { !$0.isEmpty }
        return (w.first ?? "A fazer", w.count > 1 ? w.last! : "Feito")
    }

    /// The op a verb runs on an item (nil = not applicable).
    public static func plan(_ verb: ProjectVerb, _ it: ProjectItem, workflow: (open: String, close: String)) -> ProjectVerbCall? {
        switch it.kind {
        case .issue:
            guard let p = it.path else { return nil }
            let value = verb == .archive ? "arquivado" : it.done ? workflow.open : workflow.close
            return ProjectVerbCall(op: "issue.set", args: .obj(["issue": .str(GS(p)), "field": .str("status"), "value": .str(GS(value))]))
        case .card:
            guard let b = it.board, let a = it.addr else { return nil }
            return verb == .archive
                ? ProjectVerbCall(op: "card.archive", note: b, args: .obj(["card": a]))
                : ProjectVerbCall(op: "card.toggle", note: b, args: .obj(["card": a, "checked": .bool(!it.done)]))
        case .milestone, .epic:
            guard let p = it.path else { return nil }
            let status = verb == .archive ? "arquivado" : it.done ? "aberto" : "concluído"
            return ProjectVerbCall(op: "note.meta.set", note: p, args: .obj(["set": .obj(["status": .str(GS(status))])]))
        }
    }

    /// The toast after a verb.
    public static func done(_ verb: ProjectVerb, _ it: ProjectItem) -> String {
        L(verb == .archive ? "projects.verb.archived" : it.done ? "projects.verb.reopened" : "projects.verb.completed", it.label)
    }
}
