import Foundation

// templates.go: templates and folder rules (docs/SPEC-TEMPLATES.md): the
// shared template renderer (`template.render`, vectors/templates),
// moment-style date formats with pt-BR names, folder rules (longest folder
// prefix wins), template path resolution, and the create path every op
// that makes a note from a template goes through (note.create,
// task.promote, card.promote, daily.open). Planners never read a clock:
// the date and time come from ctx.today / ctx.now. The setting types live
// in OpsTemplateTypes.swift.

/// The values a template is rendered with (templates.go `TemplateVars`).
public struct TemplateVars: Equatable, Sendable {
    public var title: GS
    /// The render date (YYYY-MM-DD): ctx.today, or the daily note's date.
    public var date: GS
    /// The clock (HH:MM[:SS]); "" = no clock: {{time}} and time formats
    /// are left as written.
    public var time: GS
    /// The format of a bare {{date}} ("" = YYYY-MM-DD; the daily format
    /// for daily notes).
    public var dateFormat: GS
    /// The book's name; "" = unknown: {{book}} is left as written.
    public var book: GS
    public var folder: GS
    public var source: GS
    public var task: GS
    /// A new issue's KEY-n and its project's title (issue.create,
    /// card.promote into a project); "" = left as written.
    public var key: GS
    public var project: GS
    /// Escape values for the inside of a JSON string (.canvas templates).
    public var json: Bool

    public init(title: GS = "", date: GS = "", time: GS = "", dateFormat: GS = "", book: GS = "",
                folder: GS = "", source: GS = "", task: GS = "", key: GS = "", project: GS = "", json: Bool = false) {
        self.title = title
        self.date = date
        self.time = time
        self.dateFormat = dateFormat
        self.book = book
        self.folder = folder
        self.source = source
        self.task = task
        self.key = key
        self.project = project
        self.json = json
    }

    /// Decode the vectors' / wire `vars` object.
    public static func from(_ v: JV?) -> TemplateVars {
        guard let v, v.isObj else { return TemplateVars() }
        func g(_ k: GS) -> GS { v[k]?.strOr("") ?? "" }
        return TemplateVars(title: g("title"), date: g("date"), time: g("time"), dateFormat: g("date_format"),
                            book: g("book"), folder: g("folder"), source: g("source"), task: g("task"),
                            key: g("key"), project: g("project"),
                            json: v["json"]?.isBool == true && v["json"]!.b)
    }
}

/// A refused templates folder or rule (templates.go `TemplateSettingsError`).
public struct TemplateSettingsError: Error, CustomStringConvertible, Sendable {
    /// Index of the bad rule, -1 for the templates folder or the list.
    public var rule: Int
    public var message: String
    public var description: String { message }
}

extension OpCtx {
    var templatesFolder: GS {
        if let t = templates {
            let f = GoStr.trim(GoStr.trimSpace(t.folder), "/")
            if !f.isEmpty { return f }
        }
        return TemplatesConfig.defaultFolder
    }

    /// ctx.now's wall-clock time as HH:MM:SS, or "" without a clock.
    var clock: GS {
        guard let m = OpCtx.reCtxNow.find(now) else { return "" }
        let h = GoStr.atoi(m[2]) ?? 0
        let mi = GoStr.atoi(m[3]) ?? 0
        var s = 0
        if !m[4].isEmpty { s = GoStr.atoi(m[4]) ?? 0 }
        if h > 23 || mi > 59 || s > 59 { return "" }
        return m[2] + ":" + m[3] + ":" + Ops.pad2(s)
    }

    func matchRule(_ dir: GS) -> FolderRule? {
        let i = Ops.matchRule(rules, dir, templatesFolder)
        if i >= 0 {
            var r = rules[i]
            r.folder = Ops.ruleFolder(r.folder)
            return r
        }
        return nil
    }

    func templateVars(_ title: GS, _ folder: GS) -> TemplateVars {
        TemplateVars(title: title, date: todayDate, time: clock, book: book, folder: folder)
    }
}

extension Ops {
    // MARK: moment-style formats

