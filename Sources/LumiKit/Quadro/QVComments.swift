import CryptoKit
import Foundation

// comments.go: comments as [!comment] callouts (docs/SPEC-QUADRO-VIVO.md §10).
//
//	> [!comment]- @vinizap (agente) · 2026-12-07 21:20 · editado · re ^c1 ^c2
//	> body (markdown)
//
// A comment is a top-level callout of kind `comment` (any case) whose
// title matches the header grammar; anything else of that kind is
// malformed (rendered, never edited by ops). Threads are flat: a root and
// its replies (`re ^<root>`). Resolved = folded (`[!comment]-`), the root
// decides. Vectors: spec/vectors/quadro/comments.json.

/// One parsed comment. Lines are 1-based and inclusive.
public struct QVComment: Equatable, Sendable {
    public var line: Int
    public var endLine: Int
    public var malformed: Bool
    public var id: String
    public var author: String
    public var agent: Bool
    /// `YYYY-MM-DD HH:MM`, floating in the book zone.
    public var at: String
    public var edited: Bool
    /// "", "-" (resolved) or "+".
    public var fold: String
    public var re: String
    public var body: String
    /// The title after the kind and fold sign (`@author … ^id`): what the
    /// ledger's header_sha256 hashes.
    public var header: String

    // byte offsets into the note (UTF-8), as comments.go keeps them
    var start = 0, end = 0
    var headerStart = 0
    var foldAt = 0
    var bodyStart = 0, bodyEnd = 0
    var lastLineCEnd = 0
    var lineIdx = 0, endIdx = 0

    public init(line: Int = 0, endLine: Int = 0, malformed: Bool = false, id: String = "", author: String = "",
                agent: Bool = false, at: String = "", edited: Bool = false, fold: String = "", re: String = "",
                body: String = "", header: String = "") {
        self.line = line
        self.endLine = endLine
        self.malformed = malformed
        self.id = id
        self.author = author
        self.agent = agent
        self.at = at
        self.edited = edited
        self.fold = fold
        self.re = re
        self.body = body
        self.header = header
    }
}

/// A root and its replies in document order.
public struct QVCommentThread: Equatable, Sendable {
    public var root: String
    public var replies: [String]
    public var resolved: Bool
    /// The root was deleted; the replies read "resposta a um comentário removido".
    public var rootMissing: Bool

    public init(root: String, replies: [String] = [], resolved: Bool = false, rootMissing: Bool = false) {
        self.root = root
        self.replies = replies
        self.resolved = resolved
        self.rootMissing = rootMissing
    }
}

public enum QVComments {
    /// The default section heading (book setting comments.heading).
    public static let defaultHeading = "Comentários"

