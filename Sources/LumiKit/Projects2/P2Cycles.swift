import Foundation

// Cycles on a projects.model 2 book (registry 1.13.0; SPEC-PROJECTS-V2
// §3.3, SPEC-NAVEGACAO-PROJETOS §6.1.1 and §6.2.1): cycle.create,
// cycle.set, cycle.plan (refuses planning into a closed cycle),
// cycle.close (writes `carried` on the issues it moves out), and the two
// reads the Ciclo view, its ruler and Relatórios draw from: cycle.summary
// (every cycle in ruler order with the project's points, one pass) and
// cycle.report (one cycle in detail). A port of go/ops
// `projects2_cycles.go` and the cycle part of `projects2_views.go`, held
// to the `cycle.*` cases of vectors/projects2/ops.json by P2VectorTests.
//
// Restricted folders: the planner reads only the notes it is handed. A
// bound book runs these on the executor over the caller's visible notes;
// a local book has no hidden notes.

private func err(_ code: String, _ msg: String, details: JV? = nil) -> OpError { OpError(code: code, message: msg, details: details) }

/// A cycle's place in the ruler order (§6.1): start ascending, undated
/// last, then the display name in natural order, then the path.
public struct P2CycleKey: Equatable, Sendable {
    public var start: String
    public var name: String
    public var path: String

    public init(start: String, name: String, path: String) {
        self.start = start
        self.name = name
        self.path = path
    }

    public static func less(_ a: P2CycleKey, _ b: P2CycleKey) -> Bool {
        if a.start.isEmpty != b.start.isEmpty { return b.start.isEmpty }
        if a.start != b.start { return GS(a.start) < GS(b.start) }
        if a.name != b.name { return P2Cycles.naturalLess(a.name, b.name) }
        return GS(a.path) < GS(b.path)
    }

    /// The opaque `cycle.summary` cursor of a row: base64url JSON of the key.
    public var cursor: String {
        let json = "{\"s\":" + P2Cycles.goJSONString(start) + ",\"n\":" + P2Cycles.goJSONString(name) + ",\"p\":" + P2Cycles.goJSONString(path) + "}"
        return Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func decode(cursor s: String) -> P2CycleKey? {
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let v = try? JV.parse(data: d), v.isObj else { return nil }
        let p = v["p"]?.strOr("").str ?? ""
        guard !p.isEmpty else { return nil }
        return P2CycleKey(start: v["s"]?.strOr("").str ?? "", name: v["n"]?.strOr("").str ?? "", path: p)
    }
}

public enum P2Cycles {
    /// The `carried` list on an issue keeps the last 8 closed cycles.
    public static let carriedMax = 8
    /// A goal in a summary row is cut at 200 UTF-16 units.
    public static let goalMax = 200
    /// `cycle.summary` page size (and its cap).
    public static let summaryLimit = 1000
    /// Cycles longer than this many days burn down weekly.
    public static let burndownDailyMax = 92
    static let bulkLimit = 500

    /// Names with digit runs compared as numbers ("S9" < "S10"), then byte
    /// order as the tie-break (go/ops NaturalLess).
    public static func naturalLess(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        var i = 0, j = 0
        while i < x.count && j < y.count {
            if digit(x[i]) && digit(y[j]) {
                let si = i, sj = j
                while i < x.count && digit(x[i]) { i += 1 }
                while j < y.count && digit(y[j]) { j += 1 }
                var p = Array(x[si..<i]), q = Array(y[sj..<j])
                while p.first == 48 { p.removeFirst() }
                while q.first == 48 { q.removeFirst() }
                if p.count != q.count { return p.count < q.count }
                if p != q { return p.lexicographicallyPrecedes(q) }
                continue
            }
            if x[i] != y[j] { return x[i] < y[j] }
            i += 1
            j += 1
        }
        if x.count - i != y.count - j { return x.count - i < y.count - j }
        return x.lexicographicallyPrecedes(y)
    }

    /// The tolerant state of a cycle note: active, closed, else planned.
    public static func state(_ status: String) -> String {
        let s = p2Fold(status)
        return s == "active" || s == "closed" ? s : "planned"
    }

    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    /// s cut to at most n UTF-16 units without splitting a pair.
    static func cutUTF16(_ s: String, _ n: Int) -> String {
        if s.utf16.count <= n { return s }
        var units = 0
        var out = ""
        for ch in s.unicodeScalars {
            let w = ch.value >= 0x10000 ? 2 : 1
            if units + w > n { break }
            units += w
            out.unicodeScalars.append(ch)
        }
        return out
    }

