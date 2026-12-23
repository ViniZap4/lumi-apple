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
    /// Another program keeps this folder, or one around it (SPEC-LIVROS
    /// §2.3.1): nothing was read, written or sent.
    case otherKeeper(MirrorKeeper.Found)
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
/// `held`: new local files the server would not take as they are. What may
/// not be sent back is in a file of its own (`Memory`).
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
        /// Hashes of other ids its file had while it was this note's: the
        /// server may give another one than the file says (a restricted
        /// folder, or `007`, which it reads as 7).
        public var names: [String]?
        /// A hash of the place, instead of `path`, for a record whose file is
        /// not there any more.
        public var place: String?
        /// Neither the file nor its path says the note's id: only this record
        /// does (`homes` keeps it apart).
        public var bare: Bool?
        /// The file does not say an id, so under another name nothing in it
        /// tells whose it is. nil: from before that was kept.
        public var unnamed: Bool?
        /// `BookFiles.mark` of an unnamed one.
        public var file: String?
        /// A pass saw that its file was missing, and what else was there. Only
        /// the disk's mark ties a file to it from then on: one with its text
        /// waits for the person, and any other new file is new.
        public var gone: Bool?

        var placeKey: String { place ?? FolderMirror.placeKey(path) }

        /// One hash of the body and the header. nil: they are not the
        /// server's, or that is not known.
        var same: String? {
            guard why == nil, !hash.isEmpty, let head, !head.isEmpty else { return nil }
            return FolderMirror.sha256Hex(Data((hash + "\n" + head).utf8))
        }
    }

    /// What a note's record leaves behind at a sign-out: `same` is
    /// `Entry.same`, "" when the two sides differed.
    public struct Synced: Codable, Sendable, Equatable {
        public var same: String
        public var names: [String]?
        /// As in `Entry`; `place` is a hash, as in `Left`.
        public var unnamed: Bool?
        public var file: String?
        public var gone: Bool?
        public var place: String?
    }

    public struct Seen: Codable, Sendable, Equatable {
        /// A hash of the server and the vault: a cursor is of no other.
        public var book: String
        public var cursor: Int64
    }

    /// A place that a note's file was moved away from. An editor that still
    /// has the file open may save it there again. No path, and no name.
    public struct Vacated: Codable, Sendable, Equatable {
        public var note: String
        public var names: [String]?
        public var since: Date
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
            /// Never of a note that left: a file with no id that may be a
            /// note of the book under another name.
            case renamed
        }
        /// Where its file is; "" when there is none.
        public var path: String
        /// A hash of where it was, once it is not there any more.
        public var place: String?
        public var reason: Reason
        /// The record it had, for when the server lists it again.
        public var hash: String?
        public var head: String?
        /// Body hashes of every text it is known to have had here.
        public var texts: [String] = []
        /// As `Entry.names`.
        public var names: [String]?
        public var since: Date

        var placeKey: String? { place ?? (path.isEmpty ? nil : FolderMirror.placeKey(path)) }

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
    /// Why, by path, when the server gave a code.
    public var heldWhy: [String: String]?
    /// Those held because the book took no writes at all: sent once it does.
    public var heldClosed: Set<String>?
    /// By a hash of the place, for a year.
    public var vacated: [String: [Vacated]]?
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
    /// What was the same on both sides at the sign-out, by a hash of the
    /// note's id. The records are gone, so this tells a file nobody touched
    /// since from one that was edited here, and either from a new one.
    public var synced: [String: Synced]?
    /// Notes whose file does not say their id, by id → a hash of the place.
    /// Kept apart from the records, which can be lost.
    public var homes: [String: String]?
    /// New files with no id that were there when the file of a note without
    /// one went missing, by a hash of the place → `BookFiles.mark`, or "":
    /// not sent until the person says that they are new notes.
    public var maybe: [String: String]?
    /// Hashes of the ids of notes whose text here may be newer than the
    /// server's, which went back to a backup: until the server's was looked
    /// at, neither that nor a deletion takes the file.
    public var unproven: Set<String>?
    /// The server went back, and was not listed whole since.
    public var relisting: Bool?
    /// How far the book was read at the last sign-out: a server that is
    /// behind that went back, and an older deletion is not of what `synced`
    /// says was there.
    public var seen: Seen?
    /// Leftovers under a temporary name whose text the server has, by path →
    /// sha256: they go once they are old enough.
    public var spent: [String: String]?
    /// Temporary names whose age could not be known: told once each.
    public var ageless: Set<String>?

    enum CodingKeys: String, CodingKey {
        case vaultID = "vault_id", serverURL = "server_url", cursor, lastSyncedAt = "last_synced_at", notes, stuck, held, heldWhy = "held_why", heldClosed = "held_closed", vacated, undeleted, unsure, refusals, left, replaced, synced, homes, maybe, unproven, relisting, seen, spent, ageless
    }

    public init(vaultID: String, serverURL: String) {
        self.vaultID = vaultID
        self.serverURL = serverURL
    }

    public static func fileURL(dir: URL, bookID: String) -> URL {
        dir.appendingPathComponent(bookID + ".mirror.json")
    }

    /// What may not be sent back. Nothing can tell it again, so it is not in
    /// the caches folder, which the system empties when it likes.
    private struct Memory: Codable {
        var left: [String: Left]?
        var replaced: [String: Entry]?
        var vacated: [String: [Vacated]]?
        var synced: [String: Synced]?
        var homes: [String: String]?
        var maybe: [String: String]?
        var unproven: Set<String>?
        var seen: Seen?
        var isEmpty: Bool {
            (left ?? [:]).isEmpty && (replaced ?? [:]).isEmpty && (vacated ?? [:]).isEmpty && (synced ?? [:]).isEmpty && (homes ?? [:]).isEmpty
                && (maybe ?? [:]).isEmpty && (unproven ?? []).isEmpty
        }
    }

    var bookKey: String { FolderMirror.sha256Hex(Data((serverURL + "\n" + vaultID).utf8)) }
    var reached: Int64 { max(cursor, seen?.cursor ?? 0) }

    private static func records(_ dir: URL, _ bookID: String) -> FolderMirrorCache? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: fileURL(dir: dir, bookID: bookID))).flatMap { try? dec.decode(FolderMirrorCache.self, from: $0) }
    }

    private static func storedMemory(_ dir: URL, _ bookID: String) -> Memory? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: memoryURL(dir: dir, bookID: bookID))).flatMap { try? dec.decode(Memory.self, from: $0) }
    }

    static func memoryURL(dir: URL, bookID: String) -> URL { dir.appendingPathComponent(bookID + ".memory.json") }

    /// `Application Support/lumi/books`.
    public static func defaultMemoryDir() -> URL {
        ReplicaStore.defaultRoot().deletingLastPathComponent().appendingPathComponent("books", isDirectory: true)
    }

    /// The book's records leave this device; `withMemory`: what may not be
    /// sent back too, when the folder is not the book's any more. When it
    /// stays, it also learns which notes these files were: one that is hidden
    /// before the next sign-in would look like a new file.
    static func erase(dir: URL, memory: URL, bookID: String, withMemory: Bool) {
        let fm = FileManager.default
        if !withMemory {
            var c = load(dir: dir, memory: memory, bookID: bookID, vaultID: "", serverURL: "")
            var all = c.vacated ?? [:], same = c.synced ?? [:]
            for (id, e) in c.notes {
                let place = FolderMirror.placeKey(e.path)
                same[FolderMirror.nameKey(id)] = Synced(same: e.same ?? "", names: e.names, unnamed: e.unnamed != false, file: e.file, gone: e.gone, place: place)
                let others = (all[place] ?? []).filter { $0.note != id }
                all[place] = Array(others.suffix(15)) + [Vacated(note: id, names: e.names, since: Date())]
            }
            if !c.notes.isEmpty {
                (c.vacated, c.synced) = (all, same)
                // The pass since the last sign-out may not have got as far.
                c.seen = storedMemory(memory, bookID)?.seen
                if let r = records(dir, bookID) {
                    let was = c.seen.flatMap { $0.book == r.bookKey ? $0.cursor : nil } ?? 0
                    c.seen = Seen(book: r.bookKey, cursor: max(was, r.reached))
                }
                // Not written down: the records stay, since only they say
                // which files are not new.
                do { try c.saveMemory(dir: memory, bookID: bookID) } catch { return }
            }
        }
        try? fm.removeItem(at: fileURL(dir: dir, bookID: bookID))
        guard withMemory else { return }
        try? fm.removeItem(at: memoryURL(dir: memory, bookID: bookID))
        try? fm.removeItem(at: FolderMirrorHub.owedURL(dir, bookID))
    }

    /// A missing or unreadable file yields a fresh cache (cursor 0 = full
    /// reconcile): the cache is derived data. A different vault or server
    /// starts over but keeps the note hashes (the files did not change) and
    /// what may not be sent. `memory`: where that is, `dir` when nil.
    public static func load(dir: URL, memory: URL? = nil, bookID: String, vaultID: String, serverURL: String) -> FolderMirrorCache {
        var fresh = FolderMirrorCache(vaultID: vaultID, serverURL: serverURL)
        let kept = storedMemory(memory ?? dir, bookID)
        if let kept { fresh.take(kept) }
        if fresh.seen?.book != fresh.bookKey { fresh.seen = nil }
        guard var disk = records(dir, bookID) else {
            // The records are lost. A file that does not say whose it is may
            // be a note that the server no longer shows: never a new one.
            for (id, place) in fresh.homes ?? [:] where fresh.vacated?[place]?.contains(where: { $0.note == id }) != true {
                fresh.vacated = (fresh.vacated ?? [:]).merging([place: [Vacated(note: id, names: nil, since: Date())]]) { Array($0.suffix(15)) + $1 }
            }
            return fresh
        }
        // An older file has it inside.
        if let kept { disk.take(kept) }
        if disk.seen?.book != disk.bookKey { disk.seen = nil }
        if disk.vaultID != vaultID || disk.serverURL != serverURL {
            fresh.notes = disk.notes
            fresh.left = disk.left
            fresh.vacated = disk.vacated
            fresh.replaced = disk.replaced
            fresh.synced = disk.synced
            fresh.homes = disk.homes
            fresh.maybe = disk.maybe
            fresh.unproven = disk.unproven
            fresh.spent = disk.spent
            fresh.ageless = disk.ageless
            return fresh
        }
        return disk
    }

    private mutating func take(_ m: Memory) {
        (left, replaced, vacated, synced) = (m.left, m.replaced, m.vacated, m.synced)
        (homes, maybe, unproven, seen) = (m.homes, m.maybe, m.unproven, m.seen)
    }

    /// Atomic writes at 0600: what may not be sent first, since the cursor
    /// in the other one says that it was seen.
    public func save(dir: URL, memory: URL? = nil, bookID: String) throws {
        try saveMemory(dir: memory ?? dir, bookID: bookID)
        var rest = self
        rest.take(Memory())
        try Self.write(rest, to: Self.fileURL(dir: dir, bookID: bookID))
    }

    private func saveMemory(dir: URL, bookID: String) throws {
        let homes = homesNow()
        let keep = Memory(left: left, replaced: replaced, vacated: vacated, synced: synced, homes: homes.isEmpty ? nil : homes, maybe: maybe, unproven: unproven, seen: seen)
        let at = Self.memoryURL(dir: dir, bookID: bookID)
        if !keep.isEmpty || FileManager.default.fileExists(atPath: at.path) { try Self.write(keep, to: at) }
    }

    /// One with no record yet stays: a pass after the records were lost may
    /// not have come to it.
    private func homesNow() -> [String: String] {
        var all = (homes ?? [:]).filter { notes[$0.key] == nil && left?[$0.key] == nil && replaced?[$0.key] == nil }
        for (id, e) in notes where e.bare == true && e.gone != true { all[id] = e.placeKey }
        return all
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let fm = FileManager.default, enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(value)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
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
    public var maySend: Bool { reason == .deleted || reason == .unknown || reason == .renamed }
}