    static let reHead = GoRegexp(#"^>[ \t]?\[!([A-Za-z]+)\]([+-]?)(.*)$"#)
    static let idPat = #"c[1-9][0-9]{0,8}"#
    static let reTitle = GoRegexp(#"^@([A-Za-z0-9._-]{1,64})( \(agente\))? · (\d{4}-\d{2}-\d{2}) (\d{2}:\d{2})( · editado)?(?: · re \^("#
        + idPat + #"))? \^("# + idPat + #")$"#)
    static let reBodyTailID = GoRegexp(#"(^|[ \t])\^([A-Za-z0-9-]+)$"#)
    static let reBodyTailEsc = GoRegexp(#"(^|[ \t])\\\^([A-Za-z0-9-]+)$"#)
    static let reAuthor = GoRegexp(#"^[A-Za-z0-9._-]{1,64}$"#)

    /// `re.ReplaceAllString` for the end-anchored tail patterns (at most
    /// one match): group 1 + mid + group 2.
    static func replaceTail(_ s: GS, _ re: GoRegexp, _ mid: GS) -> GS {
        guard let m = re.findIndex(s) else { return s }
        return s.upTo(m[0]) + s.s(m[2], m[3]) + mid + s.s(m[4], m[5])
    }

    static func validTime(_ d: GS, _ hm: GS) -> Bool {
        guard Ops.isoDate(d), let h = GoStr.atoi(hm.upTo(2)), let mi = GoStr.atoi(hm.from(3)) else { return false }
        return h <= 23 && mi <= 59
    }

    /// Every top-level [!comment] callout (well-formed or not).
    static func blocks(_ text: GS, _ ls: [Ops.MdLine]) -> [QVComment] {
        var out: [QVComment] = []
        var i = 0
        while i < ls.count {
            defer { i += 1 }
            let l = ls[i]
            if l.inFence { continue }
            guard let m = reHead.findIndex(l.s), GoStr.equalFold(l.s.s(m[2], m[3]), "comment") else { continue }
            var j = i
            while j + 1 < ls.count && !ls[j + 1].inFence && GoStr.hasPrefix(ls[j + 1].s, ">") { j += 1 }
            var c = QVComment(line: i + 1, endLine: j + 1)
            c.lineIdx = i
            c.endIdx = j
            c.start = l.start
            c.end = ls[j].end
            c.foldAt = l.start + m[3] + 1
            c.lastLineCEnd = ls[j].cEnd
            c.fold = l.s.s(m[4], m[5]).str
            var title = l.s.s(m[6], m[7])
            let lead = title.count - GoStr.trimLeft(title, " \t").count
            c.headerStart = l.start + m[6] + lead
            title = GoStr.trimSpace(title)
            var body: [GS] = []
            if j > i {
                for k in (i + 1)...j {
                    var s = ls[k].s.from(1)
                    if GoStr.hasPrefix(s, " ") { s = s.from(1) }
                    body.append(s)
                }
            }
            if let last = body.indices.last { body[last] = replaceTail(body[last], reBodyTailEsc, "^") }
            c.bodyStart = l.end
            c.bodyEnd = l.end
            if j > i {
                c.bodyStart = ls[i + 1].start
                c.bodyEnd = ls[j].cEnd
            }
            guard let t = reTitle.find(title), validTime(t[3], t[4]) else {
                var bad = QVComment(line: c.line, endLine: c.endLine, malformed: true)
                bad.start = c.start
                bad.end = c.end
                bad.lineIdx = i
                bad.endIdx = j
                out.append(bad)
                i = j
                continue
            }
            c.header = title.str
            c.author = t[1].str
            c.agent = !t[2].isEmpty
            c.at = (t[3] + " " + t[4]).str
            c.edited = !t[5].isEmpty
            c.re = t[6].str
            c.id = t[7].str
            c.body = GoStr.join(body, "\n").str
            out.append(c)
            i = j
        }
        return out
    }

    /// The 0-based lines inside comment callouts.
    static func lines(_ text: GS, _ ls: [Ops.MdLine]) -> Set<Int> {
        var out = Set<Int>()
        for c in blocks(text, ls) { for k in c.lineIdx...c.endIdx { out.insert(k) } }
        return out
    }

    /// Every comment of a note and its threads.
    public static func parse(_ text: String) -> (comments: [QVComment], threads: [QVCommentThread]) {
        parseGS(GS(text))
    }

    static func parseGS(_ text: GS) -> (comments: [QVComment], threads: [QVCommentThread]) {
        let cs = blocks(text, Ops.scanMarkdown(text))
        return (cs, threads(cs))
    }

    static func threads(_ cs: [QVComment]) -> [QVCommentThread] {
        var out: [QVCommentThread] = []
        var at: [String: Int] = [:]
        var byID: [String: QVComment] = [:]
        for c in cs where !c.malformed && byID[c.id] == nil { byID[c.id] = c }
        for c in cs where !c.malformed {
            let root = c.re.isEmpty ? c.id : c.re
            let k: Int
            if let x = at[root] {
                k = x
            } else {
                k = out.count
                at[root] = k
                var th = QVCommentThread(root: root, rootMissing: byID[root] == nil)
                th.resolved = (byID[root]?.fold ?? c.fold) == "-"
                out.append(th)
            }
            if c.id != root { out[k].replies.append(c.id) }
        }
        return out
    }

    /// The highest well-formed id + 1 ("c1" when none).
    public static func nextID(_ text: String) -> String { nextID(parse(text).comments) }

    static func nextID(_ cs: [QVComment]) -> String {
        var mx = 0
        for c in cs where !c.malformed {
            if let n = Int(c.id.dropFirst()), n > mx { mx = n }
        }
        return "c\(mx + 1)"
    }

    /// The header after the kind and fold sign.
    static func title(_ c: QVComment) -> String {
        var s = "@" + c.author
        if c.agent { s += " (agente)" }
        s += " · " + c.at
        if c.edited { s += " · editado" }
        if !c.re.isEmpty { s += " · re ^" + c.re }
        return s + " ^" + c.id
    }

    /// The ledger's header_sha256 (§10.2): SHA-256 of the title after the
    /// kind and the fold sign (resolve / reopen never change it).
    public static func headerHash(_ header: String) -> String {
        SHA256.hash(data: Data(GoStr.trimSpace(GS(header)).b)).map { String(format: "%02x", $0) }.joined()
    }

    static func serializeBody(_ body: GS) -> [GS] {
        var lines = GoStr.split(body, "\n")
        lines[lines.count - 1] = replaceTail(lines[lines.count - 1], reBodyTailID, "\\^")
        return lines.map { GoStr.trimSpace($0).isEmpty ? GS(">") : "> " + $0 }
    }

    /// A comment's callout lines (no trailing EOL).
    public static func serialize(_ c: QVComment) -> String {
        GoStr.join([GS("> [!comment]" + c.fold + " " + title(c))] + serializeBody(GS(c.body)), "\n").str
    }

    // MARK: planners

    /// `ctx.wallNow()` rendered `YYYY-MM-DD HH:MM` ("" without a clock).
    static func wallMinute(_ ctx: OpCtx) -> GS {
        let s = GoStr.trimSpace(ctx.now)
        if s.isEmpty { return "" }
        if Ops.isoDate(s) { return s + " 00:00" }
        let re = GoRegexp(#"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(Z|z|[+-]\d{2}(?::?\d{2})?)?"#)
        guard let m = re.find(s) else { return "" }
        let n = (1...6).map { GoStr.atoi(m[$0]) ?? 0 }
        let (y, mo, d, h, mi, sec) = (n[0], n[1], n[2], n[3], n[4], n[5])
        guard Ops.isoDate(m[1] + "-" + m[2] + "-" + m[3]), h <= 23, mi <= 59, sec <= 59 else { return "" }
        let zone = m[7]
        if zone.isEmpty { return m[1] + "-" + m[2] + "-" + m[3] + " " + m[4] + ":" + m[5] }
        var off = 0
        if zone != "Z" && zone != "z" {
            let sign = zone[0] == UInt8(ascii: "-") ? -1 : 1
            let z = GoStr.replaceAll(zone.from(1), ":", "")
            off = sign * ((GoStr.atoi(z.upTo(2)) ?? 0) * 3600 + (z.count >= 4 ? (GoStr.atoi(z.s(2, 4)) ?? 0) * 60 : 0))
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: off) ?? TimeZone(identifier: "UTC")!
        guard let date = cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: sec)) else { return "" }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = bookZone(ctx.tz)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return GS(f.string(from: date))
    }

    /// BookLocation: tz when valid, else America/Sao_Paulo.
    static func bookZone(_ tz: GS) -> TimeZone {
        let s = tz.str
        if !s.isEmpty, s != "Local", !s.contains(" "), !s.contains("\\"), let z = TimeZone(identifier: s) { return z }
        return TimeZone(identifier: "America/Sao_Paulo")!
    }

    static func author(_ ctx: OpCtx) throws -> (GS, GS) {
        guard reAuthor.matches(ctx.author) else {
            throw Ops.errf(Ops.errInvalidArgs, "ctx.author is required: a username [A-Za-z0-9._-]{1,64}")
        }
        let w = wallMinute(ctx)
        if w.isEmpty { throw Ops.errf(Ops.errInvalidArgs, "ctx.now is required") }
        return (ctx.author, w)
    }

    static func cleanBody(_ s0: GS) throws -> GS {
        var s = GoStr.replaceAll(GoStr.replaceAll(s0, "\r\n", "\n"), "\r", "\n")
        s = GoStr.trim(s, "\n")
        if GoStr.trimSpace(s).isEmpty { throw Ops.errf(Ops.errInvalidArgs, "body is empty") }
        if s.count > 64 * 1024 { throw Ops.errf(Ops.errInvalidArgs, "body exceeds 64 KiB") }
        return s
    }

    static func heading(_ ctx: OpCtx) -> GS {
        let h = GoStr.trimSpace(ctx.commentsHeading)
        return h.isEmpty ? GS(defaultHeading) : h
    }

    /// The comments section: the first heading whose folded text is
    /// comentarios / comments (or the book's heading), up to the next
    /// heading of the same or a higher level.
    static func section(_ ls: [Ops.MdLine], _ heading: GS) -> (head: Int, end: Int)? {
        let want: Set<GS> = ["comentarios", "comments", Ops.foldStatus(heading)]
        for (i, l) in ls.enumerated() {
            if l.inFence || l.heading == 0 || !want.contains(Ops.foldStatus(l.headingText)) { continue }
            var end = ls.count
            for j in (i + 1)..<max(ls.count, i + 1) where !ls[j].inFence && ls[j].heading > 0 && ls[j].heading <= l.heading {
                end = j
                break
            }
            return (i, end)
        }
        return nil
    }

    /// block after line i as its own paragraph.
    static func insertAfterLine(_ ls: [Ops.MdLine], _ i: Int, _ block: GS, _ eol: GS) -> OpEdit {
        let l = ls[i]
        var ins = eol + block + eol
        if l.end == l.cEnd { ins = eol + ins }
        if i + 1 < ls.count && !GoStr.trimSpace(ls[i + 1].s).isEmpty { ins += eol }
        return OpEdit(l.end, l.end, ins)
    }

    static func withEOL(_ block: String, _ eol: GS) -> GS { GoStr.replaceAll(GS(block), "\n", eol) }

    static func find(_ cs: [QVComment], _ id: String) -> QVComment? { cs.first { !$0.malformed && $0.id == id } }

    static func stale(_ text: GS, _ id: String) -> OpError {
        var e = Ops.errf(Ops.errStaleAddress, "no comment ^\(id)")
        e.details = .obj(["fresh": listResult(text)])
        return e
    }

    /// The root id and the comments of id's thread, document order.
    static func threadOf(_ cs: [QVComment], _ id: String) -> (String, [QVComment]) {
        let c = find(cs, id)
        let root = (c?.re.isEmpty ?? true) ? (c?.id ?? "") : c!.re
        return (root, cs.filter { !$0.malformed && ($0.id == root || $0.re == root) })
    }

    static func listResult(_ text: GS) -> JV {
        let (cs, ths) = parseGS(text)
        var byID: [String: QVComment] = [:]
        for c in cs where !c.malformed { byID[c.id] = c }
        func view(_ id: String, _ resolved: Bool) -> JV {
            let c = byID[id] ?? QVComment()
            let v = JV.obj(["id": .str(c.id), "author": .str(c.author), "agent": .bool(c.agent), "at": .str(c.at),
                            "edited": .bool(c.edited), "resolved": .bool(resolved), "body": .str(c.body), "line": .int(c.line)])
            if !c.re.isEmpty { v.set("re", .str(c.re)) }
            return v
        }
        var threads: [JV] = []
        var open = 0
        for t in ths {
            let th = JV.obj(["resolved": .bool(t.resolved)])
            if !t.rootMissing {
                th.set("root", view(t.root, t.resolved))
            } else {
                th.set("root", JV(kind: .null))
                th.set("root_id", .str(t.root))
            }
            th.set("replies", .arr(t.replies.map { view($0, t.resolved) }))
            threads.append(th)
            if !t.resolved { open += 1 }
        }
        return .obj(["threads": .arr(threads), "open": .int(open)])
    }

    static func planList(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        _ = try OpArgs(raw, [])
        try Ops.needMarkdown(ctx)
        return Plan(result: listResult(text))
    }

    static func planAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["body"])
        return try planWrite(text, try a.str("body"), "", ctx)
    }

    static func planReply(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["re", "body"])
        let re = try a.str("re")
        if re.isEmpty { throw Ops.errf(Ops.errInvalidArgs, "re is required") }
        return try planWrite(text, try a.str("body"), GoStr.trimPrefix(re, "^").str, ctx)
    }

    /// A root (re == "") at the end of the comments section, or a reply
    /// after its thread's last comment (reopening it).
    static func planWrite(_ text: GS, _ body0: GS, _ re: String, _ ctx: OpCtx) throws -> Plan {
        try Ops.needMarkdown(ctx)
        let body = try cleanBody(body0)
        let (author, at) = try author(ctx)
        let ls = Ops.scanMarkdown(text)
        let cs = blocks(text, ls)
        let eol = Ops.eolOf(text)
        var c = QVComment(id: nextID(cs), author: author.str, agent: ctx.agent, at: at.str, body: body.str)
        var es: [OpEdit] = []
        if !re.isEmpty {
            if find(cs, re) == nil { throw stale(text, re) }
            let (root, thread) = threadOf(cs, re)
            c.re = root
            let last = thread[thread.count - 1]
            for x in thread where x.fold == "-" { es.append(OpEdit(x.foldAt, x.foldAt + 1, "")) }
            es.append(insertAfterLine(ls, last.endIdx, withEOL(serialize(c), eol), eol))
        } else if let (head, end) = section(ls, heading(ctx)) {
            var at = head
            for k in (head + 1)..<max(end, head + 1) where !GoStr.trimSpace(ls[k].s).isEmpty { at = k }
            es.append(insertAfterLine(ls, at, withEOL(serialize(c), eol), eol))
        } else {
            var b = GS()
            if !text.isEmpty {
                if !GoStr.hasSuffix(text, "\n") { b += eol }
                if let last = ls.last, !GoStr.trimSpace(last.s).isEmpty { b += eol }
            }
            b += "## " + heading(ctx) + eol + eol + withEOL(serialize(c), eol) + eol
            es.append(OpEdit(text.count, text.count, b))
        }
        return Plan(edits: es, result: .obj(["id": .str(c.id)]))
    }

    static func idArg(_ raw: JV?) throws -> String {
        let a = try OpArgs(raw, ["id"])
        let id = GoStr.trimPrefix(try a.str("id"), "^")
        if id.isEmpty { throw Ops.errf(Ops.errInvalidArgs, "id is required") }
        return id.str
    }

    /// Adds (resolve) or removes (reopen) the fold sign on every comment
    /// of the thread: one character each, idempotent.
    static func planFold(_ text: GS, _ raw: JV?, _ ctx: OpCtx, _ resolve: Bool) throws -> Plan {
        let id = try idArg(raw)
        try Ops.needMarkdown(ctx)
        let cs = blocks(text, Ops.scanMarkdown(text))
        if find(cs, id) == nil { throw stale(text, id) }
        var es: [OpEdit] = []
        for c in threadOf(cs, id).1 {
            switch (resolve, c.fold) {
            case (true, ""): es.append(OpEdit(c.foldAt, c.foldAt, "-"))
            case (true, "+"): es.append(OpEdit(c.foldAt, c.foldAt + 1, "-"))
            case (false, "-"): es.append(OpEdit(c.foldAt, c.foldAt + 1, ""))
            default: break
            }
        }
        return Plan(edits: es, result: .emptyObj())
    }

    /// Replaces the body and marks the header `· editado`. Authorship is
    /// the executor's check; the planner never reads an author from args.
    static func planEdit(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["id", "body"])
        try Ops.needMarkdown(ctx)
        let id = GoStr.trimPrefix(try a.str("id"), "^").str
        let body = try cleanBody(try a.str("body"))
        let cs = blocks(text, Ops.scanMarkdown(text))
        guard let c = find(cs, id) else { throw stale(text, id) }
        let eol = Ops.eolOf(text)
        var es: [OpEdit] = []
        var n = c
        n.edited = true
        n.body = body.str
        if let e = OpsEdits.diffRange(GS(c.header), GS(title(n)), c.headerStart) { es.append(e) }
        let newBody = GoStr.replaceAll(GoStr.join(serializeBody(body), "\n"), "\n", eol)
        if c.bodyStart == c.end {
            es.append(OpEdit(c.lastLineCEnd, c.lastLineCEnd, eol + newBody))
        } else if let e = OpsEdits.diffRange(text.s(c.bodyStart, c.bodyEnd), newBody, c.bodyStart) {
            es.append(e)
        }
        return Plan(edits: es, result: .obj(["id": .str(id)]))
    }

