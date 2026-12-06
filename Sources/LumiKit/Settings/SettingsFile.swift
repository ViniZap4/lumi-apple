import Foundation

/// The logical content of `~/.config/lumi/settings.yaml` (SPEC-SETTINGS §6).
public struct SettingsFile: Equatable, Sendable {
    /// The `registry:` integer (0 means 1 when writing).
    public var registry: Int
    /// Device-scope values by registry id; an unset id is absent.
    public var settings: [String: SettingValue]
    /// Ids this client does not know (or holds invalid): preserved verbatim.
    public var unknown: [String: SettingValue]
    /// Legacy values that could not migrate, `<client>/<legacy key>`.
    public var legacy: [String: SettingValue]

    public init(registry: Int = 1, settings: [String: SettingValue] = [:],
                unknown: [String: SettingValue] = [:], legacy: [String: SettingValue] = [:]) {
        self.registry = registry
        self.settings = settings
        self.unknown = unknown
        self.legacy = legacy
    }
}

public enum SettingsFileError: Error, Equatable {
    /// The file does not parse, is not a map or has an unsupported version:
    /// the caller leaves it untouched and uses defaults.
    case unreadable(String)
    /// A writer-side invalid value (unknown id, wrong type, control chars).
    case invalid(String)
}

public enum SettingsFileCodec {
    static let header = "# ~/.config/lumi/settings.yaml — lumi device settings. Format: SPEC-SETTINGS §6.\n"
    static let reserved: Set<String> = ["true", "false", "null", "yes", "no", "on", "off", "y", "n"]

    /// Whether the writer omits `id = value`: equal to the default and no
    /// higher scope can override the device value.
    public static func isElided(_ row: SettingRow, _ v: SettingValue) -> Bool {
        v == row.defaultValue && !row.hasScope("account") && !row.hasScope("book")
    }

    // MARK: writer

    public static func serialize(_ f: SettingsFile, registry reg: SettingsRegistry = .shared) throws -> String {
        var b = header
        b += "version: 1\n"
        b += "registry: \(max(1, max(f.registry, reg.version)))\n"
        var keep: [String] = []
        for id in f.settings.keys.sorted(by: SettingsFormat.byteLess) {
            let v = f.settings[id]!
            guard let row = reg.byID[id], row.hasScope("device"), row.isValid(v) else {
                throw SettingsFileError.invalid("\(id): not a valid device setting")
            }
            if !isElided(row, v) { keep.append(id) }
        }
        if keep.isEmpty {
            b += "settings: {}\n"
        } else {
            b += "settings:\n"
            for id in keep { b += try entry(id, f.settings[id]!) }
        }
        for (name, m) in [("unknown", f.unknown), ("legacy", f.legacy)] where !m.isEmpty {
            b += name + ":\n"
            for k in m.keys.sorted(by: SettingsFormat.byteLess) { b += try entry(k, m[k]!) }
        }
        return b
    }

    static func entry(_ key: String, _ value: SettingValue) throws -> String {
        let k = try plainOrQuoted(key)
        var v = value
        if !v.isScalar {
            if case .list(let l) = v, l.allSatisfy({ $0.isScalar }) {} else { v = .string(v.canonicalJSON()) }
        }
        if case .list(let l) = v {
            if l.isEmpty { return "  \(k): []\n" }
            var s = "  \(k):\n"
            for e in l { s += "    - \(try one(e))\n" }
            return s
        }
        return "  \(k): \(try one(v))\n"
    }

    static func one(_ v: SettingValue) throws -> String {
        switch v {
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return SettingsFormat.number(d)
        case .string(let s): return try plainOrQuoted(s)
        default: return "null"
        }
    }

    static func isPlain(_ s: String) -> Bool {
        var first = true
        for u in s.unicodeScalars {
            let alpha = (u.value >= 0x41 && u.value <= 0x5a) || (u.value >= 0x61 && u.value <= 0x7a)
            if first {
                if !alpha { return false }
                first = false
            } else {
                let digit = u.value >= 0x30 && u.value <= 0x39
                if !(alpha || digit || "._/#-".unicodeScalars.contains(u)) { return false }
            }
        }
        return !first && !reserved.contains(s.lowercased())
    }

    static func plainOrQuoted(_ s: String) throws -> String {
        if isPlain(s) { return s }
        guard SettingRow.validString(s) else { throw SettingsFileError.invalid("control character in string") }
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }

    // MARK: reader

    /// Reads a settings.yaml. Ids the registry does not know, and known ids
    /// whose value is invalid here, move to `unknown` (preserved, never
    /// applied); an `unknown` id that is known and valid is promoted.
    public static func parse(_ text: String, registry reg: SettingsRegistry = .shared) throws -> SettingsFile {
        let doc: SettingValue
        do { doc = try SettingsYAML.parse(text) } catch { throw SettingsFileError.unreadable("\(error)") }
        guard case .map(let top) = doc else { throw SettingsFileError.unreadable("not a map") }
        guard let version = top["version"]?.intValue, version == 1 else {
            throw SettingsFileError.unreadable("unsupported version")
        }
        func section(_ k: String) throws -> [String: SettingValue] {
            switch top[k] {
            case nil, .some(.null): return [:]
            case .some(.map(let m)): return m
            default: throw SettingsFileError.unreadable("\(k) is not a map")
            }
        }
        var f = SettingsFile(registry: 1, settings: [:], unknown: try section("unknown"), legacy: try section("legacy"))
        if let r = top["registry"] {
            guard let n = r.intValue else { throw SettingsFileError.unreadable("registry is not an integer") }
            f.registry = max(1, n)
        }
        func ok(_ id: String, _ v: SettingValue) -> Bool {
            guard let row = reg.byID[id] else { return false }
            return row.hasScope("device") && row.isValid(v)
        }
        for (id, v) in try section("settings") {
            if ok(id, v) { f.settings[id] = v } else if f.unknown[id] == nil { f.unknown[id] = v }
        }
        for (id, v) in f.unknown where f.settings[id] == nil && ok(id, v) {
            f.settings[id] = v
            f.unknown[id] = nil
        }
        return f
    }
}
