import Foundation

// datesops.go: date.set, agenda.read, daily.open and the canvas timeline
// layout (docs/SPEC-DATES.md §3). The reader is OpsDates.swift.

/// A book's daily-note setting (SPEC-DATES §5).
public struct DailyConfig: Equatable, Sendable {
    /// "" = book root.
    public var folder: GS
    /// YYYY YY MM M DD D [literal]; "/" makes folders.
    public var format: GS
    /// Book-relative path of the template note ("" = none).
    public var template: GS

    public init(folder: GS = "Diário", format: GS = "YYYY-MM-DD", template: GS = "") {
        self.folder = folder
        self.format = format
        self.template = template
    }

    public static let `default` = DailyConfig()

    public static func from(_ v: JV?) -> DailyConfig {
        guard let v, v.isObj else { return .default }
        return DailyConfig(folder: v["folder"]?.strOr("") ?? "", format: v["format"]?.strOr("") ?? "",
                           template: v["template"]?.strOr("") ?? "")
    }

    public var jv: JV {
        let o = JV.emptyObj()
        o.set("folder", .str(folder))
        if !format.isEmpty { o.set("format", .str(format)) }
        if !template.isEmpty { o.set("template", .str(template)) }
        return o
    }
}

extension OpCtx {
    var dailyCfg: DailyConfig {
        guard var d = daily else { return .default }
        if d.format.isEmpty { d.format = DailyConfig.default.format }
        d.folder = GoStr.trim(d.folder, "/")
        return d
    }
}

extension Ops {
    // MARK: - daily-note paths