    static let reMomentTok = GoRegexp(#"\[[^\]]*\]|YYYY|YY|MMMM|MMM|MM|M|DD|D|dddd|ddd|HH|H|mm|ss"#)
    static let ptMonths: [GS] = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro",
                                 "outubro", "novembro", "dezembro"]
    static let ptMonthsS: [GS] = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"]
    static let ptDays: [GS] = ["domingo", "segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado"]
    static let ptDaysS: [GS] = ["dom", "seg", "ter", "qua", "qui", "sex", "sáb"]

    /// Renders a date (YYYY-MM-DD) and an optional clock (HH:MM or
    /// HH:MM:SS, "" = unknown) with a moment.js subset: YYYY YY MMMM MMM
    /// MM M DD D dddd ddd HH H mm ss and [literal], month and weekday names
    /// in pt-BR. nil when the date is invalid or the format needs a time
    /// and there is no clock.
    public static func formatMoment(_ date: GS, _ clock: GS, _ format: GS) -> GS? {
        guard let (y, mo, d) = parseISODate(date) else { return nil }
        let weekday = ((daysFromCivil(y, mo, d) % 7) + 7 + 4) % 7 // 1970-01-01 was a Thursday; Sunday = 0
        var h = 0, mi = 0, s = 0
        var hasClock = false
        if !clock.isEmpty {
            let parts = GoStr.split(clock, ":")
            if parts.count < 2 || parts.count > 3 { return nil }
            guard let hv = GoStr.atoi(parts[0]), hv >= 0, hv <= 23 else { return nil }
            guard let mv = GoStr.atoi(parts[1]), mv >= 0, mv <= 59 else { return nil }
            h = hv
            mi = mv
            if parts.count == 3 {
                guard let sv = GoStr.atoi(parts[2]), sv >= 0, sv <= 59 else { return nil }
                s = sv
            }
            hasClock = true
        }
        var out = GS()
        var last = 0
        for m in reMomentTok.findAllIndex(format) {
            out += format.s(last, m[0])
            last = m[1]
            let tok = format.s(m[0], m[1])
            switch tok {
            case "YYYY": out += GoStr.itoa(y)
            case "YY": out += pad2(y % 100)
            case "MMMM": out += ptMonths[mo - 1]
            case "MMM": out += ptMonthsS[mo - 1]
            case "MM": out += pad2(mo)
            case "M": out += GoStr.itoa(mo)
            case "DD": out += pad2(d)
            case "D": out += GoStr.itoa(d)
            case "dddd": out += ptDays[weekday]
            case "ddd": out += ptDaysS[weekday]
            case "HH", "H", "mm", "ss":
                if !hasClock { return nil }
                switch tok {
                case "HH": out += pad2(h)
                case "H": out += GoStr.itoa(h)
                case "mm": out += pad2(mi)
                default: out += pad2(s)
                }
            default:
                out += tok.s(1, tok.count - 1)
            }
        }
        out += format.from(last)
        return out
    }

    // MARK: the renderer

