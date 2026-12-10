import CryptoKit
import Foundation

// MARK: - Server surface

/// Failures a mirror pass tells apart.
public enum FolderMirrorError: Error, Equatable, Sendable {
    /// `410 resync_required` on `/changes`; `head` is the vault head read
    /// before relisting.
    case resyncRequired(head: Int64)
    /// The server refused this one request (a 4xx other than 401, 408, 410
    /// and 429): retrying the whole pass cannot fix it.
    case refused(status: Int, code: String?)
    case unauthorized
    /// Network, 5xx, 408, 429: the pass stops and keeps its cursor.
    case transient(String)
}

/// What a mirror pass needs from the server. The real one wraps the
/// account's `LumiAPIClient`; tests use an in-memory fake.
public protocol FolderMirrorAPI: Sendable {
    func changes(after: Int64, limit: Int) async throws(FolderMirrorError) -> VaultChangesResponse
    func allNotes() async throws(FolderMirrorError) -> [RemoteNote]
    /// `GET .../notes/:id/content`: the live body plus the frontmatter map.
    func noteContent(_ id: String) async throws(FolderMirrorError) -> RemoteNoteContent
    /// `POST .../import` (SPEC-LIVROS-SERVIDORES §2.4).
    func importNotes(_ request: LinkImportRequest) async throws(FolderMirrorError) -> LinkImportResponse
}

/// `FolderMirrorAPI` over a signed-in account's client.
public struct LumiFolderMirrorAPI: FolderMirrorAPI {
    public let client: LumiAPIClient
    public let vaultID: UUID

    public init(client: LumiAPIClient, vaultID: UUID) {
        self.client = client
        self.vaultID = vaultID
    }

    public func changes(after: Int64, limit: Int) async throws(FolderMirrorError) -> VaultChangesResponse {
        do {
            return try await client.vaultChanges(vaultID: vaultID, after: after, limit: limit)
        } catch {
            guard error.isResyncRequired else { throw Self.map(error) }
        }
        // Record the head FIRST, then relist (SPEC-LIVROS §3.5).
        let head: Int64
        do { head = try await client.vaultDetail(id: vaultID).head ?? 0 } catch { throw Self.map(error) }
        throw .resyncRequired(head: head)
    }

    public func allNotes() async throws(FolderMirrorError) -> [RemoteNote] {
        var all: [RemoteNote] = []
        var offset = 0
        let size = 200
        while true {
            let page: RemoteNoteListResponse
            do { page = try await client.listNotes(vaultID: vaultID, limit: size, offset: offset) } catch { throw Self.map(error) }
            all.append(contentsOf: page.notes)
            if page.notes.count < size { return all }
            offset += page.notes.count
        }
    }

    public func noteContent(_ id: String) async throws(FolderMirrorError) -> RemoteNoteContent {
        do { return try await client.getNoteContent(vaultID: vaultID, noteID: id) } catch { throw Self.map(error) }
    }

    public func importNotes(_ request: LinkImportRequest) async throws(FolderMirrorError) -> LinkImportResponse {
        do {
            return try await LumiLinkAPI(client: client).importBatch(vaultID: vaultID.uuidString.lowercased(), request)
        } catch {
            switch error {
            case .unauthorized: throw .unauthorized
            case let .http(status, _, code): throw Self.classify(status, code)
            default: throw .transient("\(error)")
            }
        }
    }

    static func map(_ error: LumiAPIError) -> FolderMirrorError {
        switch error {
        case .unauthorized, .accountLocked: return .unauthorized
        case let .server(status, code, _): return classify(status, code)
        case let .invalidResponse(status): return classify(status, nil)
        case let .network(m), let .decoding(m): return .transient(m)
        }
    }

    static func classify(_ status: Int, _ code: String?) -> FolderMirrorError {
        switch status {
        case 401: return .unauthorized
        case 408, 410, 429: return .transient("HTTP \(status)")
        case 400..<500: return .refused(status: status, code: code)
        default: return .transient("HTTP \(status)")
        }
    }
}

// MARK: - Cache