    static let reDailyTok = GoRegexp(#"\[[^\]]*\]|YYYY|YY|MM|M|DD|D"#)

    /// Render date (YYYY-MM-DD) with a daily format.
    public static func formatDaily(_ date: GS, _ format: GS) -> GS {
        guard let (y, m, d) = parseISODate(date) else { return "" }
        var out = GS()
        var last = 0
        for mm in reDailyTok.findAllIndex(format) {
            out += format.s(last, mm[0])
            let tok = format.s(mm[0], mm[1])
            switch tok {
            case "YYYY": out += GoStr.itoa(y)
            case "YY": out += pad2(y % 100)
            case "MM": out += pad2(m)
            case "M": out += GoStr.itoa(m)
            case "DD": out += pad2(d)
            case "D": out += GoStr.itoa(d)
            default: out += tok.s(1, tok.count - 1)
            }
            last = mm[1]
        }
        out += format.from(last)
        return out
    }

    /// The book-relative path of the daily note for date.
    public static func dailyPath(_ date: GS, _ cfg0: DailyConfig) -> GS {
        var cfg = cfg0
        if cfg.format.isEmpty { cfg.format = DailyConfig.default.format }
        var p = formatDaily(date, cfg.format) + ".md"
        let f = GoStr.trim(cfg.folder, "/")
        if !f.isEmpty { p = f + "/" + p }
        return p
    }

    /// The date of the daily note at p, or nil.
    public static func dailyDate(_ p0: GS, _ cfg0: DailyConfig) -> GS? {
        var cfg = cfg0
        if cfg.format.isEmpty { cfg.format = DailyConfig.default.format }
        var p = p0
        let folder = GoStr.trim(cfg.folder, "/")
        if !folder.isEmpty {
            if !GoStr.hasPrefix(p, folder + "/") { return nil }
            p = p.from(folder.count + 1)
        }
        if !GoStr.hasSuffix(p, ".md") { return nil }
        p = GoStr.trimSuffix(p, ".md")
        var re = "^"
        var groups: [GS] = []
        var last = 0
        for m in reDailyTok.findAllIndex(cfg.format) {
            re += GoRegexp.quoteMeta(cfg.format.s(last, m[0]).str)
            let tok = cfg.format.s(m[0], m[1])
            switch tok {
            case "YYYY": re += "([0-9]{4})"
            case "YY", "MM", "DD": re += "([0-9]{2})"
            case "M", "D": re += "([0-9]{1,2})"
            default:
                re += GoRegexp.quoteMeta(tok.s(1, tok.count - 1).str)
                last = m[1]
                continue
            }
            groups.append(tok)
            last = m[1]
        }
        re += GoRegexp.quoteMeta(cfg.format.from(last).str) + "$"
        guard let m = GoRegexp(re).find(p) else { return nil }
        var y = -1, mo = -1, d = -1
        for (i, g) in groups.enumerated() {
            let n = goAtoi(m[i + 1]) ?? 0
            switch g {
            case "YYYY": y = n
            case "YY": y = 2000 + n
            case "MM", "M": mo = n
            case "DD", "D": d = n
            default: break
            }
        }
        if y < 0 || mo < 0 || d < 0 { return nil }
        let s = GoStr.itoa(y) + "-" + pad2(mo) + "-" + pad2(d)
        if s.count != 10 || !validDate(s) { return nil }
        if formatDaily(s, cfg.format) != p { return nil }
        return s
    }

    // MARK: - date.set

    static let dateFields: Set<GS> = ["due", "scheduled", "start", "end", "date", "time", "remind", "recurrence"]

    struct Seg {
        var s: GS
        var off: Int
    }

    static let reRemindValue = GoRegexp(#"^(\d{4}-\d{2}-\d{2})(?: (\d{1,2}:\d{2}))?$"#)

    /// Check a date.set value for a field and normalise it.
    static func validDateValue(_ field: GS, _ v: GS, _ note: Bool) throws -> GS {
        switch field {
        case "due", "scheduled", "start", "end", "date":
            if note {
                let (d, t) = parseISODateTime(v)
                if !d.isEmpty { return t.isEmpty ? d : d + "T" + t }
                throw errf(errInvalidArgs, "\(field) must be YYYY-MM-DD or YYYY-MM-DDTHH:MM")
            }
            if !validDate(v) { throw errf(errInvalidArgs, "\(field) must be YYYY-MM-DD") }
            return v
        case "time":
            guard let hm = normTime(v) else { throw errf(errInvalidArgs, "time must be HH:MM") }
            return hm
        case "remind":
            guard let m = reRemindValue.find(GoStr.replace(v, "T", " ", 1)), validDate(m[1]) else {
                throw errf(errInvalidArgs, "remind must be YYYY-MM-DD or YYYY-MM-DD HH:MM")
            }
            if m[2].isEmpty { return m[1] }
            guard let hm = normTime(m[2]) else { throw errf(errInvalidArgs, "remind time must be HH:MM") }
            return note ? m[1] + "T" + hm : m[1] + " " + hm
        case "recurrence":
            let r = GoStr.join(GoStr.fields(v), " ")
            if parseRecurrence(r) == nil { throw errf(errInvalidArgs, "recurrence must be a rule like \"every week\"") }
            return r
        default:
            throw errf(errInvalidArgs, "unknown field \"\(field)\"")
        }
    }

    /// The token date.set appends (SPEC-DATES §2).
    static func canonicalDateToken(_ field: GS, _ v: GS, _ form: GS) -> GS {
        switch field {
        case "due": return form == "card" ? "@{" + v + "}" : "📅 " + v
        case "scheduled": return "⏳ " + v
        case "start": return "🛫 " + v
        case "time": return "@@{" + v + "}"
        case "remind": return "(@" + v + ")"
        case "recurrence": return "🔁 " + v
        default: return ""
        }
    }

    struct SegTok {
        var t: DateToken
        var seg: Int
    }

    /// Set field on a task line, a card or a canvas node's text (segs: the
    /// content lines at absolute offsets; appends go to segs[0]). form is
    /// task|card|node; val nil clears.
    static func planDateOnSegs(_ segs: [Seg], _ field: GS, _ val: GS?, _ form: GS) throws -> [OpEdit] {
        var toks: [SegTok] = []
        for (i, s) in segs.enumerated() {
            for t in parseDateTokens(s.s) { toks.append(SegTok(t: t, seg: i)) }
        }
        func find(_ f: GS, _ pred: ((SegTok) -> Bool)? = nil) -> SegTok? {
            toks.first { $0.t.field == f && (pred == nil || pred!($0)) }
        }
        func abs(_ t: SegTok, _ s: Int, _ e: Int, _ ins: GS) -> OpEdit {
            let o = segs[t.seg].off
            return OpEdit(o + s, o + e, ins)
        }
        func remove(_ t: SegTok) -> OpEdit {
            let (s, e) = tokenRemoval(segs[t.seg].s, Token(field: "", value: "", start: t.t.start, end: t.t.end, vStart: 0, vEnd: 0))
            return abs(t, s, e, "")
        }
        func appendTok(_ tok: GS) -> OpEdit {
            let p = appendPoint(segs[0].s)
            return OpEdit(segs[0].off + p, segs[0].off + p, p > 0 ? " " + tok : tok)
        }
        var es: [OpEdit] = []
        switch field {
        case "due", "scheduled", "start", "recurrence":
            let t = find(field)
            if let t, let val {
                es.append(abs(t, t.t.vStart, t.t.vEnd, val))
            } else if let t {
                es.append(remove(t))
            } else if let val {
                es.append(appendTok(canonicalDateToken(field, val, form)))
            }
        case "remind":
            let t = find("remind")
            if let t, var v = val {
                let end = t.t.tEnd >= 0 ? t.t.tEnd : t.t.vEnd
                if t.t.form != "reminder" && t.t.tStart >= 0 && t.t.tStart > t.t.vEnd && segs[t.seg].s[t.t.vEnd] == ch("T") {
                    v = GoStr.replace(v, " ", "T", 1)
                }
                es.append(abs(t, t.t.vStart, end, v))
            } else if let t {
                es.append(remove(t))
            } else if let val {
                es.append(appendTok(canonicalDateToken("remind", val, form)))
            }
        case "time":
            if let t = find("time") {
                if let val { es.append(abs(t, t.t.vStart, t.t.vEnd, val)) } else { es.append(remove(t)) }
            } else if form == "card" {
                if let val { es.append(appendTok(canonicalDateToken("time", val, form))) }
            } else if let t = find("due", { $0.t.tStart >= 0 }) {
                // Tasks have no time: it lives on a timed due (Dataview) or
                // in the reminder (SPEC-DATES §2).
                if let val {
                    es.append(abs(t, t.t.tStart, t.t.tEnd, val))
                } else {
                    es.append(abs(t, t.t.vEnd, t.t.tEnd, ""))
                }
            } else if let t = find("remind") {
                if val == nil && t.t.tStart >= 0 {
                    es.append(abs(t, t.t.vEnd, t.t.tEnd, ""))
                } else if let val, t.t.tStart >= 0 {
                    es.append(abs(t, t.t.tStart, t.t.tEnd, val))
                } else if let val {
                    es.append(abs(t, t.t.vEnd, t.t.vEnd, " " + val))
                }
            } else if let val {
                guard let due = find("due") else {
                    throw errf(errInvalidArgs, "a time needs a due date (set due first, or set remind)")
                }
                es.append(appendTok(canonicalDateToken("remind", due.t.value + " " + val, form)))
            }
        default:
            throw errf(errInvalidArgs, "field \"\(field)\" does not apply here")
        }
        var out: [OpEdit] = []
        for e in es {
            if e.from == e.to {
                out.append(e)
                continue
            }
            var cur = GS()
            for s in segs where e.from >= s.off && e.to <= s.off + s.s.count {
                cur = s.s.s(e.from - s.off, e.to - s.off)
            }
            if let t = OpsEdits.diffRange(cur, e.insert, e.from) { out.append(t) }
        }
        return out
    }

    static func planDateSet(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["target", "field", "value"])
        let tgA = try a.obj("target", ["id", "lane", "h", "i", "n", "node", "note"]) ?? OpArgs(unchecked: .emptyObj())
        let field = try a.str("field")
        guard let rawValue = a.raw("value") else { throw errf(errInvalidArgs, "value is required (null clears)") }
        let tgID = try tgA.str("id"), tgLane = try tgA.str("lane"), tgH = try tgA.str("h")
        let tgI = try tgA.optInt("i"), tgN = try tgA.optInt("n")
        let tgNode = try tgA.str("node"), isNote = try tgA.bool("note")
        var val: GS?
        if !rawValue.isNull {
            guard rawValue.isStr else { throw errf(errInvalidArgs, "value must be a string or null") }
            val = try validDateValue(field, GoStr.trimSpace(rawValue.s), isNote)
        } else if !dateFields.contains(field) {
            throw errf(errInvalidArgs, "unknown field \"\(field)\"")
        }
        if isNote {
            if !tgID.isEmpty || !tgH.isEmpty || !tgNode.isEmpty { throw errf(errInvalidArgs, "target: note takes no address") }
            if ctx.kind == "canvas" { throw errf(errWrongKind, "canvas notes have no frontmatter") }
            if field == "time" { throw errf(errInvalidArgs, "notes take a datetime due (YYYY-MM-DDTHH:MM), not time") }
            let p = MetaPatch()
            let cur = currentMeta(text, ctx)
            if let val {
                p.sets = .obj([field: .str(val)])
            } else if cur?[field] != nil {
                p.unset = [field]
            }
            let plan = Plan()
            withMeta(text, ctx, plan, p)
            let meta = JV.emptyObj()
            for kv in cur?.obj ?? [] { meta.set(kv.k, kv.v) }
            for kv in p.sets.obj { meta.set(kv.k, kv.v) }
            for k in p.unset { meta.del(k) }
            plan.result = .obj(["target": .obj(["note": .bool(true)]), "dates": frontmatterDates(meta).jv])
            return plan
        }
        if field == "end" || field == "date" {
            throw errf(errInvalidArgs, "\(field) applies to notes only ({\"note\": true})")
        }
        if !tgNode.isEmpty {
            if ctx.kind != "canvas" { throw errf(errWrongKind, "node targets apply to canvases") }
            let p = try needCanvas(text, ctx)
            guard let n = p.node(tgNode) else { throw staleCanvas(p, "node \"\(tgNode)\" not found") }
            guard n.typ == "text", let tv = n.raw.get("text"), tv.isStr else {
                throw errf(errInvalidArgs, "dates live in text nodes")
            }
            let nt = tv.s
            var segs: [Seg] = []
            var off = 0
            for l in GoStr.split(nt, "\n") {
                segs.append(Seg(s: GoStr.trimSuffix(l, "\r"), off: off))
                off += l.count + 1
            }
            let es = try planDateOnSegs(segs, field, val, "node")
            let newText = OpsEdits.apply(nt, mustNorm(nt, es))
            let plan = Plan(result: .obj(["target": .obj(["node": .str(tgNode)]), "dates": nodeDates(newText).jv]))
            if newText == nt { return plan }
            let out = n.raw.clone()
            out.set("text", .str(newText))
            var d = p.data
            for i in d.nodes.indices where d.nodes[i] === n.raw { d.nodes[i] = out }
            plan.edits = commitCanvas(text, p, d)
            return plan
        }
        if ctx.kind == "canvas" { throw errf(errInvalidArgs, "canvas targets are {\"node\": id}") }
        if ctx.kind == "board" {
            if tgN != nil { throw errf(errInvalidArgs, "card targets are {id} or {lane, h, i}") }
            let b = try needBoard(text, ctx)
            let c = try resolveCard(b, ctx, CardAddr(id: tgID, lane: tgLane, h: tgH, i: tgI ?? 0))
            let es = try planDateOnSegs(cardSegs(b, c), field, val, "card")
            let after = OpsEdits.apply(b.text, mustNorm(b.text, es))
            let ab = parseKanban(after)
            let nc = ab.lanes[c.lane].cards[c.index]
            return Plan(edits: es, result: .obj(["target": addrOf(ab, nc).jv, "dates": cardDates(ab, nc).jv]))
        }
        if !tgLane.isEmpty || tgI != nil { throw errf(errInvalidArgs, "task targets are {id} or {h, n}") }
        try needMarkdown(ctx)
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, LineAddr(id: tgID, h: tgH, n: tgN ?? 0), isTask, ctx)
        let l = ls[i]
        let es = try planDateOnSegs([Seg(s: text.s(l.contentStart, l.cEnd), off: l.contentStart)], field, val, "task")
        let after = OpsEdits.apply(text, mustNorm(text, es))
        let als = scanMarkdown(after)
        return Plan(edits: es, result: .obj(["target": lineAddrOf(als, i, isTask).jv, "dates": datesOf(als[i].s).jv]))
    }

