import Foundation

// Projects v2 write planners (SPEC-PROJECTS-V2 §7, §13): issue.create,
// issue.set and issue.move over the book model. A port of go/ops
// `projects2_ops.go` (patch, findIssue, checkParent, placeRank,
// planIssueCreate2, setField, planIssueSet2, planIssueMove2); held to the
// `issue.*` cases of vectors/projects2/ops.json by P2VectorTests.
// Every plan is minimal frontmatter edits (a meta patch per note) and
// idempotent: a value equal to the current one writes nothing. Local
// books plan here; bound books send the same ops to the executor.

/// One note changed or created by a plan.
public struct P2Step: Sendable {
    public var path: String
    public var create = false
    /// The body of a created note (before its frontmatter).
    public var body = ""
    public var sets: [(key: String, value: JV)] = []
    public var unset: [String] = []

    /// The frontmatter patch of the step.
    public var patch: MetaPatch {
        let o = JV.emptyObj()
        for kv in sets { o.set(GS(kv.key), kv.value) }
        return MetaPatch(set: o, unset: unset.map { GS($0) })
    }
}

public struct P2Plan: Sendable {
    public var steps: [P2Step] = []
    public var result: JV = .emptyObj()
}

/// What the executor hands a planner besides the notes.
public struct P2Context: Sendable {
    public var today: String
    public var me = ""
    /// `ctx.neighbors`: the ranks around the target place.
    public var neighbors: (before: String, after: String)?
    // Quadro vivo (SPEC-QUADRO-VIVO §4.1, §5, §14): `now` is ctx.now (an
    // instant or a wall clock in `tz`; "" = no clock, no trail written),
    // `tz` the book zone, `flowPolicy` ctx.flow_policy ("" = the book's
    // issues.flow_policy) and `trail` ctx.trail (nil = issues.trail).
    public var now = ""
    public var tz = ""
    public var flowPolicy = ""
    public var trail: Bool?
    public init(today: String, me: String = "", now: String = "", tz: String = "", flowPolicy: String = "", trail: Bool? = nil) {
        self.today = today
        self.me = me
        self.now = now
        self.tz = tz
        self.flowPolicy = flowPolicy
        self.trail = trail
    }
}

/// A frontmatter patch against a note's current values.
final class P2Patch {
    let cur: JV?
    var sets: [String: JV] = [:]
    var setOrder: [String] = []
    var unset = Set<String>()

    init(_ cur: JV?) { self.cur = cur }

    func put(_ k: String, _ v: JV?) {
        sets[k] = nil
        setOrder.removeAll { $0 == k }
        unset.remove(k)
        guard let v else {
            if cur?[GS(k)] != nil { unset.insert(k) }
            return
        }
        if let c = cur?[GS(k)], c.jsonEqual(v) { return }
        sets[k] = v
        setOrder.append(k)
    }

    func str(_ k: String, _ v: String?) { put(k, v.map { .str(GS($0)) }) }

    /// The value k will have after the patch.
    func get(_ k: String) -> JV? {
        if let v = sets[k] { return v }
        if unset.contains(k) { return nil }
        return cur?[GS(k)]
    }

    var isEmpty: Bool { sets.isEmpty && unset.isEmpty }

    func step(_ path: String) -> P2Step? {
        if isEmpty { return nil }
        var s = P2Step(path: path)
        s.sets = setOrder.compactMap { k in sets[k].map { (k, $0) } }
        s.unset = unset.sorted()
        return s
    }
}

private func err(_ code: String, _ msg: String, details: JV? = nil) -> OpError { OpError(code: code, message: msg, details: details) }

extension P2Book {
    // MARK: helpers

