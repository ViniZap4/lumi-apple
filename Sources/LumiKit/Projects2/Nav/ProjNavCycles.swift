import Foundation

// Ciclo's pure parts (SPEC-NAVEGACAO-PROJETOS §6, wave N3): the cycles in
// ruler order, the default cycle, the ruler (labels, window, positions,
// ticks, merged buckets, steps), jumps by number or name, `:ciclo`, and
// the cycle picker's rows. A port of lumi-spec `go/projnav` (cycles.go,
// ruler.go, jump.go, picker.go), held to `vectors/projnav` ruler.json,
// jump.json and picker.json by ProjNavCycleVectorTests.

/// A cycle as the ruler and the picker read it: a `cycle.summary` row
/// (registry 1.13.0) decodes as is. `done` is the velocity, `planned` the
/// points planned into it (the project's, §6.1.1).
public struct PNCycle: Equatable, Sendable, Identifiable {
    public var path: String
    public var title = ""
    public var aliases: [String] = []
    public var start = ""
    public var end = ""
    public var status = ""
    public var goal = ""
    public var done = 0.0
    public var planned = 0.0
    public var capacity: Double?
    public var issues = 0
    public var doneIssues = 0
    public var carriedOut = 0

    public var id: String { path }

    public init(path: String, title: String = "", aliases: [String] = [], start: String = "", end: String = "", status: String = "",
                goal: String = "", done: Double = 0, planned: Double = 0) {
        self.path = path
        self.title = title
        self.aliases = aliases
        self.start = start
        self.end = end
        self.status = status
        self.goal = goal
        self.done = done
        self.planned = planned
    }

    /// A `cycle.summary` row (or a vector's cycle).
    public static func from(_ v: JV) -> PNCycle {
        func s(_ k: GS) -> String { v[k]?.isStr == true ? v[k]!.s.str : "" }
        func n(_ k: GS) -> Double { v[k]?.isNum == true ? v[k]!.n : 0 }
        var c = PNCycle(path: s("path"), title: s("title"), aliases: (v["aliases"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil },
                        start: s("start"), end: s("end"), status: s("status"), goal: s("goal"), done: n("done"), planned: n("planned"))
        if v["capacity"]?.isNum == true { c.capacity = n("capacity") }
        c.issues = Int(n("issues"))
        c.doneIssues = Int(n("done_issues"))
        c.carriedOut = Int(n("carried_out"))
        return c
    }

    /// The display name: the title, else the file stem.
    public var name: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? NoteStem.of(path) : t
    }

    /// active, closed, or planned (anything else).
    public var state: String {
        switch status.trimmingCharacters(in: .whitespaces).lowercased() {
        case "active": return "active"
        case "closed": return "closed"
        default: return "planned"
        }
    }

    /// A closed cycle that delivered under 80 % of its plan.
    public var under: Bool { state == "closed" && planned > 0 && done < 0.8 * planned }
}

/// How one cycle draws on the ruler (§6.1). Tones are theme tone names.
public struct PNTick: Equatable, Sendable {
    public var height: Double
    public var tone: String
    public var style: String
    public var under = false
}

/// One drawn mark outside the labelled window: ticks `from…to` merged.
public struct PNBucket: Equatable, Sendable {
    public var from: Int
    public var to: Int
    public var height: Double
    public var tone: String
    public var style: String
}

/// A refused jump: no cycle answers the number (the first and last names
/// for the notice; both "" with no cycles).
public struct PNNotFound: Equatable, Sendable {
    public var first = ""
    public var last = ""
}

/// One row of the cycle picker (§6.4): a cycle, a section label
/// (`planned` | `closed`) or a quarter group (`2026-Q4`, `none`).
public struct PNPickerRow: Equatable, Sendable {
    public var kind: String
    public var path = ""
    public var name = ""
    public var key = ""
    public var count = 0
    public var open = false
}

public enum ProjNavCycles {
    public static let floorHeight = 0.18
    public static let labelShare = 40.0
    public static let minPitchPx = 2.0
    public static let maxCount = 9999

    // MARK: order and defaults

    /// The ruler order: start ascending, undated last, then the name in
    /// natural order.
    public static func order(_ cs: [PNCycle]) -> [PNCycle] {
        cs.enumerated().sorted { x, y in
            let a = x.element, b = y.element
            if a.start.isEmpty != b.start.isEmpty { return b.start.isEmpty }
            if a.start != b.start { return GS(a.start) < GS(b.start) }
            if a.name != b.name { return P2Cycles.naturalLess(a.name, b.name) }
            return x.offset < y.offset
        }.map(\.element)
    }

