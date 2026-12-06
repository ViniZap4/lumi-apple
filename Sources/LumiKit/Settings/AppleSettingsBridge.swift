import Foundation

/// Maps `apple.yaml` (flat, untyped, legacy spellings) to and from registry
/// ids and values (SPEC-SETTINGS §5). Everything Apple-specific about the
/// legacy file lives here; the registry carries the rest as data.
enum AppleSettingsBridge {
    /// Where this build's legacy spelling differs from the registry's
    /// `legacy.apple` key: the registry key -> the key apple.yaml uses.
    static let aliasForRegistryKey = ["reading_width": "reading_measure", "show_link_favicons": "link_favicons"]

    /// apple.yaml key -> registry id.
    static let idForKey: [String: String] = {
        var m: [String: String] = [:]
        for row in SettingsRegistry.shared.rows {
            guard let k = row.legacy["apple"], row.hasScope("device") else { continue }
            m[aliasForRegistryKey[k] ?? k] = row.id
        }
        return m
    }()

    /// Old Apple defaults that differ from the registry's. An upgrading
    /// install keeps its behavior: they are pinned once, at migration.
    static let preS1Defaults: [String: String] = [
        "jj_escape_mapping": "true", "jk_scroll_in_view": "true",
        "editor_font_size": "14", "preview_lines": "20",
    ]

    static func typed(_ raw: String, row: SettingRow) -> SettingValue {
        switch row.type {
        case "bool":
            switch raw.lowercased() {
            case "true", "yes", "on", "1": return .bool(true)
            case "false", "no", "off", "0": return .bool(false)
            default: return .string(raw)
            }
        case "int", "float":
            return Double(raw).map { .number($0) } ?? .string(raw)
        case "enum":
            if row.values.listValue?.first?.doubleValue != nil { return Double(raw).map { .number($0) } ?? .string(raw) }
            return row.legacyMap["apple"]?[raw] ?? .string(raw)
        case "list":
            return .list(raw.split(whereSeparator: \.isWhitespace).map { .string(String($0)) })
        default:
            return .string(raw)
        }
    }

    static func appleString(_ v: SettingValue, row: SettingRow) -> String {
        switch v {
        case .string(let s):
            if let map = row.legacyMap["apple"], let k = map.first(where: { $0.value == v })?.key { return k }
            return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return d == d.rounded() ? String(Int(d)) : String(format: "%g", d)
        case .list(let l): return l.compactMap(\.stringValue).joined(separator: " ")
        default: return ""
        }
    }

    /// The decoded legacy dictionary the migration reads, keyed by the
    /// registry's spelling of each legacy key.
    static func legacyDictionary(_ cache: [String: String]) -> [String: SettingValue] {
        var out: [String: SettingValue] = [:]
        for row in SettingsRegistry.shared.rows {
            guard let k = row.legacy["apple"] else { continue }
            var raw = cache[aliasForRegistryKey[k] ?? k]
            if k == "reading_width", cache["reading_measure"] == nil, let pts = cache["reading_width"].flatMap(Double.init) {
                raw = ReadingMeasure.nearest(to: pts).rawValue
            }
            if let raw { out[k] = typed(raw, row: row) }
        }
        return out
    }
}