    /// The card's first line after the checkbox, then its continuation
    /// lines (absolute offsets, CR stripped).
    static func cardSegs(_ b: Board, _ c: Card) -> [Seg] {
        var segs: [Seg] = []
        var pos = c.textStart
        while pos <= c.textEnd {
            let la = lineAt(b.text, pos)
            let ce = Swift.min(la.cEnd, c.textEnd)
            segs.append(Seg(s: b.text.s(pos, ce), off: pos))
            if la.next <= pos || la.next > c.textEnd { break }
            pos = la.next
        }
        return segs
    }

    static func cardDates(_ b: Board, _ c: Card) -> Dates {
        var d = Dates()
        for s in cardSegs(b, c) { d.merge(datesOf(s.s)) }
        return d
    }

    static func nodeDates(_ text: GS) -> Dates {
        var d = Dates()
        for l in GoStr.split(text, "\n") { d.merge(datesOf(GoStr.trimSuffix(l, "\r"))) }
        return d
    }

    // MARK: - agenda

    /// One dated (or undated) thing in a book (SPEC-DATES §3.2).
    public struct AgendaItem: Sendable {
        /// task|card|canvas|note|daily
        public var kind: GS = ""
        public var note: GS = ""
        public var addr: JV?
        /// 1-based source line (tasks, cards), 0 when none.
        public var line = 0
        public var order = 0
        public var title: GS = ""
        public var date: GS = ""
        public var due: GS = ""
        public var scheduled: GS = ""
        public var start: GS = ""
        public var end: GS = ""
        public var time: GS = ""
        public var remind: GS = ""
        public var recurrence: GS = ""
        public var done = false
        public var overdue = false
        public var lane: GS = ""
        public var board: GS = ""
        public var priority: GS = ""
        public var tags: [GS] = []
        public var assignees: [GS] = []
        public var color: GS = ""
        /// The task/card marker when it is not plain GFM (SPEC-PROJECTS
        /// §2): IN_PROGRESS shows as "em andamento".
        public var status: StatusView?
        /// The note this task or card links to when that note is an
        /// agenda item of its own with the same due or remind (a promoted
        /// item, SPEC-DATES §3.2): the note's item is folded into this one.
        public var linkedNote: GS = ""
        /// Server only: the note row id.
        public var noteID: GS = ""
        /// Server only: linkedNote's row id.
        public var linkedNoteID: GS = ""
        /// The unresolved links of a task or card's text (not on the wire;
        /// linkAgenda resolves them).
        var links: [AgendaLink] = []
        /// A note item's frontmatter status (closeAgendaByWorkflow closes
        /// it when it is its project's last workflow lane; not on the wire).
        var noteStatus: GS = ""

