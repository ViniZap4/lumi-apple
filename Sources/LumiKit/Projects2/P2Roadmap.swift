import Foundation

// The v2 Roadmap (SPEC-NAVEGACAO-PROJETOS §2 view 5, wave N4): releases,
// cycles and dated issues on a timeline, read through `roadmap.read`. A
// bound book asks the executor; a local model-2 book plans it here (a port
// of lumi-spec `go/ops` planRoadmapRead2, held to the `roadmap.read` cases
// of vectors/projects2/ops.json). The view draws `P2RoadBar`s: releases
// (a diamond at `due`) then issues (a bar from `start` to `due`), with the
// cycles as quiet bands behind them.

/// The result of `roadmap.read` on a model-2 book.
public struct P2RoadmapData: Equatable, Sendable {
    public struct Release: Equatable, Sendable {
        public var path, title, due, status: String
        public var issues = 0, done = 0, percent = 0
    }

    public struct Cycle: Equatable, Sendable {
        public var path, title, start, end, status: String
    }

    public struct Issue: Equatable, Sendable {
        public var path, key, title, type, status, category, start, due: String
        public var parent: String?
    }

    public var today = ""
    public var project = ""
    public var releases: [Release] = []
    public var cycles: [Cycle] = []
    public var issues: [Issue] = []
    /// The dates the read covers ("" = none dated).
    public var spanStart = ""
    public var spanEnd = ""

    public init() {}

    /// A model-2 result (it has `cycles` or `issues`); nil for anything else
    /// (a v1 project's read, an error body).
    public static func from(_ v: JV?) -> P2RoadmapData? {
        guard let v, v.isObj, v["issues"]?.isArr == true || v["cycles"]?.isArr == true else { return nil }
        func s(_ o: JV, _ k: GS) -> String { o[k]?.isStr == true ? o[k]!.s.str : "" }
        func i(_ o: JV, _ k: GS) -> Int { o[k]?.isNum == true ? Int(o[k]!.n) : 0 }
        var r = P2RoadmapData()
        r.today = s(v, "today")
        r.project = s(v, "project")
        r.releases = (v["releases"]?.arr ?? []).map {
            Release(path: s($0, "path"), title: s($0, "title"), due: s($0, "due"), status: s($0, "status"),
                    issues: i($0, "issues"), done: i($0, "done"), percent: i($0, "percent"))
        }
        r.cycles = (v["cycles"]?.arr ?? []).map {
            Cycle(path: s($0, "path"), title: s($0, "title"), start: s($0, "start"), end: s($0, "end"), status: s($0, "status"))
        }
        r.issues = (v["issues"]?.arr ?? []).map {
            let p = s($0, "parent")
            return Issue(path: s($0, "path"), key: s($0, "key"), title: s($0, "title"), type: s($0, "type"), status: s($0, "status"),
                         category: s($0, "category"), start: s($0, "start"), due: s($0, "due"), parent: p.isEmpty ? nil : p)
        }
        if let sp = v["span"], sp.isObj {
            r.spanStart = s(sp, "start")
            r.spanEnd = s(sp, "end")
        }
        return r
    }
}

/// One selectable line of the Roadmap.
public struct P2RoadBar: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case release, issue }
    public var kind: Kind
    public var path: String
    public var key = ""
    public var title: String
    public var type = ""
    public var category = ""
    /// First / last day (day numbers, inclusive); a release is one day.
    public var start: Int
    public var end: Int
    public var hasStart: Bool
    public var hasEnd: Bool
    /// A release's progress (0–100); issues: -1.
    public var percent = -1
    public var parent: String?
    public var id: String { path }
}

public enum P2Roadmap {
    /// The bars a read shows: releases with a due (by due), then issues
    /// with a date (by start, as the read sorts them). `keep` narrows the
    /// issues (the pane's filter, §7); releases always show.
    public static func bars(_ r: P2RoadmapData, keep: Set<String>? = nil) -> [P2RoadBar] {
        var out: [P2RoadBar] = []
        for x in r.releases {
            guard let d = PMDate.day(x.due) else { continue }
            out.append(P2RoadBar(kind: .release, path: x.path, title: x.title, category: x.status, start: d, end: d,
                                 hasStart: true, hasEnd: true, percent: x.percent))
        }
        for x in r.issues {
            if let keep, !keep.contains(x.path) { continue }
            var a = PMDate.day(x.start), b = PMDate.day(x.due)
            if a == nil { a = b }
            if b == nil { b = a }
            guard let s = a, let e = b else { continue }
            out.append(P2RoadBar(kind: .issue, path: x.path, key: x.key, title: x.title, type: x.type, category: x.category,
                                 start: min(s, e), end: max(s, e), hasStart: !x.start.isEmpty, hasEnd: !x.due.isEmpty, parent: x.parent))
        }
        return out
    }

    /// The cycles with both dates, as background bands.
    public static func bands(_ r: P2RoadmapData) -> [RoadBand] {
        r.cycles.compactMap { c in
            guard let a = PMDate.day(c.start), let b = PMDate.day(c.end) else { return nil }
            return RoadBand(path: c.path, name: c.title, start: a, end: b, current: c.status == "active", closed: c.status == "closed", goal: nil)
        }
    }

    /// The scale over the read's span (today included).
    public static func scale(_ r: P2RoadmapData, today: String, zoom: RoadmapZoom) -> RoadmapScale {
        RoadmapScale.make(from: r.spanStart.isEmpty ? nil : r.spanStart, to: r.spanEnd.isEmpty ? nil : r.spanEnd,
                          today: r.today.isEmpty ? today : r.today, zoom: zoom)
    }