    /// The active cycle (the last in order when several claim it), -1.
    public static func activeIndex(_ ordered: [PNCycle]) -> Int {
        ordered.lastIndex { $0.state == "active" } ?? -1
    }

    /// Ciclo's cycle with nothing viewed (and `g a`'s fallback): the
    /// active one, else the first dated planned, else the last closed,
    /// else the first undated planned. -1 with no cycles.
    public static func defaultIndex(_ ordered: [PNCycle]) -> Int {
        let a = activeIndex(ordered)
        if a >= 0 { return a }
        if let i = ordered.firstIndex(where: { $0.state == "planned" && !$0.start.isEmpty }) { return i }
        if let i = ordered.lastIndex(where: { $0.state == "closed" }) { return i }
        return ordered.firstIndex { $0.state == "planned" } ?? -1
    }

    // MARK: ticks

    public static func maxPoints(_ cs: [PNCycle]) -> Double { cs.reduce(0) { max($0, max($1.done, $1.planned)) } }

    public static func tick(_ c: PNCycle, max m: Double, active: Bool) -> PNTick {
        let pts = c.state == "planned" ? c.planned : c.done
        let h = m > 0 ? max(floorHeight, pts / m) : floorHeight
        var t = PNTick(height: (h * 1000).rounded() / 1000, tone: "muted", style: "solid", under: c.under)
        if active { t.tone = "primary" } else if t.under { t.tone = "warning" }
        if c.start.isEmpty { t.style = "dotted" } else if c.state == "planned" { t.style = "outline" }
        return t
    }

    public static func ticks(_ ordered: [PNCycle]) -> [PNTick] {
        let m = maxPoints(ordered), act = activeIndex(ordered)
        return ordered.enumerated().map { tick($0.element, max: m, active: $0.offset == act) }
    }

    // MARK: the ruler

    /// Labelled cycles for a ruler this wide: 5 from 520 pt, 3 from 360, else 1.
    public static func labels(width: Double) -> Int { width >= 520 ? 5 : width >= 360 ? 3 : 1 }

    /// The labelled range for n cycles, the viewed index and an odd label
    /// count, clamped at the ends. nil with no cycles.
    public static func window(n: Int, viewed: Int, labels: Int) -> (first: Int, last: Int, centre: Int)? {
        guard n > 0 else { return nil }
        let v = min(max(viewed, 0), n - 1)
        if labels >= n { return (0, n - 1, v) }
        let h = labels / 2
        let c = min(max(v, h), n - 1 - h)
        return (c - h, c + h, c)
    }

    /// The x centres (% of the track) for a fractional window centre c:
    /// continuous in c, so a glide is c moving on the spring. O(n).
    public static func positions(n: Int, labels: Int, centre c0: Double) -> [Double] {
        guard n > 0 else { return [] }
        if labels >= n { return (0..<n).map { (Double($0) + 0.5) * 100 / Double(n) } }
        let h = Double(labels / 2)
        let c = max(h, min(Double(n - 1) - h, c0))
        let lab = labelShare / Double(labels)
        let rest = (100 - labelShare) / Double(n - labels)
        let lo = c - Double(labels) / 2, hi = c + Double(labels) / 2
        var acc = 0.0
        var xs = [Double](repeating: 0, count: n)
        for k in 0..<n {
            let kk = Double(k)
            let inside = max(0, min(kk + 0.5, hi) - max(kk - 0.5, lo))
            let w = inside * lab + (1 - inside) * rest
            xs[k] = acc + w / 2
            acc += w
        }
        return xs
    }

    /// Adjacent ticks merged per mark so they stay at least minPitch apart.
    public static func groupSize(n: Int, labels: Int, track: Double, minPitch: Double) -> Int {
        guard n > labels, track > 0 else { return 1 }
        let pitch = track * (100 - labelShare) / 100 / Double(n - labels)
        if pitch >= minPitch { return 1 }
        return Int((minPitch / pitch - 1e-9).rounded(.up))
    }

    /// The ticks outside first…last grouped by m, counted outward from the
    /// window on each side, in index order.
    public static func buckets(_ ticks: [PNTick], first: Int, last: Int, m m0: Int) -> [PNBucket] {
        let m = max(1, m0)
        var left: [PNBucket] = [], right: [PNBucket] = []
        var to = first - 1
        while to >= 0 {
            left.insert(merge(ticks, max(0, to - m + 1), to), at: 0)
            to -= m
        }
        var from = last + 1
        while from < ticks.count {
            right.append(merge(ticks, from, min(ticks.count - 1, from + m - 1)))
            from += m
        }
        return left + right
    }

