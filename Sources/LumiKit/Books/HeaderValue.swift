import Foundation

/// What a key of a note's header says, read far enough to compare a file with
/// what the server sent: maps in any order, dates by the moment they name.
/// What is not understood is nil, and never the same as anything.
indirect enum HeaderValue {
    case null
    case bool(Bool)
    /// As it is written: read as a number, `1.10` and `1.1` are one, and
    /// more than 15 digits are not all there.
    case number(String)
    /// `plain`: without quotes, so it may be a date.
    case text(String, plain: Bool)
    case list([HeaderValue])
    case map([String: HeaderValue])

    init?(_ e: NoteHeader.Entry) {
        guard let v = Self.value(e.value, e.more) else { return nil }
        self = v
    }

    // MARK: Reading

    private static func value(_ raw: String, _ more: [String]) -> HeaderValue? {
        let v = YAMLLine.plain(raw), under = more.filter { !YAMLLine.isRemark($0) }
        if v.isEmpty {
            if under.isEmpty { return HeaderValue.null }
            return block(under)
        }
        if YAMLLine.isBlock(raw) { return nil }
        if under.isEmpty { return flow(v) }
        // A bracket over more than one line; any other long text is in doubt.
        guard v.hasPrefix("[") || v.hasPrefix("{"), !more.contains(where: { $0.contains("#") }) else { return nil }
        return flow(([v] + under.map { YAMLLine.trim($0) }).joined(separator: " "))
    }

    private static func indent(_ l: String) -> Int { l.utf8.prefix { $0 == 0x20 }.count }

    private static func isItem(_ l: String) -> Bool { let t = l.drop { $0 == " " }; return t == "-" || t.hasPrefix("- ") }

    /// Lines with none left out in between but blanks and comments.
    private static func block(_ lines: [String]) -> HeaderValue? {
        guard let first = lines.first, !lines.contains(where: { $0.prefix { $0 == " " || $0 == "\t" }.contains("\t") }) else { return nil }
        let at = indent(first)
        guard !lines.contains(where: { indent($0) < at }) else { return nil }
        return isItem(first) ? items(lines, at) : pairs(lines, at)
    }

    private static func items(_ lines: [String], _ at: Int) -> HeaderValue? {
        var out: [HeaderValue] = [], i = 0
        while i < lines.count {
            guard indent(lines[i]) == at, isItem(lines[i]) else { return nil }
            var end = i + 1
            while end < lines.count, indent(lines[end]) > at { end += 1 }
            let more = Array(lines[(i + 1)..<end])
            let rest = String(lines[i].dropFirst(at + 1)), text = YAMLLine.trim(rest)
            let item: HeaderValue?
            if text.isEmpty {
                if more.isEmpty { item = HeaderValue.null } else { item = block(more) }
            } else if YAMLLine.key(text) != nil || isItem(text) {
                // `- key: value`: a map that starts beside the dash.
                item = block([String(repeating: " ", count: at + 1) + rest] + more)
            } else {
                item = value(text, more)
            }
            guard let item else { return nil }
            out.append(item)
            i = end
        }
        return .list(out)
    }

    private static func pairs(_ lines: [String], _ at: Int) -> HeaderValue? {
        var out: [String: HeaderValue] = [:], i = 0
        while i < lines.count {
            guard indent(lines[i]) == at, let k = YAMLLine.key(String(lines[i].dropFirst(at))), out[k.key] == nil else { return nil }
            var end = i + 1
            while end < lines.count, indent(lines[end]) > at || indent(lines[end]) == at && isItem(lines[end]) { end += 1 }
            guard let v = value(k.value, Array(lines[(i + 1)..<end])) else { return nil }
            out[k.key] = v
            i = end
        }
        return .map(out)
    }

    /// What fits on one line.
    private static func flow(_ s: String) -> HeaderValue? {
        guard let c = s.first else { return HeaderValue.null }
        if c == "[" || c == "{" {
            let shut: Character = c == "[" ? "]" : "}"
            guard s.count > 1, s.last == shut else { return nil }
            let inner = String(s.dropFirst().dropLast())
            var parts: [String] = []
            if !YAMLLine.trim(inner).isEmpty { parts = Ops.splitFlowItems(GS(inner)).map { YAMLLine.trim($0.str) } }
            if parts.last == "" { parts.removeLast() } // a comma at the end
            if c == "[" {
                var all: [HeaderValue] = []
                for p in parts {
                    guard let x = flow(p) else { return nil }
                    all.append(x)
                }
                return HeaderValue.list(all)
            }
            var out: [String: HeaderValue] = [:]
            for p in parts {
                guard let pair = Ops.splitFlowPair(GS(p)), let x = flow(YAMLLine.trim(pair.1.str)), out[pair.0.str] == nil else { return nil }
                out[pair.0.str] = x
            }
            return .map(out)
        }
        if c == "&" || c == "*" || c == "!" || c == "|" || c == ">" { return nil }
        if c == "\"" || c == "'" {
            let u = FrontmatterParser.unquote(s)
            if u == s { return nil }
            return HeaderValue.text(u, plain: false)
        }
        switch s {
        case "~", "null", "Null", "NULL": return .null
        case "true", "True", "TRUE": return .bool(true)
        case "false", "False", "FALSE": return .bool(false)
        default: break
        }
        guard let v = Ops.readFrontmatter(GS("---\nk: " + s + "\n---\n"))?.get("k") else { return nil }
        return v.isNum ? HeaderValue.number(s) : HeaderValue.text(s, plain: true)
    }

    /// Whether lumi would write every number in it the same way: one that it
    /// would not loses digits when the server's header comes back.
    var keepsNumbers: Bool {
        switch self {
        case .number(let s): return Double(s).map { LinkServerText.number($0) == s } ?? false
        case .list(let a): return a.allSatisfy(\.keepsNumbers)
        case .map(let m): return m.values.allSatisfy(\.keepsNumbers)
        case .null, .bool, .text: return true
        }
    }

    // MARK: Comparing

    /// Whether it is what the server sent.
    func same(as v: AuditJSONValue) -> Bool {
        switch (self, v) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        // What lumi would write for the server's: nothing is lost by it.
        case let (.number(a), .number(b)): return a == LinkServerText.number(b)
        case let (.text(a, plain), .string(b)): return a == b || plain && Self.sameDate(a, b)
        case let (.list(a), .array(b)): return a.count == b.count && zip(a, b).allSatisfy { $0.same(as: $1) }
        case let (.map(a), .object(b)): return a.count == b.count && a.allSatisfy { k, x in b[k].map { x.same(as: $0) } ?? false }
        default: return false
        }
    }

    /// A day is what the server sends as its midnight in UTC, and no other
    /// moment; two moments are the same whatever their zones.
    private static func sameDate(_ mine: String, _ theirs: String) -> Bool {
        if isDay(mine) { return theirs == mine + "T00:00:00Z" }
        guard let a = instant(mine), let b = instant(theirs) else { return false }
        return abs(a.timeIntervalSince(b)) < 0.000_5
    }

    private static func isDay(_ s: String) -> Bool { s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }

    /// YAML's timestamps; one with no zone is in UTC.
    static func instant(_ s: String) -> Date? {
        guard s.range(of: #"^\d{4}-\d{2}-\d{2}([Tt]|[ \t]+)\d{2}:\d{2}:\d{2}(\.\d+)?[ \t]*(Z|[+-]\d{2}:\d{2})?$"#, options: .regularExpression) != nil else { return nil }
        let day = s.prefix(10)
        var rest = s.dropFirst(10).drop { "Tt \t".contains($0) }
        let clock = rest.prefix(8)
        rest = rest.dropFirst(8)
        var fraction = 0.0
        if rest.first == "." {
            let digits = rest.dropFirst().prefix { $0.isNumber }
            fraction = Double("0." + String(digits)) ?? 0
            rest = rest.dropFirst(1 + digits.count)
        }
        let zone = YAMLLine.trim(rest)
        guard let d = ISO8601DateFormatter().date(from: "\(day)T\(clock)\(zone.isEmpty ? "Z" : zone)") else { return nil }
        return d.addingTimeInterval(fraction)
    }
}
