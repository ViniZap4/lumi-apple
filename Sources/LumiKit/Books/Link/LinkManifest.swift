import Foundation
import CryptoKit

// Client side of "link a local book to a server by uploading it"
// (docs/SPEC-LIVROS-SERVIDORES.md §2): the manifest scan, the resumable job
// file, batching against `POST /api/vaults/:vault/import` and the final
// report. Behaviour-for-behaviour with the TUI's `booklink` package, held to
// the same vectors (`spec/vectors/books-servers`). It holds no user-facing
// copy: the app layer owns the text.

/// Manifest kind of a file.
public enum LinkKind: String, Codable, Sendable, Hashable {
    case note, canvas, file
}

/// Per-file job state (§2.3).
public enum LinkState: String, Codable, Sendable, Hashable {
    case pending, sent, exists, conflict, skipped, failed
}

/// The person's choice for a merge conflict (§2.5, owner decision 1).
public enum LinkResolution: String, Codable, Sendable, Hashable, CaseIterable {
    case keepBoth = "keep_both"
    case keepLocal = "keep_local"
    case keepServer = "keep_server"
    case skip
}

/// Reasons and limits shared with the server (`server/docs/IMPORT.md`).
public enum LinkLimits {
    public static let maxNoteBytes = 4 << 20
    public static let defaultMaxFileMB = 25
    public static let maxBatchNotes = 100
    /// Under the server's 8 MiB of text per request.
    public static let maxBatchBytes = 7 << 20
    public static let growthPercent = 20
}

public enum LinkReason {
    public static let tooLarge = "too_large"
    public static let invalidUTF8 = "invalid_utf8"
    public static let invalidPath = "invalid_path"
    public static let excluded = "excluded"
    public static let vanished = "vanished"
    public static let keepServer = "keep_server"
    public static let unsupported = "unsupported"
    public static let fileExists = "file_exists"
}

/// What a dry run found on the server for an entry.
public struct LinkConflict: Codable, Sendable, Hashable {
    /// `"id"` or `"path"`.
    public var kind: String
    public var otherNoteID: String
    public var otherPath: String

    public init(kind: String, otherNoteID: String = "", otherPath: String = "") {
        self.kind = kind
        self.otherNoteID = otherNoteID
        self.otherPath = otherPath
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case otherNoteID = "other_note_id"
        case otherPath = "other_path"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        otherNoteID = try c.decodeIfPresent(String.self, forKey: .otherNoteID) ?? ""
        otherPath = try c.decodeIfPresent(String.self, forKey: .otherPath) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        if !otherNoteID.isEmpty { try c.encode(otherNoteID, forKey: .otherNoteID) }
        if !otherPath.isEmpty { try c.encode(otherPath, forKey: .otherPath) }
    }
}

/// One file of the manifest and its job state. The JSON shape is the TUI's
/// job file, so a `.lumi/link.json` is portable between clients.
public struct LinkEntry: Codable, Sendable, Hashable {
    public var path: String
    public var kind: LinkKind
    public var sha256: String
    public var size: Int64
    public var noteID: String
    public var key: String
    public var state: LinkState
    public var err: String
    public var mtime: String
    /// The server's last word (created|exists|updated|...).
    public var status: String
    /// Where the server put it (a keep_both copy lands elsewhere).
    public var serverID: String
    public var serverPath: String
    public var epoch: String
    public var conflict: LinkConflict?
    /// The person's choice.
    public var resolution: String
    /// What the server applied.
    public var resolved: String
    /// Non-blocking hint (§3.4); never persisted.
    public var sensitive: Bool

    public init(path: String, kind: LinkKind, sha256: String = "", size: Int64 = 0, noteID: String = "",
                key: String = "", state: LinkState = .pending, err: String = "", mtime: String = "") {
        self.path = path
        self.kind = kind
        self.sha256 = sha256
        self.size = size
        self.noteID = noteID
        self.key = key
        self.state = state
        self.err = err
        self.mtime = mtime
        self.status = ""
        self.serverID = ""
        self.serverPath = ""
        self.epoch = ""
        self.conflict = nil
        self.resolution = ""
        self.resolved = ""
        self.sensitive = false
    }

    public var isNote: Bool { kind == .note || kind == .canvas }

