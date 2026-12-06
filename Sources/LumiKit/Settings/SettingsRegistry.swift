import Foundation

/// One registry row (SPEC-SETTINGS §3.1): the fields the S1 contract needs.
/// Generated from `spec/settings/registry.yaml` (`scripts/gen-settings-registry.rb`).
public struct SettingRow: Equatable, Sendable {
    public let id: String
    public let section: String
    public let type: String
    public let defaultValue: SettingValue
    public let values: SettingValue
    public let scopes: [String]
    public let platforms: [String]
    /// Display copy by language (`pt-BR`, `en`), from the registry.
    public let label: [String: String]
    public let help: [String: String]
    public let legacy: [String: String]
    public let legacyMap: [String: [String: SettingValue]]
    /// `hidden: true` rows exist in the registry but no screen, search or
    /// palette shows them yet (a feature still in progress).
    public var hidden: Bool = false

    public func hasScope(_ s: String) -> Bool { scopes.contains(s) }

    /// SPEC-SETTINGS §3.4: type, enum membership and min/max (step is a UI
    /// concern and is not enforced).
    public func isValid(_ v: SettingValue) -> Bool {
        switch type {
        case "bool":
            if case .bool = v { return true }
            return false
        case "string":
            guard case .string(let s) = v else { return false }
            return Self.validString(s)
        case "int", "float":
            guard case .number(let f) = v, f.isFinite else { return false }
            if type == "int", f != f.rounded(.towardZero) { return false }
            if let r = values.mapValue {
                if let mn = r["min"]?.doubleValue, f < mn { return false }
                if let mx = r["max"]?.doubleValue, f > mx { return false }
            }
            return true
        case "enum":
            return (values.listValue ?? []).contains(v)
        case "list":
            guard case .list(let l) = v else { return false }
            for e in l {
                if !e.isScalar { return false }
                if case .string(let s) = e, !Self.validString(s) { return false }
            }
            return true
        default:
            return false
        }
    }

    static func validString(_ s: String) -> Bool {
        for c in s.unicodeScalars {
            if (c.value < 0x20 && c != "\n" && c != "\t") || c.value == 0x7f { return false }
        }
        return true
    }
}

/// The settings registry (SPEC-SETTINGS §3).
public struct SettingsRegistry: Sendable {
    /// The registry integer carried in `settings.yaml`.
    public let version: Int
    /// Section ids in taxonomy order (SPEC-SETTINGS §2).
    public let sections: [String]
    public let rows: [SettingRow]
    public let byID: [String: SettingRow]

    public init(version: Int, sections: [String] = [], rows: [SettingRow]) {
        self.version = version
        self.sections = sections
        self.rows = rows
        self.byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The registry compiled into the app.
    public static let shared: SettingsRegistry = {
        guard let reg = SettingsRegistry(json: SettingsRegistryData.json) else {
            preconditionFailure("SettingsRegistry.generated.swift is not valid")
        }
        return reg
    }()

    /// Builds a registry from the generated JSON form, or from the same
    /// shape decoded out of `registry.yaml` (drift test).
    public init?(json: String) {
        guard let doc = SettingValue.parseJSON(json) else { return nil }
        self.init(document: doc)
    }

    public init?(document doc: SettingValue) {
        guard let m = doc.mapValue, let version = m["version"]?.intValue, let list = m["settings"]?.listValue else { return nil }
        func strings(_ v: SettingValue?) -> [String] { (v?.listValue ?? []).compactMap(\.stringValue) }
        var rows: [SettingRow] = []
        for item in list {
            guard let r = item.mapValue, let id = r["id"]?.stringValue else { return nil }
            func strMap(_ v: SettingValue?) -> [String: String] {
                var o: [String: String] = [:]
                for (k, x) in v?.mapValue ?? [:] { if let s = x.stringValue { o[k] = s } }
                return o
            }
            var legacy: [String: String] = [:]
            for (k, v) in r["legacy"]?.mapValue ?? [:] { if let s = v.stringValue { legacy[k] = s } }
            var legacyMap: [String: [String: SettingValue]] = [:]
            for (client, m) in r["legacy_map"]?.mapValue ?? [:] { legacyMap[client] = m.mapValue ?? [:] }
            rows.append(SettingRow(
                id: id, section: r["section"]?.stringValue ?? "", type: r["type"]?.stringValue ?? "",
                defaultValue: r["default"] ?? .null, values: r["values"] ?? .null,
                scopes: strings(r["scopes"]), platforms: strings(r["platforms"]),
                label: strMap(r["label"]), help: strMap(r["help"]),
                legacy: legacy, legacyMap: legacyMap, hidden: r["hidden"]?.boolValue ?? false
            ))
        }
        self.init(version: version, sections: strings(m["sections"]), rows: rows)
    }
}