        public init() {}

        mutating func setDates(_ d: Dates) {
            due = d.due; scheduled = d.scheduled; start = d.start; end = d.end
            time = d.time; remind = d.remind; recurrence = d.recurrence; priority = d.priority
            date = d.primary
            if time.isEmpty && d.remind.count == 16 && d.remind.upTo(10) == date { time = d.remind.from(11) }
        }

        public var jv: JV {
            let o = JV.emptyObj()
            o.set("kind", .str(kind))
            o.set("note", .str(note))
            if let addr { o.set("addr", addr) }
            if line != 0 { o.set("line", .int(line)) }
            o.set("order", .int(order))
            o.set("title", .str(title))
            for (k, v) in [("date", date), ("due", due), ("scheduled", scheduled), ("start", start), ("end", end),
                           ("time", time), ("remind", remind), ("recurrence", recurrence)] where !v.isEmpty {
                o.set(GS(k), .str(v))
            }
            o.set("done", .bool(done))
            if overdue { o.set("overdue", .bool(true)) }
            for (k, v) in [("lane", lane), ("board", board), ("priority", priority)] where !v.isEmpty { o.set(GS(k), .str(v)) }
            if !tags.isEmpty { o.set("tags", .strs(tags)) }
            if !assignees.isEmpty { o.set("assignees", .strs(assignees)) }
            if !color.isEmpty { o.set("color", .str(color)) }
            if let status { o.set("status", status.jv) }
            if !linkedNote.isEmpty { o.set("linked_note", .str(linkedNote)) }
            if !noteID.isEmpty { o.set("note_id", .str(noteID)) }
            if !linkedNoteID.isEmpty { o.set("linked_note_id", .str(linkedNoteID)) }
            return o
        }