    static func merge(_ ticks: [PNTick], _ from: Int, _ to: Int) -> PNBucket {
        var b = PNBucket(from: from, to: to, height: 0, tone: "muted", style: ticks[from].style)
        for t in ticks[from...to] {
            b.height = max(b.height, t.height)
            if t.tone == "primary" { b.tone = "primary" } else if t.tone == "warning", b.tone != "primary" { b.tone = "warning" }
            if t.style != b.style { b.style = "solid" }
        }
        return b
    }

    /// `[c` / `]c` (±1), `[C` / `]C` (±6) times a count, clamped. A move
    /// that changes nothing refuses: edge "first" / "last" ("none": no cycles).
    public static func step(n: Int, viewed: Int, by: Int) -> (to: Int, edge: String) {
        guard n > 0 else { return (-1, "none") }
        let v = min(max(viewed, 0), n - 1)
        let to = min(max(v + by, 0), n - 1)
        if to == v, by != 0 { return (to, by < 0 ? "first" : "last") }
        return (to, "")
    }

    // MARK: jumps

    /// The number a display name carries: the ASCII digit run that ends it,
    /// when it starts the name or follows a letter or a space.
    public static func number(_ name0: String) -> Int? {
        let name = Array(name0.trimmingCharacters(in: .whitespaces).unicodeScalars)
        var i = name.count
        while i > 0, name[i - 1].isASCII, ("0"..."9").contains(Character(name[i - 1])) { i -= 1 }
        if i == name.count || name.count - i > 9 { return nil }
        if i > 0 {
            let p = name[i - 1]
            if !(p.properties.isAlphabetic || p.properties.isWhitespace) { return nil }
        }
        return Int(String(String.UnicodeScalarView(name[i...])))
    }

    /// The cycle a number reaches: the one whose name carries it (the last
    /// in order); only when no name carries a number, the n-th in order.
    public static func resolveNumber(_ ordered: [PNCycle], _ n: Int) -> (index: Int, notFound: PNNotFound?) {
        var numbered = false
        for i in ordered.indices.reversed() {
            if let k = number(ordered[i].name) {
                if k == n { return (i, nil) }
                numbered = true
            }
        }
        if !numbered, n >= 1, n <= ordered.count { return (n - 1, nil) }
        guard let f = ordered.first, let l = ordered.last else { return (-1, PNNotFound()) }
        return (-1, PNNotFound(first: f.name, last: l.name))
    }

    /// The cycle a name reaches: display name, stem or alias, folded (the
    /// last in order). nil: the command line opens the picker instead.
    public static func resolveName(_ ordered: [PNCycle], _ name: String) -> Int? {
        let want = p2Fold(name)
        for i in ordered.indices.reversed() {
            let c = ordered[i]
            if ([c.name, NoteStem.of(c.path)] + c.aliases).contains(where: { p2Fold($0) == want }) { return i }
        }
        return nil
    }

    /// The margin notice of a refused jump (the catalog's copy).
    public static func notice(_ n: Int, _ nf: PNNotFound) -> String {
        if nf.first.isEmpty { return L("projects2.cycle.none_in_book") }
        let range = nf.first == nf.last ? nf.first : nf.first + "–" + nf.last
        return L("projects2.cycle.no_number", n, range)
    }

