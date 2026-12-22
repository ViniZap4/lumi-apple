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
    /// How long the server asked to be left alone (`Retry-After`), from now;
    /// 0 when it did not, or the time is over.
    func pause() async -> TimeInterval
}

extension FolderMirrorAPI {
    public func pause() async -> TimeInterval { 0 }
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

    public func pause() async -> TimeInterval { await client.pause() }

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
        /// sha256 of the header, `updated_at` aside, when the server's says
        /// the same; "" when it does not. nil: from before it was kept.
        public var head: String?
        /// Why the header is not the server's, when that is known.
        public var why: HeaderFault?
        /// sha256 of the header when that was found: another one is asked
        /// about.
        public var seen: String?
    }

    /// What keeps a file's properties from being the server's.
    public enum HeaderFault: String, Codable, Sendable, CaseIterable {
        /// A comment: no server has it.
        case comment
        /// A number that lumi would write another way.
        case number
        case other
    }

    /// A note that left, and what is needed not to send it back: its text is
    /// never kept, only what it hashes to.
    public struct Left: Codable, Sendable, Equatable {
        public enum Reason: String, Codable, Sendable {
            case deleted, hidden, rekeyed
            /// Not there, and nobody said why.
            case unknown
        }
        /// Where its file was; "" when there was none.
        public var path: String
        public var reason: Reason
        /// The record it had, for when the server lists it again.
        public var hash: String?
        public var head: String?
        /// Body hashes of every text it is known to have had here.
        public var texts: [String] = []
        public var since: Date

        /// An empty text is nobody's.
        mutating func add(_ text: String?) {
            guard let text, !text.isEmpty, text != FolderMirror.bodyHash(""), !texts.contains(text) else { return }
            texts = Array((texts + [text]).suffix(16))
        }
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
    /// Notes deleted on the server whose file is still here because it could
    /// not be deleted: tried again on every pass.
    public var undeleted: Set<String>?
    /// Notes a full list left out, with no clear answer about them since:
    /// asked again on every pass, and left alone until then.
    public var unsure: Set<String>?
    /// How many times in a row the server refused to say.
    public var refusals: [String: Int]?
    /// Notes that left, by id, until the server lists them again: another
    /// note at the path, or the file being gone, changes nothing.
    public var left: [String: Left]?
    /// Records of notes whose file has another id now: kept until the note
    /// has a file again or leaves, since its text is known only by them.
    public var replaced: [String: Entry]?
    /// Leftovers under a temporary name whose text the server has, by path →
    /// sha256: they go once they are old enough.
    public var spent: [String: String]?
    /// Temporary names whose age could not be known: told once each.
    public var ageless: Set<String>?

    enum CodingKeys: String, CodingKey {
        case vaultID = "vault_id", serverURL = "server_url", cursor, lastSyncedAt = "last_synced_at", notes, stuck, held, undeleted, unsure, refusals, left, replaced, spent, ageless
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
    /// starts over but keeps the note hashes (the files did not change) and
    /// what may not be sent.
    public static func load(dir: URL, bookID: String, vaultID: String, serverURL: String) -> FolderMirrorCache {
        var fresh = FolderMirrorCache(vaultID: vaultID, serverURL: serverURL)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL(dir: dir, bookID: bookID)),
              let disk = try? dec.decode(FolderMirrorCache.self, from: data) else { return fresh }
        if disk.vaultID != vaultID || disk.serverURL != serverURL {
            fresh.notes = disk.notes
            fresh.left = disk.left
            fresh.replaced = disk.replaced
            fresh.spent = disk.spent
            fresh.ageless = disk.ageless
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

/// A file in a book's folder whose note left, and why it is not synced. For
/// this device's screen: never logged, never sent.
public struct FolderLeft: Sendable, Hashable, Identifiable {
    public var path: String
    public var noteID: String
    public var reason: FolderMirrorCache.Left.Reason
    /// sha256 of the file when it was listed, and where from: what the
    /// person agrees to send is this text, there.
    public var sha: String
    public var server: String
    public var vault: String

    public init(path: String, noteID: String, reason: FolderMirrorCache.Left.Reason, sha: String = "", server: String = "", vault: String = "") {
        (self.path, self.noteID, self.reason) = (path, noteID, reason)
        (self.sha, self.server, self.vault) = (sha, server, vault)
    }

    public var id: String { path }

    /// Whether the person may send it as a new note. One that was hidden, or
    /// that has another id now, never.
    public var maySend: Bool { reason == .deleted || reason == .unknown }
}

/// A file whose note is the server's but for its properties: the server's
/// changes do not reach it. For this device's screen, as `FolderLeft`.
public struct FolderDiffers: Sendable, Hashable, Identifiable {
    public var path: String
    public var why: FolderMirrorCache.HeaderFault
    public init(path: String, why: FolderMirrorCache.HeaderFault) { (self.path, self.why) = (path, why) }
    public var id: String { path }
}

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
    /// Notes the server refused to serve (kept in `stuck`), and files this
    /// device cannot touch: a link is on the way, or the disk said no.
    public var refused: [String] = []
    /// New local files the server would not take (kept in `held`).
    public var held: [String] = []
    /// Files here of notes that left.
    public var left: [FolderLeft] = []
    /// Files with properties that are not the server's.
    public var differs: [FolderDiffers] = []
    /// Temporary names too young to touch: another pass once they are not.
    public var hasYoungTemps = false
    /// Temporary names whose age cannot be known, not told before: left
    /// alone.
    public var agelessTemps = 0
    /// Every file that is held now, whichever pass found it.
    public var holding: [String] = []

    public init() {}

    /// Of notes this account can no longer see, or that nobody can say
    /// anything about: they stay, and are not synced.
    public var unsynced: [String] { left.filter { $0.reason != .deleted }.map(\.path) }
    /// Of notes deleted on the server, by path → the note's id: sent only
    /// when the person says so.
    public var asking: [String: String] {
        Dictionary(left.filter { $0.reason == .deleted }.map { ($0.path, $0.noteID) }, uniquingKeysWith: { a, _ in a })
    }

    public var changedFolder: Bool { written + deleted + moved > 0 }
}

/// Keeps a bound book's local folder in step with its server vault
/// (LUMI-254; SPEC-LIVROS §6 T3, SPEC-LIVROS-SERVIDORES §3.3). A port of the
/// TUI's `feed.Mirror` + `CatchUp` in its pull-only form:
///
/// - Server → folder: `/changes` from the mirror's own cursor (full relist on
///   `410`). A note is overwritten only when CLEAN: its local body hashes to
///   what this client last wrote. A dirty note is left alone; when its body
///   already equals the server's, it is adopted as clean. A tombstone for a
///   deletion removes only a clean file; for a note that is hidden now, or
///   simply not there any more, no file is touched. What left is not sent
///   back until the server lists it again. Clean is the header too: a property changed only
///   here stays. A note the server refuses, or one whose path goes through a
///   link (nothing outside the folder is read or written), goes to `stuck` and is
///   retried next pass; it never stops the rest.
/// - Folder → server: only NEW files (an id the server does not know) go
///   through `POST .../import` with `keep_both`, after a dry run; edits to
///   existing notes are never pushed by the mirror (the editor's sync owns
///   that), so it never writes a note's text on the server.
public final class FolderMirror {
    public static let pageSize = 500

    public let root: URL
    var files: BookFiles
    public let api: any FolderMirrorAPI
    public private(set) var cache: FolderMirrorCache
    /// Send new local files (false for read-only access).
    public let sendNew: Bool

    /// The folder rules changed: what is visible may differ with no entry in
    /// `/changes` about it.
    private let relist: Bool
    /// What the person said to send, as it was listed: for this pass only.
    private let agreed: Set<FolderLeft>

    /// note id → book-relative path.
    private var index: [String: String]?
    /// What an earlier pass left under temporary names, and what lost its
    /// place in this one.
    private var leftovers: [BookFiles.Leftover] = []
    private var kept: [String] = []

    public init(root: URL, api: any FolderMirrorAPI, cache: FolderMirrorCache, sendNew: Bool = true, relist: Bool = false, agreed: Set<FolderLeft> = []) {
        self.root = root.standardizedFileURL
        self.files = BookFiles(root: self.root)
        self.api = api
        self.cache = cache
        self.sendNew = sendNew
        self.relist = relist
        self.agreed = agreed
    }

    /// One pass off the caller's actor. Returns the cache as far as it got
    /// (always save it) and the outcome.
    public static func pass(root: URL, api: any FolderMirrorAPI, cache: FolderMirrorCache,
                            sendNew: Bool = true, relist: Bool = false, agreed: Set<FolderLeft> = []) async -> (FolderMirrorCache, Result<FolderMirrorStats, FolderMirrorError>) {
        let m = FolderMirror(root: root, api: api, cache: cache, sendNew: sendNew, relist: relist, agreed: agreed)
        do {
            let stats = try await m.run()
            return (m.cache, .success(stats))
        } catch {
            return (m.cache, .failure(error))
        }
    }

    public func run() async throws(FolderMirrorError) -> FolderMirrorStats {
        var st = FolderMirrorStats()
        settleOldRecords()
        dropLeftovers(&st)
        try await catchUp(&st)
        placeLeftovers()
        st.held += kept
        if sendNew { try await sendNewFiles(&st) } else { reportLeft(&st) }
        listDiffers(&st)
        listHeld(&st)
        cache.lastSyncedAt = Date()
        return st
    }

    // MARK: Texts under a temporary name

    /// Before anything changes the records: what the server has goes, or is
    /// written down as such while it is too young to touch.
    private func dropLeftovers(_ st: inout FolderMirrorStats) {
        let before = cache.spent ?? [:], told = cache.ageless ?? []
        var ageless = Set<String>()
        cache.spent = nil
        defer { cache.ageless = ageless.isEmpty ? nil : ageless }
        for l in files.leftovers() {
            if l.age == .young { st.hasYoungTemps = true }
            if l.age == .unknown {
                ageless.insert(l.temp)
                if !told.contains(l.temp) { st.agelessTemps += 1 }
            }
            guard let data = try? files.read(l.temp, hidden: true) else { continue }
            if before[l.temp] == Self.sha256Hex(data) || isRecorded(data, l) { spend(l, data) } else { leftovers.append(l) }
        }
    }

    private func isRecorded(_ data: Data, _ l: BookFiles.Leftover) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        let hash = Self.bodyHash(Self.body(of: text, rel: l.place)), head = Self.headHash(text, rel: l.place)
        return cache.notes.values.contains { $0.hash == hash && $0.head == head && BookFiles.shortPath($0.path) == l.place }
    }

    private func spend(_ l: BookFiles.Leftover, _ data: Data) {
        if l.age == .old { return files.discard(l) }
        var spent = cache.spent ?? [:]
        spent[l.temp] = Self.sha256Hex(data)
        cache.spent = spent
    }

    /// The rest, with the folder as the server has it: the start of what is
    /// in the file goes, any other text may be the person's.
    private func placeLeftovers() {
        for l in leftovers {
            guard let data = try? files.read(l.temp, hidden: true) else { continue }
            let at = cache.notes.values.first { BookFiles.shortPath($0.path) == l.place }?.path ?? l.place
            if let now = read(at), now.starts(with: data) {
                spend(l, data)
            } else if l.age == .old, let path = files.restore(l) {
                keep(path)
            }
        }
        leftovers = []
    }

    /// A text that got another name: told, and not sent as it is.
    private func keep(_ path: String) {
        kept.append(path)
        guard let data = read(path) else { return }
        var held = cache.held ?? [:]
        held[path] = Self.sha256Hex(data)
        cache.held = held
    }

    /// Records from before headers were kept, once and before anything else:
    /// the time of the last pass is only good for this one.
    private func settleOldRecords() {
        for (id, e) in cache.notes where e.head == nil {
            guard let last = cache.lastSyncedAt, let text = read(e.path).flatMap({ String(data: $0, encoding: .utf8) }),
                  let at = try? url(e.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  at <= last.addingTimeInterval(1) else { cache.notes[id]?.head = ""; continue }
            cache.notes[id]?.head = Self.headHash(text, rel: e.path)
        }
    }

    // MARK: Catch-up

    func catchUp(_ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        for id in cache.undeleted ?? [] { applyDelete(id, &st) }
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
                // The list is read in pages, and a live note can fall
                // between two of them: its absence alone says nothing.
                let known = Set(cache.notes.keys).union((cache.stuck ?? [:]).keys).union((cache.replaced ?? [:]).keys)
                try await ask(known.subtracting(live), &st)
                cache.cursor = head
                continue
            }
            // What left first: it may leave its path to another note. A note
            // on the same page is there again.
            let there = Set(page.notes.map(\.id))
            for d in page.deleted.sorted(by: { $0.seq < $1.seq }) where !there.contains(d.id) {
                switch d.goneReason {
                case .deleted: applyDelete(d.id, &st)
                case .rekeyed(let new): rekey(d.id, to: new, &st)
                case .hidden: lose(d.id, .hidden)
                case .unknown: lose(d.id, .unknown)
                }
            }
            for n in page.notes { try await apply(n, &st) }
            // File entries (attachments) advance the cursor too.
            var next = max(cache.cursor, page.maxSeq ?? cache.cursor)
            if !page.more, page.head > next { next = page.head }
            if page.more, next <= cache.cursor { throw .transient("changes: more=true without progress") }
            cache.cursor = next
            if !page.more { break }
        }
        if relist, resyncs == 0 {
            let notes = try await api.allNotes()
            for n in notes where cache.notes[n.id] == nil { try await apply(n, &st) }
            let known = Set(cache.notes.keys).union((cache.stuck ?? [:]).keys).union((cache.replaced ?? [:]).keys).union(cache.unsure ?? [])
            try await ask(known.subtracting(notes.map(\.id)), &st)
        } else if resyncs == 0, let unsure = cache.unsure {
            try await ask(unsure, &st)
        }
        if cache.left?.isEmpty == true { cache.left = nil }
        if cache.replaced?.isEmpty == true { cache.replaced = nil }
        if cache.refusals?.isEmpty == true { cache.refusals = nil }
        if cache.stuck?.isEmpty == true { cache.stuck = nil }
        if cache.unsure?.isEmpty == true { cache.unsure = nil }
        if cache.undeleted?.isEmpty == true { cache.undeleted = nil }
    }

    /// One request for each note that a full list left out: no longer synced
    /// on 404, followed when it is there, asked again on any other answer.
    private func ask(_ ids: Set<String>, _ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        // In no order, so that notes the server cannot answer about never
        // keep the others waiting behind them.
        var failed = 0
        for id in ids.shuffled() {
            if failed == 3 { cache.unsure = (cache.unsure ?? []).union([id]); continue }
            let path = cache.notes[id]?.path ?? cache.stuck?[id]?.path
            let was = cache.stuck?[id]
            do {
                let c = try await api.noteContent(id)
                failed = 0
                try await apply(RemoteNote(id: id, vaultID: c.vaultID, path: c.path, title: was?.title ?? "",
                                           createdAt: nil, updatedAt: nil, kind: was?.kind), given: c, &st)
            } catch {
                switch error {
                case .refused(status: 404, code: "not_found"?):
                    lose(id, .unknown)
                case .unauthorized:
                    throw error
                default:
                    if case .transient = error {
                        failed = await api.pause() > 0 ? 3 : failed + 1
                    } else {
                        // Refused every time: the person should know.
                        let n = (cache.refusals?[id] ?? 0) + 1
                        cache.refusals = (cache.refusals ?? [:]).merging([id: n]) { $1 }
                        if n >= Self.refusalsToTell, let path { st.refused.append(path) }
                    }
                    cache.unsure = (cache.unsure ?? []).union([id])
                }
            }
        }
    }

    /// Apply one note; a per-note refusal is recorded as stuck.
    private func apply(_ n: RemoteNote, given: RemoteNoteContent? = nil, _ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        do {
            cache.undeleted?.remove(n.id)
            cache.unsure?.remove(n.id)
            cache.refusals?[n.id] = nil
            try await applyNote(n, given: given, &st)
            cache.stuck?[n.id] = nil
        } catch {
            guard case let .refused(status, code) = error else { throw error }
            var stuck = cache.stuck ?? [:]
            stuck[n.id] = .init(path: n.path, title: n.title, kind: n.kind, error: code ?? "HTTP \(status)")
            cache.stuck = stuck
            st.refused.append(n.path)
        }
    }

    func applyNote(_ rn: RemoteNote, given: RemoteNoteContent? = nil, _ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        buildIndex()
        guard var dest = Self.safeRel(rn.path) else { throw .refused(status: 400, code: "unsafe_path") }
        let localRel = index?[rn.id]
        // Asked before the server is: a path through a link is not the book's.
        let taken = try check(dest)
        if let lr = localRel, lr != dest { _ = try check(lr) }
        let was = localRel.flatMap(read)
        let c: RemoteNoteContent
        if let given { c = given } else { c = try await api.noteContent(rn.id) }
        resume(rn.id)
        guard let lr = localRel, let was else {
            if localRel != nil || taken {
                // Something else sits at the path: never clobber.
                st.dirty.append(localRel ?? dest)
                return
            }
            let text = Self.fileText(c, path: dest, local: nil)
            guard try write(text, to: dest, over: nil) else { st.dirty.append(dest); return }
            st.written += 1
            index?[rn.id] = dest
            record(rn.id, dest, text)
            return
        }
        // Saved while the server answered: the person's.
        guard let data = read(lr), data == was, let local = String(data: was, encoding: .utf8) else { st.dirty.append(lr); return }
        let hash = Self.bodyHash(Self.body(of: local, rel: lr)), sameHead = Self.sameHeader(local, c, rel: lr)
        // With the server's properties, only the body could be lost.
        guard isClean(rn.id, text: local, rel: lr) || sameHead && cache.notes[rn.id]?.hash == hash else {
            let sameBody = Self.bodyHash(c.body) == hash
            // Local edits (and maybe server edits too): never clobber.
            // Pushing them is the editor sync's job, not the mirror's.
            if !sameBody || !sameHead { st.dirty.append(lr) }
            // Same text with no record: adopt it, as clean when the
            // properties are the same too.
            if sameBody { record(rn.id, lr, local, why: Self.headerFault(local, c, rel: lr)) }
            return
        }
        if lr != dest {
            if taken || !move(lr, to: dest, saying: was) {
                dest = lr // the target is another file's: update in place
            } else {
                st.moved += 1
                index?[rn.id] = dest
                cache.notes[rn.id]?.path = dest
            }
        }
        let text = Self.fileText(c, path: dest, local: local)
        if Data(text.utf8) != was {
            guard try write(text, to: dest, over: was) else { st.dirty.append(dest); return }
            st.written += 1
        }
        record(rn.id, dest, text)
    }

    /// Deleted on the server: a clean file goes too. The mark stays either
    /// way, for a file that comes back from a backup.
    func applyDelete(_ id: String, _ st: inout FolderMirrorStats) {
        buildIndex()
        mark(id, .deleted)
        func forget() { cache.notes[id] = nil; cache.undeleted?.remove(id) }
        guard let rel = index?[id] else { return forget() }
        do throws(BookFiles.Problem) {
            let data = try files.read(rel)
            guard let text = String(data: data, encoding: .utf8), isClean(id, text: text, rel: rel) else { throw .changed }
            try files.remove(rel, saying: data, kept: { keep($0) })
            st.deleted += 1
            index?[id] = nil
            forget()
        } catch .missing {
            index?[id] = nil
            forget()
        } catch .changed {
            st.dirty.append(rel) // stays, and is not sent unasked
            forget()
        } catch {
            // Still here, and still the server's.
            st.refused.append(rel)
            cache.undeleted = (cache.undeleted ?? []).union([id])
        }
    }

    // MARK: Notes that left (SPEC-ENTERPRISE §8.8)

    static let refusalsToTell = 3
    private static let noText = bodyHash("")

    /// Keeps what is needed not to send the note back.
    private func mark(_ id: String, _ reason: FolderMirrorCache.Left.Reason) {
        // Its file has another id now, and maybe another text: only the text
        // that was the note's is known to be.
        let isHere = index?[id] != nil || cache.notes[id] != nil
        let e = cache.notes[id] ?? cache.replaced?[id], path = index?[id] ?? e?.path
        var l = cache.left?[id] ?? .init(path: "", reason: reason, since: Date())
        // "Deleted" is what may be sent when asked: it never replaces more.
        if reason != .deleted || l.reason == .unknown { l.reason = reason }
        if let path { l.path = path }
        if let e { (l.hash, l.head) = (e.hash, e.head) }
        l.add(e?.hash)
        if isHere, let path, let text = read(path).flatMap({ String(data: $0, encoding: .utf8) }) { l.add(Self.bodyHash(Self.body(of: text, rel: path))) }
        var all = cache.left ?? [:]
        all[id] = l
        cache.left = all
        cache.replaced?[id] = nil
        cache.stuck?[id] = nil
        cache.unsure?.remove(id)
        cache.refusals?[id] = nil
    }

    /// Out of this account's sight, or not there with no word on why: the
    /// file is the person's, and is not synced any more.
    private func lose(_ id: String, _ reason: FolderMirrorCache.Left.Reason) {
        buildIndex()
        mark(id, reason)
        cache.notes[id] = nil
        cache.undeleted?.remove(id)
    }

    /// The server lists it again: its file, when it is still there, goes on
    /// from the record it had.
    private func resume(_ id: String) {
        guard let l = cache.left?.removeValue(forKey: id), let hash = l.hash, cache.notes[id] == nil,
              let path = index?[id] else { return }
        cache.notes[id] = .init(path: path, hash: hash, head: l.head ?? "")
    }

    /// The same note under another id (§8.7): its record moves, and in its
    /// file only the `id` line changes.
    private func rekey(_ old: String, to new: String, _ st: inout FolderMirrorStats) {
        buildIndex()
        let e = cache.notes[old], rel = index?[old]
        // Any file with the old id is from before the move.
        mark(old, .rekeyed)
        cache.notes[old] = nil
        cache.undeleted?.remove(old)
        guard cache.notes[new] == nil, index?[new] == nil else { return }
        index?[old] = nil
        guard let rel else { return }
        index?[new] = rel
        cache.notes[new] = .init(path: rel, hash: e?.hash ?? "", head: e?.head ?? "", why: e?.why)
        guard !Self.isCanvas(rel), let data = read(rel), let text = String(data: data, encoding: .utf8) else { return }
        let parts = NoteHeader.split(text), asServer = e?.head == Self.headHash(text, rel: rel)
        var h = parts.header
        guard h.entry("id") != nil else { return }
        h.set("id", LinkServerText.scalar(new), insert: false)
        let next = h.file(parts.body)
        do {
            guard try write(next, to: rel, over: data) else { st.dirty.append(rel); return }
            if asServer { cache.notes[new]?.head = Self.headHash(next, rel: rel) }
        } catch { st.refused.append(rel) }
    }

    /// Which files may not be sent, and what to say about them.
    private struct Leavers {
        let left: [String: FolderMirrorCache.Left]
        private let byPath: [String: String]
        private var byText: [String: String] = [:]

        /// A Mac's disk takes `A.md` and `a.md` for one name.
        static func fold(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

        init(_ left: [String: FolderMirrorCache.Left]) {
            self.left = left
            var paths: [String: String] = [:], texts: [String: String] = [:]
            // Of two, the one that may not be sent.
            for (id, l) in left {
                let place = Leavers.fold(l.path), wins = !Leavers.maySend(l.reason)
                if !l.path.isEmpty, paths[place] == nil || wins { paths[place] = id }
                for t in l.texts where texts[t] == nil || wins { texts[t] = id }
            }
            (byPath, byText) = (paths, texts)
        }

        /// The note that left whose file this is, by its id, or by its place
        /// when it names none.
        func owner(id: String, named: Bool, path: String) -> String? {
            if left[id] != nil { return id }
            return named ? nil : byPath[Leavers.fold(path)]
        }

        private static func maySend(_ r: FolderMirrorCache.Left.Reason) -> Bool { r == .deleted || r == .unknown }
        func maySend(_ id: String) -> Bool { left[id].map { Leavers.maySend($0.reason) } ?? false }
        mutating func learn(_ text: String, of id: String) { if byText[text] == nil || !maySend(id) { byText[text] = id } }
        func copied(_ text: String) -> String? { byText[text] }
    }

    private func report(_ path: String, _ id: String, sha: String, _ st: inout FolderMirrorStats) {
        guard let reason = cache.left?[id]?.reason else { return }
        st.left.append(FolderLeft(path: path, noteID: id, reason: reason, sha: sha, server: cache.serverURL, vault: cache.vaultID))
    }

    /// The person said to send this file, with this text, to this book.
    private func isAgreed(_ path: String, sha: String) -> Bool {
        agreed.contains { $0.maySend && $0.path == path && $0.sha == sha && $0.server == cache.serverURL && $0.vault == cache.vaultID }
    }

    /// With nothing to send, only the files that are where they were.
    private func reportLeft(_ st: inout FolderMirrorStats) {
        let known = Set(cache.notes.values.map(\.path))
        for (id, l) in cache.left ?? [:] where !l.path.isEmpty && !known.contains(l.path) && (try? files.exists(l.path)) == true && !isAnother(l.path, than: id, head: nil) {
            report(l.path, id, sha: read(l.path).map(Self.sha256Hex) ?? "", &st)
        }
    }

    // MARK: New local files (§3.3)

    func sendNewFiles(_ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        guard let manifest = try? LinkScan.scan(root: root) else { return reportLeft(&st) }
        buildIndex()
        let knownPaths = Set(cache.notes.values.map(\.path)).union((cache.stuck ?? [:]).values.map(\.path))
        let stuckIDs = Set((cache.stuck ?? [:]).keys)
        var held = cache.held ?? [:]
        // A held file that changed or went away is forgotten (sent again).
        let present = Dictionary(manifest.entries.map { ($0.path, $0.sha256) }, uniquingKeysWith: { a, _ in a })
        for (p, sha) in held where present[p] != sha { held[p] = nil }
        var found: [(entry: LinkEntry, text: String, hash: String, owner: String?, isKnown: Bool)] = []
        var leavers = Leavers(cache.left ?? [:])
        for e in manifest.entries where e.isNote && e.state == .pending {
            if knownPaths.contains(e.path) || cache.notes[e.noteID] != nil || stuckIDs.contains(e.noteID) { continue }
            guard let text = read(e.path).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
            let hash = Self.bodyHash(Self.body(of: text, rel: e.path))
            // Asked of the text as it is now, not as it was scanned.
            let id = LinkScan.noteID(path: e.path, content: text), named = !Self.isCanvas(e.path) && LinkScan.hasFrontmatterID(text)
            let owner = leavers.owner(id: id, named: named, path: e.path), isKnown = cache.notes[id] != nil || stuckIDs.contains(id)
            if let owner {
                // Written on since it left: a copy of that is no new note.
                cache.left?[owner]?.add(hash)
                if hash != Self.noText { leavers.learn(hash, of: owner) }
            } else if isKnown {
                continue
            }
            found.append((e, text, hash, owner, isKnown))
        }
        // Files the person said to send, by path → the note that left and
        // what was read. The mark stays until none of them is refused.
        var going: [String: (owner: String, sha: String)] = [:]
        var candidates: [(entry: LinkEntry, note: LinkImportNote)] = []
        for (e, text, hash, owner, isKnown) in found {
            let sha = Self.sha256Hex(Data(text.utf8)), mayGo = isAgreed(e.path, sha: sha)
            var who = owner
            // The text of one that may not be sent stays, whoever else had it.
            if let other = leavers.copied(hash), who == nil || !leavers.maySend(other) { who = other }
            if let who {
                // Never a hidden one, whatever was agreed.
                guard mayGo, !isKnown, leavers.maySend(who) else { report(e.path, who, sha: sha, &st); continue }
                going[e.path] = (who, sha)
            }
            if mayGo { held[e.path] = nil }
            if held[e.path] != nil { continue }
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
                    let id = r.noteID.isEmpty ? c.entry.noteID : r.noteID
                    // The import compares the text only.
                    let there: RemoteNoteContent?
                    do { there = try await api.noteContent(id) } catch {
                        guard case .refused = error else { throw error }
                        there = nil
                    }
                    record(id, c.entry.path, c.note.content, why: there.map { Self.headerFault(c.note.content, $0, rel: c.entry.path) } ?? .other)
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
                // The server has the values, but maybe not as they are written.
                record(id, c.entry.path, c.note.content, why: Self.unwritable(c.note.content, rel: c.entry.path))
                st.sent += 1
            }
        }
        var refused = Set<String>()
        for (path, g) in going where held[path] != nil {
            refused.insert(g.owner)
            report(path, g.owner, sha: g.sha, &st)
        }
        let sent = Set(going.values.map(\.owner)).subtracting(refused)
        // The other files of a note that went were not agreed to: with no
        // mark to hold them, this does.
        for l in st.left where sent.contains(l.noteID) { held[l.path] = present[l.path] }
        for owner in sent { cache.left?[owner] = nil }
        if cache.left?.isEmpty == true { cache.left = nil }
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
        guard let e = cache.notes[id], e.hash == Self.bodyHash(Self.body(of: text, rel: rel)) else { return false }
        return e.head == Self.headHash(text, rel: rel)
    }

    /// `text` is the file's now, and its body the server's; the header too,
    /// unless `why` says it is not.
    private func record(_ id: String, _ rel: String, _ text: String, why: FolderMirrorCache.HeaderFault? = nil) {
        cache.notes[id] = .init(path: rel, hash: Self.bodyHash(Self.body(of: text, rel: rel)), head: why == nil ? Self.headHash(text, rel: rel) : "", why: why,
                                seen: why == nil ? nil : Self.headHash(text, rel: rel))
        cache.replaced?[id] = nil
    }

    /// Files that were not taken and have not changed since, on every pass.
    /// Those of a note that left are listed with it.
    private func listHeld(_ st: inout FolderMirrorStats) {
        let left = Set(st.left.map(\.path))
        st.holding = (cache.held ?? [:]).filter { path, sha in
            !left.contains(path) && read(path).map(Self.sha256Hex) == sha
        }.map(\.key).sorted()
    }

    /// Files whose properties are not the server's, on every pass. When they
    /// changed here, the next one asks the server whether they are now.
    private func listDiffers(_ st: inout FolderMirrorStats) {
        for (id, e) in cache.notes {
            guard let why = e.why, let text = read(e.path).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
            if e.seen != Self.headHash(text, rel: e.path), Self.bodyHash(Self.body(of: text, rel: e.path)) == e.hash {
                cache.unsure = (cache.unsure ?? []).union([id])
            }
            st.differs.append(FolderDiffers(path: e.path, why: why))
        }
        st.differs.sort { $0.path < $1.path }
    }

    /// Why the file's properties are not the server's; nil: they are.
    static func headerFault(_ text: String, _ c: RemoteNoteContent, rel: String) -> FolderMirrorCache.HeaderFault? {
        sameHeader(text, c, rel: rel) ? nil : unwritable(text, rel: rel) ?? .other
    }

    /// What in the file's own header lumi would lose if it wrote it again.
    static func unwritable(_ text: String, rel: String) -> FolderMirrorCache.HeaderFault? {
        if isCanvas(rel) { return nil }
        let header = NoteHeader.split(text).header
        if header.isCommented { return .comment }
        if header.isClosed, !header.isValid { return .other }
        for e in header.keyed.values {
            if let read = HeaderValue(e) {
                if !read.keepsNumbers { return .number }
            } else if !YAMLLine.isBlock(e.value) {
                return .other
            }
        }
        return nil
    }

    static func headHash(_ text: String, rel: String) -> String {
        isCanvas(rel) ? "canvas" : sha256Hex(Data(NoteHeader.split(text).header.unstamped.text.utf8))
    }

    /// Whether the file's properties are the server's, however they are
    /// written; `updated_at` is no one's edit. A server that sends none has
    /// nothing against them. An `id` that is the note's own says nothing new,
    /// on whichever side it is missing.
    static func sameHeader(_ text: String, _ c: RemoteNoteContent, rel: String) -> Bool {
        guard !isCanvas(rel), case .object(var theirs)? = c.frontmatter, !theirs.isEmpty else { return true }
        let header = NoteHeader.split(text).header, server = NoteHeader.split(LinkServerText.render(c)).header.keyed
        var mine = header.keyed
        (mine["updated_at"], theirs["updated_at"]) = (nil, nil)
        if let e = mine["id"], FrontmatterParser.unquote(YAMLLine.plain(e.value)) == c.id { mine["id"] = nil }
        if case .string(c.id)? = theirs["id"] { theirs["id"] = nil }
        // A comment is the person's, and no server has it.
        guard mine.count == theirs.count, header.isValid || !header.isClosed, !header.isCommented else { return false }
        return mine.allSatisfy { k, e in
            guard let v = theirs[k] else { return false }
            if let read = HeaderValue(e) { return read.same(as: v) }
            // Not understood: only the same lines are the same.
            return server[k].map { NoteHeader.same(e, $0) } == true
        }
    }

    /// A note's body: the whole text for a canvas, else what follows the
    /// frontmatter.
    static func body(of text: String, rel: String) -> String {
        isCanvas(rel) ? text : FrontmatterParser.split(text).body
    }

    /// sha256 of the body with surrounding whitespace trimmed, so a hash of
    /// server text matches the same body read back from disk.
    public static func bodyHash(_ body: String) -> String {
        sha256Hex(Data(body.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n")).utf8))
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
        var claimed = Set<String>(), gone = Set<String>()
        // Behind a link: still the note's place, where nothing is done.
        for (id, e) in cache.notes where (try? files.exists(e.path)) != false {
            if isAnother(e.path, than: id, head: e.head) { gone.insert(id); continue }
            idx[id] = e.path
            claimed.insert(e.path)
        }
        for (id, l) in cache.left ?? [:] where idx[id] == nil && !l.path.isEmpty && !claimed.contains(l.path) {
            guard (try? files.exists(l.path)) == true, !isAnother(l.path, than: id, head: nil) else { continue }
            idx[id] = l.path
            claimed.insert(l.path)
        }
        for rel in walk() where !claimed.contains(rel) {
            guard let text = read(rel).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
            let id = LinkScan.noteID(path: rel, content: text)
            if idx[id] == nil { idx[id] = rel }
        }
        // One that has a file again goes on from its record.
        for (id, e) in cache.replaced ?? [:] {
            guard let rel = idx[id] else { continue }
            if cache.notes[id] == nil {
                cache.notes[id] = e
                cache.notes[id]?.path = rel
            }
            cache.replaced?[id] = nil
        }
        // Its own file is elsewhere now, or nowhere.
        for id in gone {
            if let rel = idx[id] { cache.notes[id]?.path = rel } else {
                var kept = cache.replaced ?? [:]
                kept[id] = cache.notes.removeValue(forKey: id)
                cache.replaced = kept
            }
        }
        index = idx
    }

    /// Whether the file at a note's place says it is another note, and was
    /// not like that when the server's text was put there.
    private func isAnother(_ rel: String, than id: String, head: String?) -> Bool {
        guard !Self.isCanvas(rel), let text = read(rel).flatMap({ String(data: $0, encoding: .utf8) }), LinkScan.hasFrontmatterID(text) else { return false }
        let named = LinkScan.noteID(path: rel, content: text)
        // The old id, still in the file of a note that got a new one.
        if named == id || cache.left?[named]?.reason == .rekeyed { return false }
        return head != Self.headHash(text, rel: rel)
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

    private func read(_ rel: String) -> Data? { try? files.read(rel) }

    /// Whether the path is taken; refused when a link is on the way.
    private func check(_ rel: String) throws(FolderMirrorError) -> Bool {
        do { return try files.exists(rel) } catch { throw Self.refusal(error) }
    }

    private static func refusal(_ p: BookFiles.Problem) -> FolderMirrorError {
        .refused(status: 0, code: p == .linked ? "linked_path" : p == .misplaced ? "unsafe_path" : "write_failed")
    }

    private func move(_ from: String, to: String, saying data: Data) -> Bool { (try? files.move(from, to: to, saying: data)) != nil }

    /// False: somebody else wrote there meanwhile, and their text stays.
    private func write(_ text: String, to rel: String, over old: Data?) throws(FolderMirrorError) -> Bool {
        do {
            try files.write(Data(text.utf8), to: rel, over: old, kept: { keep($0) })
            return true
        } catch .changed {
            return false
        } catch { throw Self.refusal(error) }
    }
}
