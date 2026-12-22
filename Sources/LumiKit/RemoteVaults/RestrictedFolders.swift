import Foundation

// Restricted folders on the Apple client (SPEC-ENTERPRISE §8, wave E5):
// the server hides notes the caller cannot see (they are simply absent
// from every list), so the client only has to say which folders it can
// see are restricted: a lock as the folder's kind icon. The rules come
// from `GET /api/vaults/:vault/folders` (the rules the caller can see,
// §8.9); a note may also carry `restricted` / `folder_level` (read
// defensively: the E5 wire was not final when this was written). A server
// without restricted folders sends neither, and nothing changes.

/// One folder rule the caller can see (§8.2, §8.9).
public struct RestrictedFolderRule: Decodable, Sendable, Equatable, Hashable {
    /// The folder path, ending in `/` (`RH/`, `RH/Salários/`).
    public let prefix: String
    /// Always true in v1 (§8.2); a rule that says false draws no lock.
    public let restricted: Bool
    /// The caller's level at the prefix (`read|write`), when sent.
    public let level: String?

    enum CodingKeys: String, CodingKey {
        case prefix, restricted, level
        case folderLevel = "folder_level"
    }

    public init(prefix: String, restricted: Bool = true, level: String? = nil) {
        self.prefix = prefix
        self.restricted = restricted
        self.level = level
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prefix = try c.decode(String.self, forKey: .prefix)
        restricted = (try? c.decodeIfPresent(Bool.self, forKey: .restricted)) ?? true
        level = (try? c.decodeIfPresent(String.self, forKey: .level)) ?? (try? c.decodeIfPresent(String.self, forKey: .folderLevel)) ?? nil
    }
}

/// `GET /api/vaults/:vault/folders`, tolerant of the envelope: a bare
/// array, or `{folders|rules|items: [...]}`. Entries that do not decode
/// (no `prefix`) are skipped, never fatal.
public struct RestrictedFolderRuleList: Decodable, Sendable, Equatable {
    public let rules: [RestrictedFolderRule]

    public init(rules: [RestrictedFolderRule]) { self.rules = rules }

    private struct Lossy: Decodable {
        let rule: RestrictedFolderRule?
        init(from decoder: Decoder) throws { rule = try? RestrictedFolderRule(from: decoder) }
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        if let arr = try? decoder.singleValueContainer().decode([Lossy].self) {
            rules = arr.compactMap(\.rule)
            return
        }
        let c = try decoder.container(keyedBy: Key.self)
        for k in ["folders", "rules", "items"] {
            if let arr = try? c.decode([Lossy].self, forKey: Key(stringValue: k)) {
                rules = arr.compactMap(\.rule)
                return
            }
        }
        rules = []
    }
}