    /// A Go `json.Marshal` string (HTML-safe escapes), for the cursor.
    static func goJSONString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "<", ">", "&", "\u{2028}", "\u{2029}": out += String(format: "\\u%04x", u.value)
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}

extension P2Book {
    // MARK: shared

    func requireModel2(_ name: String) throws {
        if !config.isModel2 { throw err("unsupported_model", "\(name) needs projects.model 2") }
    }

    func cycleDisplayName(_ n: P2Entity) -> String {
        let t = Ops.metaString(n.meta, "title").str.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? NoteStem.of(n.path) : t
    }

    func cycleState(_ n: P2Entity) -> String { P2Cycles.state(Ops.metaString(n.meta, "status").str) }

    /// The rows of a project's view: the overview, `all` or "" = every row.
    func projectRows(_ arg: String) throws -> (rows: [IRow], project: P2Entity?) {
        if arg.isEmpty || p2Fold(arg) == "all" { return (rows, nil) }
        let n = try findNote("project", arg)
        if n.overview { return (rows, n) }
        return (rows.filter { $0.projects.contains(n.path) }, n)
    }

    /// An issue's `carried` entries resolved to cycle paths (broken and
    /// ambiguous entries drop), deduplicated, in written order.
    func carriedOf(_ r: IRow) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for raw in Ops.stringList(r.meta?["carried"]) {
            let t = raw.str.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            let res = resolve("cycle", from: r.path, t)
            guard res.state == P2Ref.ok || res.state == P2Ref.stale, !res.path.isEmpty, seen.insert(res.path).inserted else { continue }
            out.append(res.path)
        }
        return out
    }

    static func linked(_ r: IRow) -> String {
        guard let c = r.cycle, c.state == P2Ref.ok || c.state == P2Ref.stale else { return "" }
        return c.path
    }

    struct CycleAcc {
        var planned = 0.0, done = 0.0, open = 0.0
        var issues = 0, doneIssues = 0, carriedOut = 0, openIssues = 0
        var byCategory: [String: Int] = [:]
    }

    /// One pass over rows: every cycle's numbers. planned(C) counts a row
    /// whose `cycle` is C or whose `carried` holds C (once); done(C) the
    /// rows linking C in category done, bounded by closed_at ≤ end for a
    /// closed cycle with an end (the velocity rule).
    func cyclePoints(_ rows: [IRow]) -> [String: CycleAcc] {
        var accs: [String: CycleAcc] = [:]
        var ends: [String: String] = [:]
        var closed: [String: Bool] = [:]
        for n in cycles {
            accs[n.path] = CycleAcc()
            ends[n.path] = Ops.metaString(n.meta, "end").str
            closed[n.path] = cycleState(n) == "closed"
        }
        for r in rows {
            let est = r.leafEst
            let cur = Self.linked(r)
            if !cur.isEmpty, var a = accs[cur] {
                a.planned += est
                a.issues += 1
                a.byCategory[r.category, default: 0] += 1
                if r.category == P2Category.done {
                    a.doneIssues += 1
                    let end = ends[cur] ?? ""
                    if !(closed[cur] ?? false) || end.isEmpty || (!r.closedAt.isEmpty && GS(r.closedAt) <= GS(end)) { a.done += est }
                }
                if P2Category.isOpen(r.category) {
                    a.open += est
                    a.openIssues += 1
                }
                accs[cur] = a
            }
            for cp in carriedOf(r) where cp != cur {
                guard var a = accs[cp] else { continue }
                a.planned += est
                a.carriedOut += 1
                accs[cp] = a
            }
        }
        return accs
    }

    // MARK: cycle.summary

