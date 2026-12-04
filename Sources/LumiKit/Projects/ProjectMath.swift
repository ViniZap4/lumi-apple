import Foundation

// Pure math of the project views (SPEC-PROJECTS §4), ports of the web's
// `lib/projects/{plan,charts,roadmap-scale,issues-table,forms}.ts`:
// cards joined with their issues, estimates, plan-mode args, burndown /
// burn-up / velocity, capacity, the roadmap scale and drags, the Issues
// table (sort, filter, group, inline values) and the create forms.

// MARK: - Dates

public enum PMDate {
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Days since 1970-01-01 of an ISO date; nil when invalid.
    public static func day(_ iso: String?) -> Int? {
        guard let iso, iso.count == 10 else { return nil }
        let p = iso.split(separator: "-")
        guard p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]), p[0].count == 4, p[1].count == 2, p[2].count == 2,
              (1...12).contains(m), (1...31).contains(d),
              let date = utc.date(from: DateComponents(year: y, month: m, day: d)),
              utc.component(.month, from: date) == m else { return nil }
        return Int((date.timeIntervalSince1970 / 86_400).rounded())
    }

    public static func iso(_ day: Int) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(day) * 86_400))
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    public static func add(_ iso: String, _ n: Int) -> String { day(iso).map { Self.iso($0 + n) } ?? iso }

    public static func between(_ a: String, _ b: String) -> Int? {
        guard let x = day(a), let y = day(b) else { return nil }
        return y - x
    }

    /// 0 = Sunday … 6 = Saturday.
    public static func weekday(_ day: Int) -> Int { ((day + 4) % 7 + 7) % 7 }

    public static func components(_ day: Int) -> (year: Int, month: Int, day: Int) {
        let c = utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(day) * 86_400))
        return (c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    static func dayOf(year: Int, month: Int, day: Int) -> Int {
        let d = utc.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
        return Int((d.timeIntervalSince1970 / 86_400).rounded())
    }

    /// Short month names in the UI language (`dez` / `Dec`).
    public static var monthsShort: [String] {
        L10n.current == .en
            ? ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            : ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"]
    }

    /// `03/12` (English: `12/03`).
    public static func ddmm(_ iso: String?) -> String {
        guard let iso, iso.count >= 10 else { return iso ?? "" }
        let a = Array(iso)
        let dd = String(a[8...9]), mm = String(a[5...6])
        return L10n.current == .en ? mm + "/" + dd : dd + "/" + mm
    }

    /// `3 dez` (English: `Dec 3`).
    public static func short(_ iso: String?) -> String {
        guard let d = day(iso) else { return "" }
        let c = components(d)
        return dayMonth(c.day, c.month)
    }

    /// `3 dez` / `Dec 3`.
    public static func dayMonth(_ day: Int, _ month: Int) -> String {
        L10n.current == .en ? "\(monthsShort[month - 1]) \(day)" : "\(day) \(monthsShort[month - 1])"
    }

    /// Today in the local zone.
    public static func today(_ now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }
}

// MARK: - Formatting

public enum PMFormat {
    /// An estimate without a trailing `.0` (`2,5`).
    public static func est(_ n: Double?) -> String {
        guard let n, !n.isNaN else { return "–" }
        if n == n.rounded() { return String(Int(n)) }
        let s = String(format: "%.1f", n)
        return L10n.current == .en ? s : s.replacingOccurrences(of: ".", with: ",")
    }

    public static func round2(_ n: Double) -> Double { (n * 100).rounded() / 100 }

    /// Label of a sprint health state.
    public static func health(_ s: String?) -> String {
        switch s {
        case "on_track": return L("projects.health.on_track")
        case "at_risk": return L("projects.health.at_risk")
        case "behind": return L("projects.health.behind")
        default: return ""
        }
    }

    /// Label of a computed milestone / epic state.
    public static func state(_ s: String?) -> String {
        switch s {
        case "concluído": return L("projects.state.done")
        case "atrasado": return L("projects.state.late")
        case "aberto": return L("projects.state.open")
        default: return s ?? ""
        }
    }

    /// "1 cartão" / "3 cartões".
    public static func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

    /// A count through a plural catalog key (`projects.count.cards`).
    public static func count(_ key: String, _ n: Int) -> String { L(key, n) }

    /// Cadence (`2w` → `2 semanas` / `2 weeks`).
    public static func cadence(_ c: String?) -> String {
        guard let c, c.hasSuffix("w"), let n = Int(c.dropLast()) else { return c ?? "" }
        return L("projects.cadence.weeks", n)
    }
}

