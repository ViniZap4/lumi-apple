import Foundation

/// The book settings a local folder carries in `.lumi/book.yaml`, as the
/// body of `PATCH /api/vaults/:vault/settings` (LUMI-248). A port of the
/// TUI's `booklink.SettingsPatch`: linking a local book to a NEW vault takes
/// its templates, folder rules, task statuses, projects model, issue
/// registries and folder styles along. A merge keeps the server's settings.
public enum LinkSettings {
    /// What a key may hold: anything (a scalar or a list of scalars, passed
    /// as is) or an object (a list of objects uses the same shape for each
    /// element) whose keys are listed.
    indirect enum Shape {
        case any
        case object([String: Shape])
    }

    /// The subset the server accepts, key by key (it decodes strictly, so one
    /// unknown key would refuse the whole patch). `issues.seq` (the server
    /// owns the key high-water mark) and `issues.labels` are left out.
    static let shape: [String: Shape] = [
        "timezone": .any,
        "daily": .object(["folder": .any, "format": .any, "template": .any]),
        "templates": .object(["folder": .any]),
        "rules": .object(["folder": .any, "template": .any, "name": .any, "kind": .any, "promote_target": .any]),
        "task_statuses": .object(["symbol": .any, "name": .any, "type": .any, "next": .any, "icon": .any, "tone": .any]),
        "projects": .object(["model": .any, "overview": .any,
                             "folders": .object(["projects": .any, "issues": .any, "cycles": .any, "releases": .any])]),
        "issues": .object(["prefix": .any, "flow_policy": .any, "trail": .any, "follow": .any]),
        "issue_statuses": .object(["id": .any, "name": .any, "category": .any, "default": .any, "icon": .any,
                                   "tone": .any, "step": .any, "to": .any]),
        "issue_types": .object(["id": .any, "name": .any, "level": .any, "default": .any, "icon": .any, "tone": .any]),
        "comments": .object(["heading": .any]),
        "explorer": .object(["folders": .object(["path": .any, "tone": .any, "icon": .any, "inherit": .any])]),
    ]

    public struct Patch: Equatable, Sendable {
        /// The PATCH body (a map).
        public var body: SettingValue
        /// Its top-level keys, sorted.
        public var keys: [String]

        /// The body as compact JSON.
        public var json: Data { Data(body.canonicalJSON().utf8) }
    }

    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public var message: String
        public var description: String { ".lumi/book.yaml: \(message)" }
    }

    public static func fileURL(root: URL) -> URL {
        root.appendingPathComponent(".lumi", isDirectory: true).appendingPathComponent("book.yaml")
    }

    /// Read the folder's `.lumi/book.yaml`. A missing file, or one with no
    /// key the server takes, returns nil; a file that does not parse throws.
    public static func patch(root: URL) throws(ParseError) -> Patch? {
        let url = fileURL(root: root)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { throw ParseError(message: "unreadable") }
        guard let text = String(data: data, encoding: .utf8) else { throw ParseError(message: "not UTF-8") }
        return try patch(yaml: text)
    }

    public static func patch(yaml text: String) throws(ParseError) -> Patch? {
        let doc: SettingValue
        do { doc = try SettingsYAML.parse(text) } catch { throw ParseError(message: "\(error)") }
        guard case let .map(top) = doc else {
            if case .null = doc { return nil }
            throw ParseError(message: "not a map")
        }
        var out: [String: SettingValue] = [:]
        for (key, sh) in shape {
            guard let v = top[key], v != .null else { continue }
            switch sh {
            case .any: out[key] = v
            case let .object(fields):
                if let f = filter(v, fields) { out[key] = f }
            }
        }
        guard !out.isEmpty else { return nil }
        return Patch(body: .map(out), keys: out.keys.sorted())
    }

    /// The keys of `v` the shape names (recursively). `v` is an object or a
    /// list of objects; anything else does not fit and is dropped.
    static func filter(_ v: SettingValue, _ fields: [String: Shape]) -> SettingValue? {
        switch v {
        case let .map(m):
            var o: [String: SettingValue] = [:]
            for (k, sub) in fields {
                guard let val = m[k] else { continue }
                if case let .object(nested) = sub, val != .null {
                    if let f = filter(val, nested) { o[k] = f }
                    continue
                }
                o[k] = val
            }
            return o.isEmpty ? nil : .map(o)
        case let .list(l):
            return .list(l.compactMap { filter($0, fields) })
        default:
            return nil
        }
    }
}
