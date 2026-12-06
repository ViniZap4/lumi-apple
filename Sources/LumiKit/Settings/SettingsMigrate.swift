import Foundation

/// A §5.2 rule 4 conflict between a legacy key and the new store.
public struct SettingsConflict: Equatable, Sendable {
    public enum Winner: String, Sendable { case legacy, settings }
    public let id: String
    public let winner: Winner
}

public enum LegacyStore: String, Sendable {
    case tuiConfig = "tui-config"
    case appleYAML = "apple-yaml"
    case webLocalStorage = "web-localstorage"

    var client: String {
        switch self {
        case .tuiConfig: return "tui"
        case .appleYAML: return "apple"
        case .webLocalStorage: return "web"
        }
    }
}

public enum SettingsMigrate {
    /// SPEC-SETTINGS §5.2 rules 1, 2 and 4 for one legacy store. `legacy`
    /// holds the decoded flat file (tui, apple) or, for the web, the raw
    /// localStorage strings by storage key. Legacy keys without a registry
    /// row are never copied (they may be credentials).
    public static func migrate(
        registry reg: SettingsRegistry = .shared, store: LegacyStore, legacy: [String: SettingValue],
        existing: SettingsFile?, legacyNewer: Bool = false
    ) -> (file: SettingsFile, conflicts: [SettingsConflict]) {
        let client = store.client
        var out = SettingsFile(registry: 1)
        if let e = existing {
            if e.registry > 1 { out.registry = e.registry }
            out.settings = e.settings
            out.unknown = e.unknown
            out.legacy = e.legacy
        }
        var conflicts: [SettingsConflict] = []
        var parsed: [String: SettingValue] = [:]
        var badBox: Set<String> = []
        for row in reg.rows {
            guard let key = row.legacy[client], row.hasScope("device") else { continue }
            let lkey = client + "/" + key
            var val: SettingValue
            if client == "web" {
                let box: String
                var field: String?
                if let hash = key.firstIndex(of: "#") {
                    box = String(key[..<hash])
                    field = String(key[key.index(after: hash)...])
                } else {
                    box = key
                }
                guard let raw = legacy[box] else { continue }
                let bkey = client + "/" + box
                if badBox.contains(box) { continue }
                var p = parsed[box]
                if p == nil {
                    let s = raw.stringValue ?? ""
                    guard let dec = SettingValue.parseJSON(s) else {
                        badBox.insert(box)
                        out.legacy[bkey] = .string(s)
                        continue
                    }
                    p = dec
                    parsed[box] = dec
                }
                if let field {
                    guard case .map(let obj) = p! else {
                        badBox.insert(box)
                        out.legacy[bkey] = raw
                        continue
                    }
                    guard let v = obj[field] else { continue }
                    val = v
                } else {
                    val = p!
                }
            } else {
                guard let v = legacy[key] else { continue }
                val = v
            }
            // legacy_map keys are text; a number or bool is looked up by its text.
            let mapKey: String?
            switch val {
            case .string(let s): mapKey = s
            case .bool(let b): mapKey = b ? "true" : "false"
            case .number(let d): mapKey = SettingsFormat.number(d)
            default: mapKey = nil
            }
            if let k = mapKey, let m = row.legacyMap[client]?[k] { val = m }
            if !row.isValid(val) {
                out.legacy[lkey] = val
                continue
            }
            out.legacy[lkey] = nil
            if let cur = out.settings[row.id] {
                if cur != val {
                    if legacyNewer {
                        out.settings[row.id] = val
                        conflicts.append(SettingsConflict(id: row.id, winner: .legacy))
                    } else {
                        conflicts.append(SettingsConflict(id: row.id, winner: .settings))
                    }
                }
            } else {
                out.settings[row.id] = val
            }
        }
        conflicts.sort { SettingsFormat.byteLess($0.id, $1.id) }
        return (out, conflicts)
    }
}

/// SPEC-SETTINGS §4 precedence: book > account > device > default.
public struct ResolvedSetting: Equatable, Sendable {
    public struct Shadow: Equatable, Sendable {
        public let source: String
        public let value: SettingValue
    }
    public let value: SettingValue
    public let source: String
    public let overridden: Shadow?
}

public enum SettingsPrecedence {
    /// A scope's value counts only when the row lists that scope and the
    /// value is valid. `overridden` is the nearest lower scope holding a
    /// different valid value.
    public static func resolve(
        _ row: SettingRow, device: [String: SettingValue] = [:], account: [String: SettingValue] = [:],
        book: [String: SettingValue] = [:]
    ) -> ResolvedSetting {
        var winner: (value: SettingValue, source: String, shadow: ResolvedSetting.Shadow?)?
        for (src, m) in [("book", book), ("account", account), ("device", device)] {
            guard let v = m[row.id], row.hasScope(src), row.isValid(v) else { continue }
            if winner == nil {
                winner = (v, src, nil)
            } else if winner!.shadow == nil, v != winner!.value {
                winner!.shadow = ResolvedSetting.Shadow(source: src, value: v)
            }
        }
        guard let w = winner else { return ResolvedSetting(value: row.defaultValue, source: "default", overridden: nil) }
        return ResolvedSetting(value: w.value, source: w.source, overridden: w.shadow)
    }
}