    static func fileTitle(_ s: String) -> String {
        var t = Ops.oneLine(GS(s)).str.replacingOccurrences(of: #"[\\/:*?"<>|\[\]#^]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
        if t.utf16.count <= 80 { return t }
        var cut = t.startIndex
        var units = 0
        var lastSpace: String.Index?
        for i in t.indices {
            let ch = t[i]
            let n = ch.utf16.count
            if units + n > 80 { break }
            units += n
            cut = t.index(after: i)
            if ch == " " { lastSpace = i }
        }
        if let ls = lastSpace, ls > t.startIndex, cut < t.endIndex, t[cut] != " " {
            return String(t[..<ls]).trimmingCharacters(in: .whitespaces)
        }
        return String(t[..<cut]).trimmingCharacters(in: .whitespaces)
    }

    func findIssue(_ arg0: String) throws -> IRow {
        let arg = arg0.trimmingCharacters(in: .whitespacesAndNewlines)
        if arg.isEmpty { throw err("invalid_args", "an issue is required") }
        if Ops.reKeyArgP2.matches(GS(arg)) {
            let hits = rows.filter { $0.key == arg }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { throw err("ambiguous", "the key \(arg) is used by \(hits.count) issues") }
        }
        let mp = Self.mdPath(arg)
        if let r = byPath[mp] { return r }
        if allIndex.has(GS(mp)) {
            throw err("wrong_kind", "\(mp) is not an issue (lumi: issue)")
        }
        let res = resolve("issue", from: "", arg)
        switch res.state {
        case P2Ref.ok, P2Ref.stale: if let r = byPath[res.path] { return r }
        case P2Ref.ambiguous: throw err("ambiguous", "\"\(arg)\" matches several issues")
        default: break
        }
        throw err("not_found", "issue \"\(arg)\" not found")
    }

    static func mdPath(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasSuffix(".md") ? t : t + ".md"
    }

    func findNote(_ kind: String, _ arg0: String) throws -> P2Entity {
        let arg = arg0.trimmingCharacters(in: .whitespacesAndNewlines)
        if arg.isEmpty { throw err("invalid_args", "a \(kind) is required") }
        if let n = noteOf(kind, Self.mdPath(arg)) { return n }
        let res = resolve(kind, from: "", arg)
        switch res.state {
        case P2Ref.ok, P2Ref.stale: if let n = noteOf(kind, res.path) { return n }
        case P2Ref.ambiguous: throw err("ambiguous", "\"\(arg)\" matches several \(kind)s")
        default: break
        }
        throw err("not_found", "\(kind) \"\(arg)\" not found")
    }

    func projectTargets(_ args: [String]) throws -> [P2Entity] {
        var out: [P2Entity] = []
        var seen = Set<String>()
        for a in args {
            let n = try findNote("project", a)
            if n.overview { throw err("invalid_args", "\(n.path) is the overview: it is never a membership target") }
            if seen.insert(n.path).inserted { out.append(n) }
        }
        return out
    }

    func nextKey(prefix: String, seq: Int, used: Int = 0) -> (key: String, n: Int) {
        let n = max(maxN, seq) + 1 + used
        return (prefix + "-" + String(n), n)
    }

    func prefixOrThrow() throws -> String {
        let p = config.issuePrefix
        let b = Array(p.utf8)
        let ok = (2...10).contains(b.count) && b.allSatisfy { ($0 >= 65 && $0 <= 90) || ($0 >= 48 && $0 <= 57) }
        if !ok { throw err("invalid_args", "issues.prefix \"\(p)\" is not valid (A-Z, 0-9, 2 to 10 characters)") }
        return p
    }

    static func normLabels(_ input: [String]) -> [String] {
        var out: [String] = []
        for l0 in input {
            var l = Ops.oneLine(GS(l0)).str
            if l.hasPrefix("#") { l.removeFirst() }
            if !l.isEmpty, !P2Capture.containsFold(out, l) { out.append(l) }
        }
        return out
    }

    static func numberArg(_ v: JV?) -> Double? {
        guard let v else { return nil }
        if v.isNum { return v.n >= 0 ? v.n : nil }
        if v.isStr {
            let t = v.s.str.trimmingCharacters(in: .whitespaces)
            return P2Capture.isEstimate(t)
        }
        return nil
    }

    static func strList(_ v: JV?) -> [String]? {
        guard let v, v.isArr else { return nil }
        var out: [String] = []
        for e in v.arr {
            guard e.isStr else { return nil }
            out.append(e.s.str)
        }
        return out
    }

    /// A set-valued field value: a full list, or {add, remove}.
    static func listValue(_ v: JV?) -> (full: [String]?, add: [String], remove: [String], ok: Bool) {
        guard let v else { return (nil, [], [], false) }
        if v.isArr, let l = strList(v) { return (l, [], [], true) }
        if v.isObj {
            let a = v["add"].flatMap(strList) ?? []
            let r = v["remove"].flatMap(strList) ?? []
            if (v["add"] != nil && v["add"]?.isNull == false && strList(v["add"]) == nil)
                || (v["remove"] != nil && v["remove"]?.isNull == false && strList(v["remove"]) == nil) { return (nil, [], [], false) }
            return (nil, a, r, true)
        }
        return (nil, [], [], false)
    }

    static func jsonList(_ xs: [String]) -> JV { .arr(xs.map { .str(GS($0)) }) }

    // MARK: parent / type checks (§4.2)

    func ancestors(_ r: IRow) -> Int {
        var n = 0
        var cur = r.treeParent
        while cur != nil, n < 16 {
            n += 1
            cur = cur?.treeParent
        }
        return n
    }

    func height(_ r: IRow, _ ch: [ObjectIdentifier: [IRow]], _ depth: Int) -> Int {
        if depth > 8 { return 0 }
        var h = 0
        for c in ch[ObjectIdentifier(r)] ?? [] { h = max(h, 1 + height(c, ch, depth + 1)) }
        return h
    }

    /// `child.parent = parent` against the current graph: strictly lower
    /// level, no cycle, at most 4 levels in all. `child` nil = a new issue.
    func checkParent(child: IRow?, childLevel: Int, parent: IRow) throws {
        if let child, parent === child { throw err("invalid_args", "an issue cannot be its own parent") }
        if parent.level >= childLevel {
            throw err("invalid_args", "the parent \(parent.key) (\(parent.typ)) must be of a lower level than the child")
        }
        var seen = Set<ObjectIdentifier>()
        var cur: IRow? = parent
        var n = 0
        while let c = cur, n < 16 {
            n += 1
            if let child, c === child { throw err("invalid_args", "\(parent.path) is already a descendant of \(child.path): that parent would close a cycle") }
            if !seen.insert(ObjectIdentifier(c)).inserted { break }
            guard let p = c.parent, !p.path.isEmpty else { break }
            cur = byPath[p.path]
        }
        var down = 0
        if let child { down = height(child, children(), 0) }
        if ancestors(parent) + 1 + 1 + down > 4 { throw err("invalid_args", "the hierarchy would be deeper than 4 levels") }
    }

    func checkTypeChange(_ r: IRow, newLevel: Int) throws {
        if let pr = r.parent, !pr.path.isEmpty, let p = byPath[pr.path], p.level >= newLevel {
            throw err("conflict", "the parent \(p.path) would no longer be of a lower level", details: .obj(["issue": .str(GS(p.path))]))
        }
        for c in rows where c.parent?.path == r.path && c.level <= newLevel {
            throw err("conflict", "the child \(c.path) would no longer be of a higher level", details: .obj(["issue": .str(GS(c.path))]))
        }
    }

    // MARK: ranking (§5)

    func patchStep(_ path: String, _ pt: P2Patch) -> P2Step? { pt.step(path) }

    func closedAtPatch(_ pt: P2Patch, category: String, today: String) {
        if P2Category.isClosed(category) {
            if Ops.metaString(.obj(["v": pt.get("closed_at") ?? .null]), "v").isEmpty { pt.str("closed_at", today) }
            return
        }
        pt.put("closed_at", nil)
    }

    /// The rank of an issue (jitter key `jk`) placed by the before / after
    /// anchors or `ctx.neighbors` (§5). `self` is excluded from the order;
    /// rank-less anchors are ranked first (returned as extra steps).
    func placeRank(_ me: IRow?, jk: String, before: String, after: String, ctx: P2Context,
                   fallback: (([IRow]) -> (lo: String, hi: String))?) throws -> (rank: String, extra: [P2Step]) {
        let ord = rows.filter { $0 !== me }
        var extra: [P2Step] = []
        var assigned: [ObjectIdentifier: String] = [:]
        var lo = "", hi = ""
        if let nb = ctx.neighbors {
            lo = nb.after
            hi = nb.before
            if (!lo.isEmpty && !P2Rank.isValid(lo)) || (!hi.isEmpty && !P2Rank.isValid(hi)) {
                throw err("invalid_args", "ctx.neighbors holds an invalid rank")
            }
        } else if !before.isEmpty || !after.isEmpty {
            var bRow: IRow?, aRow: IRow?
            if !before.isEmpty {
                bRow = try findIssue(before)
                if bRow === me { throw err("invalid_args", "an issue cannot be placed relative to itself") }
            }
            if !after.isEmpty {
                aRow = try findIssue(after)
                if aRow === me { throw err("invalid_args", "an issue cannot be placed relative to itself") }
            }
            var last = -1
            for (i, r) in ord.enumerated() where r === bRow || r === aRow { last = i }
            if last >= 0, !P2Rank.isValid(ord[last].rank) {
                var prev = ""
                var first = ord.count
                for (i, r) in ord.enumerated() {
                    if !P2Rank.isValid(r.rank) {
                        first = i
                        break
                    }
                    prev = r.rank
                }
                if last - first + 1 > 500 { throw err("invalid_args", "more than 500 issues have no rank: run issue.rerank") }
                for i in first...last {
                    guard let rk = P2Rank.between(prev, "", key: ord[i].key + "|" + ord[i].path) else {
                        throw err("invalid_args", "no rank left after \(prev): run issue.rerank")
                    }
                    assigned[ObjectIdentifier(ord[i])] = rk
                    prev = rk
                    let pt = P2Patch(ord[i].meta)
                    pt.str("rank", rk)
                    if let st = pt.step(ord[i].path) { extra.append(st) }
                }
            }
            func idx(_ x: IRow) -> Int { ord.firstIndex { $0 === x } ?? -1 }
            func rk(_ i: Int) -> String {
                if i < 0 || i >= ord.count { return "" }
                let v = assigned[ObjectIdentifier(ord[i])] ?? ord[i].rank
                return P2Rank.isValid(v) ? v : ""
            }
            func below(_ i: Int, _ than: String) -> String {
                var j = i - 1
                while j >= 0 {
                    let v = rk(j)
                    if !v.isEmpty, than.isEmpty || P2Rank.less(v, than) { return v }
                    j -= 1
                }
                return ""
            }
            func above(_ i: Int, _ than: String) -> String {
                var j = i + 1
                while j < ord.count {
                    let v = rk(j)
                    if !v.isEmpty, P2Rank.less(than, v) { return v }
                    j += 1
                }
                return ""
            }
            if let b = bRow, let a = aRow {
                lo = rk(idx(a))
                hi = rk(idx(b))
            } else if let b = bRow {
                let i = idx(b)
                hi = rk(i)
                lo = below(i, hi)
            } else if let a = aRow {
                let i = idx(a)
                lo = rk(i)
                hi = above(i, lo)
            }
        } else if let fallback {
            (lo, hi) = fallback(ord)
        }
        if !lo.isEmpty, !hi.isEmpty, !P2Rank.less(lo, hi) {
            var fresh: [JV] = []
            for a in [before, after] where !a.isEmpty {
                if let r = try? findIssue(a) { fresh.append(.str(GS(r.path))) }
            }
            throw err("stale_address", "the anchors are no longer in that order (peers moved them)", details: .obj(["fresh": .arr(fresh)]))
        }
        guard let rank = P2Rank.between(lo, hi, key: jk) else {
            throw err("invalid_args", "no rank fits between \"\(lo)\" and \"\(hi)\": run issue.rerank")
        }
        return (rank, extra)
    }

    /// The default bounds of a new issue: after the last issue of the same
    /// category in the first project's view, before the next ranked one.
    static func endOfView(_ ord: [IRow], project: String, category: String) -> (lo: String, hi: String) {
        var idx = -1
        var pass = 0
        while pass < 2, idx < 0 {
            for (i, r) in ord.enumerated() where P2Rank.isValid(r.rank) {
                if r.projects.contains(project), pass == 1 || r.category == category { idx = i }
            }
            pass += 1
        }
        if idx < 0 { for (i, r) in ord.enumerated() where P2Rank.isValid(r.rank) { idx = i } }
        if idx < 0 { return ("", "") }
        let lo = ord[idx].rank
        var hi = ""
        for r in ord[(idx + 1)...] where P2Rank.isValid(r.rank) && P2Rank.less(lo, r.rank) {
            hi = r.rank
            break
        }
        return (lo, hi)
    }

    // MARK: issue.create

    public func planCreate(_ a: JV, ctx: P2Context) throws -> P2Plan {
        for n in ["board", "lane", "index", "card", "epic", "milestone", "sprint", "target", "folder"] where a[GS(n)] != nil {
            throw err("unsupported_model", "the argument \"\(n)\" belongs to projects.model 1")
        }
        func s(_ k: String) -> String { a[GS(k)]?.strOr("").str ?? "" }
        let title = Ops.oneLine(GS(s("title"))).str
        let ft = Self.fileTitle(title)
        if title.isEmpty || ft.isEmpty { throw err("invalid_args", "title is empty") }
        var names = Self.strList(a["projects"]) ?? []
        if names.isEmpty, !s("project").isEmpty { names = [s("project")] }
        if names.isEmpty { throw err("invalid_args", "projects is required (at least one project)") }
        let projects = try projectTargets(names)
        var typ = registry.defaultType
        if !s("type").isEmpty {
            guard let t = registry.type(s("type")) else { throw err("invalid_args", "unknown type \"\(s("type"))\"") }
            typ = t
        }
        var st = registry.defaultStatus
        if !s("status").isEmpty {
            guard let x = registry.status(s("status")) else { throw err("invalid_args", "unknown status \"\(s("status"))\"") }
            st = x
        }
        var parent: IRow?
        if !s("parent").isEmpty {
            let p = try findIssue(s("parent"))
            try checkParent(child: nil, childLevel: typ.level, parent: p)
            parent = p
        }
        let prio = s("priority")
        if !prio.isEmpty, !["p0", "p1", "p2", "p3"].contains(prio) { throw err("invalid_args", "priority is p0 to p3") }
        for (n, v) in [("start", s("start")), ("due", s("due"))] where !v.isEmpty && !Ops.isoDate(GS(v)) {
            throw err("invalid_args", "\(n) must be YYYY-MM-DD")
        }
        let prefix = try prefixOrThrow()
        let (key, seq) = nextKey(prefix: prefix, seq: config.seq)
        // the default shard `<issues>/YYYY/MM` of the creation instant (§3.5)
        let zone = QVTime.zone(ctx.tz)
        let instant = ctx.now.trimmingCharacters(in: .whitespaces).isEmpty ? nil : QVTime.parseInstant(ctx.now, tz: ctx.tz)
        let wall = instant ?? QVTime.parseInstant(ctx.today, tz: ctx.tz) ?? Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let ym = cal.dateComponents([.year, .month], from: wall)
        let folder = config.folder("issue") + String(format: "/%04d/%02d", ym.year ?? 0, ym.month ?? 0)
        let np = try Ops.cleanPath(Ops.pathJoin(GS(folder), GS(key + " " + ft)), ".md").str
        if allIndex.has(GS(np)) || byPath[np] != nil { throw err("conflict", "\(np) exists") }
        var meta: [(String, JV)] = [("lumi", .str("issue")), ("title", .str(GS(title))), ("key", .str(GS(key))),
                                    ("type", .str(GS(typ.id))), ("status", .str(GS(st.id)))]
        if let instant { meta.append(("created_at", .str(GS(QVTime.rfc3339(instant, zone))))) }
        meta.append(("projects", Self.jsonList(projects.map { Self.refPath($0.path) }))) // §3.4: paths, never wikilinks
        if let parent { meta.append(("parent", .str(GS(Self.refPath(parent.path))))) }
        if !prio.isEmpty { meta.append(("priority", .str(GS(prio)))) }
        if let e = a["est"], !e.isNull {
            guard let f = Self.numberArg(e) else { throw err("invalid_args", "est is a number ≥ 0") }
            meta.append(("est", .num(f)))
        }
        var asg = Ops.oneLine(GS(s("assignee"))).str
        if asg.hasPrefix("@") { asg.removeFirst() }
        if !asg.isEmpty { meta.append(("assignee", .str(GS(asg)))) }
        if !s("start").isEmpty { meta.append(("start", .str(GS(s("start"))))) }
        if !s("due").isEmpty { meta.append(("due", .str(GS(s("due"))))) }
        for (field, kind) in [("cycle", "cycle"), ("release", "release")] where !s(field).isEmpty {
            let n = try findNote(kind, s(field))
            meta.append((field, .str(GS(Self.refPath(n.path)))))
        }
        if let ls = Self.strList(a["labels"]) {
            let norm = Self.normLabels(ls)
            if !norm.isEmpty { meta.append(("labels", Self.jsonList(norm))) }
        }
        if P2Category.isClosed(st.category) { meta.append(("closed_at", .str(GS(ctx.today)))) }
        let first = projects[0].path
        let cat = st.category
        let (rank, extra) = try placeRank(nil, jk: key, before: s("before"), after: s("after"), ctx: ctx) { ord in
            Self.endOfView(ord, project: first, category: cat)
        }
        meta.append(("rank", .str(GS(rank))))
        var body = "# " + title + "\n"
        let desc = s("body").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { body += "\n" + desc + "\n" }
        var step = P2Step(path: np)
        step.create = true
        step.body = body
        step.sets = meta.map { (key: $0.0, value: $0.1) }
        let res = JV.obj(pairs: [("path", .str(GS(np))), ("key", .str(GS(key))), ("rank", .str(GS(rank))), ("seq", .int(seq)),
                                 ("status", .str(GS(st.id))), ("type", .str(GS(typ.id)))])
        return P2Plan(steps: extra + [step], result: res)
    }

    // MARK: issue.set

    public func planSet(_ a: JV, ctx: P2Context) throws -> P2Plan {
        let field = a["field"]?.strOr("").str ?? ""
        if ["epic", "milestone", "sprint", "target", "tags"].contains(field) {
            throw err("unsupported_model", "the field \"\(field)\" belongs to projects.model 1")
        }
        let r = try findIssue(a["issue"]?.strOr("").str ?? "")
        let pt = P2Patch(r.meta)
        let res = JV.obj(pairs: [("issue", .str(GS(r.path))), ("field", .str(GS(field)))])
        try setField(r, field, a["value"], pt, res, ctx: ctx)
        var steps: [P2Step] = []
        if let st = pt.step(r.path) { steps.append(st) }
        res.set("changed", .bool(!steps.isEmpty))
        return P2Plan(steps: steps, result: res)
    }

    // MARK: references as paths (refpaths.go, SPEC-PROJECTS-V2 §3.4)

    /// The canonical written form of a reference: the full book-relative path.
    static func refPath(_ target: String) -> String { target }

    /// Whether the written reference already resolves to want.
    func sameRef(_ kind: String, from: String, _ raw: String, _ want: String) -> Bool {
        !raw.isEmpty && resolve(kind, from: from, raw).path == want
    }

    /// Writes reference field as the canonical path to target, unless its
    /// current value already resolves there (a legacy form naming the same
    /// note is left as written; the migration converts it).
    func putRef(_ pt: P2Patch, kind: String, from: String, field: String, target: String) {
        if let cur = pt.cur?[GS(field)], cur.isStr, sameRef(kind, from: from, cur.s.str, target) {
            pt.put(field, cur)
            return
        }
        pt.str(field, Self.refPath(target))
    }

    func setField(_ r: IRow, _ field: String, _ v: JV?, _ pt: P2Patch, _ res: JV, ctx: P2Context) throws {
        let isNull = v == nil || v?.isNull == true
        func str() -> String? { v?.isStr == true ? Ops.oneLine(v!.s).str : nil }
        switch field {
        case "title":
            guard let s = str(), !s.isEmpty else { throw err("invalid_args", "title is a non-empty string") }
            pt.str("title", s)
        case "type":
            guard let s = str(), !s.isEmpty else { throw err("invalid_args", "type is required (it cannot be unset)") }
            guard let t = registry.type(s) else { throw err("invalid_args", "unknown type \"\(s)\"") }
            try checkTypeChange(r, newLevel: t.level)
            pt.str("type", t.id)
        case "status":
            guard let s = str(), !s.isEmpty else { throw err("invalid_args", "status is required (it cannot be unset)") }
            guard let st = registry.status(s) else { throw err("invalid_args", "unknown status \"\(s)\"") }
            // SPEC-QUADRO-VIVO §4.1/§5: flow_policy block and the trail
            try statusWrite(r, st, pt, ctx: ctx)
            res.set("status", .str(GS(st.id)))
        case "priority":
            if isNull { pt.put("priority", nil); return }
            guard let s = str(), ["p0", "p1", "p2", "p3"].contains(s) else { throw err("invalid_args", "priority is p0 to p3") }
            pt.str("priority", s)
        case "est":
            if isNull { pt.put("est", nil); return }
            guard let f = Self.numberArg(v) else { throw err("invalid_args", "est is a number ≥ 0") }
            pt.put("est", .num(f))
        case "assignee":
            if isNull { pt.put("assignee", nil); return }
            var s = str() ?? ""
            if s.hasPrefix("@") { s.removeFirst() }
            if s.isEmpty { throw err("invalid_args", "assignee is a username") }
            pt.str("assignee", s)
        case "start", "due":
            if isNull { pt.put(field, nil); return }
            guard let s = str(), Ops.isoDate(GS(s)) else { throw err("invalid_args", "\(field) must be YYYY-MM-DD") }
            pt.str(field, s)
        case "labels":
            if isNull { pt.put("labels", nil); return }
            let lv = Self.listValue(v)
            guard lv.ok else { throw err("invalid_args", "labels is a list or {add, remove}") }
            var next: [String]
            if lv.full == nil {
                next = r.labels
                for l in Self.normLabels(lv.remove) { next = next.filter { p2Fold($0) != p2Fold(l) } }
                for l in Self.normLabels(lv.add) where !P2Capture.containsFold(next, l) { next.append(l) }
            } else {
                next = Self.normLabels(lv.full ?? [])
            }
            pt.put("labels", next.isEmpty ? nil : Self.jsonList(next))
        case "cycle", "release":
            if isNull { pt.put(field, nil); return }
            guard let s = str(), !s.isEmpty else { throw err("invalid_args", "\(field) is a note reference") }
            let n = try findNote(field, s)
            putRef(pt, kind: field, from: r.path, field: field, target: n.path)
        case "parent":
            if isNull { pt.put("parent", nil); return }
            guard let s = str(), !s.isEmpty else { throw err("invalid_args", "parent is an issue reference") }
            let p = try findIssue(s)
            try checkParent(child: r, childLevel: r.level, parent: p)
            putRef(pt, kind: "issue", from: r.path, field: "parent", target: p.path)
        case "projects":
            let lv = Self.listValue(v)
            guard lv.ok else { throw err("invalid_args", "projects is a list or {add, remove}") }
            struct Ent { var raw: String; var path: String }
            let cur = r.projectsRaw.map { Ent(raw: $0, path: resolve("project", from: r.path, $0).path) }
            var next: [Ent] = []
            if lv.full == nil {
                var removeAt = Set<String>()
                for a in lv.remove {
                    do { removeAt.insert(try findNote("project", a).path) } catch let e as OpError where e.code == "not_found" { continue }
                }
                for e in cur where !(!e.path.isEmpty && removeAt.contains(e.path)) { next.append(e) }
                for n in try projectTargets(lv.add) where !next.contains(where: { $0.path == n.path }) {
                    next.append(Ent(raw: Self.refPath(n.path), path: n.path))
                }
            } else {
                for n in try projectTargets(lv.full ?? []) {
                    var raw = Self.refPath(n.path)
                    if let e = cur.first(where: { $0.path == n.path }) { raw = e.raw }
                    next.append(Ent(raw: raw, path: n.path))
                }
            }
            if next.isEmpty { throw err("invalid_args", "an issue keeps at least one project") }
            // the list is one value: when its membership changes, every
            // resolvable entry is written as the canonical path (§3.4);
            // unresolvable ones stay as written
            var changed = next.count != cur.count
            for i in next.indices where !changed { changed = next[i].path != cur[i].path || next[i].raw != cur[i].raw }
            pt.put("projects", Self.jsonList(changed ? next.map { $0.path.isEmpty ? $0.raw : Self.refPath($0.path) } : cur.map(\.raw)))
        case "key":
            if !isNull { throw err("invalid_args", "key can only be unset (null) to get a fresh key") }
            let prefix = try prefixOrThrow()
            let (key, seq) = nextKey(prefix: prefix, seq: config.seq)
            pt.str("key", key)
            res.set("key", .str(GS(key)))
            res.set("seq", .int(seq))
        default:
            throw err("invalid_args", "field \"\(field)\" cannot be set on an issue")
        }
    }

    /// An issue's status change with closed_at, the trail and the block
    /// policy (quadro_ops.go `statusWrite`).
    func statusWrite(_ r: IRow, _ st: P2Status, _ pt: P2Patch, ctx: P2Context) throws {
        let policy = ctx.flowPolicy.isEmpty ? config.flowPolicy : ctx.flowPolicy
        let now = ctx.now.trimmingCharacters(in: .whitespaces).isEmpty ? nil : QVTime.parseInstant(ctx.now, tz: ctx.tz)
        try QVStatusWrite.apply(statuses: registry.statuses, policy: policy, trailOn: ctx.trail ?? config.trail, now: now,
                                tz: QVTime.zone(ctx.tz), meta: r.meta, pt: pt, cur: r.status, to: st,
                                registry: registry, today: ctx.today)
    }

    // MARK: issue.move

    public func planMove(_ a: JV, ctx: P2Context) throws -> P2Plan {
        for n in ["card", "from", "board", "to_lane", "to_index"] where a[GS(n)] != nil {
            throw err("unsupported_model", "the argument \"\(n)\" belongs to projects.model 1")
        }
        func s(_ k: String) -> String { a[GS(k)]?.strOr("").str ?? "" }
        if s("status").isEmpty, s("before").isEmpty, s("after").isEmpty {
            throw err("invalid_args", "issue.move needs a status or a before / after anchor")
        }
        let r = try findIssue(s("issue"))
        let pt = P2Patch(r.meta)
        let res = JV.obj(pairs: [("issue", .str(GS(r.path))), ("key", .str(GS(r.key)))])
        var steps: [P2Step] = []
        if !s("status").isEmpty {
            guard let st = registry.status(s("status")) else { throw err("invalid_args", "unknown status \"\(s("status"))\"") }
            // SPEC-QUADRO-VIVO §4.1/§5: flow_policy block and the trail
            try statusWrite(r, st, pt, ctx: ctx)
            res.set("status", .str(GS(st.id)))
        }
        if !s("before").isEmpty || !s("after").isEmpty || ctx.neighbors != nil {
            let (rank, extra) = try placeRank(r, jk: r.key + "|" + r.path, before: s("before"), after: s("after"), ctx: ctx, fallback: nil)
            steps += extra
            pt.str("rank", rank)
            res.set("rank", .str(GS(rank)))
        }
        if let st = pt.step(r.path) { steps.append(st) }
        res.set("changed", .bool(!steps.isEmpty))
        return P2Plan(steps: steps, result: res)
    }

    /// Plan op `name` (issue.create | issue.set | issue.move | roadmap.read | cycle.*).
    public func plan(_ name: String, args: JV, ctx: P2Context) throws -> P2Plan {
        switch name {
        case "issue.create": return try planCreate(args, ctx: ctx)
        case "issue.set": return try planSet(args, ctx: ctx)
        case "issue.move": return try planMove(args, ctx: ctx)
        case "roadmap.read": return try planRoadmapRead(args)
        case "cycle.create": return try planCycleCreate(args)
        case "cycle.set": return try planCycleSet(args)
        case "cycle.plan": return try planCyclePlan(args)
        case "cycle.close": return try planCycleClose(args)
        case "cycle.summary": return try planCycleSummary(args)
        case "cycle.report": return try planCycleReport(args)
        default: throw err("unsupported", "\(name) is not a local projects v2 op")
        }
    }
}