public enum RestrictedFolders {
    /// `fold(p) = lower(NFC(p))` (§8.3), without the trailing `/`.
    public static func fold(_ p: String) -> String {
        let t = p.hasSuffix("/") ? String(p.dropLast()) : p
        return t.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The folded folder paths that draw a lock: every restricted rule's
    /// prefix; without rules (an older E5 wire, a caller the route
    /// refuses), the topmost folders whose visible notes all say
    /// `restricted` — the safest reading of a per-note flag, which never
    /// names a folder the caller cannot see.
    public static func locked(rules: [RestrictedFolderRule], notes: [RemoteNote]) -> Set<String> {
        // a rule the caller holds at `none` draws no lock (web / TUI parity)
        let fromRules = Set(rules.filter { $0.restricted && $0.level?.lowercased() != "none" }.map { fold(NoteTree.normalizePath($0.prefix)) }.filter { !$0.isEmpty })
        if !fromRules.isEmpty || !notes.contains(where: { $0.restricted == true }) { return fromRules }
        // per folder: does every note under it (recursively) say restricted?
        var all: [String: Bool] = [:]
        for n in notes {
            var dir = NoteTree.dirOf(NoteTree.normalizePath(n.path))
            while dir != NoteTree.root {
                let k = fold(dir)
                all[k] = (all[k] ?? true) && n.restricted == true
                dir = NoteTree.dirOf(dir)
            }
        }
        var out = Set<String>()
        for (dir, every) in all where every {
            // topmost: no ancestor already all-restricted
            var parent = NoteTree.dirOf(dir)
            var covered = false
            while parent != NoteTree.root {
                if all[parent] == true { covered = true; break }
                parent = NoteTree.dirOf(parent)
            }
            if !covered { out.insert(dir) }
        }
        return out
    }

    /// Whether the folder at `path` (book-relative, no trailing `/`) is a
    /// restricted folder.
    public static func isLocked(_ path: String, in locked: Set<String>) -> Bool {
        guard !locked.isEmpty, !path.isEmpty else { return false }
        return locked.contains(fold(NoteTree.normalizePath(path)))
    }

    /// The lock drawn as a restricted folder's kind icon (SF Symbol) and
    /// its tone name (SPEC-CORES-TIPOS §2: a tone, never a colour).
    public static let lockSymbol = "lock"
    public static let lockTone = "warning"
}

extension LumiAPIClient {
    /// `GET /api/vaults/:vault/folders` (§8.9): the rules the caller can
    /// see. `[]` when the server has no restricted folders (404, `422`,
    /// `403`: the lock is decoration, never a reason to fail the book).
    public func folderRules(vaultID: UUID) async -> [RestrictedFolderRule] {
        do {
            let list: RestrictedFolderRuleList = try await request(
                method: "GET", path: "/api/vaults/\(vaultID.uuidString.lowercased())/folders",
                body: nil as EmptyBody?, requireToken: true)
            FolderRoutes.saw(baseURL)
            return list.rules
        } catch {
            if FolderRoutes.isAnswer(error) { FolderRoutes.saw(baseURL) }
            return []
        }
    }
}

private struct FolderRenameRequest: Encodable, Sendable {
    let from: String
    let to: String
}

extension LumiAPIClient {
    /// Whether the server has restricted-folder routes (E5): only a 404 /
    /// 405 / 501 on `GET …/folders` itself means an older server.
    public func hasFolderRoutes(vaultID: UUID) async -> Bool {
        do {
            let _: EmptyResponse = try await request(
                method: "GET", path: "/api/vaults/\(vaultID.uuidString.lowercased())/folders",
                body: nil as EmptyBody?, requireToken: true)
            FolderRoutes.saw(baseURL)
            return true
        } catch {
            if FolderRoutes.isAnswer(error) { FolderRoutes.saw(baseURL) }
            switch error {
            case .server(404, _, _), .server(405, _, _), .server(501, _, _),
                 .invalidResponse(404), .invalidResponse(405), .invalidResponse(501): return false
            default: return true
            }
        }
    }

    /// `POST /api/vaults/:vault/folders/rename {from, to}` (E5): moves the
    /// folder's notes and its rules in one transaction. Every refusal is
    /// thrown (`RestrictedFolders.renameMessage` words it); a 404 here
    /// means nothing to move, never an older server.
    public func renameFolder(vaultID: UUID, from: String, to: String) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(
            method: "POST", path: "/api/vaults/\(vaultID.uuidString.lowercased())/folders/rename",
            body: FolderRenameRequest(from: from, to: to), requireToken: true)
    }
}

public extension RestrictedFolders {
    /// The person-facing text of a restricted-folder refusal, nil for any
    /// other error: `folder_declassify` (moving a note out of a restriction
    /// needs `folder.manage`) and `folder_denied`.
    static func message(for error: Error) -> String? {
        guard let e = error as? LumiAPIError, case let .server(403, code, _) = e else { return nil }
        switch code {
        case "folder_declassify": return L("explorer.error.folder_declassify")
        case "folder_denied": return L("explorer.error.folder_denied")
        default: return nil
        }
    }

    /// The text of a refused folder rename / move (`POST …/folders/rename`,
    /// final codes): the restricted-folder refusals, 404 "nothing to move",
    /// the 409s and 422; nil for anything else (the generic text).
    static func renameMessage(for error: Error) -> String? {
        if let m = message(for: error) { return m }
        guard let e = error as? LumiAPIError else { return nil }
        switch e {
        case .server(404, _, _), .invalidResponse(404): return L("explorer.error.folder_nothing")
        case let .server(409, code, _):
            switch code {
            case "folder_has_files": return L("explorer.error.folder_has_files")
            case "rule_exists": return L("explorer.error.folder_rule_exists")
            default: return L("explorer.error.folder_conflict")
            }
        case .server(422, _, _): return L("explorer.error.invalid_folder")
        default: return nil
        }
    }

    /// The new path of `path` when folder `from` becomes `to` (nil: not under it).
    static func movedPath(_ path: String, from: String, to: String) -> String? {
        let p = NoteTree.normalizePath(path), f = NoteTree.normalizePath(from), t = NoteTree.normalizePath(to)
        guard !f.isEmpty, p.hasPrefix(f + "/") else { return nil }
        return (t.isEmpty ? "" : t + "/") + p.dropFirst(f.count + 1)
    }
}
