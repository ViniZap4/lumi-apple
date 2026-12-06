import Foundation

/// Display text for enum values and numbers: the clients' own labels where
/// they exist (registry values map to the Apple raw values via the legacy
/// map), else the value capitalised.
public enum SettingsLabels {
    public static func label(_ row: SettingRow, _ v: SettingValue) -> String {
        let raw = AppleSettingsBridge.appleString(v, row: row)
        switch row.id {
        case "general.language": return LumiLanguage.parse(raw).label
        case "general.open-in": return LumiPreferences.DefaultOpenMode(rawValue: raw)?.label ?? fallback(v)
        case "general.edit-mode": return LumiPreferences.EditMode(rawValue: raw)?.label ?? fallback(v)
        case "general.on-launch": return LaunchTarget.parse(raw).label
        case "general.on-book-open": return BookOpenTarget.parse(raw).label
        case "appearance.theme-mode": return LumiPreferences.ThemeMode(rawValue: raw)?.label ?? fallback(v)
        case "appearance.density": return ShellDensity(rawValue: raw)?.label ?? fallback(v)
        case "appearance.reading-width": return ReadingMeasure(rawValue: raw)?.label ?? fallback(v)
        case "appearance.prose-font": return LumiPreferences.ReadingFontFamily(rawValue: raw)?.label ?? fallback(v)
        case "appearance.hr-style": return MarkdownHrStyle(rawValue: raw)?.label ?? fallback(v)
        case "appearance.motion": return MotionLevel(rawValue: raw)?.label ?? fallback(v)
        case "books.link-format": return LinkFormat(rawValue: raw)?.label ?? fallback(v)
        default: return fallback(v)
        }
    }

    static func fallback(_ v: SettingValue) -> String {
        switch v {
        case .string(let s): return s.prefix(1).uppercased() + s.dropFirst()
        case .number(let d): return SettingsFormat.number(d)
        case .bool(let b): return b ? "true" : "false"
        default: return ""
        }
    }

    public static func number(_ row: SettingRow, _ d: Double) -> String {
        switch row.id {
        case "editor.font-size": return String(format: "%.0f pt", d)
        case "editor.escape-timeout": return "\(Int(d)) ms"
        case "editor.split-preview-ratio": return String(format: "%.0f%%", d * 100)
        case "appearance.reading-scale": return String(format: "%.2f×", d)
        default: return SettingsFormat.number(d)
        }
    }
}
