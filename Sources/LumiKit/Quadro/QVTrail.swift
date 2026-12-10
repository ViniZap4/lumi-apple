import Foundation

// Stage history `trail` (docs/SPEC-QUADRO-VIVO.md §5): a bounded,
// op-owned frontmatter map written with every status change lumi makes.
//
//   trail:
//     at: "2026-12-08T14:03:12-03:00"   # last recorded move; absent after a correction
//     path: todo doing review           # last ≤ 16 stops
//     returns: 1                        # recorded hops into an earlier step
//     visits: doing:2 review:1 todo:1   # every stop ever, by id, sorted
//
// Port of lumi-spec go/ops/trail.go; vectors/quadro/trail.json.

public struct QVTrailVisit: Equatable, Sendable {
    public var id: String
    public var n: Int
    public init(id: String, n: Int) { self.id = id; self.n = n }
}

/// The panel's "caminho" (§5.2).
public struct QVTrailView: Equatable, Sendable {
    /// The last 6 stops.
    public var shown: [String]
    /// "… N antes".
    public var before: Int
    /// `returnHops[i]`: the hop into `shown[i+1]` was a return.
    public var returnHops: [Bool]
    /// Visits in registry order (only when `before > 0`).
    public var visits: [QVTrailVisit]
    public var returns: Int
}

/// A parsed trail (trail.go `trailData`).
struct QVTrailData {
    var at = ""
    var path: [String] = []
    var returns = 0
    var visits: [String: Int] = [:]

    static func validID(_ s: Substring) -> Bool { !s.isEmpty && !s.contains(where: { $0 == ":" || $0.isWhitespace }) }

    static func fields(_ s: String) -> [Substring] { s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }) }

    /// A stored trail; nil when absent or unparsable (a fresh one replaces it).
    static func parse(_ v: JV?) -> QVTrailData? {
        guard let v, v.isObj else { return nil }
        var t = QVTrailData()
        let p = v["path"]?.isStr == true ? v["path"]!.s.str : ""
        let ps = fields(p)
        if ps.isEmpty { return nil }
        for id in ps where !validID(id) { return nil }
        t.path = ps.map(String.init)
        guard let n = trailInt(v["returns"]) else { return nil }
        t.returns = n
        let vs = v["visits"]?.isStr == true ? v["visits"]!.s.str : ""
        for f in fields(vs) {
            guard let c = f.firstIndex(of: ":") else { return nil }
            let id = f[..<c], num = f[f.index(after: c)...]
            guard validID(id), let k = Int(num), k >= 1 else { return nil }
            t.visits[String(id), default: 0] += k
        }
        if t.visits.isEmpty { return nil }
        if let at = v["at"], at.isStr, !at.s.isEmpty, QVTime.parseRFC3339(at.s.str) != nil { t.at = at.s.str }
        return t
    }

    static func trailInt(_ v: JV?) -> Int? {
        guard let v else { return nil }
        if v.isNum { return v.n >= 0 && v.n == v.n.rounded(.towardZero) ? Int(v.n) : nil }
        if v.isStr, let n = Int(v.s.str.trimmingCharacters(in: .whitespacesAndNewlines)), n >= 0 { return n }
        return nil
    }

    var value: JV {
        let vs = visits.keys.sorted { GS($0) < GS($1) }.map { $0 + ":" + String(visits[$0]!) }.joined(separator: " ")
        var pairs: [(GS, JV)] = []
        if !at.isEmpty { pairs.append(("at", .str(at))) }
        pairs += [("path", .str(path.joined(separator: " "))), ("returns", .int(returns)), ("visits", .str(vs))]
        return .obj(pairs: pairs)
    }

    mutating func hop(_ g: QVGraph, _ to: String) {
        if g.isReturn(path[path.count - 1], to) { returns += 1 }
        path.append(to)
        visits[to, default: 0] += 1
        if path.count > QVTrail.cap { path = Array(path.suffix(QVTrail.cap)) }
    }
}

/// Instants for the trail and the planners' `ctx.now` (projects2_layout.go
/// `ParseInstant`, `BookLocation`).
public enum QVTime {
    public static let defaultTimezone = "America/Sao_Paulo"

    /// The zone for an IANA name, the default zone when empty or invalid.
    public static func zone(_ tz: String) -> TimeZone {
        if !tz.isEmpty, tz != "Local", !tz.contains(" "), !tz.contains("\\"), let z = TimeZone(identifier: tz) { return z }
        return TimeZone(identifier: defaultTimezone) ?? .current
    }

