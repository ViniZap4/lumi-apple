import Foundation

// tokens.go: inline metadata tokens on a card or task line (SPEC-OPS
// §5.4; Q11 (a)). Readers accept every form; writers emit the canonical one.

extension Ops {
    static let reTokDue = GoRegexp(#"@\{(\d{4}-\d{2}-\d{2})\}"#)
    static let reTokDueDV = GoRegexp(#"\[due::[ \t]*(\d{4}-\d{2}-\d{2})[ \t]*\]"#)
    static let reTokDueEmoji = GoRegexp(#"📅[ \t]*(\d{4}-\d{2}-\d{2})"#)
    static let reTokTime = GoRegexp(#"@@\{(\d{1,2}:\d{2})\}"#)
    static let reTokEst = GoRegexp(#"\[est::[ \t]*([0-9]+(?:\.[0-9]+)?)[ \t]*\]"#)
    static let reTokDone = GoRegexp(#"✅[ \t]*(\d{4}-\d{2}-\d{2})"#)
    static let reTokCreated = GoRegexp(#"➕[ \t]*(\d{4}-\d{2}-\d{2})"#)
    static let reTokCancel = GoRegexp(#"❌[ \t]*(\d{4}-\d{2}-\d{2})"#)
    static let reTokTag = GoRegexp(#"#([\p{L}\p{N}_/-]+)"#)
    static let reTokUser = GoRegexp(#"@([A-Za-z0-9_][A-Za-z0-9_.-]*)"#)
    static let reTokID = GoRegexp(#"[ \t]\^([A-Za-z0-9-]+)[ \t]*$"#)
    static let rePriority = GoRegexp(#"^p[1-3]$"#)
    static let reTagValue = GoRegexp(#"^[\p{L}\p{N}_/-]+$"#)
    static let reUserValue = GoRegexp(#"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#)
    static let reTimeValue = GoRegexp(#"^\d{1,2}:\d{2}$"#)

    fileprivate static func tokBoundary(_ line: GS, _ i: Int) -> Bool {
        i == 0 || line[i - 1] == ch(" ") || line[i - 1] == ch("\t")
    }

    /// Scan a single line. Tokens inside `code` spans are ignored.
    static func parseTokens(_ line: GS) -> [Token] {
        let masked = maskCode(line)
        var out: [Token] = []
        var taken = [Bool](repeating: false, count: line.count + 1)
        func add(_ field: GS, _ re: GoRegexp, _ needBoundary: Bool) {
            for m in re.findAllIndex(masked) {
                if needBoundary && !tokBoundary(line, m[0]) { continue }
                if taken[m[0]] { continue }
                for k in m[0]..<m[1] { taken[k] = true }
                out.append(Token(field: field, value: line.s(m[2], m[3]), start: m[0], end: m[1], vStart: m[2], vEnd: m[3]))
            }
        }
        if let m = reTokID.findIndex(masked) {
            var k = m[0] + 1
            while k < m[1] { taken[k] = true; k += 1 }
            out.append(Token(field: "id", value: line.s(m[2], m[3]), start: m[0] + 1, end: m[3], vStart: m[2], vEnd: m[3]))
        }
        add("time", reTokTime, true)
        add("due", reTokDue, true)
        add("due", reTokDueDV, true)
        add("due", reTokDueEmoji, true)
        add("est", reTokEst, true)
        add("done", reTokDone, true)
        add("created", reTokCreated, true)
        add("cancelled", reTokCancel, true)
        for m in reTokTag.findAllIndex(masked) {
            if !tokBoundary(line, m[0]) || taken[m[0]] { continue }
            let v = line.s(m[2], m[3])
            var f: GS = "tag"
            if rePriority.matches(v) { f = "priority" }
            out.append(Token(field: f, value: v, start: m[0], end: m[1], vStart: m[2], vEnd: m[3]))
        }
        for m in reTokUser.findAllIndex(masked) {
            if !tokBoundary(line, m[0]) || taken[m[0]] { continue }
            if m[1] < line.count && line[m[1]] == ch("{") { continue }
            let v = GoStr.trimRight(line.s(m[2], m[3]), ".-")
            out.append(Token(field: "assignee", value: v, start: m[0], end: m[2] + v.count, vStart: m[2], vEnd: m[2] + v.count))
        }
        sortTokens(&out)
        return out
    }

    fileprivate static func sortTokens(_ t: inout [Token]) {
        if t.count < 2 { return }
        for i in 1..<t.count {
            var j = i
            while j > 0 && t[j].start < t[j - 1].start {
                t.swapAt(j, j - 1)
                j -= 1
            }
        }
    }

    /// Replace the contents of `code` spans with spaces (same length).
    static func maskCode(_ s: GS) -> GS {
        if !GoStr.contains(s, "`") { return s }
        var b = s.b
        var inCode = false
        for i in b.indices {
            if b[i] == ch("`") {
                inCode.toggle()
                continue
            }
            if inCode { b[i] = ch(" ") }
        }
        return GS(bytes: b)
    }

    static func metaOf(_ line: GS) -> CardMeta {
        var m = CardMeta()
        for t in parseTokens(line) {
            switch t.field {
            case "due": if m.due.isEmpty { m.due = t.value }
            case "time": m.time = t.value
            case "priority": m.priority = t.value
            case "tag": m.tags.append(t.value)
            case "assignee": m.assignees.append(t.value)
            case "est": if let f = GoStr.parseFloat(t.value) { m.est = f }
            case "created": m.created = t.value
            case "done": m.done = t.value
            case "cancelled": m.cancelled = t.value
            case "id": m.id = t.value
            default: break
            }
        }
        return m
    }

    /// Decode the MetaChange fields (`set`, `tags`, `assignees`) of an args
    /// object already checked against the caller's allowed keys.
    static func decodeMetaChange(_ a: OpArgs) throws -> MetaChange {
        var ch = MetaChange()
        if let set = a.raw("set"), !set.isNull {
            guard set.isObj else { throw OpArgs.bad("set", "object") }
            let s = try OpArgs(set, ["due", "time", "priority", "est", "created", "done"])
            func nl(_ k: GS) throws -> Nullable {
                guard let x = s.raw(k) else { return Nullable() }
                var n = Nullable()
                n.set = true
                switch x.kind {
                case .null: n.null = true
                case .str: n.s = x.s
                case .num: n.s = x.lit ?? jsNumber(x.n)
                default: throw OpArgs.bad(k, "nullable")
                }
                return n
            }
            ch.due = try nl("due")
            ch.time = try nl("time")
            ch.priority = try nl("priority")
            ch.est = try nl("est")
            ch.created = try nl("created")
            ch.done = try nl("done")
        }
        func ar(_ k: GS) throws -> AddRemove? {
            guard let o = try a.obj(k, ["add", "remove"]) else { return nil }
            return AddRemove(add: try o.strList("add"), remove: try o.strList("remove"))
        }
        ch.tags = try ar("tags")
        ch.assignees = try ar("assignees")
        return ch
    }

    fileprivate static func formatEst(_ s: GS) -> GS {
        guard let f = GoStr.parseFloat(s) else { return s }
        return GoStr.formatFloatF(f)
    }

    /// Render a canonical token.
    static func tokenText(_ field: GS, _ v: GS) -> GS {
        switch field {
        case "due": return "@{" + v + "}"
        case "time": return "@@{" + v + "}"
        case "priority": return "#" + v
        case "tag": return "#" + v
        case "assignee": return "@" + v
        case "est": return "[est:: " + formatEst(v) + "]"
        case "created": return "➕ " + v
        case "done": return "✅ " + v
        case "cancelled": return "❌ " + v
        default: return ""
        }
    }

    /// The range removing token t from line, eating one adjacent space.
    static func tokenRemoval(_ line: GS, _ t: Token) -> (Int, Int) {
        let s = t.start, e = t.end
        if s > 0 && (line[s - 1] == ch(" ") || line[s - 1] == ch("\t")) { return (s - 1, e) }
        if e < line.count && (line[e] == ch(" ") || line[e] == ch("\t")) { return (s, e + 1) }
        return (s, e)
    }

    /// Where new tokens go: before a trailing ` ^id` and trailing whitespace.
    static func appendPoint(_ line: GS) -> Int {
        var p = GoStr.trimRight(line, " \t").count
        if let m = reTokID.findIndex(maskCode(line)) {
            p = GoStr.trimRight(line.upTo(m[0]), " \t").count
        }
        return p
    }

    /// Plan token edits on one line (offsets relative to the line).
    static func planLineMeta(_ line: GS, _ chg: MetaChange) throws -> [OpEdit] {
        let toks = parseTokens(line)
        func find(_ field: GS) -> Token? { toks.first { $0.field == field } }
        var edits: [OpEdit] = []
        var appends: [GS] = []
        func scalar(_ field: GS, _ n: Nullable) throws {
            if !n.set { return }
            if !n.null {
                switch field {
                case "due", "created", "done", "cancelled":
                    if !isoDate(n.s) { throw errf(errInvalidArgs, "\(field) must be YYYY-MM-DD") }
                case "time":
                    if !reTimeValue.matches(n.s) { throw errf(errInvalidArgs, "time must be HH:MM") }
                case "priority":
                    if !rePriority.matches(n.s) { throw errf(errInvalidArgs, "priority must be p1, p2 or p3") }
                case "est":
                    guard let f = GoStr.parseFloat(n.s), f >= 0 else {
                        throw errf(errInvalidArgs, "est must be a non-negative number")
                    }
                default: break
                }
            }
            let t = find(field)
            if n.null, let t {
                let (s, e) = tokenRemoval(line, t)
                edits.append(OpEdit(s, e, ""))
            } else if n.null {
            } else if let t {
                var v = n.s
                if field == "est" { v = formatEst(v) }
                if let e = OpsEdits.diffRange(line.s(t.vStart, t.vEnd), v, t.vStart) { edits.append(e) }
            } else {
                appends.append(tokenText(field, n.s))
            }
        }
        try scalar("due", chg.due)
        try scalar("time", chg.time)
        try scalar("priority", chg.priority)
        func list(_ field: GS, _ ar: AddRemove?, _ valid: GoRegexp) throws {
            guard let ar else { return }
            var have: [GS: Token] = [:]
            for t in toks where t.field == field { have[GoStr.toLower(t.value)] = t }
            for v in ar.remove ?? [] {
                if let t = have[GoStr.toLower(GoStr.trimLeft(v, "#@"))] {
                    let (s, e) = tokenRemoval(line, t)
                    edits.append(OpEdit(s, e, ""))
                    have[GoStr.toLower(t.value)] = nil
                }
            }
            for v0 in ar.add ?? [] {
                let v = GoStr.trimLeft(v0, "#@")
                if !valid.matches(v) || (field == "tag" && rePriority.matches(v)) {
                    throw errf(errInvalidArgs, "invalid \(field) \"\(v)\"")
                }
                if have[GoStr.toLower(v)] == nil {
                    appends.append(tokenText(field, v))
                    have[GoStr.toLower(v)] = Token(field: "", value: v, start: 0, end: 0, vStart: 0, vEnd: 0)
                }
            }
        }
        try list("tag", chg.tags, reTagValue)
        try list("assignee", chg.assignees, reUserValue)
        try scalar("est", chg.est)
        try scalar("created", chg.created)
        try scalar("done", chg.done)
        try scalar("cancelled", chg.cancelled)
        if !appends.isEmpty {
            let p = appendPoint(line)
            var ins = GoStr.join(appends, " ")
            if p > 0 { ins = " " + ins }
            edits.append(OpEdit(p, p, ins))
        }
        return trimEdits(line, mergeTouching(line, edits))
    }

    /// Sort edits and fuse an insert that touches a deletion end (or two
    /// removals overlapping through a shared space).
    static func mergeTouching(_ text: GS, _ edits: [OpEdit]) -> [OpEdit] {
        if edits.count < 2 { return edits }
        var es = edits
        for i in 1..<es.count {
            var j = i
            while j > 0 && (es[j].from < es[j - 1].from || (es[j].from == es[j - 1].from && es[j].to < es[j - 1].to)) {
                es.swapAt(j, j - 1)
                j -= 1
            }
        }
        var out = [es[0]]
        for e in es.dropFirst() {
            let li = out.count - 1
            if e.from <= out[li].to {
                let to = Swift.max(out[li].to, e.to)
                out[li].insert = out[li].insert + e.insert
                out[li].to = to
                continue
            }
            out.append(e)
        }
        return out
    }

    static func shift(_ edits: [OpEdit], _ by: Int) -> [OpEdit] {
        edits.map { OpEdit($0.from + by, $0.to + by, $0.insert) }
    }

    /// Trim every edit to its own common prefix/suffix; drop no-ops.
    static func trimEdits(_ text: GS, _ edits: [OpEdit]) -> [OpEdit] {
        var out: [OpEdit] = []
        for e in edits {
            if e.from == e.to {
                if !e.insert.isEmpty { out.append(e) }
                continue
            }
            if let t = OpsEdits.diffRange(text.s(e.from, e.to), e.insert, e.from) { out.append(t) }
        }
        return out
    }
}