/// A file whose note is the server's but for its properties: the server's
/// changes do not reach it. For this device's screen, as `FolderLeft`.
public struct FolderDiffers: Sendable, Hashable, Identifiable {
    public var path: String
    public var why: FolderMirrorCache.HeaderFault
    public init(path: String, why: FolderMirrorCache.HeaderFault) { (self.path, self.why) = (path, why) }
    public var id: String { path }
}

/// A new file that is not sent as it is. For this device's screen, as
/// `FolderLeft`.
public struct FolderHeld: Sendable, Hashable, Identifiable {
    /// The server's code for an id that its note no longer has.
    static let retired = "id_retired"

    public var path: String
    /// What the server answered, when it gave a code. Never translated.
    public var code: String?
    /// The file is from before its note moved.
    public var isOldCopy: Bool

    public init(path: String, code: String? = nil, isOldCopy: Bool = false) {
        (self.path, self.code, self.isOldCopy) = (path, code, isOldCopy || code == Self.retired)
    }

    public var id: String { path }

    /// A code as servers write them; anything else is not shown.
    static func code(_ s: String?) -> String? {
        guard let s, !s.isEmpty, s.utf8.count <= 64,
              s.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A || $0 >= 0x30 && $0 <= 0x39 || $0 == 0x5F }) else { return nil }
        return s
    }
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
    public var holding: [FolderHeld] = []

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
/// - A note comes down as the server has it: one whose properties have no
///   `id` gets none here. Which note its file is stays in the records, and
///   in the memory apart from them.
/// - A file with no id is tied to its note under another name by the disk's
///   mark of it (`BookFiles.mark`), edited or not, or by its text when only
///   one missing file had it and only one new file has it. When neither tells,
///   the new files with no id that are there wait for the person.
/// - Limit: one that was away while a pass ran (moved out of the folder), and
///   comes back both edited and saved as another file, goes up as a new note.
///   A canvas has its path for an id, so a renamed one is always a new one.
/// - Limit: a server that went back to a backup while nobody was signed in
///   here, and is past the old cursor by the next sign-in, looks like one
///   that did not. Older text does not take a file for a note that was not
///   changed after the restore, or whose change is still behind that cursor;
///   one changed past it takes a file with no edits here.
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
    /// Files of notes that were synced at the last sign-out and are under
    /// another name now, by a hash of the note's id.
    private var renamed: [String: String] = [:]
    /// Every folder of the book, and every file that is no known note's,
    /// could be read.
    private var sawAll = true
    /// Writes the cache down in the middle of a pass.
    private let save: (@Sendable (FolderMirrorCache) throws -> Void)?

    public init(root: URL, api: any FolderMirrorAPI, cache: FolderMirrorCache, sendNew: Bool = true, relist: Bool = false, agreed: Set<FolderLeft> = [],
                save: (@Sendable (FolderMirrorCache) throws -> Void)? = nil) {
        self.save = save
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
                            sendNew: Bool = true, relist: Bool = false, agreed: Set<FolderLeft> = [],
                            save: (@Sendable (FolderMirrorCache) throws -> Void)? = nil) async -> (FolderMirrorCache, Result<FolderMirrorStats, FolderMirrorError>) {
        let m = FolderMirror(root: root, api: api, cache: cache, sendNew: sendNew, relist: relist, agreed: agreed, save: save)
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
        hashGonePlaces()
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
        cache.heldWhy?[path] = nil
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
        // From before it was kept whether the file says an id.
        for (id, e) in cache.notes where e.unnamed == nil {
            if let text = read(e.path).flatMap({ String(data: $0, encoding: .utf8) }) { stamp(id, text, rel: e.path) }
        }
    }

    /// What tells the note's file again when it has another name.
    private func stamp(_ id: String, _ text: String, rel: String) {
        let unnamed = !Self.isCanvas(rel) && !LinkScan.hasFrontmatterID(text)
        cache.notes[id]?.unnamed = unnamed
        cache.notes[id]?.file = unnamed ? files.mark(rel) : nil
        cache.notes[id]?.bare = Self.isBare(text, id: id, rel: rel)
    }

    // MARK: Catch-up

    func catchUp(_ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        var resyncs = 0, isOwed = true
        while true {
            let page: VaultChangesResponse
            do {
                page = try await api.changes(after: cache.cursor, limit: Self.pageSize)
            } catch {
                guard case let .resyncRequired(head) = error else { throw error }
                resyncs += 1
                if resyncs > 1 { throw .transient("changes: 410 again right after a resync") }
                if head >= cache.reached, cache.relisting != true, isOwed {
                    isOwed = false
                    try await applyOwed(&st)
                }
                try await listAgain(&st, head: head)
                continue
            }
            if page.head < cache.reached || cache.relisting == true {
                resyncs += 1
                if resyncs > 1 { throw .transient("changes: the server went back again right after a resync") }
                try await listAgain(&st, head: page.head)
                continue
            }
            // Not before it is known that the server did not go back.
            if isOwed {
                isOwed = false
                try await applyOwed(&st)
            }
            // What left first: it may leave its path to another note.
            for d in page.left.sorted(by: { $0.seq < $1.seq }) {
                // From an earlier life of a note that was there since.
                if let seen = cache.seen, d.seq <= seen.cursor, cache.synced?[Self.nameKey(d.id)] != nil { continue }
                switch d.goneReason {
                case .deleted: applyDelete(d.id, &st)
                case .rekeyed(let new): rekey(d.id, to: new, &st)
                case .hidden: lose(d.id, .hidden)
                case .unknown, .unanswered, .listed, .restored: lose(d.id, .unknown)
                }
            }
            // Not changed since the last sign-out, and so what its file said
            // then. When it says less, the server went back while nobody was
            // signed in, and the file stays.
            if let seen = cache.seen {
                let old = page.live.filter { page.noteSeqs[$0.id].map { $0 <= seen.cursor } ?? false }.map { Self.nameKey($0.id) }
                if !old.isEmpty { cache.unproven = (cache.unproven ?? []).union(old) }
            }
            for n in page.live { try await apply(n, &st) }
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
        cache.seen = nil
        if let all = cache.unproven {
            let known = Set(cache.notes.keys).union((cache.left ?? [:]).keys).union((cache.replaced ?? [:]).keys)
            let kept = all.intersection(Set(known.map(Self.nameKey)).union((cache.synced ?? [:]).keys))
            cache.unproven = kept.isEmpty ? nil : kept
        }
    }

    /// What an earlier pass could not finish.
    private func applyOwed(_ st: inout FolderMirrorStats) async throws(FolderMirrorError) {
        for id in cache.undeleted ?? [] { applyDelete(id, &st) }
        for (id, s) in cache.stuck ?? [:] {
            try await apply(RemoteNote(id: id, vaultID: UUID(), path: s.path, title: s.title ?? "", createdAt: nil, updatedAt: nil, kind: s.kind), &st)
        }
    }

    /// Every note again, and the cursor at `head`. The server is behind it
    /// when it went back to a backup: then the cursor goes down, no file
    /// takes the older text (it may be the only one with the newer), and a
    /// note that is not there keeps its file, sent as a new one only when
    /// the person says so. That it went back is written down before the first
    /// file is touched: a pass that stops halfway is not the last to know,
    /// also when the server is past the old cursor again by then.
    private func listAgain(_ st: inout FolderMirrorStats, head: Int64) async throws(FolderMirrorError) {
        if head < cache.reached {
            let known = Set(cache.notes.keys).union((cache.left ?? [:]).keys).union((cache.replaced ?? [:]).keys)
            cache.unproven = Set(known.map(Self.nameKey)).union((cache.synced ?? [:]).keys)
            (cache.cursor, cache.relisting, cache.seen) = (head, true, nil)
            do { try save?(cache) } catch { throw .transient("the cache could not be written") }
        }
        let notes = try await api.allNotes()
        for n in notes { try await apply(n, &st) }
        // The list is read in pages, and a live note can fall
        // between two of them: its absence alone says nothing.
        let known = Set(cache.notes.keys).union((cache.stuck ?? [:]).keys).union((cache.replaced ?? [:]).keys)
        try await ask(known.subtracting(notes.map(\.id)), &st)
        (cache.cursor, cache.relisting) = (head, nil)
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
        if cache.left?[rn.id] == nil { adopt(rn.id) }
        let localRel = index?[rn.id]
        // Asked before the server is: a path through a link is not the book's.
        let taken = try check(dest)
        if let lr = localRel, lr != dest { _ = try check(lr) }
        let was = localRel.flatMap(read)
        let c: RemoteNoteContent
        if let given { c = given } else { c = try await api.noteContent(rn.id) }
        resume(rn.id)
        adopt(rn.id)
        // Its record was lost, and the file does not say its id: whether it
        // was edited is not known, so the record matches no text.
        if let localRel, cache.notes[rn.id] == nil, cache.homes?[rn.id] == Self.placeKey(localRel) {
            cache.notes[rn.id] = .init(path: localRel, hash: "", head: "", bare: true)
        }
        // Its record matches no text: the same one is taken as synced again,
        // another stays as an edit made here.
        if cache.unproven?.remove(Self.nameKey(rn.id)) != nil {
            cache.notes[rn.id]?.hash = ""
            cache.notes[rn.id]?.head = ""
        }
        guard let lr = localRel, let was else {
            if localRel == nil, taken, settle(rn.id, at: dest, c) { return }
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
            learnName(rn.id, local, rel: lr)
            if taken || !move(lr, to: dest, saying: was) {
                dest = lr // the target is another file's: update in place
            } else {
                st.moved += 1
                vacate(Self.placeKey(lr), of: rn.id, names: cache.notes[rn.id]?.names, for: dest)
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

    /// The file at the note's own path says no id, and what it says is the
    /// server's: it is the note's. True: recorded as such.
    private func settle(_ id: String, at rel: String, _ c: RemoteNoteContent) -> Bool {
        guard !Self.isCanvas(rel), let text = read(rel).flatMap({ String(data: $0, encoding: .utf8) }), !LinkScan.hasFrontmatterID(text),
              Self.bodyHash(Self.body(of: text, rel: rel)) == Self.bodyHash(c.body), Self.sameHeader(text, c, rel: rel),
              !cache.notes.values.contains(where: { $0.path == rel }) else { return false }
        // Its path had named another note.
        let byPath = LinkScan.noteID(path: rel, content: "")
        if index?[byPath] == rel { index?[byPath] = nil }
        index?[id] = rel
        record(id, rel, text)
        return true
    }

    /// Whether nothing but the record says that the file is note `id`.
    private static func isBare(_ text: String, id: String, rel: String) -> Bool? {
        !isCanvas(rel) && LinkScan.noteID(path: rel, content: "") != id && !LinkScan.hasFrontmatterID(text) ? true : nil
    }

    /// The note's file is somewhere else from here on. One saved here again
    /// without an id, or with another the note had, is known only by its
    /// place, so the place is remembered. Notes may have had it in turn.
    private func vacate(_ place: String, of id: String, names: [String]?, for dest: String) {
        guard place != Self.placeKey(dest) else { return }
        var all = cache.vacated ?? [:]
        let others = (all[place] ?? []).filter { $0.note != id }
        all[place] = Array(others.suffix(15)) + [FolderMirrorCache.Vacated(note: id, names: names, since: Date())]
        cache.vacated = all
    }

    /// There is still a file at the place: its year starts again (not on
    /// every pass, which would write the memory each time).
    private func stillUsed(_ place: String, _ notes: [String]) {
        let limit = Date().addingTimeInterval(-30 * 86400)
        guard let all = cache.vacated?[place], all.contains(where: { $0.since < limit && notes.contains($0.note) }) else { return }
        cache.vacated?[place] = all.map { v in
            var v = v
            if notes.contains(v.note) { v.since = Date() }
            return v
        }
    }

    static let placeAge: TimeInterval = 365 * 86400

    /// Only once the files there were looked at: after a year signed out the
    /// first pass still has to know them.
    private func forgetOldPlaces() {
        guard let all = cache.vacated else { return }
        let limit = Date().addingTimeInterval(-Self.placeAge)
        let kept = all.mapValues { $0.filter { $0.since > limit } }.filter { !$0.value.isEmpty }
        cache.vacated = kept.isEmpty ? nil : kept
    }

    /// A path is kept only while there is a file at it; after that a hash is
    /// enough to know one that comes back.
    private func hashGonePlaces() {
        for (id, l) in cache.left ?? [:] where !l.path.isEmpty && (try? files.exists(l.path)) == false {
            cache.left?[id]?.place = l.placeKey
            cache.left?[id]?.path = ""
        }
        for (id, e) in cache.replaced ?? [:] where e.place == nil {
            cache.replaced?[id]?.place = e.placeKey
            cache.replaced?[id]?.path = ""
        }
    }

    static func placeKey(_ path: String) -> String { sha256Hex(Data(Leavers.fold(path).utf8)) }
    static func nameKey(_ id: String) -> String { sha256Hex(Data(id.utf8)) }

    /// The id in the file of note `id`, when it is another one.
    private static func otherName(_ text: String, of id: String, rel: String) -> String? {
        guard !isCanvas(rel), LinkScan.hasFrontmatterID(text) else { return nil }
        let named = LinkScan.noteID(path: rel, content: text)
        return named.isEmpty || named == id ? nil : nameKey(named)
    }

    private static func adding(_ name: String?, to names: [String]?) -> [String]? {
        guard let name, names?.contains(name) != true else { return names }
        return Array(((names ?? []) + [name]).suffix(8))
    }

    private func learnName(_ id: String, _ text: String, rel: String) {
        guard let e = cache.notes[id] else { return }
        cache.notes[id]?.names = Self.adding(Self.otherName(text, of: id, rel: rel), to: e.names)
    }

    /// Deleted on the server: a clean file goes too. The mark stays either
    /// way, for a file that comes back from a backup.
    func applyDelete(_ id: String, _ st: inout FolderMirrorStats) {
        buildIndex()
        adopt(id)
        mark(id, .deleted)
        func forget() { cache.notes[id] = nil; cache.undeleted?.remove(id) }
        guard let rel = index?[id] else { return forget() }
        do throws(BookFiles.Problem) {
            let data = try files.read(rel)
            guard let text = String(data: data, encoding: .utf8), isClean(id, text: text, rel: rel),
                  cache.unproven?.contains(Self.nameKey(id)) != true else { throw .changed }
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
        if let path, !path.isEmpty { (l.path, l.place) = (path, nil) } else if let place = e?.place { (l.path, l.place) = ("", place) }
        if let e { (l.hash, l.head) = (e.hash, e.head) }
        l.add(e?.hash)
        for n in e?.names ?? [] { l.names = Self.adding(n, to: l.names) }
        if isHere, let path, !path.isEmpty, let text = read(path).flatMap({ String(data: $0, encoding: .utf8) }) {
            l.add(Self.bodyHash(Self.body(of: text, rel: path)))
            l.names = Self.adding(Self.otherName(text, of: id, rel: path), to: l.names)
        }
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
        adopt(id)
        mark(id, reason)
        cache.notes[id] = nil
        cache.undeleted?.remove(id)
    }

    /// The server lists it again: its file, when it is still there, goes on
    /// from the record it had.
    private func resume(_ id: String) {
        guard let l = cache.left?.removeValue(forKey: id), let hash = l.hash, cache.notes[id] == nil,
              let path = index?[id] else { return }
        cache.notes[id] = .init(path: path, hash: hash, head: l.head ?? "", names: l.names)
        if let text = read(path).flatMap({ String(data: $0, encoding: .utf8) }) { stamp(id, text, rel: path) }
    }

    /// The first time after a sign-in: a file that still says what both sides
    /// had at the sign-out gets its record back. Any other is the note's too,
    /// with edits: its record matches no text, so it stays as it is and does
    /// not go up as a new file.
    private func adopt(_ id: String) {
        guard cache.notes[id] == nil, let s = cache.synced?[Self.nameKey(id)] else { return }
        // Under another id the note had, when the file still says that one.
        if index?[id] == nil, let names = s.names,
           let other = index?.keys.first(where: { cache.notes[$0] == nil && names.contains(Self.nameKey($0)) }) {
            let at = index?.removeValue(forKey: other)
            index?[id] = at
        }
        if index?[id] == nil, let rel = renamed[Self.nameKey(id)] { index?[id] = rel }
        guard let rel = index?[id], let text = read(rel).flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        let names = Self.adding(Self.otherName(text, of: id, rel: rel), to: s.names)
        let bare = Self.isBare(text, id: id, rel: rel)
        let e = FolderMirrorCache.Entry(path: rel, hash: Self.bodyHash(Self.body(of: text, rel: rel)), head: Self.headHash(text, rel: rel), names: names, bare: bare)
        cache.notes[id] = e.same == s.same ? e : .init(path: rel, hash: "", head: "", names: names, bare: bare)
        stamp(id, text, rel: rel)
        cache.synced?[Self.nameKey(id)] = nil
    }

    /// The same note under another id (§8.7): its record moves, and in its
    /// file only the `id` line changes.
    private func rekey(_ old: String, to new: String, _ st: inout FolderMirrorStats) {
        buildIndex()
        adopt(old)
        let e = cache.notes[old], rel = index?[old]
        // Any file with the old id is from before the move.
        mark(old, .rekeyed)
        cache.notes[old] = nil
        cache.undeleted?.remove(old)
        if cache.unproven?.contains(Self.nameKey(old)) == true { cache.unproven?.insert(Self.nameKey(new)) }
        guard cache.notes[new] == nil, index?[new] == nil else { return }
        index?[old] = nil
        guard let rel else { return }
        index?[new] = rel
        cache.notes[new] = .init(path: rel, hash: e?.hash ?? "", head: e?.head ?? "", why: e?.why, names: e?.names)
        guard !Self.isCanvas(rel), let data = read(rel), let text = String(data: data, encoding: .utf8) else { return }
        stamp(new, text, rel: rel)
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
        /// Place and other name → the note.
        private let byName: [String: String]
        private var byText: [String: String] = [:]

        /// A Mac's disk takes `A.md` and `a.md` for one name.
        static func fold(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

        init(_ left: [String: FolderMirrorCache.Left]) {
            self.left = left
            var paths: [String: String] = [:], texts: [String: String] = [:], names: [String: String] = [:]
            // Of two, the one that may not be sent.
            for (id, l) in left {
                let wins = !Leavers.maySend(l.reason)
                if let place = l.placeKey {
                    if paths[place] == nil || wins { paths[place] = id }
                    for n in l.names ?? [] where names[place + "\n" + n] == nil || wins { names[place + "\n" + n] = id }
                }
                for t in l.texts where texts[t] == nil || wins { texts[t] = id }
            }
            (byPath, byText, byName) = (paths, texts, names)
        }

        /// The note that left whose file this is, by its id, or by its place
        /// when it names none, or another the note had.
        func owner(id: String, named: Bool, path: String) -> String? {
            if left[id] != nil { return id }
            let place = FolderMirror.placeKey(path)
            return named ? byName[place + "\n" + FolderMirror.nameKey(id)] : byPath[place]
        }

        /// Of the notes whose place this was: the one whose rule holds the
        /// file now. nil: one of them is still in the book.
        func owner(among notes: [String]) -> String? {
            let gone = notes.filter { left[$0] != nil }
            return gone.first { !maySend($0) } ?? (gone.count == notes.count ? gone.first : nil)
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
        // The one in use is from the start of the pass: a file may have been
        // renamed since, and would look new in the scan.
        index = nil
        buildIndex()
        let knownPaths = Set(cache.notes.values.map(\.path)).union((cache.stuck ?? [:]).values.map(\.path))
        let stuckIDs = Set((cache.stuck ?? [:]).keys)
        var held = cache.held ?? [:], why = cache.heldWhy ?? [:]
        // A held file that changed or went away is forgotten (sent again).
        let present = Dictionary(manifest.entries.map { ($0.path, $0.sha256) }, uniquingKeysWith: { a, _ in a })
        for (p, sha) in held where present[p] != sha { held[p] = nil }
        // Of the notes that were synced at the last sign-out and that the
        // server has not listed since: their ids, and their texts.
        let synced = cache.synced ?? [:]
        let syncedNames = Set(synced.keys).union(synced.values.flatMap { $0.names ?? [] })
        let syncedTexts = Set(synced.values.map(\.same)).subtracting([""])
        var found: [(entry: LinkEntry, text: String, hash: String, owner: String?, isKnown: Bool)] = []
        var leavers = Leavers(cache.left ?? [:])
        for e in manifest.entries where e.isNote && e.state == .pending {
            if knownPaths.contains(e.path) { continue }
            // The notes whose file was here until it moved.
            let before = cache.vacated?[Self.placeKey(e.path)] ?? []
            if before.isEmpty, cache.notes[e.noteID] != nil || stuckIDs.contains(e.noteID) { continue }
            guard let text = read(e.path).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
            let hash = Self.bodyHash(Self.body(of: text, rel: e.path))
            // Asked of the text as it is now, not as it was scanned.
            let id = LinkScan.noteID(path: e.path, content: text), named = !Self.isCanvas(e.path) && LinkScan.hasFrontmatterID(text)
            var owner = leavers.owner(id: id, named: named, path: e.path)
            if owner == nil {
                let name = Self.nameKey(id)
                let was = before.filter { !named || $0.note == id || $0.names?.contains(name) == true }.map(\.note)
                stillUsed(Self.placeKey(e.path), was)
                owner = leavers.owner(among: was)
                if owner == nil, !was.isEmpty {
                    // Saved again by an editor that had it open: the text is
                    // that note's, which may be in a restricted folder now.
                    st.holding.append(FolderHeld(path: e.path, isOldCopy: true))
                    continue
                }
            }
            let isKnown = cache.notes[id] != nil || stuckIDs.contains(id)
            if owner == nil, !isKnown {
                // Renamed since the sign-out, and its note is out of sight
                // with no word about it: not a new file, edited or not.
                let same = FolderMirrorCache.Entry(path: e.path, hash: hash, head: Self.headHash(text, rel: e.path)).same
                if syncedNames.contains(Self.nameKey(id)) || renamed.values.contains(e.path) || hash != Self.noText && same.map(syncedTexts.contains) == true {
                    st.holding.append(FolderHeld(path: e.path, isOldCopy: true))
                    continue
                }
                // Maybe a note of the book under another name.
                let sha = Self.sha256Hex(Data(text.utf8))
                if !named, !Self.isCanvas(e.path), cache.maybe?[Self.placeKey(e.path)] != nil, !isAgreed(e.path, sha: sha) {
                    st.left.append(FolderLeft(path: e.path, noteID: "", reason: .renamed, sha: sha, server: cache.serverURL, vault: cache.vaultID))
                    continue
                }
            }
            if let owner {
                // Written on since it left: a copy of that is no new note.
                cache.left?[owner]?.add(hash)
                if hash != Self.noText { leavers.learn(hash, of: owner) }
            } else if isKnown {
                continue
            }
            found.append((e, text, hash, owner, isKnown))
        }
        forgetOldPlaces()
        // Files the person said to send, by path → the note that left and
        // what was read. The mark stays until none of them is refused.
        var going: [String: (owner: String, sha: String, id: String)] = [:]
        var candidates: [(entry: LinkEntry, note: LinkImportNote)] = []
        var waiting: [(entry: LinkEntry, note: LinkImportNote)] = []
        var closed = (cache.heldClosed ?? []).filter { held[$0] != nil }
        for (e, text, hash, owner, isKnown) in found {
            let sha = Self.sha256Hex(Data(text.utf8)), mayGo = isAgreed(e.path, sha: sha)
            var who = owner
            // The text of one that may not be sent stays, whoever else had it.
            if let other = leavers.copied(hash), who == nil || !leavers.maySend(other) { who = other }
            if let who {
                // Never a hidden one, whatever was agreed.
                guard mayGo, !isKnown, leavers.maySend(who) else { report(e.path, who, sha: sha, &st); continue }
                going[e.path] = (who, sha, LinkScan.noteID(path: e.path, content: text))
            }
            if mayGo { held[e.path] = nil }
            if held[e.path] != nil, !closed.contains(e.path) { continue }
            let key = "mirror-" + String(Self.sha256Hex(Data((cache.vaultID + "\n" + e.path + "\n" + e.sha256).utf8)).prefix(40))
            let note = LinkImportNote(key: key, path: e.path, content: text, mtime: e.mtime)
            if held[e.path] == nil { candidates.append((e, note)) } else { waiting.append((e, note)) }
        }
        defer {
            cache.held = held.isEmpty ? nil : held
            why = why.filter { held[$0.key] != nil }
            cache.heldWhy = why.isEmpty ? nil : why
            closed = closed.filter { held[$0] != nil }
            cache.heldClosed = closed.isEmpty ? nil : closed
        }
        func hold(_ e: LinkEntry, _ code: String?, status: Int = 0) {
            held[e.path] = e.sha256
            why[e.path] = FolderHeld.code(code)
            if status == 403 { closed.insert(e.path) } else { closed.remove(e.path) }
            st.held.append(e.path)
        }
        // The book took no writes. One file, the smallest, asks whether it
        // does now, for all of them.
        if let first = waiting.min(by: { $0.note.content.utf8.count < $1.note.content.utf8.count }) {
            do {
                _ = try await api.importNotes(LinkImportRequest(job: "mirror", dryRun: true, onConflict: "keep_both", notes: [first.note]))
                for w in waiting { held[w.entry.path] = nil }
                candidates += waiting
            } catch {
                guard case let .refused(status, code) = error else { throw error }
                if status == 403 { for w in waiting { why[w.entry.path] = FolderHeld.code(code) } }
            }
        }
        for batch in Self.batches(candidates) {
            // Dry run first: only notes the server would CREATE as they are
            // are sent; an id or path conflict is never turned into a copy
            // behind the person's back.
            let dry: LinkImportResponse
            do {
                dry = try await api.importNotes(LinkImportRequest(job: "mirror", dryRun: true, onConflict: "keep_both",
                                                                  notes: batch.map(\.note)))
            } catch {
                guard case let .refused(status, code) = error else { throw error }
                for c in batch { hold(c.entry, code, status: status) }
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
                    hold(c.entry, r?.error)
                }
            }
            guard !send.isEmpty else { continue }
            let real: LinkImportResponse
            do {
                real = try await api.importNotes(LinkImportRequest(job: "mirror", dryRun: false, onConflict: "keep_both",
                                                                   notes: send.map(\.note)))
            } catch {
                guard case let .refused(status, code) = error else { throw error }
                for c in send { hold(c.entry, code, status: status) }
                continue
            }
            let got = Dictionary(real.results.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for c in send {
                guard let r = got[c.note.key], r.status == "created" || r.status == "exists",
                      r.path.isEmpty || r.path == c.entry.path else {
                    // Landed elsewhere (a race made it a keep_both copy) or
                    // refused: the next catch-up brings the copy down.
                    hold(c.entry, got[c.note.key]?.error)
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
            // Now it is known why the note left: asking again is no use. The
            // file may name another one, which says nothing about this.
            if why[path] == FolderHeld.retired, g.id == g.owner { cache.left?[g.owner]?.reason = .rekeyed }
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
        if let before = cache.notes[id] ?? cache.replaced?[id] { vacate(before.placeKey, of: id, names: before.names, for: rel) }
        let names = Self.adding(Self.otherName(text, of: id, rel: rel), to: cache.notes[id]?.names ?? cache.replaced?[id]?.names)
        cache.notes[id] = .init(path: rel, hash: Self.bodyHash(Self.body(of: text, rel: rel)), head: why == nil ? Self.headHash(text, rel: rel) : "", why: why,
                                seen: why == nil ? nil : Self.headHash(text, rel: rel), names: names)
        stamp(id, text, rel: rel)
        cache.unproven?.remove(Self.nameKey(id))
        cache.maybe?[Self.placeKey(rel)] = nil
        cache.replaced?[id] = nil
        cache.synced?[Self.nameKey(id)] = nil
        if cache.synced?.isEmpty == true { cache.synced = nil }
    }

    /// Files that were not taken and have not changed since, on every pass.
    /// Those of a note that left are listed with it.
    private func listHeld(_ st: inout FolderMirrorStats) {
        let told = Set(st.left.map(\.path)).union(st.holding.map(\.path))
        for (path, sha) in cache.held ?? [:] where !told.contains(path) && read(path).map(Self.sha256Hex) == sha {
            st.holding.append(FolderHeld(path: path, code: cache.heldWhy?[path]))
        }
        st.holding.sort { $0.path < $1.path }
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
            var props = m
            // The file has the note's id, and the server's properties do not:
            // it stays, as nothing says to take it away.
            if m["id"] == nil, let local, LinkScan.hasFrontmatterID(local), LinkScan.noteID(path: path, content: local) == c.id {
                props["id"] = .string(c.id)
            }
            return LinkServerText.render(path: c.path, frontmatter: .object(props), body: String(body))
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
        sawAll = true
        var idx: [String: String] = [:]
        var claimed = Set<String>(), gone = Set<String>()
        // Behind a link: still the note's place, where nothing is done.
        for (id, e) in cache.notes where (try? files.exists(e.path)) != false {
            if isAnother(e.path, than: id, head: e.head) { gone.insert(id); continue }
            idx[id] = e.path
            claimed.insert(e.path)
            // An editor may save it as another file.
            if e.unnamed == true { cache.notes[id]?.file = files.mark(e.path) }
            cache.notes[id]?.gone = nil
        }
        for (id, l) in cache.left ?? [:] where idx[id] == nil && !l.path.isEmpty && !claimed.contains(l.path) {
            guard (try? files.exists(l.path)) == true, !isAnother(l.path, than: id, head: nil) else { continue }
            idx[id] = l.path
            claimed.insert(l.path)
        }
        let homes = Dictionary((cache.homes ?? [:]).map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let all = walk()
        var loose: [Loose] = []
        for rel in all where !claimed.contains(rel) {
            // One that cannot be read may be the missing one.
            guard let data = read(rel) else { sawAll = false; continue }
            guard let text = String(data: data, encoding: .utf8) else { continue }
            // It does not say its id: the note that was known to be here.
            if !homes.isEmpty, !Self.isCanvas(rel), let id = homes[Self.placeKey(rel)], cache.notes[id] == nil, idx[id] == nil,
               !LinkScan.hasFrontmatterID(text) {
                idx[id] = rel
                continue
            }
            let id = LinkScan.noteID(path: rel, content: text)
            if !Self.isCanvas(rel), !LinkScan.hasFrontmatterID(text) {
                loose.append(Loose(rel: rel, id: id, text: Self.bodyHash(Self.body(of: text, rel: rel)), head: Self.headHash(text, rel: rel),
                                   file: files.mark(rel), wasHeld: cache.held?[rel] == Self.sha256Hex(data)))
                continue
            }
            if idx[id] == nil { idx[id] = rel }
        }
        let tied = findRenamed(&idx, loose, all)
        for l in loose where !tied.contains(l.rel) && idx[l.id] == nil { idx[l.id] = l.rel }
        // One that has a file again goes on from its record.
        for (id, e) in cache.replaced ?? [:] {
            guard let rel = idx[id] else { continue }
            if cache.notes[id] == nil {
                // Its old place is remembered by hash, as after a move.
                vacate(e.placeKey, of: id, names: e.names, for: rel)
                cache.notes[id] = e
                cache.notes[id]?.path = rel
                cache.notes[id]?.place = nil
            }
            cache.replaced?[id] = nil
        }
        // Its own file is elsewhere now, or nowhere.
        for id in gone {
            if let rel = idx[id] { cache.notes[id]?.path = rel } else {
                var kept = cache.replaced ?? [:]
                kept[id] = cache.notes.removeValue(forKey: id).map { e in
                    var e = e
                    (e.place, e.path) = (e.placeKey, "")
                    return e
                }
                cache.replaced = kept
            }
        }
        index = idx
    }

    /// A file that is no note's by the records, and that says no id.
    private struct Loose {
        var rel: String
        /// The one its path gives.
        var id: String
        var text: String
        var head: String
        var file: String?
        /// Not taken by an earlier pass, and as it was then.
        var wasHeld: Bool
        var same: String? { text == FolderMirror.noText ? nil : FolderMirrorCache.Entry(path: rel, hash: text, head: head).same }
    }

    /// A note whose file says no id and is not where it was.
    private struct Lost {
        /// nil: known by `name` alone, since the sign-out.
        var id: String?
        var name: String
        var same: String?
        var file: String?
        var gone: Bool
    }

    /// Finds the files of notes that say no id under their new names, and
    /// returns those. With no such file for one that went missing since the
    /// last pass, each new file with no id that is here may be it.
    private func findRenamed(_ idx: inout [String: String], _ loose: [Loose], _ all: [String]) -> Set<String> {
        let byPath = Set(loose.map(\.id)), byPathName = Set(loose.map { Self.nameKey($0.id) })
        var lost: [Lost] = []
        for (id, e) in cache.notes where idx[id] == nil && e.unnamed != false && !Self.isCanvas(e.path) && !byPath.contains(id) {
            let head = e.head?.isEmpty == false ? e.head : e.seen
            let same = e.hash == Self.noText ? nil : FolderMirrorCache.Entry(path: "", hash: e.hash, head: head).same
            lost.append(Lost(id: id, name: Self.nameKey(id), same: same, file: e.file, gone: e.gone == true))
        }
        let here: Set<String> = cache.synced == nil && cache.homes == nil ? [] : Set(all.map(Self.placeKey))
        let said: Set<String> = cache.synced == nil ? [] : Set(idx.keys.map(Self.nameKey))
        let empty = FolderMirrorCache.Entry(path: "", hash: Self.noText, head: Self.headHash("", rel: "")).same
        for (name, s) in cache.synced ?? [:] where s.unnamed == true && !said.contains(name) && !byPathName.contains(name) {
            guard let place = s.place, !here.contains(place) else { continue }
            lost.append(Lost(id: nil, name: name, same: s.same.isEmpty || s.same == empty ? nil : s.same, file: s.file, gone: s.gone == true))
        }
        // Its record was lost too: only that it was somewhere is known.
        let homeless = (cache.homes ?? [:]).filter { id, place in
            idx[id] == nil && cache.notes[id] == nil && cache.left?[id] == nil && cache.replaced?[id] == nil
                && cache.synced?[Self.nameKey(id)] == nil && !here.contains(place)
        }.keys

        let places = Set((cache.synced ?? [:]).values.compactMap(\.place))
        // The path is a note's own, or where one was at the sign-out.
        var open = loose.filter { l in
            !l.wasHeld && (cache.notes[l.id] == nil || idx[l.id] != nil) && cache.synced?[Self.nameKey(l.id)] == nil && !places.contains(Self.placeKey(l.rel))
        }
        var tied = Set<String>()
        func tie(_ key: (Lost) -> String?, _ keyOf: (Loose) -> String?, _ may: (Lost, Loose) -> Bool) {
            let files = Dictionary(grouping: open.filter { keyOf($0) != nil }, by: { keyOf($0)! })
            let notes = Dictionary(grouping: lost.filter { key($0) != nil }, by: { key($0)! })
            for (k, n) in notes {
                guard n.count == 1, let f = files[k], f.count == 1, may(n[0], f[0]) else { continue }
                let l = f[0], x = n[0]
                tied.insert(l.rel)
                if let id = x.id {
                    if let e = cache.notes[id] { vacate(e.placeKey, of: id, names: e.names, for: l.rel) }
                    idx[id] = l.rel
                    cache.notes[id]?.path = l.rel
                    cache.notes[id]?.place = nil
                    cache.notes[id]?.unnamed = true
                    cache.notes[id]?.file = l.file
                    cache.notes[id]?.gone = nil
                    cache.notes[id]?.bare = LinkScan.noteID(path: l.rel, content: "") != id ? true : nil
                } else {
                    renamed[x.name] = l.rel
                }
                lost.removeAll { $0.name == x.name }
                open.removeAll { $0.rel == l.rel }
            }
        }
        var maybe = cache.maybe ?? [:]
        tie({ $0.file }, { $0.file }) { _, _ in true }
        // After a pass that did not find it, a file may say the same by
        // chance (a note made from the same template): it waits.
        tie({ $0.same }, { $0.same }) { x, _ in !x.gone }

        let waits = !homeless.isEmpty || lost.contains { !$0.gone }
        let texts = Set(lost.compactMap(\.same)), marks = Set(maybe.values).subtracting([""])
        for l in open where maybe[Self.placeKey(l.rel)] == nil {
            // The last: one that waits, renamed.
            if waits || l.same.map(texts.contains) == true || l.file.map(marks.contains) == true { maybe[Self.placeKey(l.rel)] = l.file ?? "" }
        }
        if sawAll {
            for x in lost {
                if let id = x.id { cache.notes[id]?.gone = true } else { cache.synced?[x.name]?.gone = true }
            }
            for id in homeless { cache.homes?[id] = nil }
            let left = Set(loose.filter { !tied.contains($0.rel) }.map { Self.placeKey($0.rel) })
            maybe = maybe.filter { left.contains($0.key) }
        }
        cache.maybe = maybe.isEmpty ? nil : maybe
        return tied
    }

    /// Whether the file at a note's place says it is another note, and was
    /// not like that when the server's text was put there.
    private func isAnother(_ rel: String, than id: String, head: String?) -> Bool {
        guard !Self.isCanvas(rel), let text = read(rel).flatMap({ String(data: $0, encoding: .utf8) }), LinkScan.hasFrontmatterID(text) else { return false }
        let named = LinkScan.noteID(path: rel, content: text)
        // The old id, still in the file of a note that got a new one.
        if named == id || cache.left?[named]?.reason == .rekeyed { return false }
        // Another id that this very note had.
        if (cache.notes[id]?.names ?? cache.left?[id]?.names)?.contains(Self.nameKey(named)) == true { return false }
        return head != Self.headHash(text, rel: rel)
    }

    private func walk() -> [String] {
        var out: [String] = []
        let fm = FileManager.default
        func go(_ dir: URL, _ prefix: String) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { sawAll = false; return }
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