    func planCycleSummary(_ a: JV) throws -> P2Plan {
        try requireModel2("cycle.summary")
        let project = a["project"]?.strOr("").str ?? ""
        if project.trimmingCharacters(in: .whitespaces).isEmpty { throw err("invalid_args", "project is required (a project note or \"all\")") }
        var limit = P2Cycles.summaryLimit
        if let l = a["limit"], !l.isNull {
            guard l.isNum, l.n == l.n.rounded(), l.n >= 1, l.n <= Double(P2Cycles.summaryLimit) else {
                throw err("invalid_args", "limit is 1 to \(P2Cycles.summaryLimit)")
            }
            limit = Int(l.n)
        }
        var after: P2CycleKey?
        if let s = a["after"]?.strOr("").str, !s.isEmpty {
            guard let k = P2CycleKey.decode(cursor: s) else {
                throw err("invalid_args", "the cursor no longer decodes; restart without after", details: .obj(pairs: [("reason", .str("bad_cursor"))]))
            }
            after = k
        }
        let (prows, pn) = try projectRows(project)
        let accs = cyclePoints(prows)
        var all: [(key: P2CycleKey, row: JV)] = []
        var maxPts = 0.0
        for n in cycles {
            let ac = accs[n.path] ?? CycleAcc()
            var o: [(GS, JV)] = [("path", .str(n.path)), ("status", .str(cycleState(n))),
                                 ("planned", .num(P2Cycles.round2(ac.planned))), ("done", .num(P2Cycles.round2(ac.done))),
                                 ("issues", .int(ac.issues)), ("done_issues", .int(ac.doneIssues)), ("carried_out", .int(ac.carriedOut))]
            let title = Ops.metaString(n.meta, "title").str.trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { o.append(("title", .str(title))) }
            if !n.aliases.isEmpty { o.append(("aliases", .arr(n.aliases.map { .str($0) }))) }
            var start = ""
            for k in ["start", "end"] {
                let v = Ops.metaString(n.meta, GS(k))
                if Ops.isoDate(v) {
                    o.append((GS(k), .str(v)))
                    if k == "start" { start = v.str }
                }
            }
            let goal = Ops.oneLine(Ops.metaString(n.meta, "goal")).str
            if !goal.isEmpty { o.append(("goal", .str(P2Cycles.cutUTF16(goal, P2Cycles.goalMax)))) }
            if let c = Ops.metaNumber(n.meta, "capacity") { o.append(("capacity", .num(c))) }
            all.append((P2CycleKey(start: start, name: cycleDisplayName(n), path: n.path), .obj(pairs: o)))
            maxPts = max(maxPts, max(P2Cycles.round2(ac.planned), P2Cycles.round2(ac.done)))
        }
        all.sort { P2CycleKey.less($0.key, $1.key) }
        var page: [JV] = []
        var more = false
        var last: P2CycleKey?
        for x in all {
            if let after, !P2CycleKey.less(after, x.key) { continue }
            if page.count == limit {
                more = true
                break
            }
            page.append(x.row)
            last = x.key
        }
        var res: [(GS, JV)] = [("project", .str(pn?.path ?? "all")), ("cycles", .arr(page)), ("total", .int(all.count)),
                               ("max_points", .num(P2Cycles.round2(maxPts))), ("more", .bool(more))]
        if more, let last { res.append(("next", .str(last.cursor))) }
        return P2Plan(steps: [], result: .obj(pairs: res))
    }

    // MARK: cycle.report