// MARK: - Cards and plan mode

/// One card ready for a view (board.read joined with issue.list).
public struct PlanCard: Equatable, Sendable, Identifiable {
    public var key: String
    public var lane: String
    public var title: String
    public var est: Double
    public var estKnown: Bool
    public var done: Bool
    public var issue: PMIssue?
    public var created: String?
    public var doneAt: String?
    public var card: PMBoardCard

    public var id: String { key }
    public var addr: JV { card.addr }
}

public enum PlanCards {
    static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: []) }
    static let mdLink = regex(#"\[[^\]]*\]\((<[^>]*>|[^)\s]+)\)"#)
    static let wiki = regex(#"\[\[([^\]|#^]+)(?:[#^][^\]|]*)?(?:\|[^\]]*)?\]\]"#)

    static func dirOf(_ p: String) -> String {
        guard let i = p.lastIndex(of: "/") else { return "" }
        return String(p[..<i])
    }

    static func normPath(_ p: String) -> String {
        var out: [Substring] = []
        for seg in p.split(separator: "/", omittingEmptySubsequences: false) {
            if seg.isEmpty || seg == "." { continue }
            if seg == ".." { _ = out.popLast() } else { out.append(seg) }
        }
        return out.joined(separator: "/")
    }

    static func stripMD(_ p: String) -> String { p.lowercased().hasSuffix(".md") ? String(p.dropLast(3)) : p }
    static func stem(_ p: String) -> String { stripMD(p.split(separator: "/").last.map(String.init) ?? p) }

    /// The issue a card's first line links to (markdown link relative to
    /// the board, or a wikilink by path / stem).
    public static func issueOf(card text: String, board: String, issues: [PMIssue]) -> PMIssue? {
        let first = String(text.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
        let ns = first as NSString
        var links: [(md: Bool, target: String, at: Int)] = []
        for m in mdLink.matches(in: first, range: NSRange(location: 0, length: ns.length)) {
            var t = ns.substring(with: m.range(at: 1))
            if t.hasPrefix("<") { t = String(t.dropFirst().dropLast()) }
            if t.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil { continue }
            t = t.removingPercentEncoding ?? t
            links.append((true, String(t.split(separator: "#", omittingEmptySubsequences: false).first ?? ""), m.range.location))
        }
        for m in wiki.matches(in: first, range: NSRange(location: 0, length: ns.length)) {
            links.append((false, ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces), m.range.location))
        }
        links.sort { $0.at < $1.at }
        for l in links {
            if l.md {
                let p = normPath(dirOf(board) + "/" + l.target)
                if let hit = issues.first(where: { $0.path == p }) { return hit }
            } else {
                let t = stripMD(l.target)
                if let hit = issues.first(where: { stripMD($0.path) == t }) ?? issues.first(where: { stem($0.path) == t })
                    ?? issues.first(where: { stem($0.path).lowercased() == t.lowercased() }) { return hit }
            }
        }
        return nil
    }

    static let titleRules: [(NSRegularExpression, String)] = [
        (regex(#"\[([^\]]*)\]\((?:<[^>]*>|[^)\s]+)\)"#), "$1"),
        (regex(#"\[\[([^\]|]+)\|([^\]]+)\]\]"#), "$2"),
        (regex(#"\[\[([^\]#^]+)(?:[#^][^\]]*)?\]\]"#), "$1"),
        (try! NSRegularExpression(pattern: #"\[[a-z]+::[^\]]*\]"#, options: [.caseInsensitive]), ""),
        (regex(#"(?:✅|➕|❌|📅|⏳|🛫)\s*\d{4}-\d{2}-\d{2}"#), ""),
        (regex(#"@\{\d{4}-\d{2}-\d{2}\}"#), ""),
        (regex(#"\s\^[A-Za-z0-9-]+\s*$"#), ""),
        (regex(#"\s+"#), " "),
    ]

    /// Card text for display: first line, links reduced to labels,
    /// tokens and block ids dropped.
    public static func title(_ text: String) -> String {
        var s = String(text.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
        for (re, tpl) in titleRules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: tpl)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// board.read → view cards with issues and estimates.
    public static func make(_ board: PMBoard, path: String, issues: [PMIssue]) -> [PlanCard] {
        var out: [PlanCard] = []
        for lane in board.lanes {
            for (i, c) in lane.cards.enumerated() {
                let issue = issueOf(card: c.text, board: path, issues: issues)
                let est = issue?.est ?? c.est ?? 1
                let done = lane.complete || c.checked || c.statusType == "DONE" || c.statusType == "CANCELLED"
                let h = c.addr["h"]?.strOr("").str ?? c.addr["id"]?.strOr("").str ?? ""
                out.append(PlanCard(key: "\(lane.title)#\(i)#\(h)", lane: lane.title, title: issue?.label ?? title(c.text), est: est,
                                    estKnown: c.est != nil || issue != nil, done: done, issue: issue, created: c.created,
                                    doneAt: c.doneAt, card: c))
            }
        }
        return out
    }

    public static func sum(_ cards: [PlanCard]) -> Double { PMFormat.round2(cards.reduce(0) { $0 + $1.est }) }

    /// The `sprint.plan` args for the selected cards, in board order.
    public static func sprintPlanArgs(_ cards: [PlanCard], selected: Set<String>, sprint: String, backlog: String) -> JV {
        let addrs = cards.filter { selected.contains($0.key) }.map { $0.addr.clone() }
        return .obj(["sprint": .str(sprint), "backlog": .str(backlog), "cards": .arr(addrs)])
    }

    /// Sprints a backlog can plan into: the current one, then open ones
    /// that start later (by start), never closed ones.
    public static func plannable(_ sprints: [SprintRow], current: String?, today: String) -> [SprintRow] {
        let open = sprints.filter { !$0.isClosed }
        let cur = open.filter { $0.path == current || $0.current }
        let later = open.filter { s in !cur.contains(s) && (s.start == nil || s.start! >= today) }
            .sorted { ($0.start ?? "9999") < ($1.start ?? "9999") }
        let rest = open.filter { !cur.contains($0) && !later.contains($0) }
        return cur + later + rest
    }
}

// MARK: - Charts

public enum PMCharts {
    /// The ideal line: from the first day's scope down to 0.
    public static func ideal(_ points: [SprintStatusRead.BurnPoint]) -> [Double] {
        guard let top = points.first?.remaining else { return [] }
        let n = points.count
        if n == 1 { return [top] }
        return points.indices.map { PMFormat.round2(top * (1 - Double($0) / Double(n - 1))) }
    }

    /// The burndown up to today (no future actuals).
    public static func actual(_ points: [SprintStatusRead.BurnPoint], today: String) -> [SprintStatusRead.BurnPoint] {
        points.filter { $0.date <= today }
    }

    public struct BurnUp: Equatable, Sendable {
        public var date: String
        public var scope: Double
        public var done: Double
    }

    /// Burn-up from the burndown plus each card's ➕: scope(d) = Σ est of
    /// cards added by d; done(d) = scope(d) − remaining(d).
    public static func burnUp(_ points: [SprintStatusRead.BurnPoint], cards: [(est: Double, created: String?)]) -> [BurnUp] {
        points.map { p in
            var scope = 0.0
            for c in cards where c.created == nil || c.created! <= p.date { scope += c.est }
            return BurnUp(date: p.date, scope: PMFormat.round2(scope), done: PMFormat.round2(max(0, scope - p.remaining)))
        }
    }

    public static func average(_ xs: [Double]) -> Double {
        xs.isEmpty ? 0 : PMFormat.round2(xs.reduce(0, +) / Double(xs.count))
    }

    public enum Capacity: String, Sendable { case none, ok, near, over }

    /// `used` against `capacity` (≥ 90 % near, > 100 % over).
    public static func capacity(used: Double, of capacity: Double?) -> (state: Capacity, ratio: Double) {
        guard let capacity, capacity > 0 else { return (.none, 0) }
        let r = used / capacity
        return (r > 1 ? .over : r >= 0.9 ? .near : .ok, r)
    }

    /// Clean axis ticks from 0 to ≥ max (about `count`).
    public static func ticks(_ max: Double, count: Double = 4) -> [Double] {
        guard max > 0 else { return [0, 1] }
        let raw = max / count
        let mag = pow(10, floor(log10(raw)))
        let step = [1, 2, 2.5, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? 10 * mag
        let top = ceil(max / step) * step
        var out: [Double] = []
        var v = 0.0
        while v <= top + step / 2 {
            out.append(PMFormat.round2(v))
            v += step
        }
        return out
    }
}

// MARK: - Roadmap

public enum RoadmapZoom: String, CaseIterable, Sendable {
    case weeks, months

    public var pxPerDay: Double { self == .weeks ? 28 : 7 }
    public var label: String { self == .weeks ? L("projects.zoom.weeks") : L("projects.zoom.months") }
}

public struct RoadmapScale: Equatable, Sendable {
    public var zoom: RoadmapZoom
    public var from: Int
    public var to: Int

    public var pxPerDay: Double { zoom.pxPerDay }
    public var width: Double { Double(to - from + 1) * pxPerDay }
    public func x(_ day: Int) -> Double { Double(day - from) * pxPerDay }
    public func day(at x: Double) -> Int { from + Int(floor(x / pxPerDay)) }

    /// A scale over [from, to] padded to whole weeks / months plus a margin.
    public static func make(from fromISO: String?, to toISO: String?, today: String, zoom: RoadmapZoom) -> RoadmapScale {
        let t = PMDate.day(today) ?? 0
        var a = min(PMDate.day(fromISO) ?? t - 14, t)
        var b = max(PMDate.day(toISO) ?? t + 28, t)
        if zoom == .weeks {
            a -= 7
            a -= ((a + 3) % 7 + 7) % 7 // the Monday before
            b += 14
        } else {
            let s = PMDate.components(a)
            a = PMDate.dayOf(year: s.year, month: s.month - 1, day: 1)
            let e = PMDate.components(b)
            b = PMDate.dayOf(year: e.year, month: e.month + 2, day: 1) - 1
        }
        return RoadmapScale(zoom: zoom, from: a, to: b)
    }

    public struct Tick: Equatable, Sendable {
        public var day: Int
        public var x: Double
        public var label: String
        public var major: Bool
    }

    /// Every Monday (weeks) or every 1st (months).
    public var ticks: [Tick] {
        var out: [Tick] = []
        guard to >= from else { return out }
        for d in from...to {
            let c = PMDate.components(d)
            if zoom == .weeks, PMDate.weekday(d) == 1 {
                out.append(Tick(day: d, x: x(d), label: PMDate.dayMonth(c.day, c.month), major: c.day <= 7))
            } else if zoom == .months, c.day == 1 {
                out.append(Tick(day: d, x: x(d), label: c.month == 1 ? "\(PMDate.monthsShort[0]) \(c.year)" : PMDate.monthsShort[c.month - 1], major: true))
            }
        }
        return out
    }
}

public struct RoadItem: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case milestone, epic }
    public var kind: Kind
    public var path: String
    public var title: String
    /// Bars: first / last day (inclusive); diamonds: start = end = due.
    public var start: Int?
    public var end: Int?
    public var state: String
    public var percent: Int
    public var color: String?
    /// Which dates the source has (an epic may have only one of them).
    public var hasStart: Bool
    public var hasEnd: Bool

    public var id: String { path }
}

public struct RoadBand: Equatable, Sendable, Identifiable {
    public var path: String
    public var name: String
    public var start: Int
    public var end: Int
    public var current: Bool
    public var closed: Bool
    public var goal: String?
    public var id: String { path }
}

public enum RoadmapModel {
    public static func bands(_ r: Roadmap) -> [RoadBand] {
        r.sprints.compactMap { s in
            guard let a = PMDate.day(s.start), let b = PMDate.day(s.end) else { return nil }
            return RoadBand(path: s.path, name: s.name, start: a, end: b, current: s.current, closed: s.isClosed, goal: s.goal)
        }
    }

    /// Milestones first (by due), then epics (by start), as the read sorts them.
    public static func items(_ r: Roadmap) -> [RoadItem] {
        var out: [RoadItem] = r.milestones.map { m in
            let d = PMDate.day(m.due)
            return RoadItem(kind: .milestone, path: m.path, title: m.title, start: d, end: d, state: m.state,
                            percent: m.progress.percent, color: nil, hasStart: d != nil, hasEnd: d != nil)
        }
        for e in r.epics {
            var a = PMDate.day(e.start), b = PMDate.day(e.target)
            if a == nil, b != nil { a = b }
            if b == nil, a != nil { b = a }
            out.append(RoadItem(kind: .epic, path: e.path, title: e.title, start: a, end: b, state: e.state,
                                percent: e.progress.percent, color: e.color, hasStart: e.start != nil, hasEnd: e.target != nil))
        }
        return out
    }

    public enum DragMode: Sendable { case move, start, end }

    /// The frontmatter a drag (or h/l) of `days` writes: a milestone's
    /// `due`; an epic's `start` and `target` (move) or one edge (never
    /// crossing the other). Empty when nothing changes.
    public static func change(_ it: RoadItem, _ mode: DragMode, days: Int) -> [String: String] {
        guard days != 0, let s = it.start, let e = it.end else { return [:] }
        if it.kind == .milestone { return ["due": PMDate.iso(s + days)] }
        switch mode {
        case .move:
            var out: [String: String] = [:]
            if it.hasStart || !it.hasEnd { out["start"] = PMDate.iso(s + days) }
            if it.hasEnd || !it.hasStart { out["target"] = PMDate.iso(e + days) }
            return out
        case .start:
            let n = min(s + days, e)
            return n == s ? [:] : ["start": PMDate.iso(n)]
        case .end:
            let n = max(e + days, s)
            return n == e ? [:] : ["target": PMDate.iso(n)]
        }
    }

    /// The item after a change (optimistic).
    public static func applying(_ ch: [String: String], to it: RoadItem) -> RoadItem {
        var o = it
        if it.kind == .milestone {
            let d = ch["due"].flatMap(PMDate.day) ?? it.start
            o.start = d
            o.end = d
            return o
        }
        if let s = ch["start"].flatMap(PMDate.day) { o.start = s; o.hasStart = true }
        if let t = ch["target"].flatMap(PMDate.day) { o.end = t; o.hasEnd = true }
        return o
    }
}

// MARK: - Issues table

public enum IssueColumn: String, CaseIterable, Sendable, Identifiable {
    case key, title, status, assignee, est, sprint, epic, milestone, due

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .key: return L("projects.column.key")
        case .title: return L("projects.field.title")
        case .status: return L("projects.field.status")
        case .assignee: return L("projects.field.assignee")
        case .est: return L("projects.column.est")
        case .sprint: return L("projects.field.sprint")
        case .epic: return L("projects.field.epic")
        case .milestone: return L("projects.field.milestone")
        case .due: return L("projects.field.due")
        }
    }

    /// The `issue.set` field an inline edit writes (nil: not editable).
    public var field: String? { self == .key ? nil : rawValue }
}

public enum IssueGroupBy: String, CaseIterable, Sendable, Identifiable {
    case none, status, sprint, epic, milestone, assignee
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .none: return L("projects.group.none")
        case .status: return L("projects.field.status")
        case .sprint: return L("projects.field.sprint")
        case .epic: return L("projects.field.epic")
        case .milestone: return L("projects.field.milestone")
        case .assignee: return L("projects.field.assignee")
        }
    }
}

public extension IssueGroupBy {
    /// The grouping a column offers (`gr` on it); none for the others.
    static func of(_ c: IssueColumn) -> IssueGroupBy {
        switch c {
        case .status: return .status
        case .sprint: return .sprint
        case .epic: return .epic
        case .milestone: return .milestone
        case .assignee: return .assignee
        default: return .none
        }
    }
}

public struct IssueQuery: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable { case open, closed, all }
    public var state: State = .open
    public var assignee: String?
    public var epic: String?
    public var milestone: String?
    public var label: String?
    public var text = ""

    public init(state: State = .open) { self.state = state }
}

public struct IssueGroup: Equatable, Sendable, Identifiable {
    public var key: String
    public var label: String
    public var issues: [PMIssue]
    public var est: Double
    public var done: Int
    public var id: String { key }
}

public enum IssuesTable {
    static func keyNum(_ k: String?) -> Int {
        guard let k, let r = k.range(of: #"-(\d+)$"#, options: .regularExpression) else { return Int.max }
        return Int(k[r].dropFirst()) ?? Int.max
    }

    public static func cell(_ i: PMIssue, _ c: IssueColumn) -> String {
        switch c {
        case .key: return i.key ?? ""
        case .title: return i.title
        case .status: return i.status ?? i.lane ?? ""
        case .assignee: return i.assignee.map { "@" + $0 } ?? ""
        case .est: return PMFormat.est(i.est)
        case .sprint: return i.sprint.map { ProjectPaths.name($0) } ?? (i.board != nil ? L("projects.backlog") : "")
        case .epic: return ProjectPaths.name(i.epic)
        case .milestone: return ProjectPaths.name(i.milestone)
        case .due: return i.due ?? ""
        }
    }

    static func ptCompare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: Locale(identifier: "pt_BR"))
    }

    /// Stable sort by a column (empty cells last whatever the direction),
    /// ties by key.
    public static func sort(_ list: [PMIssue], by col: IssueColumn, ascending: Bool) -> [PMIssue] {
        let dir = ascending ? 1 : -1
        return list.enumerated().sorted { p, q in
            let x = cell(p.element, col), y = cell(q.element, col)
            if col != .est, col != .key, x.isEmpty != y.isEmpty { return !x.isEmpty }
            var c = 0
            switch col {
            case .key:
                c = keyNum(p.element.key) < keyNum(q.element.key) ? -1 : keyNum(p.element.key) > keyNum(q.element.key) ? 1 : 0
            case .est:
                c = p.element.est < q.element.est ? -1 : p.element.est > q.element.est ? 1 : 0
            default:
                let r = ptCompare(x, y)
                c = r == .orderedAscending ? -1 : r == .orderedDescending ? 1 : 0
            }
            if c != 0 { return c * dir < 0 }
            let ka = keyNum(p.element.key), kb = keyNum(q.element.key)
            if ka != kb { return ka < kb }
            return p.offset < q.offset
        }.map(\.element)
    }

    public static func filter(_ list: [PMIssue], _ q: IssueQuery) -> [PMIssue] {
        let t = q.text.trimmingCharacters(in: .whitespaces).lowercased()
        return list.filter { i in
            if q.state == .open && i.done { return false }
            if q.state == .closed && !i.done { return false }
            if let a = q.assignee, i.assignee != a { return false }
            if let e = q.epic, i.epic != e { return false }
            if let m = q.milestone, i.milestone != m { return false }
            if let l = q.label, !i.labels.contains(l) { return false }
            if !t.isEmpty {
                let hay = "\(i.key ?? "") \(i.title) \(i.status ?? "") \(i.assignee ?? "") \(i.labels.joined(separator: " "))".lowercased()
                if !hay.contains(t) { return false }
            }
            return true
        }
    }

    static let backlogKey = "\u{0}backlog"

    static func groupKey(_ i: PMIssue, _ by: IssueGroupBy) -> String {
        switch by {
        case .none: return ""
        case .status: return i.status ?? i.lane ?? ""
        case .sprint: return i.sprint ?? (i.board != nil ? backlogKey : "")
        case .epic: return i.epic ?? ""
        case .milestone: return i.milestone ?? ""
        case .assignee: return i.assignee ?? ""
        }
    }

    static func groupLabel(_ k: String, _ by: IssueGroupBy) -> String {
        if k.isEmpty {
            switch by {
            case .assignee: return L("projects.group.no_assignee")
            case .epic: return L("projects.group.no_epic")
            case .milestone: return L("projects.group.no_milestone")
            case .sprint: return L("projects.group.no_board")
            default: return L("projects.group.no_status")
            }
        }
        if k == backlogKey { return L("projects.backlog") }
        if by == .assignee { return "@" + k }
        if by == .status { return k }
        return ProjectPaths.name(k)
    }

    /// Groups in first-seen order of the (sorted) list; the empty group last.
    public static func group(_ list: [PMIssue], by: IssueGroupBy) -> [IssueGroup] {
        func sum(_ l: [PMIssue]) -> Double { PMFormat.round2(l.reduce(0) { $0 + $1.est }) }
        if by == .none { return [IssueGroup(key: "", label: "", issues: list, est: sum(list), done: list.filter(\.done).count)] }
        var order: [String] = []
        var m: [String: [PMIssue]] = [:]
        for i in list {
            let k = groupKey(i, by)
            if m[k] == nil { order.append(k) }
            m[k, default: []].append(i)
        }
        let keys = order.filter { !$0.isEmpty } + order.filter(\.isEmpty)
        return keys.map { k in
            let xs = m[k]!
            return IssueGroup(key: k, label: groupLabel(k, by), issues: xs, est: sum(xs), done: xs.filter(\.done).count)
        }
    }

    /// Distinct values for the filters.
    public static func facets(_ list: [PMIssue]) -> (assignees: [String], labels: [String], statuses: [String]) {
        var a = Set<String>(), l = Set<String>(), s = Set<String>()
        for i in list {
            if let x = i.assignee { a.insert(x) }
            for x in i.labels { l.insert(x) }
            if let x = i.status { s.insert(x) }
            if let x = i.lane { s.insert(x) }
        }
        func srt(_ x: Set<String>) -> [String] { x.sorted { ptCompare($0, $1) == .orderedAscending } }
        return (srt(a), srt(l), srt(s))
    }

    public static let commonStatuses = ["A fazer", "Fazendo", "Revisão", "Feito"]

    public enum EditValue: Equatable, Sendable {
        case value(JV)
        case error(String)

        public static func == (a: EditValue, b: EditValue) -> Bool {
            switch (a, b) {
            case let (.value(x), .value(y)): return x.jsonEqual(y)
            case let (.error(x), .error(y)): return x == y
            default: return false
            }
        }
    }

    /// The `issue.set` value of an edited cell, or a pt-BR error.
    /// Empty = null (unset); est a non-negative number; dates
    /// YYYY-MM-DD; labels a comma list; assignee without `@`.
    public static func editValue(_ field: String, _ raw: String?) -> EditValue {
        guard let raw else { return .value(.null) }
        let v = raw.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return .value(field == "title" ? .str("") : .null) }
        switch field {
        case "est":
            guard let n = Double(v.replacingOccurrences(of: ",", with: ".")), n >= 0, n.isFinite else {
                return .error(L("projects.error.est_number"))
            }
            return .value(.num(n))
        case "due", "start", "target":
            guard PMDate.day(v) != nil else { return .error(L("projects.error.date_format")) }
            return .value(.str(v))
        case "labels", "tags":
            let xs = v.split(separator: ",").map { s -> GS in
                var t = s.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("#") { t.removeFirst() }
                return GS(t)
            }.filter { !$0.isEmpty }
            return .value(.strs(xs))
        case "assignee":
            return .value(.str(v.hasPrefix("@") ? String(v.dropFirst()) : v))
        default:
            return .value(.str(v))
        }
    }

    /// Optimistic local copy of an issue after an edit.
    public static func patch(_ i: PMIssue, field: String, value: JV) -> PMIssue {
        var n = i
        let s: String? = value.isStr && !value.s.isEmpty ? value.s.str : nil
        switch field {
        case "title": n.title = s ?? n.title
        case "status":
            n.status = s
            if let s { n.lane = s }
        case "assignee": n.assignee = s
        case "est": n.est = value.isNum ? value.n : 1
        case "due": n.due = s
        case "start": n.start = s
        case "target": n.target = s
        case "priority": n.priority = s
        case "labels": n.labels = value.isArr ? value.arr.map(\.s.str) : []
        case "epic": n.epic = s
        case "milestone": n.milestone = s
        case "sprint": n.sprint = s
        default: break
        }
        return n
    }
}

// MARK: - Create forms

public enum ProjectCreateKind: String, CaseIterable, Sendable, Identifiable {
    case project, sprint, milestone, epic, issue
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .project: return L("projects.new.project")
        case .sprint: return L("projects.new.sprint")
        case .milestone: return L("projects.new.milestone")
        case .epic: return L("projects.new.epic")
        case .issue: return L("projects.new.issue")
        }
    }

    /// The op it runs.
    public var op: String {
        switch self {
        case .project: return "project.create"
        case .sprint: return "sprint.create"
        case .milestone: return "milestone.create"
        case .epic: return "epic.create"
        case .issue: return "issue.create"
        }
    }
}

/// The fields of every create dialog (strings as typed).
public struct ProjectCreateForm: Equatable, Sendable {
    public var path = ""
    public var key = ""
    public var name = ""
    public var owner = ""
    public var cadence = "2w"
    public var start = ""
    public var end = ""
    public var goal = ""
    public var capacity = ""
    public var due = ""
    public var description = ""
    public var milestone = ""
    public var color = ""
    public var target = ""
    public var title = ""
    public var est = ""
    public var assignee = ""
    public var priority = ""
    public var labels = ""
    public var epic = ""
    public var sprint = ""

    public init() {}
}

public enum ProjectForms {
    public static let cadences = ["1w", "2w", "3w", "4w"]
    public static let priorities = ["p1", "p2", "p3", "p4"]

    static func t(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func num(_ s: String) -> Double?? {
        let v = t(s).replacingOccurrences(of: ",", with: ".")
        if v.isEmpty { return .some(nil) }
        guard let n = Double(v), n.isFinite, n >= 0 else { return nil }
        return .some(n)
    }

    static func isoOK(_ s: String) -> Bool { t(s).isEmpty || PMDate.day(t(s)) != nil }

    /// "Lumi App" → "LA", "Site" → "SITE".
    public static func suggestKey(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "pt_BR")).uppercased()
        let words = folded.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        guard let w0 = words.first else { return "" }
        var k = words.count == 1 ? String(w0.prefix(4)) : String(words.map { String($0.prefix(1)) }.joined().prefix(6))
        if let f = k.first, !f.isLetter { k = "P" + k }
        if k.count < 2 { k = String((k + w0.dropFirst().prefix(2)).prefix(3)) }
        return String(k.prefix(10))
    }

    /// The default folder of a new project (`Projetos/<nome>`).
    public static func suggestPath(_ name: String) -> String {
        let n = t(name)
        guard !n.isEmpty else { return "" }
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|[]#^")
        let clean = n.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
        return "Projetos/" + clean
    }

    /// Field → localized error; empty = valid.
    public static func validate(_ kind: ProjectCreateKind, _ f: ProjectCreateForm) -> [String: String] {
        var e: [String: String] = [:]
        func date(_ k: String, _ v: String) { if !isoOK(v) { e[k] = L("projects.form.date") } }
        switch kind {
        case .project:
            if t(f.name).isEmpty { e["name"] = L("projects.form.project_name") }
            if t(f.key).range(of: #"^[A-Z][A-Z0-9]{1,9}$"#, options: .regularExpression) == nil {
                e["key"] = L("projects.form.key")
            }
            let p = t(f.path)
            if p.isEmpty { e["path"] = L("projects.form.path_missing") }
            else if p.hasPrefix("/") || p.contains("\\") || p.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
                e["path"] = L("projects.form.path_invalid")
            }
            if !cadences.contains(f.cadence) { e["cadence"] = L("projects.form.cadence") }
        case .sprint:
            date("start", f.start)
            date("end", f.end)
            if e["start"] == nil, e["end"] == nil, !t(f.start).isEmpty, !t(f.end).isEmpty, t(f.end) < t(f.start) {
                e["end"] = L("projects.form.end_after_start")
            }
            if num(f.capacity) == nil { e["capacity"] = L("projects.form.capacity") }
        case .milestone:
            if t(f.name).isEmpty { e["name"] = L("projects.form.milestone_name") }
            date("due", f.due)
        case .epic:
            if t(f.name).isEmpty { e["name"] = L("projects.form.epic_name") }
            date("start", f.start)
            date("target", f.target)
            if e["start"] == nil, e["target"] == nil, !t(f.start).isEmpty, !t(f.target).isEmpty, t(f.target) < t(f.start) {
                e["target"] = L("projects.form.target_after_start")
            }
            if !t(f.color).isEmpty,
               t(f.color).range(of: #"^(#[0-9a-fA-F]{6}|[1-6]|[a-z][a-z0-9-]{0,31})$"#, options: .regularExpression) == nil {
                e["color"] = L("projects.form.color")
            }
        case .issue:
            if t(f.title).isEmpty { e["title"] = L("projects.form.issue_title") }
            if num(f.est) == nil { e["est"] = L("projects.form.est") }
            date("due", f.due)
        }
        return e
    }

    /// The op args of a valid form (empty fields omitted).
    public static func args(_ kind: ProjectCreateKind, _ f: ProjectCreateForm, project: String) -> JV {
        let o = JV.emptyObj()
        func put(_ k: String, _ v: String) { if !t(v).isEmpty { o.set(GS(k), .str(t(v))) } }
        func putNum(_ k: String, _ v: String) { if case let .some(.some(n)) = num(v) { o.set(GS(k), .num(n)) } }
        func noAt(_ s: String) -> String { let x = t(s); return x.hasPrefix("@") ? String(x.dropFirst()) : x }
        switch kind {
        case .project:
            put("path", t(f.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            put("key", f.key)
            put("name", f.name)
            put("owner", noAt(f.owner))
            put("cadence", f.cadence)
        case .sprint:
            o.set("project", .str(project))
            put("start", f.start)
            put("end", f.end)
            put("name", f.name)
            put("goal", f.goal)
            putNum("capacity", f.capacity)
        case .milestone:
            o.set("project", .str(project))
            put("name", f.name)
            put("due", f.due)
            put("goal", f.goal)
            put("description", f.description)
        case .epic:
            o.set("project", .str(project))
            put("name", f.name)
            put("milestone", f.milestone)
            put("owner", noAt(f.owner))
            put("color", f.color)
            put("start", f.start)
            put("target", f.target)
            put("description", f.description)
        case .issue:
            o.set("project", .str(project))
            put("title", f.title)
            putNum("est", f.est)
            put("assignee", noAt(f.assignee))
            put("due", f.due)
            put("priority", f.priority)
            let labels = t(f.labels).split(separator: ",").map { s -> GS in
                var x = s.trimmingCharacters(in: .whitespaces)
                if x.hasPrefix("#") { x.removeFirst() }
                return GS(x)
            }.filter { !$0.isEmpty }
            if !labels.isEmpty { o.set("labels", .strs(labels)) }
            put("epic", f.epic)
            put("milestone", f.milestone)
            put("sprint", f.sprint)
        }
        return o
    }
}