    static let reInstant = try! NSRegularExpression(
        pattern: #"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(Z|z|[+-]\d{2}(?::?\d{2})?)?"#)

    /// A timestamp: RFC 3339 with a zone designator (an instant), a wall
    /// clock `YYYY-MM-DDTHH:MM[:SS]` (read in tz) or a plain date
    /// (midnight in tz).
    public static func parseInstant(_ s0: String, tz: String) -> Date? {
        let s = s0.trimmingCharacters(in: .whitespacesAndNewlines)
        let loc = zone(tz)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = loc
        if Ops.isoDate(GS(s)) {
            let p = s.split(separator: "-").compactMap { Int($0) }
            guard p.count == 3 else { return nil }
            let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
            if let d, cal.component(.day, from: d) != p[2] { return nil }
            return d
        }
        let ns = s as NSString
        guard let m = reInstant.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
        let y = Int(g(1)) ?? 0, mo = Int(g(2)) ?? 0, d = Int(g(3)) ?? 0, h = Int(g(4)) ?? 0, mi = Int(g(5)) ?? 0, sec = Int(g(6)) ?? 0
        if mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || sec > 59 { return nil }
        let z = g(7)
        if z.isEmpty {
            guard let t = cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: sec)),
                  cal.component(.day, from: t) == d else { return nil }
            return t
        }
        var off = 0
        if z != "Z" && z != "z" {
            let sign = z.hasPrefix("-") ? -1 : 1
            let digits = z.dropFirst().replacingOccurrences(of: ":", with: "")
            let hh = Int(digits.prefix(2)) ?? 0
            let mm = digits.count >= 4 ? Int(digits.dropFirst(2).prefix(2)) ?? 0 : 0
            off = sign * (hh * 3600 + mm * 60)
        }
        var fixed = Calendar(identifier: .gregorian)
        fixed.timeZone = TimeZone(secondsFromGMT: off) ?? loc
        guard let t = fixed.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: sec)),
              fixed.component(.day, from: t) == d else { return nil }
        return t
    }

    /// Strict RFC 3339 (Go `time.Parse(time.RFC3339, …)`): seconds and a zone required.
    static func parseRFC3339(_ s: String) -> Date? {
        guard s.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$"#, options: .regularExpression) != nil else { return nil }
        return parseInstant(s, tz: "UTC")
    }

    /// RFC 3339 with seconds and the zone's offset (`Z` for UTC), Go
    /// `t.Format(time.RFC3339)`.
    public static func rfc3339(_ d: Date, _ tz: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let off = tz.secondsFromGMT(for: d)
        var zs = "Z"
        if off != 0 {
            let a = abs(off)
            zs = (off < 0 ? "-" : "+") + String(format: "%02d:%02d", a / 3600, (a % 3600) / 60)
        }
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0) + zs
    }
}

public enum QVTrail {
    /// The number of stops a trail keeps.
    public static let cap = 16
    /// The number of stops the display shows.
    public static let show = 6
    /// The correction window (strict: now − at < 30 s).
    public static let correction: TimeInterval = 30

    /// The trail after a move of an issue from `status` to `to` at `now`
    /// (rendered in `tz`, RFC 3339 with seconds). `trail` is the stored
    /// value (nil when absent). `.null` when nothing is written (same status).
    public static func record(_ list: [P2Status], trail: JV?, status: String, to: String, now: Date, tz: TimeZone) -> JV {
        if status == to || to.isEmpty { return .null }
        let g = QVGraph(list)
        let stamp = QVTime.rfc3339(now, tz)
        if var t = QVTrailData.parse(trail), !status.isEmpty {
            let n = t.path.count
            if t.path[n - 1] != status {
                t.hop(g, status) // stale (a hand edit): the current status is an unrecorded hop
            } else if n >= 2, t.path[n - 2] == to, !t.at.isEmpty, let at = QVTime.parseRFC3339(t.at),
                      now.timeIntervalSince(at) < correction {
                // a correction: erase the hop to → status
                t.path.removeLast()
                t.visits[status, default: 0] -= 1
                if t.visits[status]! <= 0 { t.visits[status] = nil }
                if g.isReturn(to, status) && t.returns > 0 { t.returns -= 1 }
                t.at = ""
                return t.value
            }
            t.hop(g, to)
            t.at = stamp
            return t.value
        }
        let first = status.isEmpty ? to : status // no status at all: the trail starts at the target
        var t = QVTrailData(path: [first], visits: [first: 1])
        if first == to {
            t.at = stamp
            return t.value
        }
        t.hop(g, to)
        t.at = stamp
        return t.value
    }

    /// The panel's "caminho": the last 6 stops, the hops between them that
    /// were returns, "… N antes" and, only then, the visits in registry
    /// order (ids no longer in the registry last, by id). nil for an absent
    /// or unparsable trail.
    public static func display(_ list: [P2Status], trail: JV?) -> QVTrailView? {
        guard let t = QVTrailData.parse(trail) else { return nil }
        let g = QVGraph(list)
        let shown = Array(t.path.suffix(show))
        let total = t.visits.values.reduce(0, +)
        var v = QVTrailView(shown: shown, before: 0, returnHops: [], visits: [], returns: t.returns)
        if total > shown.count { v.before = total - shown.count }
        if shown.count > 1 { for i in 1..<shown.count { v.returnHops.append(g.isReturn(shown[i - 1], shown[i])) } }
        if v.before > 0 {
            var done = Set<String>()
            for s in list {
                if let n = t.visits[s.id], !done.contains(s.id) {
                    v.visits.append(QVTrailVisit(id: s.id, n: n))
                    done.insert(s.id)
                }
            }
            for id in t.visits.keys.filter({ !done.contains($0) }).sorted(by: { GS($0) < GS($1) }) {
                v.visits.append(QVTrailVisit(id: id, n: t.visits[id]!))
            }
        }
        return v
    }

    /// The recorded returns of a trail (the card chip); 0 when absent.
    public static func returns(_ trail: JV?) -> Int { QVTrailData.parse(trail)?.returns ?? 0 }
}