    func planCycleReport(_ a: JV) throws -> P2Plan {
        try requireModel2("cycle.report")
        let project = a["project"]?.strOr("").str ?? ""
        if project.trimmingCharacters(in: .whitespaces).isEmpty { throw err("invalid_args", "project is required (a project note or \"all\")") }
        let cn = try findNote("cycle", a["cycle"]?.strOr("").str ?? "")
        let (prows, _) = try projectRows(project)
        let ac = cyclePoints(prows)[cn.path] ?? CycleAcc()
        let st = cycleState(cn)
        let start = Ops.metaString(cn.meta, "start").str, end = Ops.metaString(cn.meta, "end").str
        let closedBound = st == "closed" && !end.isEmpty

        var cv: [(GS, JV)] = [("path", .str(cn.path)), ("status", .str(st))]
        let title = Ops.metaString(cn.meta, "title").str.trimmingCharacters(in: .whitespaces)
        if !title.isEmpty { cv.append(("title", .str(title))) }
        if Ops.isoDate(GS(start)) { cv.append(("start", .str(start))) }
        if Ops.isoDate(GS(end)) { cv.append(("end", .str(end))) }
        let goal = Ops.oneLine(Ops.metaString(cn.meta, "goal")).str
        if !goal.isEmpty { cv.append(("goal", .str(goal))) }
        let capacity = Ops.metaNumber(cn.meta, "capacity")
        if let capacity { cv.append(("capacity", .num(capacity))) }

        // the cycle's rows: linking it, or carried out of it
        var members: [(r: IRow, linking: Bool)] = []
        for r in prows {
            let linking = Self.linked(r) == cn.path
            if linking || carriedOf(r).contains(cn.path) { members.append((r, linking)) }
        }
        func countsDone(_ m: (r: IRow, linking: Bool)) -> Bool {
            m.linking && m.r.category == P2Category.done && (!closedBound || (!m.r.closedAt.isEmpty && GS(m.r.closedAt) <= GS(end)))
        }
        var res: [(GS, JV)] = [
            ("cycle", .obj(pairs: cv)),
            ("points", .obj(pairs: [("planned", .num(P2Cycles.round2(ac.planned))), ("done", .num(P2Cycles.round2(ac.done))),
                                    ("open", .num(P2Cycles.round2(ac.open))), ("carried_out", .int(ac.carriedOut))])),
            ("issues", .obj(pairs: [("total", .int(ac.issues)), ("done", .int(ac.doneIssues)), ("open", .int(ac.openIssues)),
                                    ("by_category", .obj(pairs: ac.byCategory.sorted { $0.key < $1.key }.map { (GS($0.key), .int($0.value)) }))])),
        ]
        if let capacity, capacity > 0 { res.append(("load", .num(P2Cycles.round2(ac.planned / capacity)))) }

        // burndown: one point per day (weekly past 92 days, the end always
        // included); remaining(d) = planned − Σ est of member rows done by d
        var burn: [JV] = []
        if let ts = Ops.dayNumber(GS(start)), let te = Ops.dayNumber(GS(end)), te >= ts {
            let span = te - ts
            let step = span + 1 > P2Cycles.burndownDailyMax ? 7 : 1
            let planned = P2Cycles.round2(ac.planned)
            var days = Array(stride(from: 0, through: span, by: step))
            if days.last != span { days.append(span) }
            for d in days {
                let date = Ops.formatDay(ts + d).str
                let ideal = span > 0 ? P2Cycles.round2(planned * Double(span - d) / Double(span)) : 0
                var pt: [(GS, JV)] = [("date", .str(date)), ("ideal", .num(ideal))]
                if GS(date) > GS(today) {
                    pt.append(("remaining", .null))
                } else {
                    var burned = 0.0
                    for m in members where countsDone(m) && !m.r.closedAt.isEmpty && GS(m.r.closedAt) <= GS(date) { burned += m.r.leafEst }
                    pt.append(("remaining", .num(P2Cycles.round2(planned - burned))))
                }
                burn.append(.obj(pairs: pt))
            }
            if step != 1 { res.append(("step", .int(step))) }
        }
        res.append(("burndown", .arr(burn)))

        // by assignee: planned and done per person, unassigned last
        var per: [String: (planned: Double, done: Double)] = [:]
        var order: [String] = []
        for m in members {
            let w = m.r.assignee
            if per[w] == nil {
                per[w] = (0, 0)
                order.append(w)
            }
            per[w]!.planned += m.r.leafEst
            if countsDone(m) { per[w]!.done += m.r.leafEst }
        }
        let sorted = order.enumerated().sorted { x, y in
            let a = per[x.element]!, b = per[y.element]!
            if x.element.isEmpty != y.element.isEmpty { return y.element.isEmpty }
            if a.planned != b.planned { return a.planned > b.planned }
            if x.element != y.element { return GS(x.element) < GS(y.element) }
            return x.offset < y.offset
        }.map(\.element)
        res.append(("by_assignee", .arr(sorted.map { w in
            .obj(pairs: [("assignee", w.isEmpty ? .null : .str(w)), ("planned", .num(P2Cycles.round2(per[w]!.planned))),
                         ("done", .num(P2Cycles.round2(per[w]!.done)))])
        })))
        return P2Plan(steps: [], result: .obj(pairs: res))
    }

    // MARK: cycle.create / cycle.set