        public static func from(_ v: JV) -> AgendaItem {
            var it = AgendaItem()
            func g(_ k: GS) -> GS { v[k]?.strOr("") ?? "" }
            it.kind = g("kind"); it.note = g("note"); it.addr = v["addr"]
            it.line = Int(v["line"]?.n ?? 0); it.order = Int(v["order"]?.n ?? 0)
            it.title = g("title"); it.date = g("date"); it.due = g("due"); it.scheduled = g("scheduled")
            it.start = g("start"); it.end = g("end"); it.time = g("time"); it.remind = g("remind")
            it.recurrence = g("recurrence"); it.done = v["done"]?.b ?? false; it.overdue = v["overdue"]?.b ?? false
            it.lane = g("lane"); it.board = g("board"); it.priority = g("priority")
            it.tags = (v["tags"]?.arr ?? []).map(\.s); it.assignees = (v["assignees"]?.arr ?? []).map(\.s)
            it.color = g("color"); it.noteID = g("note_id")
            it.linkedNote = g("linked_note"); it.linkedNoteID = g("linked_note_id")
            it.status = StatusView.from(v["status"])
            return it
        }
    }

    /// One link of a task or card's text, unresolved.
    struct AgendaLink: Sendable {
        var wiki: Bool
        var target: GS
    }

    /// The non-embed links of a task or card's text.
    static func itemLinks(_ text: GS) -> [AgendaLink] {
        scanLinks(text, 0).filter { !$0.embed }.map { AgendaLink(wiki: $0.wiki, target: $0.wiki ? $0.target : $0.dest) }
    }

