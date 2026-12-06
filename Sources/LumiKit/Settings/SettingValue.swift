import Foundation

/// A decoded settings value (SPEC-SETTINGS §3, §6): every number is a
/// `Double` (like the reference's `Norm`), lists and maps nest. The same
/// shape holds registry defaults, `settings.yaml` entries and vector data.
public indirect enum SettingValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case list([SettingValue])
    case map([String: SettingValue])

    public var isScalar: Bool {
        switch self {
        case .bool, .number, .string: return true
        default: return false
        }
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var doubleValue: Double? { if case .number(let d) = self { return d }; return nil }
    public var intValue: Int? {
        if case .number(let d) = self, d == d.rounded(), abs(d) < 1e15 { return Int(d) }
        return nil
    }
    public var listValue: [SettingValue]? { if case .list(let l) = self { return l }; return nil }
    public var mapValue: [String: SettingValue]? { if case .map(let m) = self { return m }; return nil }

    /// Converts a `JSONSerialization` object (fragments allowed).
    public static func from(json obj: Any) -> SettingValue {
        switch obj {
        case is NSNull: return .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let s as String: return .string(s)
        case let a as [Any]: return .list(a.map { from(json: $0) })
        case let d as [String: Any]: return .map(d.mapValues { from(json: $0) })
        default: return .null
        }
    }

    /// Parses a JSON document or fragment; nil when it is not valid JSON.
    public static func parseJSON(_ text: String) -> SettingValue? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        return from(json: obj)
    }

    /// Compact JSON with sorted keys (the one-line form of §6 for values
    /// that are not a scalar or a list of scalars).
    public func canonicalJSON() -> String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return SettingsFormat.number(d)
        case .string(let s): return SettingsFormat.jsonString(s)
        case .list(let l): return "[" + l.map { $0.canonicalJSON() }.joined(separator: ",") + "]"
        case .map(let m):
            let body = m.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
                .map { SettingsFormat.jsonString($0) + ":" + m[$0]!.canonicalJSON() }
            return "{" + body.joined(separator: ",") + "}"
        }
    }
}

/// Scalar formatting shared by the settings.yaml writer.
enum SettingsFormat {
    /// Integral values without `.0`, otherwise the shortest round-trip
    /// decimal and never an exponent.
    static func number(_ d: Double) -> String {
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        let s = "\(d)"
        guard s.contains("e") || s.contains("E") else { return s }
        if let dec = Decimal(string: s) { return "\(dec)" }
        return s
    }

    static func jsonString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{2028}": out += "\\u2028"
            case "\u{2029}": out += "\\u2029"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    /// Byte-order comparison of keys (Go's `sort.Strings`).
    static func byteLess(_ a: String, _ b: String) -> Bool {
        Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
    }
}