    static let reTplVar = GoRegexp(#"\{\{([a-z]+)(:[^{}\r\n]*)?\}\}"#)

    /// templates.go `renderTemplate`: substitutes the placeholders of
    /// SPEC-TEMPLATES §2 in one pass (substituted values are never
    /// re-scanned) and removes every {{cursor}}; cursor is the byte offset
    /// of the first one in the output, or -1.
    static func renderTemplateB(_ tpl: GS, _ v: TemplateVars) -> (GS, Int) {
        var sb = GS()
        var cursor = -1
        var last = 0
        for m in reTplVar.findAllIndex(tpl) {
            let name = tpl.s(m[2], m[3])
            let hasFmt = m[4] >= 0
            var f = GS()
            if hasFmt { f = tpl.s(m[4] + 1, m[5]) }
            var val = GS()
            var ok = true
            switch name {
            case "title", "book", "folder", "source", "task", "key", "project":
                if hasFmt {
                    ok = false
                    break
                }
                switch name {
                case "title": val = v.title
                case "book": (val, ok) = (v.book, !v.book.isEmpty)
                case "folder": val = v.folder
                case "source": val = v.source
                case "key": (val, ok) = (v.key, !v.key.isEmpty)
                case "project": (val, ok) = (v.project, !v.project.isEmpty)
                default: val = v.task
                }
                if ok && v.json {
                    val = JSONText.jsQuote(val)
                    val = val.s(1, val.count - 1)
                }
            case "date":
                if f.isEmpty {
                    f = v.dateFormat
                    if f.isEmpty { f = "YYYY-MM-DD" }
                }
                if let r = formatMoment(v.date, v.time, f) { val = r } else { ok = false }
            case "time":
                if f.isEmpty { f = "HH:mm" }
                if v.time.isEmpty {
                    ok = false
                    break
                }
                if let r = formatMoment(v.date, v.time, f) { val = r } else { ok = false }
            case "cursor":
                if hasFmt {
                    ok = false
                    break
                }
                sb += tpl.s(last, m[0])
                if cursor < 0 { cursor = sb.count }
                last = m[1]
                continue
            default:
                ok = false
            }
            if !ok { continue } // left as written
            sb += tpl.s(last, m[0])
            sb += val
            last = m[1]
        }
        sb += tpl.from(last)
        return (sb, cursor)
    }

    /// Renders a template (the `template.render` function of
    /// SPEC-TEMPLATES §2). cursor is the UTF-16 offset of the first
    /// {{cursor}} in the output, or -1.
    public static func renderTemplate(_ tpl: GS, _ v: TemplateVars) -> (text: GS, cursor: Int) {
        var (out, c) = renderTemplateB(tpl, v)
        if c >= 0 { c = OpsEdits.utf16Len(out.upTo(c)) }
        return (out, c)
    }

    /// `renderTemplate` over Swift strings (the cursor is a UTF-16 offset).
    public static func renderTemplate(_ tpl: String, _ v: TemplateVars) -> (text: String, cursor: Int) {
        let (out, c) = renderTemplate(GS(tpl), v)
        return (out.str, c)
    }

    /// Makes a rendered name safe as a file name: `/`, `\` and `:` become
    /// `-`; `* ? " < > | [ ] # ^` and control characters are dropped;
    /// whitespace runs collapse to one space; leading dots and surrounding
    /// spaces are trimmed; at most 120 characters (runes).
    public static func sanitizeFileName(_ s: GS) -> GS {
        var sb = GS()
        let drop: Set<UInt32> = Set(#"*?"<>|[]#^"#.unicodeScalars.map(\.value))
        for x in GoStr.runes(s) {
            let r = x.r
            if r == 0x2F || r == 0x5C || r == 0x3A {
                sb.append(byte: ch("-"))
            } else if drop.contains(r) || r < 0x20 || r == 0x7F {
            } else if GoStr.isSpace(r) {
                sb.append(byte: ch(" "))
            } else {
                sb.append(rune: r)
            }
        }
        var out = GoStr.join(GoStr.fields(sb), " ")
        out = GoStr.trimLeft(out, ". ")
        let rs = GoStr.runes(out)
        if rs.count > 120 { out = out.upTo(rs[120].i) }
        return GoStr.trimRight(out, " .")
    }

    /// Renders a rule's `name` pattern for a note titled v.title; an empty
    /// result falls back to the sanitised title.
    public static func ruleFileName(_ pattern: GS, _ v0: TemplateVars) -> GS {
        var v = v0
        v.json = false
        let (out, _) = renderTemplateB(pattern, v)
        let n = sanitizeFileName(out)
        if !n.isEmpty { return n }
        return sanitizeFileName(v.title)
    }

    // MARK: folder rules

    static func ruleFolder(_ f: GS) -> GS { GoStr.trim(GoStr.trimSpace(f), "/") }

    /// The index of the rule for notes created in folder dir
    /// (book-relative, "" = root): the longest matching folder prefix
    /// (whole segments, canonically equivalent under NFC), the first on a
    /// tie; -1 when none matches. Notes inside the templates folder match
    /// no rule.
    public static func matchRule(_ rules: [FolderRule], _ dir0: GS, _ templatesFolder: GS) -> Int {
        var dir = nfdKey(GoStr.trim(dir0, "/"))
        if dir == "." { dir = "" }
        let tf = nfdKey(GoStr.trim(templatesFolder, "/"))
        if !tf.isEmpty && (dir == tf || GoStr.hasPrefix(dir, tf + "/")) { return -1 }
        var best = -1, bestLen = -1
        for (i, r) in rules.enumerated() {
            let f = nfdKey(ruleFolder(r.folder))
            if f.isEmpty || dir == f || GoStr.hasPrefix(dir, f + "/") {
                if f.count > bestLen {
                    best = i
                    bestLen = f.count
                }
            }
        }
        return best
    }

    /// The index of the rule marked promote_target, or -1.
    public static func promoteRule(_ rules: [FolderRule]) -> Int {
        rules.firstIndex(where: \.promoteTarget) ?? -1
    }

    /// Whether p is a safe book-relative folder or file path: no empty,
    /// `.`/`..` or hidden segments, no backslash or NUL, at most 256
    /// bytes. "" (the root) is valid.
    public static func validBookFolder(_ p0: GS) -> Bool {
        let p = GoStr.trim(p0, "/")
        if p.isEmpty { return true }
        if p.count > 256 || GoStr.containsAny(p, GS(bytes: [0x5C, 0x00, 0x0D, 0x0A])) { return false }
        for seg in GoStr.split(p, "/") {
            if seg.isEmpty || seg == "." || seg == ".." || GoStr.hasPrefix(seg, ".") { return false }
        }
        return true
    }

    /// Validates and normalises the book settings `templates.folder` and
    /// `rules` (SPEC-TEMPLATES §3): folders trimmed of slashes, a template
    /// without an extension gets `.md`, kinds checked against the
    /// template's extension, at most 50 rules, unique folders, at most one
    /// promote target. Throws `TemplateSettingsError`.
    public static func normalizeTemplateSettings(_ folder0: GS, _ rules: [FolderRule]) throws -> (folder: GS, rules: [FolderRule]) {
        let folder = ruleFolder(folder0)
        if !folder.isEmpty && !validBookFolder(folder) {
            throw TemplateSettingsError(rule: -1, message: "invalid templates folder")
        }
        if rules.count > FolderRule.maxRules {
            throw TemplateSettingsError(rule: -1, message: "at most 50 folder rules")
        }
        var out: [FolderRule] = []
        var seen = Set<GS>()
        var promote = false
        for (i, r0) in rules.enumerated() {
            func bad(_ msg: String) -> TemplateSettingsError {
                TemplateSettingsError(rule: i, message: "rule \(i + 1): " + msg)
            }
            var r = r0
            r.folder = ruleFolder(r.folder)
            if !validBookFolder(r.folder) { throw bad("invalid folder") }
            let k = nfdKey(r.folder)
            if seen.contains(k) { throw bad("duplicate folder") }
            seen.insert(k)
            r.template = GoStr.trimSpace(r.template)
            var tkind = GS()
            if !r.template.isEmpty {
                r.template = GoStr.trimPrefix(r.template, "/")
                let low = GoStr.toLower(r.template)
                if GoStr.hasSuffix(low, ".canvas") {
                    tkind = "canvas"
                } else if !GoStr.hasSuffix(low, ".md") {
                    r.template += ".md"
                }
                if !validBookFolder(r.template) || r.template.count > 512 { throw bad("invalid template path") }
            }
            r.name = GoStr.trimSpace(r.name)
            if r.name.count > 200 || GoStr.containsAny(r.name, GS(bytes: [0x0D, 0x0A, 0x00])) {
                throw bad("invalid name pattern")
            }
            r.kind = GoStr.trimSpace(r.kind)
            switch r.kind {
            case "", "note", "board":
                if tkind == "canvas" && !r.kind.isEmpty { throw bad("a .canvas template makes canvases") }
            case "canvas":
                if !r.template.isEmpty && tkind != "canvas" { throw bad("a canvas rule needs a .canvas template") }
            default:
                throw bad("kind is note, board or canvas")
            }
            if r.promoteTarget {
                if promote { throw bad("only one folder can be the promote target") }
                promote = true
            }
            out.append(r)
        }
        return (folder, out)
    }

    // MARK: template resolution

    /// The book paths a `template` argument may name, in lookup order: a
    /// path with a `/` is a book path; a bare name is looked up in the
    /// templates folder, then at the book root. Without an extension `.md`
    /// is tried before `.canvas`.
    public static func templateCandidates(_ arg0: GS, _ ctx: OpCtx) throws -> [GS] {
        let arg = GoStr.trimSpace(arg0)
        if arg.isEmpty || reBadPath.matches(arg) || GoStr.containsAny(arg, GS(bytes: [0])) {
            throw errf(errInvalidArgs, "invalid template \"\(arg)\"")
        }
        func withExt(_ p: GS) -> [GS] {
            let low = GoStr.toLower(p)
            if GoStr.hasSuffix(low, ".md") || GoStr.hasSuffix(low, ".canvas") { return [p] }
            return [p + ".md", p + ".canvas"]
        }
        if GoStr.contains(arg, "/") { return withExt(arg) }
        return withExt(ctx.templatesFolder + "/" + arg) + withExt(arg)
    }

    /// `templateCandidates` for a book's templates folder ("" = "Modelos").
    public static func templateCandidates(_ arg: GS, templatesFolder: GS) throws -> [GS] {
        let c = OpCtx()
        if !templatesFolder.isEmpty { c.templates = TemplatesConfig(folder: templatesFolder) }
        return try templateCandidates(arg, c)
    }

    static func resolveTemplate(_ input: MultiIn, _ arg: GS, _ ctx: OpCtx) throws -> (GS, NoteIn) {
        let cands = try templateCandidates(arg, ctx)
        for p in cands {
            if let n = input.notes[p] { return (p, n) }
        }
        var e = errf(errNotFound, "template \"\(arg)\" not found")
        e.details = .obj(["template": .str(arg)])
        throw e
    }

    /// A template note split into its body, its frontmatter (cleaned: id,
    /// created_at and updated_at dropped; a `title` kept only when it
    /// holds a placeholder, since a literal title is the template's own
    /// name) and its kind.
    static func templateParts(_ p: GS, _ n: NoteIn, _ ctx: OpCtx) -> (body: GS, meta: JV?, kind: GS) {
        var kind = n.kind
        if GoStr.hasSuffix(GoStr.toLower(p), ".canvas") { return (n.text, nil, "canvas") }
        var body: GS
        var raw: JV?
        if ctx.inline {
            body = n.text
            let b = findFrontmatter(n.text)
            if b.ok {
                raw = readFrontmatter(n.text)
                body = n.text.from(b.end)
            }
            if kind.isEmpty && isKanbanText(n.text) { kind = "board" }
        } else {
            body = n.text
            raw = n.meta
            if kind.isEmpty, let kp = raw?["kanban-plugin"], !kp.isNull { kind = "board" }
        }
        if kind.isEmpty { kind = "markdown" }
        var meta: JV?
        for kv in raw?.obj ?? [] {
            switch kv.k {
            case "id", "created_at", "updated_at":
                continue
            case "title":
                if !(kv.v.isStr && GoStr.contains(kv.v.s, "{{")) { continue }
            default:
                break
            }
            if meta == nil { meta = .emptyObj() }
            meta!.set(kv.k, kv.v)
        }
        return (body, meta, kind)
    }

    /// Renders the placeholders of every string value (lists and flat maps
    /// included); values lumi cannot write back are dropped.
    static func renderMeta(_ meta: JV?, _ v0: TemplateVars) -> JV {
        var v = v0
        v.json = false
        func r(_ s: GS) -> GS { renderTemplateB(s, v).0 }
        let out = JV.emptyObj()
        for kv in meta?.obj ?? [] {
            var val = kv.v
            switch val.kind {
            case .str:
                val = .str(r(val.s))
            case .arr:
                val = .arr(val.arr.map { $0.isStr ? .str(r($0.s)) : $0 })
            case .obj:
                val = .obj(pairs: val.obj.map { ($0.k, $0.v.isStr ? .str(r($0.v.s)) : $0.v) })
            default:
                break
            }
            if renderMetaKey(kv.k, val, "\n") != nil { out.set(kv.k, val) }
        }
        return out
    }

    /// The template's frontmatter overridden by the op's own keys; `tags`
    /// are the union (template first).
    static func mergeMeta(_ tpl: JV?, _ own: JV?) -> JV? {
        if (tpl?.obj.isEmpty ?? true) && (own?.obj.isEmpty ?? true) { return nil }
        let out = JV.emptyObj()
        for kv in tpl?.obj ?? [] { out.set(kv.k, kv.v) }
        for kv in own?.obj ?? [] {
            if kv.k == "tags", let t = out["tags"] {
                out.set("tags", .arr(unionList(t, kv.v)))
                continue
            }
            out.set(kv.k, kv.v)
        }
        return out
    }

    static func asList(_ v: JV?) -> [JV] {
        guard let v, !v.isNull else { return [] }
        if v.isArr { return v.arr }
        return [v]
    }

    static func unionList(_ a: JV?, _ b: JV?) -> [JV] {
        var out: [JV] = []
        var seen = Set<GS>()
        for v in asList(a) + asList(b) {
            let k = JSONText.goMarshal(v)
            if !seen.contains(k) {
                seen.insert(k)
                out.append(v)
            }
        }
        return out
    }

    static func checkTemplateMeta(_ m: JV?) throws {
        guard let m else { return }
        if m.obj.count > 64 { throw errf(errInvalidArgs, "the frontmatter has more than 64 keys") }
        var size = 0
        for kv in m.obj { size += (renderMetaKey(kv.k, kv.v, "\n") ?? GS()).count }
        if size > 8192 { throw errf(errInvalidArgs, "the frontmatter exceeds 8 KB") }
    }

    // MARK: creating a note from a template

    struct TplCreate {
        /// Final path, extension included.
        var path: GS
        /// markdown | board | canvas
        var kind: GS
        var tplPath: GS = ""
        /// nil: no template.
        var tpl: NoteIn?
        var vars = TemplateVars()
        /// Appended after the rendered body (markdown, board).
        var extra: GS = ""
        /// The body without a template.
        var fallback: GS = ""
        /// The op's own frontmatter (wins).
        var own: JV?
        /// Ensure kanban-plugin: board.
        var needBoard = false

        /// The create step and the caret ({{cursor}}) as a UTF-16 offset in
        /// the new note's text (-1 when the template has none).
        func build(_ ctx: OpCtx) throws -> (RawStep, Int) {
            var body = fallback
            var cur = -1
            var meta = own
            if let tpl {
                let (tb, tmeta, _) = Ops.templateParts(tplPath, tpl, ctx)
                var v = vars
                v.json = kind == "canvas"
                (body, cur) = Ops.renderTemplateB(tb, v)
                meta = Ops.mergeMeta(Ops.renderMeta(tmeta, vars), own)
            }
            if !extra.isEmpty {
                if GoStr.trimSpace(body).isEmpty {
                    body = extra
                } else {
                    let trimmed = GoStr.trimRight(body, "\r\n")
                    if cur > trimmed.count { cur = trimmed.count }
                    body = trimmed + "\n\n" + extra
                }
            }
            if kind == "canvas" {
                meta = nil
            } else if needBoard && (meta?["kanban-plugin"] == nil || meta!["kanban-plugin"]!.isNull) && !Ops.isKanbanText(body) {
                let m = JV.obj(["kanban-plugin": .str("board")])
                for kv in meta?.obj ?? [] { m.set(kv.k, kv.v) }
                meta = m
            }
            try Ops.checkTemplateMeta(meta)
            let st = Ops.createStep(path, kind, body, meta, ctx)
            if cur >= 0 {
                var full = body
                if !st.edits.isEmpty { full = st.edits[0].insert }
                // meta is only ever inserted before the body (the template's
                // frontmatter was split off), so the caret moves by its length
                cur = OpsEdits.utf16Len(full) - OpsEdits.utf16Len(body) + OpsEdits.utf16Len(body.upTo(cur))
            }
            return (st, cur)
        }
    }

    static func dirOfPath(_ p: GS) -> GS {
        let d = pathDir(p)
        if d == "." || d == "/" { return "" }
        return d
    }

    static func extKind(_ kind: GS) -> GS { kind == "canvas" ? ".canvas" : ".md" }

    static func argKind(_ k: GS) throws -> GS {
        switch k {
        case "": return ""
        case "note", "markdown": return "markdown"
        case "board", "canvas": return k
        default: throw errf(errInvalidArgs, "kind is note, board or canvas")
        }
    }

    static func sortedKeys(_ m: [GS: NoteIn]) -> [GS] { m.keys.sorted() }
}