    /// The dates `h`/`l` (`edge: both`) or `H`/`L` (`edge: end`) write for
    /// an issue bar moved by `days`: only the dates the issue has; the end
    /// never crosses the start. Empty when nothing changes.
    public static func shift(_ i: P2RoadmapData.Issue, edge: String, days: Int) -> [String: String] {
        guard days != 0 else { return [:] }
        var out: [String: String] = [:]
        if edge == "end" {
            if let d = PMDate.day(i.due) {
                let n = PMDate.day(i.start).map { max($0, d + days) } ?? d + days
                if n != d { out["due"] = PMDate.iso(n) }
            } else if let s = PMDate.day(i.start) {
                out["start"] = PMDate.iso(s + days)
            }
            return out
        }
        if let s = PMDate.day(i.start) { out["start"] = PMDate.iso(s + days) }
        if let d = PMDate.day(i.due) { out["due"] = PMDate.iso(d + days) }
        return out
    }
}

// MARK: - the local planner (go/ops planRoadmapRead2)

extension P2Book {
    func planRoadmapRead(_ a: JV) throws -> P2Plan {
        func arg(_ k: GS) -> String { a[k]?.isStr == true ? a[k]!.s.str : "" }
        let projectArg = arg("project")
        var scoped = rows
        var note: P2Entity?
        if !projectArg.isEmpty, p2Fold(projectArg) != "all" {
            let n = try findNote("project", projectArg)
            note = n
            if !n.overview { scoped = rows.filter { $0.projects.contains(n.path) } }
        }
        let q = P2Query.parse(arg("query"))
        let qc = QCtx(self)
        var lo = "", hi = ""
        func span(_ ds: String...) {
            for d in ds where Ops.isoDate(GS(d)) {
                if lo.isEmpty || P2Rank.less(d, lo) { lo = d }
                if hi.isEmpty || P2Rank.less(hi, d) { hi = d }
            }
        }
        func opt(_ s: String) -> JV { s.isEmpty ? .null : .str(s) }
        var issues: [(JV, String, String)] = []
        var relUse = Set<String>(), cycUse = Set<String>()
        for r in scoped {
            if let c = r.cycle, !c.path.isEmpty { cycUse.insert(c.path) }
            if let c = r.rel, !c.path.isEmpty { relUse.insert(c.path) }
            if (r.start.isEmpty && r.due.isEmpty) || !qc.matches(r, q) { continue }
            let parent = r.parent.flatMap { $0.path.isEmpty ? nil : $0.path } ?? ""
            let v = JV.obj(pairs: [("path", .str(r.path)), ("key", .str(r.key)), ("title", .str(r.title)), ("type", .str(r.typ)),
                                   ("status", .str(r.status)), ("category", .str(r.category)), ("start", opt(r.start)),
                                   ("due", opt(r.due)), ("parent", opt(parent))])
            issues.append((v, r.start, r.path))
            span(r.start, r.due)
        }
        let partial = note.map { !$0.overview } ?? false
        var releases: [(JV, String, String)] = []
        for rn in self.releases {
            if partial, !relUse.contains(rn.path) { continue }
            let st = p2Fold(rn.status) == "released" ? "released" : "open"
            var tot = 0, dn = 0
            for r in scoped where r.rel?.path == rn.path {
                tot += 1
                if r.category == P2Category.done { dn += 1 }
            }
            let pct = tot <= 0 ? 0 : Int((Double(dn) * 100 / Double(tot)).rounded(.down))
            releases.append((.obj(pairs: [("path", .str(rn.path)), ("title", .str(rn.title)), ("due", .str(rn.due)), ("status", .str(st)),
                                          ("issues", .int(tot)), ("done", .int(dn)), ("percent", .int(pct))]), rn.due, rn.path))
            span(rn.due)
        }
        var cycles: [(JV, String, String)] = []
        for cn in self.cycles {
            if partial, !cycUse.contains(cn.path) { continue }
            var st = p2Fold(cn.status)
            if st != "active", st != "closed" { st = "planned" }
            cycles.append((.obj(pairs: [("path", .str(cn.path)), ("title", .str(cn.title)), ("start", .str(cn.start)),
                                        ("end", .str(cn.end)), ("status", .str(st))]), cn.start, cn.path))
            span(cn.start, cn.end)
        }
        // by date (undated last), then path, byte order (Go's sort)
        func byDate(_ xs: [(JV, String, String)]) -> [JV] {
            xs.enumerated().sorted { l, r in
                let (a, b) = (l.element.1, r.element.1)
                if a.isEmpty != b.isEmpty { return !a.isEmpty }
                if a != b { return P2Rank.less(a, b) }
                if l.element.2 != r.element.2 { return P2Rank.less(l.element.2, r.element.2) }
                return l.offset < r.offset
            }.map(\.element.0)
        }
        if let n = note, !n.overview { span(Ops.metaString(n.meta, "start").str, Ops.metaString(n.meta, "target").str) }
        let res = JV.obj(pairs: [("today", .str(today)), ("releases", .arr(byDate(releases))), ("cycles", .arr(byDate(cycles))),
                                 ("issues", .arr(byDate(issues)))])
        if !lo.isEmpty { res.set("span", .obj(pairs: [("start", .str(lo)), ("end", .str(hi))])) }
        if let n = note { res.set("project", .str(n.path)) }
        var plan = P2Plan()
        plan.result = res
        return plan
    }
}