    /// `:ciclo` / `:cycle` (§6.3) and the bar verbs (§8): nil for any other
    /// line. `args` carries `view`, `n` or `name`.
    public static func parseCommand(_ line: String) -> (command: String, args: [String: P2Arg])? {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix(":") { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespaces)
        var word = s, rest = ""
        if let i = s.firstIndex(where: { $0.isWhitespace }) {
            word = String(s[..<i])
            rest = s[i...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let w = word.lowercased()
        let verbs = ["regras": "project.rules", "rules": "project.rules", "adotar": "project.adopt", "adopt": "project.adopt",
                     "nota": "project.note", "note": "project.note"]
        if let id = verbs[w], rest.isEmpty { return (id, [:]) }
        guard w == "ciclo" || w == "cycle" else { return nil }
        if rest.isEmpty { return ("project.tab", ["view": .str("cycle")]) }
        if ["ativo", "atual", "active", "current"].contains(p2Fold(rest)) { return ("cycle.active", [:]) }
        let digits = rest.hasPrefix("#") ? String(rest.dropFirst()) : rest
        if !digits.isEmpty, digits.unicodeScalars.allSatisfy({ $0.isASCII && ("0"..."9").contains(Character($0)) }) {
            var n = 0
            for ch in digits { n = min(maxCount, n * 10 + (ch.wholeNumberValue ?? 0)) }
            return ("cycle.goto", ["n": .int(n)])
        }
        return ("cycle.goto", ["name": .str(rest)])
    }

    // MARK: the picker

    /// A date's quarter, "YYYY-Qn"; "none" without a date.
    public static func quarter(_ date: String) -> String {
        let u = Array(date.utf8)
        guard u.count >= 7, let m = Int(String(decoding: u[5..<7], as: UTF8.self)), (1...12).contains(m) else { return "none" }
        return String(decoding: u[0..<4], as: UTF8.self) + "-Q" + String((m - 1) / 3 + 1)
    }

    static let monthsPt = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"]
    static let monthsPtLong = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"]
    static let monthsEn = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static let monthsEnLong = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    static let stateWords = ["planned": "planejado planned", "active": "ativo active", "closed": "encerrado closed"]

    static func dateWords(_ date: String) -> String {
        let u = Array(date.utf8)
        guard u.count >= 7, let m = Int(String(decoding: u[5..<7], as: UTF8.self)), (1...12).contains(m) else { return "" }
        let i = m - 1
        return [monthsPt[i], monthsPtLong[i], monthsEn[i], monthsEnLong[i], String(decoding: u[0..<4], as: UTF8.self)].joined(separator: " ")
    }

    /// The folded text a picker query searches.
    public static func haystack(_ c: PNCycle) -> String {
        p2Fold([c.name, c.aliases.joined(separator: " "), c.goal, dateWords(c.start), dateWords(c.end), stateWords[c.state] ?? ""].joined(separator: " "))
    }

    /// Every whitespace token of the folded query is a substring of the haystack.
    public static func matches(_ c: PNCycle, _ query: String) -> Bool {
        let h = haystack(c)
        return p2Fold(query).split(whereSeparator: { $0.isWhitespace }).allSatisfy { h.contains($0) }
    }

    /// The picker: the active cycle; "planned" and the planned cycles
    /// ascending; "closed" and the closed ones descending, grouped by the
    /// quarter of their start (undated last). Without a query the newest
    /// quarter and the viewed cycle's are open; with one, every group with
    /// a match is open and empty sections and groups are left out.
    /// `flipped`: quarters whose open state the person toggled.
    public static func pickerRows(_ ordered: [PNCycle], query: String, viewed: String, flipped: Set<String> = []) -> [PNPickerRow] {
        let q = !query.trimmingCharacters(in: .whitespaces).isEmpty
        var active: [PNCycle] = [], planned: [PNCycle] = [], closed: [PNCycle] = [], undated: [PNCycle] = []
        for c in ordered where matches(c, query) {
            switch c.state {
            case "active": active.append(c)
            case "closed": if c.start.isEmpty { undated.append(c) } else { closed.insert(c, at: 0) }
            default: planned.append(c)
            }
        }
        closed += undated
        func row(_ c: PNCycle) -> PNPickerRow { PNPickerRow(kind: "cycle", path: c.path, name: c.name) }
        var rows = active.map(row)
        if !planned.isEmpty {
            rows.append(PNPickerRow(kind: "label", key: "planned", count: planned.count))
            rows += planned.map(row)
        }
        guard let newest = closed.first else { return rows }
        rows.append(PNPickerRow(kind: "label", key: "closed", count: closed.count))
        var open: Set<String> = [quarter(newest.start)]
        for c in closed where c.path == viewed { open.insert(quarter(c.start)) }
        var groups: [(key: String, cycles: [PNCycle])] = []
        for c in closed {
            let k = quarter(c.start)
            if let i = groups.firstIndex(where: { $0.key == k }) { groups[i].cycles.append(c) } else { groups.append((k, [c])) }
        }
        for g in groups {
            let isOpen = (q || open.contains(g.key)) != flipped.contains(g.key)
            rows.append(PNPickerRow(kind: "group", key: g.key, count: g.cycles.count, open: isOpen))
            if isOpen { rows += g.cycles.map(row) }
        }
        return rows
    }

    /// The picker's cursor (a cycle path): the viewed cycle without a
    /// query; with one, the first whose name equals it, else the first.
    public static func pickerCursor(_ rows: [PNPickerRow], query: String, viewed: String) -> String {
        let q = p2Fold(query)
        var first = ""
        for r in rows where r.kind == "cycle" {
            if (!q.isEmpty && p2Fold(r.name) == q) || (q.isEmpty && r.path == viewed) { return r.path }
            if first.isEmpty { first = r.path }
        }
        return first
    }
}