    static let reWS = GoRegexp(#"[ \t]+"#)

    /// Strip date and metadata tokens from a line of prose.
    static func agendaTitle(_ s: GS) -> (GS, [GS], [GS]) {
        var cut: [OpEdit] = []
        var tags: [GS] = [], people: [GS] = []
        for t in parseDateTokens(s) { cut.append(OpEdit(t.start, t.end, "")) }
        for t in parseTokens(s) {
            if t.field == "tag" { tags.append(t.value) }
            if t.field == "assignee" { people.append(t.value) }
            cut.append(OpEdit(t.start, t.end, ""))
        }
        // links read as their labels (embeds stay as written)
        for l in scanLinks(s, 0) where !l.embed { cut.append(OpEdit(l.start, l.end, linkLabelText(l))) }
        cut = stableSorted(cut) { $0.from < $1.from }
        var b = GS()
        var last = 0
        for e in cut {
            if e.from < last {
                if e.to > last { last = e.to }
                continue
            }
            b += s.s(last, e.from)
            b += e.insert
            last = e.to
        }
        b += s.from(last)
        var collapsed = GS()
        var prev = 0
        for m in reWS.findAllIndex(b) {
            collapsed += b.s(prev, m[0]) + " "
            prev = m[1]
        }
        collapsed += b.from(prev)
        return (GoStr.trimSpace(collapsed), tags, people)
    }

    /// What a link reads as in plain text.
    static func linkLabelText(_ l: LinkRef) -> GS {
        if !l.wiki { return unescapeMD(l.label) }
        if l.hasAlias && !GoStr.trimSpace(l.alias).isEmpty { return GoStr.trimSpace(l.alias) }
        if !l.target.isEmpty { return l.target }
        return l.frag
    }

    /// The folder and workflow lanes of a project note (<dir>/project.md,
    /// `lumi: project`, a non-empty workflow).
    public static func projectWorkflow(_ p: GS, _ n: NoteIn, _ ctx: OpCtx) -> (dir: GS, workflow: [GS])? {
        if p != "project.md" && !GoStr.hasSuffix(p, "/project.md") { return nil }
        let meta = noteMeta(n, noteCtx(ctx, p, n))
        if metaStr(meta, "lumi") != "project" { return nil }
        let wf = stringList(meta?["workflow"])
        if wf.isEmpty { return nil }
        return (dirOfPath(p), wf)
    }

    /// Mark done every "note" item whose status is the last workflow lane
    /// of the nearest enclosing project (SPEC-DATES §3.2).
    public static func closeAgendaByWorkflow(_ items: inout [AgendaItem], _ workflows: [GS: [GS]]) {
        if workflows.isEmpty { return }
        for i in items.indices {
            let it = items[i]
            if it.kind != "note" || it.done || it.noteStatus.isEmpty { continue }
            var best: GS = "", found = false
            for d in workflows.keys where (d.isEmpty || GoStr.hasPrefix(it.note, d + "/")) && (!found || d.count > best.count) {
                best = d
                found = true
            }
            if found && statusCloses(it.noteStatus, workflows[best]!) { items[i].done = true }
        }
    }

    static func agendaNoteTitle(_ p: GS, _ meta: JV?) -> GS {
        if let t = meta?["title"], t.isStr, !GoStr.trimSpace(t.s).isEmpty { return GoStr.trimSpace(t.s) }
        var base = pathBase(p)
        let i = GoStr.lastIndexByte(base, ch("."))
        if i > 0 { base = base.upTo(i) }
        return base
    }

    /// Every agenda item of one note, unfiltered.
    public static func agendaNote(_ p: GS, _ n: NoteIn, _ ctx: OpCtx) -> [AgendaItem] {
        let nc = noteCtx(ctx, p, n)
        var out: [AgendaItem] = []
        var order = 0
        func add(_ it0: AgendaItem) {
            var it = it0
            it.note = p
            it.order = order
            order += 1
            out.append(it)
        }
        let text = n.text
        var meta: JV?
        if nc.kind != "canvas" { meta = noteMeta(n, nc) }
        if let day = dailyDate(p, nc.dailyCfg) {
            var it = AgendaItem()
            it.kind = "daily"
            it.title = agendaNoteTitle(p, nil)
            it.date = day
            it.addr = .obj(["note": .bool(true)])
            add(it)
        } else {
            let fd = frontmatterDates(meta)
            if !fd.isZero {
                var it = AgendaItem()
                it.kind = "note"
                it.title = agendaNoteTitle(p, meta)
                it.addr = .obj(["note": .bool(true)])
                it.setDates(fd)
                if it.date.isEmpty && !fd.end.isEmpty { it.date = fd.end }
                if let s = meta?["status"], s.isStr {
                    it.noteStatus = s.s
                    it.done = statusCloses(s.s, [])
                }
                add(it)
            }
        }
        switch nc.kind {
        case "board":
            let b = parseKanban(text)
            let board = agendaNoteTitle(p, meta)
            for l in b.lanes {
                for c in l.cards {
                    let segs = cardSegs(b, c)
                    let d = cardDates(b, c)
                    let (title, tags, people) = agendaTitle(segs[0].s)
                    var it = AgendaItem()
                    it.kind = "card"
                    it.addr = addrOf(b, c).jv
                    it.line = GoStr.count(text.upTo(c.start), "\n") + 1
                    it.title = title
                    it.tags = tags
                    it.assignees = people
                    it.lane = l.title
                    it.board = board
                    it.done = nc.cardDone(c) || l.complete || !d.done.isEmpty || !d.cancelled.isEmpty
                    if c.hasCheckbox {
                        let st = nc.statuses.of(c.status)
                        if !st.isTask { continue } // NON_TASK markers are not agenda items
                        it.status = statusView(nc.statuses, c.status, c.modifier)
                    }
                    it.setDates(d)
                    it.links = itemLinks(text.s(c.textStart, c.textEnd))
                    add(it)
                }
            }
        case "canvas":
            guard let cp = try? parseCanvasText(text) else { return out }
            for nd in cp.nodes {
                guard nd.typ == "text", let tv = nd.raw.get("text"), tv.isStr else { continue }
                let d = nodeDates(tv.s)
                if d.isZero && d.recurrence.isEmpty { continue }
                var first = GS()
                for l in GoStr.split(tv.s, "\n") where !GoStr.trimSpace(l).isEmpty {
                    first = GoStr.trimSuffix(l, "\r")
                    break
                }
                first = GoStr.trimLeft(first, "# ")
                first = GoStr.trimPrefix(GoStr.trimPrefix(first, "- [ ] "), "- [x] ")
                let (title, tags, people) = agendaTitle(first)
                var it = AgendaItem()
                it.kind = "canvas"
                it.addr = .obj(["node": .str(nd.id)])
                it.title = title
                it.tags = tags
                it.assignees = people
                it.done = !d.done.isEmpty || !d.cancelled.isEmpty
                it.color = sOr(nd.raw.get("color"))
                it.setDates(d)
                add(it)
            }
        default:
            let ls = scanMarkdown(text)
            for (i, l) in ls.enumerated() where isTask(l) {
                let d = datesOf(l.s)
                let (title, tags, people) = agendaTitle(text.s(l.contentStart, l.cEnd))
                let st = nc.statuses.of(l.status)
                if !st.isTask { continue } // NON_TASK markers are not agenda items
                var it = AgendaItem()
                it.kind = "task"
                it.addr = lineAddrOf(ls, i, isTask).jv
                it.line = i + 1
                it.title = title
                it.tags = tags
                it.assignees = people
                it.done = st.isDone || !d.done.isEmpty || !d.cancelled.isEmpty
                it.status = statusView(nc.statuses, l.status, l.mod)
                it.setDates(d)
                it.links = itemLinks(text.s(l.contentStart, l.cEnd))
                add(it)
            }
        }
        return out
    }

    /// agenda.read's args.
    public struct AgendaQuery: Sendable {
        public var from: GS = ""
        public var to: GS = ""
        public var include: [GS] = []
        public var done = false
        public var overdue: Bool?
        public var undated = false
        public var limit = 0
        public init(from: GS = "", to: GS = "", include: [GS] = [], done: Bool = false, overdue: Bool? = nil,
                    undated: Bool = false, limit: Int = 0) {
            self.from = from
            self.to = to
            self.include = include
            self.done = done
            self.overdue = overdue
            self.undated = undated
            self.limit = limit
        }

        public var jv: JV {
            let o = JV.obj(["from": .str(from), "to": .str(to)])
            if !include.isEmpty { o.set("include", .strs(include)) }
            if done { o.set("done", .bool(true)) }
            if let overdue { o.set("overdue", .bool(overdue)) }
            if undated { o.set("undated", .bool(true)) }
            if limit > 0 { o.set("limit", .int(limit)) }
            return o
        }
    }

    static let agendaKinds: Set<GS> = ["tasks", "cards", "canvas", "notes", "daily"]
    static let kindGroup: [GS: GS] = ["task": "tasks", "card": "cards", "canvas": "canvas", "note": "notes", "daily": "daily"]

    public static func parseAgendaQuery(_ raw: JV?) throws -> AgendaQuery {
        let a = try OpArgs(raw, ["from", "to", "include", "done", "overdue", "undated", "limit"])
        var q = AgendaQuery()
        q.from = try a.str("from")
        q.to = try a.str("to")
        q.include = try a.strList("include") ?? []
        q.done = try a.bool("done")
        q.overdue = try a.optBool("overdue")
        q.undated = try a.bool("undated")
        q.limit = try a.int("limit")
        guard let fa = dayNumber(q.from), let tb = dayNumber(q.to), q.to >= q.from else {
            throw errf(errInvalidArgs, "from and to are YYYY-MM-DD with from ≤ to")
        }
        if tb - fa > 366 { throw errf(errInvalidArgs, "the window is at most 366 days") }
        for k in q.include where !agendaKinds.contains(k) { throw errf(errInvalidArgs, "include: unknown kind \"\(k)\"") }
        if q.limit <= 0 || q.limit > 2000 { q.limit = 2000 }
        return q
    }

    /// Sets linkedNote on every task and card whose text links (wikilink
    /// or markdown link, resolved by the shared resolver relative to the
    /// item's note) to a "note" item with the same due or the same remind
    /// (SPEC-DATES §3.2). `paths` are the book's files. filterAgenda then
    /// drops those notes' own items.
    public static func linkAgenda(_ items: inout [AgendaItem], _ paths: [GS]) {
        var notes: [GS: Int] = [:]
        for (i, it) in items.enumerated() where it.kind == "note" { notes[it.note] = i }
        if notes.isEmpty { return }
        var ix: LinkIndex?
        for i in items.indices {
            items[i].linkedNote = ""
            let it = items[i]
            if (it.kind != "task" && it.kind != "card") || it.links.isEmpty { continue }
            if ix == nil { ix = LinkIndex(paths) }
            for l in it.links {
                let p: GS? = l.wiki ? ix!.resolve(it.note, l.target, nil)?.0 : ix!.resolveMarkdown(it.note, l.target)
                guard let p, p != it.note, let j = notes[p] else { continue }
                let n = items[j]
                if (!it.due.isEmpty && it.due == n.due) || (!it.remind.isEmpty && it.remind == n.remind) {
                    items[i].linkedNote = p
                    break
                }
            }
        }
    }

    /// Select and sort items for a query (SPEC-DATES §3.2). A "note" item
    /// is dropped when a selected task or card stands for it (linkedNote).
    public static func filterAgenda(_ items: [AgendaItem], _ q: AgendaQuery, _ today: GS) -> (items: [AgendaItem], truncated: Bool) {
        let inc = Set(q.include)
        let overdue = q.overdue ?? true
        func inWin(_ d: GS) -> Bool { !d.isEmpty && d.upTo(10) >= q.from && d.upTo(10) <= q.to }
        var out: [AgendaItem] = []
        for it0 in items {
            var it = it0
            if !inc.isEmpty && !inc.contains(kindGroup[it.kind] ?? "") { continue }
            if it.done && !q.done { continue }
            it.overdue = !it.done && !it.due.isEmpty && it.due < today
            var ok = false, dated = false
            for d in [it.due, it.scheduled, it.start, it.end, it.date, it.remind] where !d.isEmpty {
                dated = true
                ok = ok || inWin(d)
            }
            var s = it.start, e = it.due
            if s.isEmpty { s = it.date }
            if !it.end.isEmpty { e = it.end }
            if !s.isEmpty && !e.isEmpty && s <= q.to && e >= q.from { ok = true }
            if !ok && overdue && !it.done && !it.due.isEmpty && it.due < q.from {
                ok = true
                it.date = it.due
            }
            if !ok && !dated && q.undated && (it.kind == "task" || it.kind == "card") { ok = true }
            if ok { out.append(it) }
        }
        let linked = Set(out.map(\.linkedNote).filter { !$0.isEmpty })
        if !linked.isEmpty { out.removeAll { $0.kind == "note" && linked.contains($0.note) } }
        let sorted = out.enumerated().sorted { x, y in
            let a = x.element, b = y.element
            if a.date.isEmpty != b.date.isEmpty { return !a.date.isEmpty }
            if a.date != b.date { return a.date < b.date }
            if a.time != b.time { return a.time < b.time }
            if a.note != b.note { return a.note < b.note }
            if a.order != b.order { return a.order < b.order }
            return x.offset < y.offset
        }.map(\.element)
        let limit = q.limit <= 0 ? 2000 : q.limit
        if sorted.count > limit { return (Array(sorted.prefix(limit)), true) }
        return (sorted, false)
    }

    /// The agenda.read result object.
    static func agendaResult(_ q: AgendaQuery, _ today: GS, _ items: [AgendaItem], _ truncated: Bool) -> JV {
        let o = JV.obj(["from": .str(q.from), "to": .str(q.to), "today": .str(today)])
        if truncated { o.set("truncated", .bool(true)) }
        o.set("items", .arr(items.map(\.jv)))
        return o
    }

    static func planAgendaRead(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let q = try parseAgendaQuery(raw)
        var all: [AgendaItem] = []
        var wfs: [GS: [GS]] = [:]
        for k in input.notes.keys.sorted() {
            all += agendaNote(k, input.notes[k]!, ctx)
            if let w = projectWorkflow(k, input.notes[k]!, ctx) { wfs[w.dir] = w.workflow }
        }
        closeAgendaByWorkflow(&all, wfs)
        linkAgenda(&all, linkFiles(input))
        let (items, trunc) = filterAgenda(all, q, ctx.todayDate)
        return ([], agendaResult(q, ctx.todayDate, items, trunc))
    }

    // MARK: - daily.open

    /// Substitutes {{date}} (in the daily format), {{date:FORMAT}} and
    /// {{title}} through the shared renderer (no clock: {{time}} is left
    /// as written; {{cursor}} is removed).
    public static func renderDailyTemplate(_ s: GS, _ date: GS, _ format: GS, _ title: GS) -> GS {
        renderTemplate(s, TemplateVars(title: title, date: date, dateFormat: format)).text
    }

    static func planDailyOpen(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["date", "template"])
        var date = try a.str("date")
        let tplArg = try a.str("template")
        if date.isEmpty { date = ctx.todayDate }
        if !validDate(date) { throw errf(errInvalidArgs, "date must be YYYY-MM-DD") }
        let cfg = ctx.dailyCfg
        let p = try cleanPath(dailyPath(date, cfg), "")
        if exists(input, p) {
            return ([], .obj(["path": .str(p), "date": .str(date), "created": .bool(false)]))
        }
        let tpl = tplArg.isEmpty ? cfg.template : tplArg
        var vars = ctx.templateVars(GoStr.trimSuffix(pathBase(p), ".md"), dirOfPath(p))
        (vars.date, vars.dateFormat) = (date, cfg.format)
        var c = TplCreate(path: p, kind: "markdown", vars: vars)
        if !tpl.isEmpty {
            let (tp, tn) = try resolveTemplate(input, tpl, ctx)
            if templateParts(tp, tn, ctx).kind == "canvas" {
                throw errf(errInvalidArgs, "a daily note cannot use the canvas template \(tp)")
            }
            (c.tplPath, c.tpl) = (tp, tn)
        }
        let (st, cur) = try c.build(ctx)
        let res = JV.obj(["path": .str(p), "date": .str(date), "created": .bool(true)])
        if cur >= 0 { res.set("cursor", .int(cur)) }
        return ([st], res)
    }