    enum CodingKeys: String, CodingKey {
        case path, kind, sha256, size, key, state, err, mtime, status, epoch, conflict, resolution, resolved
        case noteID = "note_id"
        case serverID = "server_id"
        case serverPath = "server_path"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        kind = try c.decode(LinkKind.self, forKey: .kind)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        noteID = try c.decodeIfPresent(String.self, forKey: .noteID) ?? ""
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        state = try c.decodeIfPresent(LinkState.self, forKey: .state) ?? .pending
        err = try c.decodeIfPresent(String.self, forKey: .err) ?? ""
        mtime = try c.decodeIfPresent(String.self, forKey: .mtime) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        serverID = try c.decodeIfPresent(String.self, forKey: .serverID) ?? ""
        serverPath = try c.decodeIfPresent(String.self, forKey: .serverPath) ?? ""
        epoch = try c.decodeIfPresent(String.self, forKey: .epoch) ?? ""
        conflict = try c.decodeIfPresent(LinkConflict.self, forKey: .conflict)
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution) ?? ""
        resolved = try c.decodeIfPresent(String.self, forKey: .resolved) ?? ""
        sensitive = false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(kind, forKey: .kind)
        try c.encode(sha256, forKey: .sha256)
        try c.encode(size, forKey: .size)
        if !noteID.isEmpty { try c.encode(noteID, forKey: .noteID) }
        try c.encode(key, forKey: .key)
        try c.encode(state, forKey: .state)
        if !err.isEmpty { try c.encode(err, forKey: .err) }
        if !mtime.isEmpty { try c.encode(mtime, forKey: .mtime) }
        if !status.isEmpty { try c.encode(status, forKey: .status) }
        if !serverID.isEmpty { try c.encode(serverID, forKey: .serverID) }
        if !serverPath.isEmpty { try c.encode(serverPath, forKey: .serverPath) }
        if !epoch.isEmpty { try c.encode(epoch, forKey: .epoch) }
        try c.encodeIfPresent(conflict, forKey: .conflict)
        if !resolution.isEmpty { try c.encode(resolution, forKey: .resolution) }
        if !resolved.isEmpty { try c.encode(resolved, forKey: .resolved) }
    }
}

/// The scan result.
public struct LinkManifest: Sendable {
    public var entries: [LinkEntry]
    /// Files left out silently (hidden, unsupported types).
    public var ignored: Int

    public init(entries: [LinkEntry] = [], ignored: Int = 0) {
        self.entries = entries
        self.ignored = ignored
    }

    /// Re-mark pending attachments against the server's real limit
    /// (`max_file_mb` of `GET /api/info`) once it is known.
    public mutating func applyFileLimit(maxMB: Int) {
        guard maxMB > 0 else { return }
        let limit = Int64(maxMB) << 20
        for i in entries.indices where entries[i].kind == .file && entries[i].state == .pending && entries[i].size > limit {
            entries[i].state = .skipped
            entries[i].err = LinkReason.tooLarge
        }
    }
}

/// What a disclosure shows (§3.4).
public struct LinkTotals: Sendable, Equatable {
    public var notes = 0
    public var canvases = 0
    public var files = 0
    public var bytes: Int64 = 0
    public var skipped = 0
    public var largest: [LinkEntry] = []
    public var topFolders: [String] = []
    public var sensitive: [LinkEntry] = []

    public var count: Int { notes + canvases + files }
}