    func planCycleCreate(_ a: JV) throws -> P2Plan {
        try requireModel2("cycle.create")
        func s(_ k: String) -> String { a[GS(k)]?.strOr("").str ?? "" }
        let title = Ops.oneLine(GS(s("title"))).str
        let ft = Self.fileTitle(title)
        if title.isEmpty || ft.isEmpty { throw err("invalid_args", "title is empty") }
        let start = s("start"), end = s("end")
        if !Ops.isoDate(GS(start)) || !Ops.isoDate(GS(end)) || GS(end) < GS(start) {
            throw err("invalid_args", "start and end are dates, end not before start")
        }
        var status = "planned"
        if !s("status").isEmpty {
            guard ["planned", "active", "closed"].contains(s("status")) else { throw err("invalid_args", "status is planned, active or closed") }
            status = s("status")
        }
        let np = try Ops.cleanPath(Ops.pathJoin(GS(config.folder("cycle")), GS(ft)), ".md").str
        if allIndex.has(GS(np)) { throw err("conflict", "\(np) exists") }
        var meta: [(String, JV)] = [("lumi", .str("cycle")), ("title", .str(title)), ("start", .str(start)), ("end", .str(end)), ("status", .str(status))]
        let goal = Ops.oneLine(GS(s("goal"))).str
        if !goal.isEmpty { meta.append(("goal", .str(goal))) }
        if let c = a["capacity"], !c.isNull {
            guard let f = Self.numberArg(c) else { throw err("invalid_args", "capacity is a number ≥ 0") }
            meta.append(("capacity", .num(f)))
        }
        var step = P2Step(path: np)
        step.create = true
        step.body = "# " + title + "\n"
        step.sets = meta.map { (key: $0.0, value: $0.1) }
        return P2Plan(steps: [step], result: .obj(pairs: [("path", .str(np))]))
    }

    func planCycleSet(_ a: JV) throws -> P2Plan {
        try requireModel2("cycle.set")
        let n = try findNote("cycle", a["cycle"]?.strOr("").str ?? "")
        let field = a["field"]?.strOr("").str ?? ""
        let pt = P2Patch(n.meta)
        let spec = ["title": "str!", "start": "date!", "end": "date!", "goal": "str", "capacity": "num", "status": "enum:planned,active,closed!"]
        guard var sp = spec[field] else { throw err("invalid_args", "field \"\(field)\" cannot be set on a cycle") }
        let required = sp.hasSuffix("!")
        if required { sp.removeLast() }
        let v = a["value"]
        if v == nil || v!.isNull {
            if required { throw err("invalid_args", "\(field) cannot be unset") }
            pt.put(field, nil)
        } else {
            let str = v!.isStr ? Ops.oneLine(v!.s).str : nil
            switch sp {
            case "str":
                guard let x = str, !x.isEmpty else { throw err("invalid_args", "\(field) is a non-empty string") }
                pt.str(field, x)
            case "date":
                guard let x = str, Ops.isoDate(GS(x)) else { throw err("invalid_args", "\(field) is YYYY-MM-DD") }
                pt.str(field, x)
            case "num":
                guard let f = Self.numberArg(v) else { throw err("invalid_args", "\(field) is a number ≥ 0") }
                pt.put(field, .num(f))
            default:
                let allowed = sp.dropFirst("enum:".count).split(separator: ",").map(String.init)
                guard let x = str, allowed.contains(x) else { throw err("invalid_args", "\(field) is one of \(allowed.joined(separator: ","))") }
                pt.str(field, x)
            }
        }
        let st = pt.get("start").map { $0.isStr ? $0.s.str : "" } ?? ""
        let en = pt.get("end").map { $0.isStr ? $0.s.str : "" } ?? ""
        if !st.isEmpty, !en.isEmpty, GS(en) < GS(st) { throw err("invalid_args", "end is before start") }
        let steps = pt.step(n.path).map { [$0] } ?? []
        return P2Plan(steps: steps, result: .obj(pairs: [("cycle", .str(n.path)), ("field", .str(field)), ("changed", .bool(!steps.isEmpty))]))
    }

    // MARK: cycle.plan / cycle.close