    // MARK: - canvas timeline layout

    /// Columns by date (undated last), rows by lane (node colour,
    /// uncoloured first, then colours in file order); a cell stacks by
    /// time, then file order.
    static func layoutTimeline(_ gap: Double, _ ts: [CNode], _ pos: inout [GS: (Double, Double)]) {
        var minX = Double.infinity, minY = Double.infinity, maxW = 0.0, maxH = 0.0
        for t in ts {
            minX = Swift.min(minX, t.x)
            minY = Swift.min(minY, t.y)
            maxW = Swift.max(maxW, t.w)
            maxH = Swift.max(maxH, t.h)
        }
        struct TN {
            var n: CNode
            var date: GS
            var time: GS
            var lane: Int
            var ord: Int
        }
        var laneIdx: [GS: Int] = ["": 0]
        var lanes = 1
        var items: [TN] = []
        var dates = Set<GS>()
        for (i, t) in ts.enumerated() {
            var d = Dates()
            if t.typ == "text", let tv = t.raw.get("text"), tv.isStr { d = nodeDates(tv.s) }
            let c = sOr(t.raw.get("color"))
            if laneIdx[c] == nil {
                laneIdx[c] = lanes
                lanes += 1
            }
            let it = TN(n: t, date: d.primary, time: d.time, lane: laneIdx[c]!, ord: i)
            if !it.date.isEmpty { dates.insert(it.date) }
            items.append(it)
        }
        let cols = dates.sorted()
        var colOf: [GS: Int] = [:]
        for (i, d) in cols.enumerated() { colOf[d] = i }
        items.sort { a, b in
            if a.lane != b.lane { return a.lane < b.lane }
            if a.time != b.time { return a.time < b.time }
            return a.ord < b.ord
        }
        func col(_ it: TN) -> Int { it.date.isEmpty ? cols.count : colOf[it.date]! }
        var count: [Int: Int] = [:]
        var rank = [Int](repeating: 0, count: items.count)
        var bandRows = [Int](repeating: 0, count: lanes)
        for (i, it) in items.enumerated() {
            let k = col(it) * 100_000 + it.lane
            rank[i] = count[k] ?? 0
            count[k] = rank[i] + 1
            if count[k]! > bandRows[it.lane] { bandRows[it.lane] = count[k]! }
        }
        var bandTop = [Double](repeating: 0, count: lanes)
        var y = minY
        for l in 0..<lanes {
            bandTop[l] = y
            y += Double(bandRows[l]) * (maxH + gap)
        }
        for (i, it) in items.enumerated() {
            pos[it.n.id] = (minX + Double(col(it)) * (maxW + gap), bandTop[it.lane] + Double(rank[i]) * (maxH + gap))
        }
    }
}