public enum LinkScan {
    /// Walk `root` (no network) and build the manifest: notes (`*.md`,
    /// `*.canvas`) and allow-listed attachments, skipping dotfiles and
    /// dot-folders (`.git`, `.obsidian`, `.trash`, `.lumi`), symlinks and
    /// conflict copies. Sorted by path (UTF-8 bytes), so every client builds
    /// the same manifest for the same folder.
    public static func scan(root: URL, maxFileBytes: Int64 = 0, newKey: @Sendable () -> String = { ULID.make() }) throws -> LinkManifest {
        let limit = maxFileBytes > 0 ? maxFileBytes : Int64(LinkLimits.defaultMaxFileMB) << 20
        var m = LinkManifest()
        let fm = FileManager.default
        func walk(_ dir: URL, _ prefix: String) throws {
            let items = try fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                             .fileSizeKey, .contentModificationDateKey],
                options: [])
            for url in items {
                let name = url.lastPathComponent
                let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                                         .fileSizeKey, .contentModificationDateKey])
                let isLink = v.isSymbolicLink ?? false
                let isDir = (v.isDirectory ?? false) && !isLink
                if name.hasPrefix(".") {
                    if !isDir { m.ignored += 1 }
                    continue
                }
                if isDir {
                    try walk(url, prefix + name + "/")
                    continue
                }
                guard v.isRegularFile ?? false, !isLink else { m.ignored += 1; continue }
                let rel = prefix + name
                let lower = rel.lowercased()
                let kind: LinkKind
                if lower.hasSuffix(".md") {
                    kind = .note
                } else if lower.hasSuffix(".canvas") {
                    kind = .canvas
                } else if AttachmentKind.isAllowed(rel) && !isConflictCopy(rel) {
                    kind = .file
                } else {
                    m.ignored += 1
                    continue
                }
                let mtime = v.contentModificationDate.map(isoUTC) ?? ""
                var e = LinkEntry(path: rel, kind: kind, size: Int64(v.fileSize ?? 0), key: newKey(), mtime: mtime)
                if !validRelPath(rel) {
                    e.state = .skipped
                    e.err = LinkReason.invalidPath
                    m.entries.append(e)
                    continue
                }
                if e.isNote {
                    guard let data = try? Data(contentsOf: url) else {
                        e.state = .failed
                        e.err = "unreadable"
                        m.entries.append(e)
                        continue
                    }
                    e.sha256 = sha256Hex(data)
                    e.size = Int64(data.count)
                    if data.count > LinkLimits.maxNoteBytes {
                        e.state = .skipped
                        e.err = LinkReason.tooLarge
                    } else if data.contains(0) || String(data: data, encoding: .utf8) == nil {
                        e.state = .skipped
                        e.err = LinkReason.invalidUTF8
                    } else if let text = String(data: data, encoding: .utf8) {
                        e.noteID = noteID(path: rel, content: text)
                        e.sensitive = sensitiveHint(path: rel, content: text)
                    }
                } else {
                    if let h = hashFile(url) {
                        e.sha256 = h
                    } else {
                        e.state = .failed
                        e.err = "unreadable"
                    }
                    if e.state == .pending && e.size > limit {
                        e.state = .skipped
                        e.err = LinkReason.tooLarge
                    }
                    e.sensitive = sensitiveRE(rel)
                }
                m.entries.append(e)
            }
        }
        try walk(root, "")
        m.entries.sort { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }
        return m
    }

    // MARK: Rules

    static func isConflictCopy(_ rel: String) -> Bool {
        (rel as NSString).lastPathComponent.contains(".conflict-")
    }

    /// Client mirror of the server's path rules: no empty or dot-prefixed
    /// segment, no backslash or control character.
    static func validRelPath(_ p: String) -> Bool {
        if p.isEmpty || p.utf8.count > 1024 || p.hasPrefix("/") { return false }
        for s in p.unicodeScalars where s == "\\" || s.properties.generalCategory == .control { return false }
        for seg in p.split(separator: "/", omittingEmptySubsequences: false) {
            if seg.isEmpty || seg.hasPrefix(".") || seg.trimmingCharacters(in: .whitespacesAndNewlines) != String(seg) {
                return false
            }
        }
        return true
    }

    /// The YAML block of a markdown file ("" when none).
    static func frontmatterBlock(_ content: String) -> String {
        guard content.hasPrefix("---\n") || content.hasPrefix("---\r\n") else { return "" }
        // UTF-16 offsets: a "\r\n" is one Character in Swift, never equal to "\n".
        let ns = content as NSString
        var offset = ns.range(of: "\n").location + 1
        let start = offset
        while offset < ns.length {
            let nl = ns.range(of: "\n", range: NSRange(location: offset, length: ns.length - offset))
            let lineEnd = nl.location == NSNotFound ? ns.length : nl.location
            let line = ns.substring(with: NSRange(location: offset, length: lineEnd - offset)).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line == "---" { return ns.substring(with: NSRange(location: start, length: offset - start)) }
            if nl.location == NSNotFound { break }
            offset = lineEnd + 1
        }
        return ""
    }

    /// The id the server will give a file: the frontmatter `id`, else the
    /// path-derived one (a canvas is its path; a note the slug of its path
    /// without `.md`). The server's answer replaces this guess.
    public static func noteID(path rel: String, content: String) -> String {
        if rel.lowercased().hasSuffix(".canvas") { return rel }
        let fm = frontmatterBlock(content)
        if !fm.isEmpty, let id = FrontmatterParser.parse(fm).id?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
            return id
        }
        let ext = (rel as NSString).pathExtension
        let stem = ext.isEmpty ? rel : String(rel.dropLast(ext.count + 1))
        return slug(stem)
    }

    static func slug(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var dash = true
        for u in s.lowercased().unicodeScalars {
            let cat = u.properties.generalCategory
            let letter = [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter].contains(cat)
            if letter || cat == .decimalNumber {
                out.append(u)
                dash = false
            } else if !dash {
                out.append("-")
                dash = true
            }
        }
        var r = String(out)
        while r.hasPrefix("-") { r.removeFirst() }
        while r.hasSuffix("-") { r.removeLast() }
        return r.isEmpty ? "note" : r
    }

    /// Whether a markdown file already carries an `id`.
    public static func hasFrontmatterID(_ content: String) -> Bool {
        let fm = frontmatterBlock(content)
        guard !fm.isEmpty else { return false }
        return FrontmatterParser.parse(fm).id != nil
            || fm.split(separator: "\n").contains { $0.hasPrefix("id:") }
    }

    /// `content` with `id: <id>` added to its frontmatter (a new block when
    /// there is none). Everything else is preserved byte for byte.
    public static func withID(_ content: String, id: String) -> String {
        let nl = content.contains("\r\n") ? "\r\n" : "\n"
        if !frontmatterBlock(content).isEmpty, let first = content.firstIndex(of: "\n") {
            let i = content.index(after: first)
            return String(content[..<i]) + "id: " + id + nl + String(content[i...])
        }
        return "---" + nl + "id: " + id + nl + "---" + nl + nl + content
    }

    static func sensitiveRE(_ s: String) -> Bool {
        let l = s.lowercased()
        return ["senha", "password", "token", "cpf", "chave"].contains { l.contains($0) }
    }

    static func sensitiveHint(path: String, content: String) -> Bool {
        if sensitiveRE(path) { return true }
        let fm = frontmatterBlock(content)
        return !fm.isEmpty && sensitiveRE(fm)
    }

    // MARK: Totals and the disclosure rule

    /// Counts what would be sent (skipped entries are not).
    public static func totals(_ entries: [LinkEntry]) -> LinkTotals {
        var t = LinkTotals()
        var folders = Set<String>()
        var sendable: [LinkEntry] = []
        for e in entries {
            if e.state == .skipped { t.skipped += 1; continue }
            switch e.kind {
            case .note: t.notes += 1
            case .canvas: t.canvases += 1
            case .file: t.files += 1
            }
            t.bytes += e.size
            sendable.append(e)
            if let i = e.path.firstIndex(of: "/"), i != e.path.startIndex { folders.insert(String(e.path[..<i])) }
            if e.sensitive { t.sensitive.append(e) }
        }
        t.largest = Array(sendable.enumerated().sorted { a, b in
            a.element.size != b.element.size ? a.element.size > b.element.size : a.offset < b.offset
        }.map(\.element).prefix(5))
        t.topFolders = folders.sorted()
        return t
    }

    /// The §3.4 re-prompt rule: never accepted, a different server, growth of
    /// more than 20 percent in files or bytes, or a new top-level folder.
    /// `prevFolders` nil means unknown (only the counts are compared).
    public static func needsDisclosure(accepted: Bool, sameServer: Bool, prevFiles: Int, prevBytes: Int64,
                                       totals t: LinkTotals, prevFolders: [String]? = nil) -> Bool {
        if !accepted || !sameServer { return true }
        if grew(Int64(prevFiles), Int64(t.count)) || grew(prevBytes, t.bytes) { return true }
        if let prev = prevFolders {
            let known = Set(prev)
            if t.topFolders.contains(where: { !known.contains($0) }) { return true }
        }
        return false
    }

    static func grew(_ prev: Int64, _ now: Int64) -> Bool {
        if prev <= 0 { return now > 0 }
        return now * 100 > prev * Int64(100 + LinkLimits.growthPercent)
    }

    // MARK: Helpers

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func hashFile(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isoUTC(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }
}