    func planCyclePlan(_ a: JV) throws -> P2Plan {
        try requireModel2("cycle.plan")
        let issues = Self.strList(a["issues"]) ?? []
        if issues.isEmpty || issues.count > P2Cycles.bulkLimit { throw err("invalid_args", "issues has 1 to \(P2Cycles.bulkLimit) entries") }
        let mode = a["mode"]?.strOr("").str ?? ""
        if !mode.isEmpty, mode != "add", mode != "remove" { throw err("invalid_args", "mode is add or remove") }
        let cn = try findNote("cycle", a["cycle"]?.strOr("").str ?? "")
        if mode != "remove", cycleState(cn) == "closed" {
            // 1.13.0: planning into a closed cycle is refused (issue.set {cycle} stays open for history repair)
            throw err("invalid_args", "\(cn.path) is closed", details: .obj(pairs: [("reason", .str("cycle_closed"))]))
        }
        var steps: [P2Step] = []
        var seen = Set<String>()
        for ia in issues {
            let r = try findIssue(ia)
            guard seen.insert(r.path).inserted else { continue }
            let pt = P2Patch(r.meta)
            if mode == "remove" {
                if r.cycle?.path == cn.path { pt.put("cycle", nil) }
            } else {
                putRef(pt, kind: "cycle", from: r.path, field: "cycle", target: cn.path)
            }
            if let s = pt.step(r.path) { steps.append(s) }
        }
        return P2Plan(steps: steps, result: .obj(pairs: [("cycle", .str(cn.path)), ("planned", .int(seen.count)), ("changed", .int(steps.count))]))
    }

    /// Adds the closed cycle to an issue's `carried` (canonical path, no
    /// duplicate, the last 8 kept).
    func appendCarried(_ pt: P2Patch, _ r: IRow, _ cyclePath: String) {
        let cur = Ops.stringList(r.meta?["carried"]).map(\.str)
        for raw in cur {
            let res = resolve("cycle", from: r.path, raw)
            if res.path == cyclePath, res.state == P2Ref.ok || res.state == P2Ref.stale { return }
        }
        var next = cur + [Self.refPath(cyclePath)]
        if next.count > P2Cycles.carriedMax { next = Array(next.suffix(P2Cycles.carriedMax)) }
        pt.put("carried", Self.jsonList(next))
    }

    func planCycleClose(_ a: JV) throws -> P2Plan {
        try requireModel2("cycle.close")
        let carry = (a["carry"]?.strOr("").str).flatMap { $0.isEmpty ? nil : $0 } ?? "next"
        if carry != "next", carry != "backlog" { throw err("invalid_args", "carry is next or backlog") }
        let after = a["after"]?.strOr("").str ?? ""
        let cn = try findNote("cycle", a["cycle"]?.strOr("").str ?? "")
        var nextPath = ""
        if carry == "next" {
            let (cur, nx) = currentCycles()
            if cur == cn.path {
                nextPath = nx
            } else {
                // not the current one: the first not-closed cycle starting after its end
                let end = Ops.metaString(cn.meta, "end")
                var best = GS()
                for n in cycles where n.path != cn.path && p2Fold(Ops.metaString(n.meta, "status").str) != "closed" {
                    let st = Ops.metaString(n.meta, "start")
                    if st > end, nextPath.isEmpty || st < best {
                        nextPath = n.path
                        best = st
                    }
                }
            }
            if nextPath.isEmpty {
                throw err("invalid_args", "there is no next cycle to carry the open issues to (create one or use carry: backlog)")
            }
        }
        var steps: [P2Step] = []
        let pt = P2Patch(cn.meta)
        pt.str("status", "closed")
        if let s = pt.step(cn.path) { steps.append(s) }
        let def = registry.defaultStatus
        var carried = 0
        var nextCursor = ""
        let paths = rows.filter { $0.cycle?.path == cn.path && P2Category.isOpen($0.category) }.map(\.path).sorted { GS($0) < GS($1) }
        for (i, p) in paths.enumerated() {
            if !after.isEmpty, GS(p) <= GS(after) { continue }
            if carried == P2Cycles.bulkLimit {
                nextCursor = paths[i - 1]
                break
            }
            guard let r = byPath[p] else { continue }
            let ip = P2Patch(r.meta)
            appendCarried(ip, r, cn.path) // 1.13.0: the plan of the closed cycle stays readable (§3.3)
            if carry == "next" {
                putRef(ip, kind: "cycle", from: p, field: "cycle", target: nextPath)
            } else {
                ip.put("cycle", nil)
                if r.category != P2Category.backlog {
                    ip.str("status", def.id)
                    closedAtPatch(ip, category: def.category, today: today)
                }
            }
            if let s = ip.step(p) { steps.append(s) }
            carried += 1
        }
        var res: [(GS, JV)] = [("cycle", .str(cn.path)), ("carried", .int(carried)), ("carry", .str(carry))]
        if !nextPath.isEmpty { res.append(("to", .str(nextPath))) }
        if !nextCursor.isEmpty { res.append(("next", .str(nextCursor))) }
        return P2Plan(steps: steps, result: .obj(pairs: res))
    }
}