    /// Removes the callout and one blank line beside it. Replies of a
    /// deleted root stay.
    static func planDelete(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let id = try idArg(raw)
        try Ops.needMarkdown(ctx)
        let ls = Ops.scanMarkdown(text)
        guard let c = find(blocks(text, ls), id) else { throw stale(text, id) }
        var from = c.start, to = c.end
        if c.endIdx + 1 < ls.count && GoStr.trimSpace(ls[c.endIdx + 1].s).isEmpty {
            to = ls[c.endIdx + 1].end
        } else if c.lineIdx > 0 && GoStr.trimSpace(ls[c.lineIdx - 1].s).isEmpty {
            from = ls[c.lineIdx - 1].start
        }
        return Plan(edits: [OpEdit(from, to, "")], result: .obj(["id": .str(id), "deleted": .bool(true)]))
    }

    /// Local-book planning: returns the new full text (ranged edits
    /// applied) or throws OpError.
    public static func apply(_ op: String, args: JV, text: String, author: String, agent: Bool, now: Date, tz: TimeZone,
                             heading: String) throws -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let ctx = OpCtx(kind: "markdown")
        ctx.author = GS(author)
        ctx.agent = agent
        ctx.now = GS(f.string(from: now))
        ctx.tz = GS(tz.identifier)
        ctx.commentsHeading = GS(heading)
        let out = try Ops.run(op, GS(text), args, ctx)
        return try OpsEdits.applyWire(text, out.edits)
    }
}