/// Per-book mirror state that must NOT live in books.yaml (SPEC-LIVROS
/// §4.2) nor in the notes folder: the cursor and the body hash of every
/// note this client last wrote into the folder, the basis of the "never
/// overwrite a locally-modified note" rule. The same shape as the TUI's
/// `feed.BookCache` (`<Caches>/lumi/books/<id>.mirror.json`, 0600), plus
/// `held`: new local files the server would not take as they are.
public struct FolderMirrorCache: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        /// Relative to the book folder.
        public var path: String
        /// sha256 of the trimmed body (frontmatter excluded).
        public var hash: String
    }

    public struct Stuck: Codable, Sendable, Equatable {
        public var path: String
        public var title: String?
        public var kind: String?
        public var error: String
    }

    public var vaultID: String
    /// The cursor is per server (SPEC-LIVROS §2.4.5).
    public var serverURL: String
    public var cursor: Int64 = 0
    public var lastSyncedAt: Date?
    public var notes: [String: Entry] = [:]
    /// Notes the server listed but refused to serve: the cursor moves past
    /// them so one bad note never freezes the mirror; every pass retries
    /// them first (LUMI-254).
    public var stuck: [String: Stuck]?
    /// Local new files the import refused or found in conflict, by path →
    /// sha256 of the bytes then. Reported, never retried in a loop; a
    /// change to the file sends it again (§3.3).
    public var held: [String: String]?

    enum CodingKeys: String, CodingKey {
        case vaultID = "vault_id", serverURL = "server_url", cursor, lastSyncedAt = "last_synced_at", notes, stuck, held
    }

    public init(vaultID: String, serverURL: String) {
        self.vaultID = vaultID
        self.serverURL = serverURL
    }

    public static func fileURL(dir: URL, bookID: String) -> URL {
        dir.appendingPathComponent(bookID + ".mirror.json")
    }

    /// A missing or unreadable file yields a fresh cache (cursor 0 = full
    /// reconcile): the cache is derived data. A different vault or server
    /// starts over but keeps the note hashes (the files did not change).
    public static func load(dir: URL, bookID: String, vaultID: String, serverURL: String) -> FolderMirrorCache {
        var fresh = FolderMirrorCache(vaultID: vaultID, serverURL: serverURL)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL(dir: dir, bookID: bookID)),
              let disk = try? dec.decode(FolderMirrorCache.self, from: data) else { return fresh }
        if disk.vaultID != vaultID || disk.serverURL != serverURL {
            fresh.notes = disk.notes
            return fresh
        }
        return disk
    }

    /// Atomic write at 0600.
    public func save(dir: URL, bookID: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = Self.fileURL(dir: dir, bookID: bookID)
        try enc.encode(self).write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: - Mirror

/// One pass summary.
public struct FolderMirrorStats: Sendable, Equatable {
    public var written = 0
    public var deleted = 0
    public var moved = 0
    /// New local files sent through `POST .../import`.
    public var sent = 0
    /// Local files found identical on the server and recorded as synced.
    public var adopted = 0
    /// Locally-modified notes left alone (relative paths).
    public var dirty: [String] = []
    /// Notes the server refused to serve (kept in `stuck`).
    public var refused: [String] = []
    /// New local files the server would not take (kept in `held`).
    public var held: [String] = []

    public init() {}

    public var changedFolder: Bool { written + deleted + moved > 0 }
}

/// Keeps a bound book's local folder in step with its server vault
/// (LUMI-254; SPEC-LIVROS §6 T3, SPEC-LIVROS-SERVIDORES §3.3). A port of the
/// TUI's `feed.Mirror` + `CatchUp` in its pull-only form:
///
/// - Server → folder: `/changes` from the mirror's own cursor (full relist on
///   `410`). A note is overwritten only when CLEAN: its local body hashes to
///   what this client last wrote. A dirty note is left alone; when its body
///   already equals the server's, it is adopted as clean. A tombstone removes
///   only a clean file. A note the server refuses goes to `stuck` and is
///   retried next pass; it never stops the rest.
/// - Folder → server: only NEW files (an id the server does not know) go
///   through `POST .../import` with `keep_both`, after a dry run; edits to
///   existing notes are never pushed by the mirror (the editor's sync owns
///   that), so it never writes a note's text on the server.
public final class FolderMirror {
    public static let pageSize = 500

    public let root: URL
    public let api: any FolderMirrorAPI
    public private(set) var cache: FolderMirrorCache
    /// Send new local files (false for read-only access).
    public let sendNew: Bool

    /// note id → book-relative path.
    private var index: [String: String]?

    public init(root: URL, api: any FolderMirrorAPI, cache: FolderMirrorCache, sendNew: Bool = true) {
        self.root = root.standardizedFileURL
        self.api = api
        self.cache = cache
        self.sendNew = sendNew
    }

    /// One pass off the caller's actor. Returns the cache as far as it got
    /// (always save it) and the outcome.
    public static func pass(root: URL, api: any FolderMirrorAPI, cache: FolderMirrorCache,
                            sendNew: Bool = true) async -> (FolderMirrorCache, Result<FolderMirrorStats, FolderMirrorError>) {
        let m = FolderMirror(root: root, api: api, cache: cache, sendNew: sendNew)
        do {
            let stats = try await m.run()
            return (m.cache, .success(stats))
        } catch {
            return (m.cache, .failure(error))
        }
    }

    public func run() async throws(FolderMirrorError) -> FolderMirrorStats {
        var st = FolderMirrorStats()
        try await catchUp(&st)
        if sendNew { try await sendNewFiles(&st) }
        cache.lastSyncedAt = Date()
        return st
    }

    // MARK: Catch-up

    func catchUp(_ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        for (id, s) in cache.stuck ?? [:] {
            try await apply(RemoteNote(id: id, vaultID: UUID(), path: s.path, title: s.title ?? "", createdAt: nil, updatedAt: nil, kind: s.kind), &st)
        }
        var resyncs = 0
        while true {
            let page: VaultChangesResponse
            do {
                page = try await api.changes(after: cache.cursor, limit: Self.pageSize)
            } catch {
                guard case let .resyncRequired(head) = error else { throw error }
                resyncs += 1
                if resyncs > 1 { throw .transient("changes: 410 again right after a resync") }
                let notes = try await api.allNotes()
                let live = Set(notes.map(\.id))
                for n in notes { try await apply(n, &st) }
                for id in (cache.stuck ?? [:]).keys where !live.contains(id) { cache.stuck?[id] = nil }
                for id in cache.notes.keys where !live.contains(id) { applyDelete(id, &st) }
                cache.cursor = head
                continue
            }
            for n in page.notes { try await apply(n, &st) }
            for d in page.deleted {
                cache.stuck?[d.id] = nil
                applyDelete(d.id, &st)
            }
            // File entries (attachments) advance the cursor too.
            var next = max(cache.cursor, page.maxSeq ?? cache.cursor)
            if !page.more, page.head > next { next = page.head }
            if page.more, next <= cache.cursor { throw .transient("changes: more=true without progress") }
            cache.cursor = next
            if !page.more { break }
        }
        if cache.stuck?.isEmpty == true { cache.stuck = nil }
    }

    /// Apply one note; a per-note refusal is recorded as stuck.
    private func apply(_ n: RemoteNote, _ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        do {
            try await applyNote(n, &st)
            cache.stuck?[n.id] = nil
        } catch {
            guard case let .refused(status, code) = error else { throw error }
            var stuck = cache.stuck ?? [:]
            stuck[n.id] = .init(path: n.path, title: n.title, kind: n.kind, error: code ?? "HTTP \(status)")
            cache.stuck = stuck
            st.refused.append(n.path)
        }
    }

    func applyNote(_ rn: RemoteNote, _ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        buildIndex()
        guard var dest = Self.safeRel(rn.path) else { throw .refused(status: 400, code: "unsafe_path") }
        let localRel = index?[rn.id]
        let localText = localRel.flatMap(read)
        if let lr = localRel, let lt = localText, !isClean(rn.id, text: lt, rel: lr) {
            let c = try await api.noteContent(rn.id)
            if Self.bodyHash(c.body) == Self.bodyHash(Self.body(of: lt, rel: lr)) {
                // Same text with no record: adopt it as clean.
                record(rn.id, lr, body: c.body)
            } else {
                // Local edits (and maybe server edits too): never clobber.
                // Pushing them is the editor sync's job, not the mirror's.
                st.dirty.append(lr)
            }
            return
        }
        let c = try await api.noteContent(rn.id)
        let text = Self.fileText(c, path: dest, local: localText)
        if let lr = localRel, localText != nil {
            if lr != dest {
                if exists(dest) {
                    dest = lr // target taken by another file: update in place
                } else if move(lr, to: dest) {
                    st.moved += 1
                } else {
                    dest = lr
                }
            }
            guard let wrote = writeIfChanged(dest, text) else { throw .refused(status: 0, code: "write_failed") }
            if wrote { st.written += 1 }
        } else {
            if exists(dest) {
                // An unrelated local file sits at the path: never clobber.
                st.dirty.append(dest)
                return
            }
            guard writeIfChanged(dest, text) != nil else { throw .refused(status: 0, code: "write_failed") }
            st.written += 1
        }
        index?[rn.id] = dest
        record(rn.id, dest, body: c.body)
    }

    func applyDelete(_ id: String, _ st: inout FolderMirrorStats) {
        buildIndex()
        guard let rel = index?[id] else { cache.notes[id] = nil; return }
        guard let text = read(rel) else { index?[id] = nil; cache.notes[id] = nil; return }
        if !isClean(id, text: text, rel: rel) {
            st.dirty.append(rel) // now a local-only note
            cache.notes[id] = nil
            return
        }
        try? FileManager.default.removeItem(at: url(rel))
        index?[id] = nil
        cache.notes[id] = nil
        st.deleted += 1
    }

    // MARK: New local files (§3.3)

    func sendNewFiles(_ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        guard let manifest = try? LinkScan.scan(root: root) else { return }
        buildIndex()
        let knownPaths = Set(cache.notes.values.map(\.path))
        let stuckIDs = Set((cache.stuck ?? [:]).keys)
        var held = cache.held ?? [:]
        // A held file that changed or went away is forgotten (sent again).
        let present = Dictionary(manifest.entries.map { ($0.path, $0.sha256) }, uniquingKeysWith: { a, _ in a })
        for (p, sha) in held where present[p] != sha { held[p] = nil }
        var candidates: [(entry: LinkEntry, note: LinkImportNote)] = []
        for e in manifest.entries where e.isNote && e.state == .pending {
            if knownPaths.contains(e.path) || cache.notes[e.noteID] != nil || stuckIDs.contains(e.noteID) { continue }
            if held[e.path] != nil { continue }
            guard let text = read(e.path) else { continue }
            let key = "mirror-" + String(Self.sha256Hex(Data((cache.vaultID + "\n" + e.path + "\n" + e.sha256).utf8)).prefix(40))
            candidates.append((e, LinkImportNote(key: key, path: e.path, content: text, mtime: e.mtime)))
        }
        defer { cache.held = held.isEmpty ? nil : held }
        for batch in Self.batches(candidates) {
            // Dry run first: only notes the server would CREATE as they are
            // are sent; an id or path conflict is never turned into a copy
            // behind the person's back.
            let dry: LinkImportResponse
            do {
                dry = try await api.importNotes(LinkImportRequest(job: "mirror", dryRun: true, onConflict: "keep_both",
                                                                  notes: batch.map(\.note)))
            } catch {
                guard case .refused = error else { throw error }
                for c in batch { held[c.entry.path] = c.entry.sha256; st.held.append(c.entry.path) }
                continue
            }
            let byKey = Dictionary(dry.results.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            var send: [(entry: LinkEntry, note: LinkImportNote)] = []
            for c in batch {
                let r = byKey[c.note.key]
                if r?.status == "created", r?.conflict == nil, r?.resolution ?? "" == "" {
                    send.append(c)
                } else if r?.status == "exists", let r, r.path.isEmpty || r.path == c.entry.path {
                    record(r.noteID.isEmpty ? c.entry.noteID : r.noteID, c.entry.path, body: Self.body(of: c.note.content, rel: c.entry.path))
                    st.adopted += 1
                } else {
                    held[c.entry.path] = c.entry.sha256
                    st.held.append(c.entry.path)
                }
            }
            guard !send.isEmpty else { continue }
            let real: LinkImportResponse
            do {
                real = try await api.importNotes(LinkImportRequest(job: "mirror", dryRun: false, onConflict: "keep_both",
                                                                   notes: send.map(\.note)))
            } catch {
                guard case .refused = error else { throw error }
                for c in send { held[c.entry.path] = c.entry.sha256; st.held.append(c.entry.path) }
                continue
            }
            let got = Dictionary(real.results.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for c in send {
                guard let r = got[c.note.key], r.status == "created" || r.status == "exists",
                      r.path.isEmpty || r.path == c.entry.path else {
                    // Landed elsewhere (a race made it a keep_both copy) or
                    // refused: the next catch-up brings the copy down.
                    held[c.entry.path] = c.entry.sha256
                    st.held.append(c.entry.path)
                    continue
                }
                let id = r.noteID.isEmpty ? c.entry.noteID : r.noteID
                index?[id] = c.entry.path
                record(id, c.entry.path, body: Self.body(of: c.note.content, rel: c.entry.path))
                st.sent += 1
            }
        }
    }

    static func batches(_ items: [(entry: LinkEntry, note: LinkImportNote)]) -> [[(entry: LinkEntry, note: LinkImportNote)]] {
        var out: [[(entry: LinkEntry, note: LinkImportNote)]] = []
        var cur: [(entry: LinkEntry, note: LinkImportNote)] = []
        var bytes = 0
        for it in items {
            let n = it.note.content.utf8.count
            if !cur.isEmpty, cur.count >= LinkLimits.maxBatchNotes || bytes + n > LinkLimits.maxBatchBytes {
                out.append(cur)
                cur = []
                bytes = 0
            }
            cur.append(it)
            bytes += n
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: Clean / dirty

    func isClean(_ id: String, text: String, rel: String) -> Bool {
        guard let e = cache.notes[id] else { return false }
        return e.hash == Self.bodyHash(Self.body(of: text, rel: rel))
    }

    private func record(_ id: String, _ rel: String, body: String) {
        cache.notes[id] = .init(path: rel, hash: Self.bodyHash(body))
    }

    /// A note's body: the whole text for a canvas, else what follows the
    /// frontmatter.
    static func body(of text: String, rel: String) -> String {
        isCanvas(rel) ? text : FrontmatterParser.split(text).body
    }

    /// sha256 of the body with surrounding whitespace trimmed, so a hash of
    /// server text matches the same body read back from disk.
    public static func bodyHash(_ body: String) -> String {
        sha256Hex(Data(body.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The file for a server note: its frontmatter (verbatim keys) and body,
    /// as the TUI writes it. When the server sends no frontmatter, a local
    /// head is kept byte for byte.
    static func fileText(_ c: RemoteNoteContent, path: String, local: String?) -> String {
        if isCanvas(path) { return c.body }
        if case .object(let m)? = c.frontmatter, !m.isEmpty {
            // The server's body keeps the blank line after the fence; the
            // renderer adds its own.
            var body = Substring(c.body)
            while body.first == "\n" || body.first == "\r\n" || body.first == "\r" { body = body.dropFirst() }
            return LinkServerText.render(path: c.path, id: c.id, frontmatter: c.frontmatter, body: String(body))
        }
        if let local {
            let body = FrontmatterParser.split(local).body
            let head = String(decoding: local.utf8.dropLast(body.utf8.count), as: UTF8.self)
            if !head.isEmpty {
                var b = c.body
                while b.hasSuffix("\n") { b.removeLast() }
                if !b.hasPrefix("\n") { b = "\n" + b }
                return head + b + "\n"
            }
        }
        return LinkServerText.render(c)
    }

    // MARK: Paths and files

    static func isCanvas(_ p: String) -> Bool { p.lowercased().hasSuffix(".canvas") }
    static func isNoteFile(_ p: String) -> Bool { p.lowercased().hasSuffix(".md") || isCanvas(p) }

    /// A server path made safe for the folder: relative, no `..` or dot
    /// segment, a note extension.
    static func safeRel(_ p: String) -> String? {
        guard !p.isEmpty, !p.hasPrefix("/"), !p.contains("\\") else { return nil }
        let segs = p.split(separator: "/", omittingEmptySubsequences: false)
        for s in segs where s.isEmpty || s == "." || s == ".." || s.hasPrefix(".") { return nil }
        return isNoteFile(p) ? p : p + ".md"
    }

    /// id → path: first what the cache recorded (the server's id for a file
    /// with none in its frontmatter), then every other note file by its
    /// frontmatter id or path-derived id.
    private func buildIndex() {
        guard index == nil else { return }
        var idx: [String: String] = [:]
        var claimed = Set<String>()
        for (id, e) in cache.notes where exists(e.path) {
            idx[id] = e.path
            claimed.insert(e.path)
        }
        for rel in walk() where !claimed.contains(rel) {
            guard let text = read(rel) else { continue }
            let id = LinkScan.noteID(path: rel, content: text)
            if idx[id] == nil { idx[id] = rel }
        }
        index = idx
    }

    private func walk() -> [String] {
        var out: [String] = []
        let fm = FileManager.default
        func go(_ dir: URL, _ prefix: String) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
            for u in items {
                let name = u.lastPathComponent
                if name.hasPrefix(".") { continue }
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if v?.isSymbolicLink == true { continue }
                if v?.isDirectory == true { go(u, prefix + name + "/"); continue }
                if Self.isNoteFile(name) { out.append(prefix + name) }
            }
        }
        go(root, "")
        return out.sorted()
    }

    private func url(_ rel: String) -> URL { root.appendingPathComponent(rel) }

    private func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: url(rel).path) }

    private func read(_ rel: String) -> String? {
        guard let d = try? Data(contentsOf: url(rel)) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private func move(_ from: String, to: String) -> Bool {
        let dest = url(to)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url(from), to: dest)
            return true
        } catch { return false }
    }

    /// Write when the bytes differ: true written, false already equal, nil
    /// when the write failed.
    private func writeIfChanged(_ rel: String, _ text: String) -> Bool? {
        let u = url(rel)
        let data = Data(text.utf8)
        if let cur = try? Data(contentsOf: u), cur == data { return false }
        do {
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: u, options: .atomic)
            return true
        } catch { return nil }
    }
}
