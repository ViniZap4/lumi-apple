import Foundation
import CryptoKit
import Synchronization

/// Identity of one persisted note replica: `(server_url, account,
/// vault_id, note_id)`. Two accounts on the same server never share a
/// replica, and neither do two vaults (a re-created vault has a new id).
public struct ReplicaKey: Sendable, Hashable, Codable, CustomStringConvertible {
    public let serverURL: String
    public let username: String
    public let vaultID: UUID
    public let noteID: String

    public init(account: AccountKey, vaultID: UUID, noteID: String) {
        self.serverURL = account.serverURL
        self.username = account.username
        self.vaultID = vaultID
        self.noteID = noteID
    }

    public var account: AccountKey { AccountKey(serverURL: serverURL, username: username) }

    public var description: String { "\(account)/\(vaultID.uuidString.lowercased())/\(noteID)" }
}

/// Persisted facts about a replica, next to its Yjs state.
public struct ReplicaMeta: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var serverURL: String
    public var username: String
    public var vaultID: UUID
    public var noteID: String
    /// Last known title / path, for the conflict copy and the recovery list.
    public var title: String?
    public var path: String?
    /// Lineage stamp: the server's `notes.created_at` for this id when the
    /// replica was first synced. A delete + recreate gets a new one.
    public var noteCreatedAt: Date?
    /// Server CRDT lineage (`crdt_epoch`) this replica was synced under;
    /// nil for replicas persisted before the server exposed it.
    public var crdtEpoch: String?
    /// lib0-v1 state vector the server provably holds (its SyncStep1 at
    /// join, plus every state acknowledged by a probe round-trip). Inside
    /// one lineage the server's vector only grows (`ReplicaLineage`).
    public var knownServerSV: Data
    /// The book's `change_seq` when the note was last known to be there: an
    /// entry of `/changes` that is not newer does not explain why it is gone.
    /// nil: from before it was kept.
    public var seenSeq: Int64?
    /// The note's own `change_seq`, as `/changes` last gave it: what says,
    /// after a restore, whether the backup is from before its last change.
    /// `seenSeq` does not: the book may have been read far past that change.
    /// nil: not known, so the note is never offered.
    public var changeSeq: Int64?
    /// Local edits not yet acknowledged by the server ("Pendente").
    public var dirty: Bool
    /// LRU clock.
    public var lastAccess: Date

    public init(key: ReplicaKey, title: String? = nil, path: String? = nil, noteCreatedAt: Date? = nil,
                crdtEpoch: String? = nil,
                knownServerSV: Data = Data(), dirty: Bool = false, lastAccess: Date = Date()) {
        self.version = Self.currentVersion
        self.serverURL = key.serverURL
        self.username = key.username
        self.vaultID = key.vaultID
        self.noteID = key.noteID
        self.title = title
        self.path = path
        self.noteCreatedAt = noteCreatedAt
        self.crdtEpoch = crdtEpoch
        self.knownServerSV = knownServerSV
        self.dirty = dirty
        self.lastAccess = lastAccess
    }

    public var key: ReplicaKey {
        ReplicaKey(account: AccountKey(serverURL: serverURL, username: username), vaultID: vaultID, noteID: noteID)
    }
}

/// One incremental record of the replica log (`<note>.log`).
public enum ReplicaLogRecord: Sendable, Equatable {
    /// A local (editor / undo / init) update — marks the replica dirty.
    case local(Data)
    /// An update received from the server.
    case remote(Data)
    /// Pending flag / acknowledged server vector / lineage stamp changed.
    case state(ReplicaState)

    var kind: UInt8 {
        switch self {
        case .local: return 1
        case .remote: return 2
        case .state: return 3
        }
    }
}

/// The mutable part of `ReplicaMeta` that changes between compactions.
public struct ReplicaState: Codable, Sendable, Equatable {
    public var dirty: Bool
    public var knownServerSV: Data
    public var noteCreatedAt: Date?
    /// Optional for logs written before the field existed.
    public var crdtEpoch: String?
    public var seenSeq: Int64?
    public var changeSeq: Int64?

    public init(dirty: Bool, knownServerSV: Data, noteCreatedAt: Date?, crdtEpoch: String? = nil, seenSeq: Int64? = nil, changeSeq: Int64? = nil) {
        self.dirty = dirty
        self.knownServerSV = knownServerSV
        self.noteCreatedAt = noteCreatedAt
        self.crdtEpoch = crdtEpoch
        self.seenSeq = seenSeq
        self.changeSeq = changeSeq
    }
}

/// A replica read back from disk: the compacted state first, then the
/// log's updates in order. Applying them all (CRDT merges are idempotent
/// and commutative) rebuilds the doc.
public struct StoredReplica: Sendable {
    public var meta: ReplicaMeta
    public var updates: [Data]
    public var byteSize: Int
}

/// Directory-scan result used for eviction and the pending list.
public struct ReplicaSummary: Sendable, Equatable {
    public var key: ReplicaKey
    public var meta: ReplicaMeta
    public var byteSize: Int

    public init(key: ReplicaKey, meta: ReplicaMeta, byteSize: Int) { (self.key, self.meta, self.byteSize) = (key, meta, byteSize) }
}

/// An offline note this version cannot turn into text: a newer lumi wrote
/// it, or its state does not decode. Its files may hold the only copy of
/// an edit, so only its author discards them.
public struct UnreadReplica: Hashable, Sendable, Identifiable {
    public var account: AccountKey
    public var vaultID: UUID
    /// Its files: `<name>.replica` + `.log`, or `.unread` + `.unread-log`
    /// once a fresh replica took its place.
    var name: String
    var isAside: Bool
    /// What its header says (nil: the header cannot be read either).
    var key: ReplicaKey?
    public var title: String?
    public var path: String?

    /// `pending` counts it too.
    public var isPending: Bool { !isAside && key != nil }
    /// The pending replica it is (nil: only a file).
    public var replicaKey: ReplicaKey? { isPending ? key : nil }
    public var id: String { "\(account)/\(vaultID.uuidString.lowercased())/\(name)" }
    public var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        return path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? L("sync.list.unread_title")
    }

    /// `<vault>/<file>` of each.
    var places: [String] {
        (isAside ? [".unread", ".unread-log"] : [".replica", ".log"]).map { vaultID.uuidString.lowercased() + "/" + name + $0 }
    }
}

/// Text salvaged from a replica that could not be merged: lineage changed,
/// note deleted on the server, or access/account gone while edits were
/// pending. Never a CRDT state — just text, which the user can upload as a
/// new note ("<title> (conflito offline)") or export.
public struct RecoveredNote: Codable, Sendable, Identifiable, Equatable {
    public enum Reason: String, Codable, Sendable {
        case lineageChanged = "lineage_changed"
        case noteDeleted = "note_deleted"
        case accessRevoked = "access_revoked"
        case sessionEnded = "session_ended"
        case accountRemoved = "account_removed"
        /// The server went back to a backup that does not have the note, and
        /// the person said to send it as a new one.
        case serverRestored = "server_restored"
    }

    public var id: UUID
    public var serverURL: String
    public var username: String
    public var vaultID: UUID
    public var noteID: String
    public var title: String
    public var path: String?
    public var text: String
    public var reason: Reason
    public var createdAt: Date
    /// True when the copy can still be uploaded to the same book (lineage
    /// changed / note deleted); false when access is gone (export only).
    public var uploadable: Bool
    /// A comment or an issue nobody sent (nil: a note's text).
    public var kind: UnsentOp.Kind?
    /// The server will not take the copy: its reason (it stays, to export).
    public var refused: String?
    /// It was sent and no answer came: it may be on the server already.
    public var mayHaveArrived: Bool?
    /// The request that carries the copy, kept before it goes: a later try
    /// asks for the same note, never for a second one.
    public var sent: NoteCreationTry?
    /// Read again from files that were set aside: the name of those files,
    /// a hash of the note's id. Its access is the note's: when that is
    /// gone, so is this text (T24).
    public var asideOf: String?
    /// The history (`crdt_epoch`) the text belongs to; nil: not known. A
    /// listed note of another one is another note, whatever its id.
    public var epoch: String?

    public init(id: UUID = UUID(), key: ReplicaKey, title: String?, path: String?, text: String,
                reason: Reason, createdAt: Date = Date(), uploadable: Bool, epoch: String? = nil) {
        self.epoch = epoch
        self.id = id
        self.serverURL = key.serverURL
        self.username = key.username
        self.vaultID = key.vaultID
        self.noteID = key.noteID
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = t.isEmpty ? key.noteID : t
        self.path = path
        self.text = text
        self.reason = reason
        self.createdAt = createdAt
        self.uploadable = uploadable
    }

    public var account: AccountKey { AccountKey(serverURL: serverURL, username: username) }

    /// It may be on the server already: said so, or its request still has no
    /// clear answer.
    public var mayBeThere: Bool { mayHaveArrived == true || sent != nil }

    /// Title of the note the copy is uploaded as.
    public var conflictTitle: String { kind == nil && reason != .serverRestored ? "\(title) (conflito offline)" : title }
}

/// Last-known note list of a book, for the explorer while offline.
public struct BookListingCache: Codable, Sendable, Equatable {
    public var notes: [RemoteNote]
    /// The signed-in member's capabilities in the vault (only our own row
    /// is kept — other members' data stays on the server).
    public var capabilities: [String]?
    public var fetchedAt: Date

    public init(notes: [RemoteNote], capabilities: [String]?, fetchedAt: Date = Date()) {
        self.notes = notes
        self.capabilities = capabilities
        self.fetchedAt = fetchedAt
    }
}

/// On-disk store of per-note Yjs replicas (offline editing of server
/// books), the book listing caches and the recovered-text records.
///
/// Layout under `root` (default `Application Support/lumi/replicas`):
///
///     a-<sha256(server#account)[0..32]>/
///         <vault-uuid>/
///             <sha256(note_id)[0..40]>.replica   header + compacted state
///             <sha256(note_id)[0..40]>.log       incremental records
///             listing.json                        BookListingCache
///     recovered/<uuid>.json                       RecoveredNote
///
/// Any of them with `.withheld` after its name is of a note out of sight
/// until the server answers about it: only `withhold`, `giveBack` and what
/// deletes look at it.
///
/// `.replica` = `"LRP1"` · u32be(metaLen) · meta JSON · lib0-v1 update
/// (`encodeStateAsUpdate`). `.log` = repeated `u8 kind · u32be len ·
/// payload` (1 local update, 2 remote update, 3 `ReplicaState` JSON); a
/// torn tail record is ignored, so appends need no fsync dance. Writes of
/// whole files are atomic. iOS: files are protected
/// `completeUntilFirstUserAuthentication`; the root is excluded from
/// backups (both platforms).
///
/// Synchronous I/O behind one lock: replicas are small (tens of KB) and
/// writes are debounced by `ReplicaBinding`.
public final class ReplicaStore: Sendable {
    public let root: URL
    /// Soft cap for the sum of all replicas; LRU eviction skips dirty ones.
    public let maxBytes: Int
    private let lock = Mutex(false) // value = root prepared
    /// Replicas a `ReplicaBinding` holds now: only it writes them.
    private let held = Mutex<[ReplicaKey: Int]>([:])

    /// Notes whose unsent edits went with the access to them, until the
    /// person is told: hashes, never an id, a title or a text.
    private let unsentRemoved = Mutex<Set<String>>([])

    /// How many since it was last asked; each is told once.
    public func takeUnsentRemoved() -> Int { unsentRemoved.withLock { s in defer { s = [] }; return s.count } }

    /// Unsent edits of `key` that were not on disk went too.
    func noteUnsentRemoved(_ key: ReplicaKey) { unsentRemoved.withLock { _ = $0.insert(Self.lostName(key.vaultID, Self.hex(key.noteID, 40))) } }

    private static func lostName(_ vaultID: UUID, _ name: String) -> String { vaultID.uuidString.lowercased() + "/" + name.prefix(40) }

    /// While it lives, nothing but its owner writes the replica of `key`.
    final class Hold: Sendable {
        private let store: ReplicaStore, key: ReplicaKey

        fileprivate init(_ store: ReplicaStore, _ key: ReplicaKey) {
            (self.store, self.key) = (store, key)
            store.held.withLock { $0[key, default: 0] += 1 }
        }

        deinit { store.held.withLock { h in h[key] = h[key].flatMap { $0 > 1 ? $0 - 1 : nil } } }
    }

    /// Read and held in one step, so nothing is added to it in between.
    func hold(_ key: ReplicaKey) -> (hold: Hold, stored: StoredReplica?) {
        locked { (Hold(self, key), loadLocked(key)) }
    }

    static let magic = Data("LRP1".utf8)

    public init(root: URL, maxBytes: Int = 256 << 20) {
        self.root = root
        self.maxBytes = maxBytes
    }

    /// `Application Support/lumi/replicas`.
    public static func defaultRoot() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("lumi", isDirectory: true)
            .appendingPathComponent("replicas", isDirectory: true)
    }

    public static let shared = ReplicaStore(root: defaultRoot())

    // MARK: Paths

    static func hex(_ s: String, _ n: Int) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined().prefix(n).description
    }

    func accountDir(_ account: AccountKey) -> URL {
        root.appendingPathComponent("a-" + Self.hex(account.keychainAccount, 32), isDirectory: true)
    }

    func vaultDir(_ account: AccountKey, _ vaultID: UUID) -> URL {
        accountDir(account).appendingPathComponent(vaultID.uuidString.lowercased(), isDirectory: true)
    }

    func replicaURL(_ key: ReplicaKey) -> URL {
        vaultDir(key.account, key.vaultID).appendingPathComponent(Self.hex(key.noteID, 40) + ".replica")
    }

    func logURL(_ key: ReplicaKey) -> URL {
        vaultDir(key.account, key.vaultID).appendingPathComponent(Self.hex(key.noteID, 40) + ".log")
    }

    /// `<vault>/<file>`: the file name alone repeats across books.
    static func place(_ u: URL) -> String { u.pathComponents.suffix(2).joined(separator: "/") }

    var recoveredDir: URL { root.appendingPathComponent("recovered", isDirectory: true) }

    // MARK: Replicas

    /// Write the compacted replica atomically and drop the log it absorbed.
    /// Throws, and changes nothing, when a file that cannot be read is in
    /// the way and cannot be moved: it may be the only copy of an edit.
    public func save(_ meta: ReplicaMeta, state: Data) throws {
        try locked {
            let key = meta.key
            try ensureDir(vaultDir(key.account, key.vaultID))
            if FileManager.default.fileExists(atPath: replicaURL(key).path), Self.header(replicaURL(key))?.key != key, !clearWayLocked(key) {
                throw CocoaError(.fileWriteNoPermission)
            }
            try writeAtomically(Self.file(meta, state), to: replicaURL(key))
            try? FileManager.default.removeItem(at: logURL(key))
        }
    }

    /// Append log records. Returns the log's size afterwards. No-op when
    /// the replica itself does not exist (nothing to append to).
    @discardableResult
    public func append(_ key: ReplicaKey, _ records: [ReplicaLogRecord]) throws -> Int {
        try locked {
            guard !records.isEmpty else { return logSize(key) }
            let fm = FileManager.default
            guard fm.fileExists(atPath: replicaURL(key).path) else { return 0 }
            var blob = Data()
            for r in records {
                let payload: Data
                switch r {
                case .local(let d), .remote(let d): payload = d
                case .state(let s): payload = try Self.encoder.encode(s)
                }
                blob.append(r.kind)
                blob.append(Self.u32(UInt32(payload.count)))
                blob.append(payload)
            }
            let url = logURL(key)
            if !fm.fileExists(atPath: url.path) {
                guard fm.createFile(atPath: url.path, contents: blob, attributes: Self.fileAttributes) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            } else {
                let h = try FileHandle(forWritingTo: url)
                defer { try? h.close() }
                try h.seekToEnd()
                try h.write(contentsOf: blob)
            }
            return logSize(key)
        }
    }

    /// Read a replica back. nil when absent or unreadable: one whose header
    /// does not parse is set aside, because it or its log may hold unsent
    /// edits (only a copy known to be sent just goes).
    public func load(_ key: ReplicaKey) -> StoredReplica? {
        locked { loadLocked(key) }
    }

    public func exists(_ key: ReplicaKey) -> Bool {
        locked { FileManager.default.fileExists(atPath: replicaURL(key).path) }
    }

    /// `andAside`: the access to the note is gone, so copies of it that
    /// could not be read go too (T24).
    public func delete(_ key: ReplicaKey, andAside: Bool = false) {
        locked {
            if andAside { removeAsideLocked(key) }
            removeFilesLocked(key)
            tidyLocked(key.account)
        }
    }

    /// Every replica on disk (header + log scanned, state not decoded).
    public func summaries() -> [ReplicaSummary] {
        locked { summariesLocked() }
    }

    /// Replicas with unsent local edits, optionally narrowed.
    public func pending(account: AccountKey? = nil, vaultID: UUID? = nil) -> [ReplicaSummary] {
        summaries().filter {
            $0.meta.dirty
                && (account == nil || $0.key.account == account)
                && (vaultID == nil || $0.key.vaultID == vaultID)
        }
    }

    public var totalBytes: Int { summaries().reduce(0) { $0 + $1.byteSize } }

    /// LRU eviction down to `maxBytes`. Never evicts a dirty replica or
    /// one in `protecting` (open notes). Returns the evicted keys.
    @discardableResult
    public func evict(protecting: Set<ReplicaKey> = []) -> [ReplicaKey] {
        locked {
            var all = summariesLocked()
            var total = all.reduce(0) { $0 + $1.byteSize }
            guard total > maxBytes else { return [] }
            all.sort { $0.meta.lastAccess < $1.meta.lastAccess }
            var evicted: [ReplicaKey] = []
            for s in all where total > maxBytes {
                guard !s.meta.dirty, !protecting.contains(s.key) else { continue }
                try? FileManager.default.removeItem(at: replicaURL(s.key))
                try? FileManager.default.removeItem(at: logURL(s.key))
                total -= s.byteSize
                evicted.append(s.key)
            }
            for a in Set(evicted.map(\.account)) { tidyLocked(a) }
            return evicted
        }
    }

    /// Sign-out: only what the server does not have stays. Replicas
    /// without pending edits and the listing caches go; one this version
    /// cannot read may hold a text, so it stays.
    public func wipeSent(account: AccountKey) {
        locked {
            let fm = FileManager.default
            // by key, never by file name: names hash the note id alone, and
            // two books may hold the same id
            for s in summariesLocked() where s.key.account == account && !s.meta.dirty {
                try? fm.removeItem(at: replicaURL(s.key))
                try? fm.removeItem(at: logURL(s.key))
            }
            if !strangersLocked(account, nil).isEmpty { nameOwnerLocked(account) }
            for book in (try? fm.contentsOfDirectory(at: accountDir(account), includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: book.appendingPathComponent("listing.json"))
            }
            tidyLocked(account)
        }
    }

    /// Offline notes of the account that cannot be turned into text. Those
    /// set aside are tried again first: another version of lumi may have
    /// written them, and this may be it now.
    public func unread(account: AccountKey, vaultID: UUID? = nil, materialize: ([Data]) -> String? = ReplicaText.materialize) -> [UnreadReplica] {
        locked {
            recoverAsideLocked(account, vaultID, materialize)
            return strangersLocked(account, vaultID) + summariesLocked().filter {
                $0.meta.dirty && $0.key.account == account && (vaultID == nil || $0.key.vaultID == vaultID)
                    && loadLocked($0.key).flatMap({ materialize($0.updates) }) == nil
            }.map {
                UnreadReplica(account: account, vaultID: $0.key.vaultID, name: Self.hex($0.key.noteID, 40), isAside: false,
                              key: $0.key, title: $0.meta.title, path: $0.meta.path)
            }
        }
    }

    /// Those of them that `pending` does not count.
    public func strangers(account: AccountKey, vaultID: UUID? = nil) -> [UnreadReplica] {
        locked { strangersLocked(account, vaultID) }
    }

    /// False: it reads now, so it is a text again and stays.
    @discardableResult
    public func discard(_ u: UnreadReplica, materialize: ([Data]) -> String? = ReplicaText.materialize) -> Bool {
        locked {
            let main = accountDir(u.account).appendingPathComponent(u.places[0]), log = accountDir(u.account).appendingPathComponent(u.places[1])
            if let stored = Self.read(main, log: log), !u.isAside, u.key == nil || materialize(stored.updates) != nil { return false }
            if u.isAside, Self.read(main, log: log).flatMap({ materialize($0.updates) }) != nil { return false }
            for f in [main, log] { try? FileManager.default.removeItem(at: f) }
            tidyLocked(u.account)
            return true
        }
    }

    /// The replica cannot be read: its files make room for a fresh one and
    /// stay until their author decides. False: they could not be moved.
    @discardableResult
    public func setAside(_ key: ReplicaKey) -> Bool { locked { setAsideLocked(key) } }

    /// The note has another id now: copies of it that were set aside go
    /// with it, so they leave with the note (T24) and not before.
    public func moveAside(_ key: ReplicaKey, to newNoteID: String) {
        locked { moveAsideLocked(key, to: newNoteID) }
    }

    /// The open note `key` has another id now: `meta` and `state` are what
    /// it holds in memory.
    public func move(_ meta: ReplicaMeta, state: Data, from key: ReplicaKey, to newNoteID: String) -> Move {
        locked { moveLocked(meta, state, from: key, to: newNoteID) }
    }

    /// Accounts with replicas here, listed on this device or not.
    public func owners() -> Set<AccountKey> {
        locked {
            var out = Set(summariesLocked().map(\.key.account))
            for d in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                guard let data = try? Data(contentsOf: d.appendingPathComponent(Self.ownerFile)),
                      let o = try? Self.decoder.decode([String: String].self, from: data), let url = o["server"], let name = o["account"] else { continue }
                out.insert(AccountKey(serverURL: url, username: name))
            }
            return out
        }
    }

    /// Everything of the account goes, except `keeping`.
    public func wipe(account: AccountKey, keeping: [UnreadReplica] = []) {
        locked { removeLocked(account, nil, keeping: Set(keeping.flatMap(\.places))) }
    }

    /// LGPD wipe of an account (or one of its books). Pending replicas are
    /// first turned into `RecoveredNote`s (text only, `uploadable: false`)
    /// via `materialize` so the user can export them; everything else —
    /// replicas, logs, listing caches — is deleted. Returns the recovered
    /// records it created. A pending text that could not be written as a
    /// record, or that cannot be read, keeps its replica: nothing unsent
    /// goes without its author. `offer` false: access is gone, all goes.
    @discardableResult
    public func purge(account: AccountKey, vaultID: UUID? = nil, reason: RecoveredNote.Reason, offer: Bool = true,
                      materialize: ([Data]) -> String?) -> [RecoveredNote] {
        locked {
            var recovered: [RecoveredNote] = []
            var kept = Set(offer ? strangersLocked(account, vaultID).flatMap(\.places) : [])
            for s in summariesLocked() where s.key.account == account && (vaultID == nil || s.key.vaultID == vaultID) {
                guard s.meta.dirty, offer else { continue }
                guard let text = loadLocked(s.key).flatMap({ materialize($0.updates) }) else {
                    kept.formUnion([Self.place(replicaURL(s.key)), Self.place(logURL(s.key))])
                    continue
                }
                let rec = RecoveredNote(key: s.key, title: s.meta.title, path: s.meta.path, text: text,
                                        reason: reason, uploadable: false)
                if (try? saveRecoveredLocked(rec)) != nil { recovered.append(rec) } else {
                    kept.formUnion([Self.place(replicaURL(s.key)), Self.place(logURL(s.key))])
                }
            }
            // their access was the note's, and it is gone
            if !offer { dropAsideTextsLocked(account, vaultID) { _ in true } }
            removeLocked(account, vaultID, keeping: kept)
            return recovered
        }
    }

    /// Folder-access loss (SPEC-ENTERPRISE §8.8, T24): delete every
    /// replica of `vaultID` whose note is not in `visible`, pending edits
    /// included. Unlike `purge`, nothing becomes a recovered record: the
    /// text of a note this user may no longer read is never offered for
    /// export. Returns the dropped keys.
    @discardableResult
    public func dropReplicas(account: AccountKey, vaultID: UUID, keeping visible: Set<String>) -> [ReplicaKey] {
        locked {
            var dropped: [ReplicaKey] = []
            for s in summariesLocked() where s.key.account == account && s.key.vaultID == vaultID
                && !visible.contains(s.key.noteID) {
                if s.meta.dirty { noteUnsentRemoved(s.key) }
                try? FileManager.default.removeItem(at: replicaURL(s.key))
                try? FileManager.default.removeItem(at: logURL(s.key))
                dropped.append(s.key)
            }
            // One that cannot be read names its note only by its file.
            let seen = Set(visible.map { Self.hex($0, 40) })
            for u in strangersLocked(account, vaultID) where !seen.contains(String(u.name.prefix(40))) {
                unsentRemoved.withLock { _ = $0.insert(Self.lostName(vaultID, u.name)) }
                for p in u.places { try? FileManager.default.removeItem(at: accountDir(account).appendingPathComponent(p)) }
            }
            dropAsideTextsLocked(account, vaultID) { !seen.contains($0) }
            tidyLocked(account)
            return dropped
        }
    }

    /// Delete the replicas of exactly these notes (a `hidden` tombstone),
    /// without a recovered record. Returns the keys that existed.
    @discardableResult
    public func dropReplicas(account: AccountKey, vaultID: UUID, noteIDs: Set<String>) -> [ReplicaKey] {
        locked {
            var dropped: [ReplicaKey] = []
            for id in noteIDs {
                let key = ReplicaKey(account: account, vaultID: vaultID, noteID: id)
                let url = replicaURL(key)
                removeAsideLocked(key)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                if Self.read(url, log: logURL(key))?.meta.dirty == true { noteUnsentRemoved(key) }
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: logURL(key))
                dropped.append(key)
            }
            tidyLocked(account)
            return dropped
        }
    }

    // MARK: A server that went back

    /// The server lists these with this `change_seq`: older entries do not
    /// explain it when one is gone. An open note's session keeps its own.
    /// `epochs`: which note each is; another one's number says nothing here.
    public func markSeen(account: AccountKey, vaultID: UUID, _ seqs: [String: Int64], epochs: [String: String]) {
        for (id, seq) in seqs {
            amend(ReplicaKey(account: account, vaultID: vaultID, noteID: id)) {
                guard ReplicaLineage.compareEpoch(replica: $0.crdtEpoch, server: epochs[id]) == .same else { return }
                $0.seenSeq = max($0.seenSeq ?? 0, seq)
                $0.changeSeq = max($0.changeSeq ?? 0, seq)
            }
        }
    }

    /// The history of what is here of a note, in its place or withheld;
    /// nil: nothing is, or it does not say.
    func epoch(of key: ReplicaKey) -> String? {
        locked {
            let main = replicaURL(key), log = logURL(key)
            if FileManager.default.fileExists(atPath: main.path) { return Self.read(main, log: log)?.meta.crdtEpoch }
            return Self.read(main.appendingPathExtension("withheld"), log: log.appendingPathExtension("withheld"))?.meta.crdtEpoch
        }
    }

    /// A server that went back lists these: its numbers start over from its
    /// head, so one seen above it says nothing any more.
    public func capSeen(account: AccountKey, vaultID: UUID, _ noteIDs: Set<String>, at head: Int64) {
        for id in noteIDs {
            amend(ReplicaKey(account: account, vaultID: vaultID, noteID: id)) { s in
                s.seenSeq = s.seenSeq.map { min($0, head) }
                s.changeSeq = s.changeSeq.map { min($0, head) }
            }
        }
    }

    /// The server lost these notes in a restore: what is here of them may be
    /// the only copy, so it counts as not sent, and nothing that clears away
    /// copies of the server's text takes it. An open note's session does the
    /// same for its own.
    public func markUnsent(account: AccountKey, vaultID: UUID, _ noteIDs: Set<String>) {
        for id in noteIDs { amend(ReplicaKey(account: account, vaultID: vaultID, noteID: id)) { $0.dirty = true } }
    }

    private func amend(_ key: ReplicaKey, _ change: (inout ReplicaState) -> Void) {
        let next: ReplicaState? = locked {
            guard held.withLock({ $0[key] == nil }), let m = loadLocked(key)?.meta else { return nil }
            let was = ReplicaState(dirty: m.dirty, knownServerSV: m.knownServerSV, noteCreatedAt: m.noteCreatedAt, crdtEpoch: m.crdtEpoch, seenSeq: m.seenSeq,
                                   changeSeq: m.changeSeq)
            var s = was
            change(&s)
            return s == was ? nil : s
        }
        if let next { _ = try? append(key, [.state(next)]) }
    }

    /// The person sends a note that the server lost as a new one: its text
    /// becomes a copy to upload, and only then its replica goes. nil: open
    /// somewhere, unreadable, or not written, and everything is as it was.
    public func turnIntoCopy(_ key: ReplicaKey, materialize: ([Data]) -> String?) -> RecoveredNote? {
        locked {
            guard held.withLock({ $0[key] == nil }), let stored = loadLocked(key), let text = materialize(stored.updates) else { return nil }
            let rec = RecoveredNote(key: key, title: stored.meta.title, path: stored.meta.path, text: text, reason: .serverRestored, uploadable: true,
                                    epoch: stored.meta.crdtEpoch)
            guard (try? saveRecoveredLocked(rec)) != nil else { return nil }
            removeFilesLocked(key)
            tidyLocked(key.account)
            return rec
        }
    }

    // MARK: Withheld (SPEC-ENTERPRISE §8.8)

    private static let withheld = ".withheld"

    /// A folder rule left these notes out and the server has not answered
    /// about each: what it has goes, and what was not sent is kept under
    /// names nothing else reads, so it is not listed, opened, sent or
    /// exported. A note a session still holds stays as it is. `whole`: of
    /// these also what was sent is kept, whatever they say of themselves.
    public func withhold(account: AccountKey, vaultID: UUID, noteIDs: Set<String>, whole: Set<String> = []) {
        locked {
            for id in noteIDs {
                let key = ReplicaKey(account: account, vaultID: vaultID, noteID: id)
                guard held.withLock({ $0[key] == nil }) else { continue }
                let fm = FileManager.default, dir = vaultDir(account, vaultID), name = Self.hex(id, 40)
                // Stopped halfway before, its edits are in the log already apart.
                let half = fm.fileExists(atPath: logURL(key).path + Self.withheld)
                if !half, !whole.contains(id), let stored = loadLocked(key), !stored.meta.dirty { removeFilesLocked(key) }
                // An earlier one is there: both stay.
                if fm.fileExists(atPath: replicaURL(key).path), fm.fileExists(atPath: replicaURL(key).path + Self.withheld) { setAsideLocked(key) }
                // The log first: a replica without it would drop it when saved.
                let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(name + ".") && !$0.hasSuffix(Self.withheld) }
                if !files.isEmpty { nameOwnerLocked(account) }
                for f in files.sorted(by: { $0.hasSuffix("log") && !$1.hasSuffix("log") }) {
                    try? fm.moveItem(at: dir.appendingPathComponent(f), to: dir.appendingPathComponent(f + Self.withheld))
                }
                for rec in recoveredLocked(account, vaultID) where rec.asideOf == name {
                    let at = recoveredDir.appendingPathComponent(rec.id.uuidString.lowercased() + ".json")
                    try? fm.moveItem(at: at, to: at.appendingPathExtension("withheld"))
                }
            }
            tidyLocked(account)
        }
    }

    /// The server lists the note again: what was withheld is back in its
    /// place. True when there was something.
    @discardableResult
    public func giveBack(_ key: ReplicaKey) -> Bool {
        locked {
            let fm = FileManager.default, dir = vaultDir(key.account, key.vaultID), name = Self.hex(key.noteID, 40)
            var any = false
            func back(_ from: URL) {
                let to = from.deletingPathExtension()
                if !fm.fileExists(atPath: to.path), (try? fm.moveItem(at: from, to: to)) != nil { any = true }
            }
            let main = replicaURL(key).appendingPathExtension("withheld"), log = logURL(key).appendingPathExtension("withheld")
            if fm.fileExists(atPath: replicaURL(key).path), fm.fileExists(atPath: main.path) {
                // A fresh replica took the place: its edits join it, or stay
                // apart for their author.
                let stored = Self.read(main, log: log)
                var done = stored?.meta.dirty == false
                if !done, let stored, let state = ReplicaText.merge(stored.updates) {
                    done = joinLocked(state, epoch: stored.meta.crdtEpoch, into: key)
                    if !done {
                        nameOwnerLocked(key.account)
                        done = (try? writeAtomically(Self.file(stored.meta, state), to: asideURL(key))) != nil
                    }
                }
                if done {
                    any = true
                    for f in [main, log] { try? fm.removeItem(at: f) }
                }
            } else {
                back(log)
                back(main)
            }
            for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasPrefix(name + ".") && f.contains(".unread") && f.hasSuffix(Self.withheld) {
                back(dir.appendingPathComponent(f))
            }
            for (at, rec) in withheldTextsLocked(key.account, key.vaultID) where rec.asideOf == name { back(at) }
            tidyLocked(key.account)
            return any
        }
    }

    /// The notes with something withheld that say their own id: on disk, so
    /// what the app last remembered of them does not matter.
    public func withheldKeys() -> Set<ReplicaKey> {
        locked {
            var out = Set<ReplicaKey>()
            let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for u in all where u.lastPathComponent.hasSuffix(Self.withheld) {
                if u.deletingLastPathComponent().lastPathComponent == recoveredDir.lastPathComponent {
                    guard let data = try? Data(contentsOf: u), let rec = try? Self.decoder.decode(RecoveredNote.self, from: data) else { continue }
                    out.insert(ReplicaKey(account: rec.account, vaultID: rec.vaultID, noteID: rec.noteID))
                } else if let meta = Self.header(u) {
                    out.insert(meta.key)
                }
            }
            return out
        }
    }

    /// The file names, one for each note, of what is withheld in a book, or
    /// in all of the account's: also of what cannot be read.
    private func withheldNamesLocked(_ account: AccountKey, _ vaultID: UUID?) -> Set<String> {
        let fm = FileManager.default
        let dirs = vaultID.map { [vaultDir(account, $0)] } ?? ((try? fm.contentsOfDirectory(at: accountDir(account), includingPropertiesForKeys: nil)) ?? [])
        var out = Set<String>()
        for d in dirs {
            guard let vault = UUID(uuidString: d.lastPathComponent) else { continue }
            for f in (try? fm.contentsOfDirectory(atPath: d.path)) ?? [] where f.hasSuffix(Self.withheld) { out.insert(Self.lostName(vault, f)) }
        }
        for (_, rec) in withheldTextsLocked(account, vaultID) {
            if let name = rec.asideOf { out.insert(Self.lostName(rec.vaultID, name)) }
        }
        return out
    }

    /// How many notes have unsent edits out of sight: what leaves the book or
    /// the account behind has to count them.
    public func withheldCount(account: AccountKey, vaultID: UUID? = nil) -> Int {
        locked { withheldNamesLocked(account, vaultID).count }
    }

    /// Of these notes, the ones with something withheld.
    public func withheld(account: AccountKey, vaultID: UUID, among noteIDs: some Sequence<String>) -> Set<String> {
        locked {
            let names = withheldNamesLocked(account, vaultID)
            if names.isEmpty { return [] }
            return Set(noteIDs.filter { names.contains(Self.lostName(vaultID, Self.hex($0, 40))) })
        }
    }

    /// Whether a session has it open.
    func isHeld(_ key: ReplicaKey) -> Bool { held.withLock { $0[key] != nil } }

    private func withheldTextsLocked(_ account: AccountKey, _ vaultID: UUID?) -> [(URL, RecoveredNote)] {
        ((try? FileManager.default.contentsOfDirectory(at: recoveredDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "withheld" }
            .compactMap { u in (try? Self.decoder.decode(RecoveredNote.self, from: Data(contentsOf: u))).map { (u, $0) } }
            .filter { $0.1.account == account && (vaultID == nil || $0.1.vaultID == vaultID) }
    }

    /// Move a replica to another note id (a `rekeyed` tombstone): same
    /// state and meta, new key. One with unsent edits that cannot take the
    /// new id (it does not decode, or a replica it cannot join is already
    /// there) is set aside under it, so it lives and goes with the note.
    /// One a session holds stays: it may be sending it, and moves it on its
    /// own 404.
    @discardableResult
    public func rekey(_ key: ReplicaKey, to newNoteID: String) -> Move {
        locked {
            guard newNoteID != key.noteID else { return .nothing }
            guard held.withLock({ $0[key] == nil }), let stored = loadLocked(key) else {
                moveAsideLocked(key, to: newNoteID)
                return .nothing
            }
            return moveLocked(stored.meta, ReplicaText.merge(stored.updates), from: key, to: newNoteID)
        }
    }

    /// Where a note's edits went when it changed id. `aside`: apart, for
    /// their author to export or discard. `stuck`: not all of them could be
    /// written. `nothing`: there was nothing the server lacks.
    public enum Move: Sendable { case moved, aside, stuck, nothing }

    /// Never writes over a replica of the new id, unsent or not. A sent one
    /// of the same lineage that nobody holds takes the edits and is unsent
    /// again; an open one would drop them in its next save.
    private func moveLocked(_ meta: ReplicaMeta, _ state: Data?, from key: ReplicaKey, to newNoteID: String) -> Move {
        var meta = meta
        meta.noteID = newNoteID
        let target = meta.key
        moveAsideLocked(key, to: newNoteID)
        _ = loadLocked(target) // one that cannot be read makes room
        let isTaken = FileManager.default.fileExists(atPath: replicaURL(target).path)
        if let state, !isTaken, (try? writeAtomically(Self.file(meta, state), to: replicaURL(target))) != nil {
            removeFilesLocked(key)
            return .moved
        }
        guard meta.dirty else {
            // a cache: the server has it
            removeFilesLocked(key)
            return .nothing
        }
        if let state, isTaken, joinLocked(state, epoch: meta.crdtEpoch, into: target) {
            removeFilesLocked(key)
            return .moved
        }
        if let state {
            nameOwnerLocked(key.account)
            if (try? writeAtomically(Self.file(meta, state), to: asideURL(target))) != nil {
                removeFilesLocked(key)
                return .aside
            }
        }
        // no room to write: a rename still keeps what is on disk
        guard setAsideLocked(key) else { return .stuck }
        moveAsideLocked(key, to: newNoteID)
        return state == nil ? .aside : .stuck
    }

    private func joinLocked(_ state: Data, epoch: String?, into key: ReplicaKey) -> Bool {
        guard held.withLock({ $0[key] == nil }), let stored = loadLocked(key), !stored.meta.dirty,
              ReplicaLineage.compareEpoch(replica: epoch, server: stored.meta.crdtEpoch) == .same,
              let joined = ReplicaText.merge(stored.updates + [state]) else { return false }
        var meta = stored.meta
        meta.dirty = true
        // First: read over the joined state, it would say it was sent. What
        // it holds is in `joined`, and the server has it.
        try? FileManager.default.removeItem(at: logURL(key))
        guard !FileManager.default.fileExists(atPath: logURL(key).path) else { return false }
        return (try? writeAtomically(Self.file(meta, joined), to: replicaURL(key))) != nil
    }

    // MARK: Listing cache

    public func saveListing(_ listing: BookListingCache, account: AccountKey, vaultID: UUID) {
        locked {
            let dir = vaultDir(account, vaultID)
            guard (try? ensureDir(dir)) != nil, let data = try? Self.encoder.encode(listing) else { return }
            try? writeAtomically(data, to: dir.appendingPathComponent("listing.json"))
        }
    }

    public func loadListing(account: AccountKey, vaultID: UUID) -> BookListingCache? {
        locked {
            let url = vaultDir(account, vaultID).appendingPathComponent("listing.json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? Self.decoder.decode(BookListingCache.self, from: data)
        }
    }

    // MARK: Recovered texts

    public func saveRecovered(_ note: RecoveredNote) throws {
        try locked { try saveRecoveredLocked(note) }
    }

    public func recovered(account: AccountKey? = nil, vaultID: UUID? = nil) -> [RecoveredNote] {
        locked { recoveredLocked(account, vaultID) }
    }

    private func recoveredLocked(_ account: AccountKey?, _ vaultID: UUID?) -> [RecoveredNote] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: recoveredDir, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? Self.decoder.decode(RecoveredNote.self, from: Data(contentsOf: $0)) }
            .filter { (account == nil || $0.account == account) && (vaultID == nil || $0.vaultID == vaultID) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// The record as it is on disk now; nil: discarded.
    func recovered(_ id: UUID) -> RecoveredNote? {
        locked {
            let url = recoveredDir.appendingPathComponent(id.uuidString.lowercased() + ".json")
            return (try? Data(contentsOf: url)).flatMap { try? Self.decoder.decode(RecoveredNote.self, from: $0) }
        }
    }

    public func hasRecovered(_ id: UUID) -> Bool {
        locked { FileManager.default.fileExists(atPath: recoveredDir.appendingPathComponent(id.uuidString.lowercased() + ".json").path) }
    }

    /// Write down the request that is about to carry the copy. False: it was
    /// discarded meanwhile, or could not be written.
    func keep(_ sent: NoteCreationTry?, of id: UUID) -> Bool {
        locked {
            let url = recoveredDir.appendingPathComponent(id.uuidString.lowercased() + ".json")
            guard let data = try? Data(contentsOf: url), var rec = try? Self.decoder.decode(RecoveredNote.self, from: data) else { return false }
            rec.sent = sent
            return (try? saveRecoveredLocked(rec)) != nil
        }
    }

    public func deleteRecovered(_ id: UUID) {
        locked {
            try? FileManager.default.removeItem(at: recoveredDir.appendingPathComponent(id.uuidString.lowercased() + ".json"))
        }
    }

    /// Write recovered texts as `.md` files into `directory` (created if
    /// needed) and return their URLs. Records are not deleted here. One
    /// that fails takes back the files this call wrote, and only those.
    public static func export(_ notes: [RecoveredNote], to directory: URL,
                              write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws -> [URL] {
        let isNew = !FileManager.default.fileExists(atPath: directory.path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var urls: [URL] = [], whole = false
        defer {
            if !whole {
                for u in urls { try? FileManager.default.removeItem(at: u) }
                if isNew { rmdir(directory.path) }
            }
        }
        for n in notes {
            let safe = n.conflictTitle.prefix(80).map { $0.isNewline || "/:\\?%*|\"<>".contains($0) ? "-" : $0 }
            var url = directory.appendingPathComponent(String(safe) + ".md")
            var i = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = directory.appendingPathComponent("\(String(safe)) \(i).md")
                i += 1
            }
            let note = n.mayBeThere ? "> " + L("sync.recovery.may_have_arrived") + "\n\n" : ""
            try write(Data((note + n.text).utf8), url)
            urls.append(url)
        }
        whole = true
        return urls
    }

    // MARK: Internals

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        try lock.withLock { prepared in
            if !prepared {
                prepareRoot()
                prepared = true
            }
            return try body()
        }
    }

    private func prepareRoot() {
        try? ensureDir(root)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private func ensureDir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: Self.fileAttributes)
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: Self.writeOptions)
    }

    private func saveRecoveredLocked(_ note: RecoveredNote) throws {
        try ensureDir(recoveredDir)
        try writeAtomically(try Self.encoder.encode(note),
                            to: recoveredDir.appendingPathComponent(note.id.uuidString.lowercased() + ".json"))
    }

    private func logSize(_ key: ReplicaKey) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: logURL(key).path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    private func loadLocked(_ key: ReplicaKey) -> StoredReplica? {
        guard FileManager.default.isReadableFile(atPath: replicaURL(key).path) else { return nil }
        guard let stored = Self.read(replicaURL(key), log: logURL(key)), stored.meta.key == key else {
            clearWayLocked(key)
            return nil
        }
        return stored
    }

    /// nil: the header does not parse.
    private static func read(_ url: URL, log: URL) -> StoredReplica? {
        guard let blob = try? Data(contentsOf: url), let (meta, state) = parseReplica(blob) else { return nil }
        var result = StoredReplica(meta: meta, updates: state.isEmpty ? [] : [state], byteSize: blob.count)
        if let log = try? Data(contentsOf: log) {
            result.byteSize += log.count
            replayLog(log, into: &result)
        }
        return result
    }

    private func removeFilesLocked(_ key: ReplicaKey) {
        try? FileManager.default.removeItem(at: replicaURL(key))
        try? FileManager.default.removeItem(at: logURL(key))
    }

    /// Room for a fresh replica where one cannot be read. False: it could
    /// not be moved, so nothing may be written there.
    @discardableResult
    private func clearWayLocked(_ key: ReplicaKey) -> Bool {
        if Self.mayHoldText(replicaURL(key), log: logURL(key)) { return setAsideLocked(key) }
        removeFilesLocked(key)
        tidyLocked(key.account)
        return true
    }

    /// A replica file: header and compacted state.
    private static func file(_ meta: ReplicaMeta, _ state: Data) throws -> Data {
        let metaJSON = try encoder.encode(meta)
        return magic + u32(UInt32(metaJSON.count)) + metaJSON + state
    }

    /// A new name for files of `key` that are set aside.
    private func asideURL(_ key: ReplicaKey) -> URL {
        replicaURL(key).deletingPathExtension().appendingPathExtension(String(UUID().uuidString.prefix(8)).lowercased()).appendingPathExtension("unread")
    }

    private static let ownerFile = "account.json"

    /// Files nobody can read do not say whose they are.
    private func nameOwnerLocked(_ account: AccountKey) {
        guard let data = try? Self.encoder.encode(["server": account.serverURL, "account": account.username]) else { return }
        try? writeAtomically(data, to: accountDir(account).appendingPathComponent(Self.ownerFile))
    }

    /// Both files or none.
    @discardableResult
    private func setAsideLocked(_ key: ReplicaKey) -> Bool {
        let fm = FileManager.default
        let to = asideURL(key), log = to.deletingPathExtension().appendingPathExtension("unread-log"), hasLog = fm.fileExists(atPath: logURL(key).path)
        // first: stopped halfway, the log alone still says whose it is
        nameOwnerLocked(key.account)
        if hasLog, (try? fm.moveItem(at: logURL(key), to: log)) == nil { return false }
        guard (try? fm.moveItem(at: replicaURL(key), to: to)) != nil else {
            if hasLog { try? fm.moveItem(at: log, to: logURL(key)) }
            return false
        }
        return true
    }

    private func moveAsideLocked(_ key: ReplicaKey, to newNoteID: String) {
        let dir = vaultDir(key.account, key.vaultID), old = Self.hex(key.noteID, 40), new = Self.hex(newNoteID, 40)
        guard old != new else { return }
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        where f.hasPrefix(old + ".") && (f.hasSuffix(".unread") || f.hasSuffix(".unread-log") || f.hasSuffix(Self.withheld)) {
            let to = dir.appendingPathComponent(new + f.dropFirst(old.count))
            guard (try? FileManager.default.moveItem(at: dir.appendingPathComponent(f), to: to)) != nil else { continue }
            // one whose header reads says the id of now too
            if let (meta, state) = (try? Data(contentsOf: to)).flatMap(Self.parseReplica) {
                var meta = meta
                meta.noteID = newNoteID
                try? writeAtomically(Self.file(meta, state), to: to)
            }
        }
        for var rec in recoveredLocked(key.account, key.vaultID) where rec.asideOf == old {
            (rec.asideOf, rec.noteID) = (new, newNoteID)
            try? saveRecoveredLocked(rec)
        }
        for (at, was) in withheldTextsLocked(key.account, key.vaultID) where was.asideOf == old {
            var rec = was
            (rec.asideOf, rec.noteID) = (new, newNoteID)
            if let data = try? Self.encoder.encode(rec) { try? writeAtomically(data, to: at) }
        }
    }

    /// Texts read again from set-aside files go with the access to their note.
    private func dropAsideTextsLocked(_ account: AccountKey, _ vaultID: UUID?, where gone: (String) -> Bool) {
        for rec in recoveredLocked(account, vaultID) where rec.asideOf.map(gone) == true {
            try? FileManager.default.removeItem(at: recoveredDir.appendingPathComponent(rec.id.uuidString.lowercased() + ".json"))
        }
    }

    /// The same for those out of sight.
    private func dropWithheldTextsLocked(_ account: AccountKey, _ vaultID: UUID?, where gone: (String) -> Bool) {
        for (at, rec) in withheldTextsLocked(account, vaultID) where rec.asideOf.map(gone) == true {
            if let name = rec.asideOf { unsentRemoved.withLock { _ = $0.insert(Self.lostName(rec.vaultID, name)) } }
            try? FileManager.default.removeItem(at: at)
        }
    }

    /// Those that read now become recovered texts, for their author to
    /// export or discard; the files go once that is on disk.
    private func recoverAsideLocked(_ account: AccountKey, _ vaultID: UUID?, _ materialize: ([Data]) -> String?) {
        for u in strangersLocked(account, vaultID) where u.isAside {
            let at = u.places.map { accountDir(account).appendingPathComponent($0) }
            guard let stored = Self.read(at[0], log: at[1]), let text = materialize(stored.updates) else { continue }
            var rec = RecoveredNote(key: stored.meta.key, title: stored.meta.title, path: stored.meta.path, text: text,
                                    reason: .lineageChanged, uploadable: false)
            rec.asideOf = String(u.name.prefix(40))
            guard (try? saveRecoveredLocked(rec)) != nil else { continue }
            for f in at { try? FileManager.default.removeItem(at: f) }
        }
        tidyLocked(account)
    }

    /// Nothing left to name an owner for: its address and user name, and
    /// folders with nothing in them, do not stay on disk.
    private func tidyLocked(_ account: AccountKey) {
        let fm = FileManager.default, dir = accountDir(account)
        guard let books = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let vaults = books.filter { UUID(uuidString: $0.lastPathComponent) != nil }
        let holds = vaults.contains { v in
            ((try? fm.contentsOfDirectory(atPath: v.path)) ?? []).contains { $0.hasSuffix(".replica") || $0.hasSuffix(".unread") || $0.hasSuffix(".unread-log") || $0.hasSuffix(Self.withheld) }
        }
        if !holds { try? fm.removeItem(at: dir.appendingPathComponent(Self.ownerFile)) }
        // only empty ones go
        for v in vaults + [dir] { rmdir(v.path) }
    }

    private func removeAsideLocked(_ key: ReplicaKey) {
        let dir = vaultDir(key.account, key.vaultID), name = Self.hex(key.noteID, 40)
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        where f.hasPrefix(name + ".") && (f.hasSuffix(".unread") || f.hasSuffix(".unread-log") || f.hasSuffix(Self.withheld)) {
            noteUnsentRemoved(key)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
        dropAsideTextsLocked(key.account, key.vaultID) { $0 == name }
        dropWithheldTextsLocked(key.account, key.vaultID) { $0 == name }
    }

    private func strangersLocked(_ account: AccountKey, _ vaultID: UUID?) -> [UnreadReplica] {
        let fm = FileManager.default
        let dirs = vaultID.map { [vaultDir(account, $0)] } ?? ((try? fm.contentsOfDirectory(at: accountDir(account), includingPropertiesForKeys: nil)) ?? [])
        return dirs.sorted { $0.path < $1.path }.flatMap { d -> [UnreadReplica] in
            guard let vault = UUID(uuidString: d.lastPathComponent) else { return [] }
            return ((try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }.compactMap { u in
                // a log whose note never followed it (stopped halfway) is one too
                let note = u.deletingPathExtension().appendingPathExtension("unread")
                let u = u.pathExtension == "unread-log" && !fm.fileExists(atPath: note.path) ? note : u
                guard ["replica", "unread"].contains(u.pathExtension) else { return nil }
                let head = Self.header(u), aside = u.pathExtension == "unread"
                if head != nil, !aside { return nil }
                let log = u.deletingPathExtension().appendingPathExtension(aside ? "unread-log" : "log")
                guard Self.mayHoldText(u, log: log) else { return nil }
                return UnreadReplica(account: account, vaultID: vault, name: u.deletingPathExtension().lastPathComponent, isAside: aside,
                                     key: head?.key, title: head?.title, path: head?.path)
            }
        }
    }

    private func removeLocked(_ account: AccountKey, _ vaultID: UUID?, keeping kept: Set<String>) {
        let dir = vaultID.map { vaultDir(account, $0) } ?? accountDir(account)
        let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for u in all where u.lastPathComponent.hasSuffix(Self.withheld) {
            guard let vault = UUID(uuidString: u.deletingLastPathComponent().lastPathComponent) else { continue }
            unsentRemoved.withLock { _ = $0.insert(Self.lostName(vault, u.lastPathComponent)) }
        }
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        } else if let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) {
            let files = walker.compactMap { $0 as? URL }
            for u in files where !kept.contains(Self.place(u))
                && (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                try? FileManager.default.removeItem(at: u)
            }
            nameOwnerLocked(account)
        }
        // never offered, so nothing of it outlives the book here
        dropWithheldTextsLocked(account, vaultID) { _ in true }
        tidyLocked(account)
    }

    private func summariesLocked() -> [ReplicaSummary] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [ReplicaSummary] = []
        for case let url as URL in walker where url.pathExtension == "replica" {
            guard let blob = try? Data(contentsOf: url), let (meta, _) = Self.parseReplica(blob) else { continue }
            var stored = StoredReplica(meta: meta, updates: [], byteSize: blob.count)
            if let log = try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("log")) {
                stored.byteSize += log.count
                Self.replayLog(log, into: &stored, keepUpdates: false)
            }
            out.append(ReplicaSummary(key: meta.key, meta: stored.meta, byteSize: stored.byteSize))
        }
        return out
    }

    /// The header alone: the state may be large.
    private static func header(_ u: URL) -> ReplicaMeta? {
        guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 8), head.count == 8, head.prefix(4) == magic else { return nil }
        let len = head.suffix(4).reduce(0) { $0 << 8 | Int($1) }
        guard len <= 1 << 20, let meta = try? h.read(upToCount: len) else { return nil }
        return parseReplica(head + meta)?.0
    }

    /// A file that does not parse may hold unsent edits, unless what can be
    /// read of its header says it was sent and nothing was logged since.
    private static func mayHoldText(_ url: URL, log: URL) -> Bool {
        struct Loose: Decodable { var dirty: Bool? }
        if let size = (try? FileManager.default.attributesOfItem(atPath: log.path))?[.size] as? NSNumber, size.intValue > 0 { return true }
        guard let blob = try? Data(contentsOf: url), blob.count >= 8, blob.prefix(3) == magic.prefix(3) else { return true }
        let len = blob.dropFirst(4).prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard let loose = try? decoder.decode(Loose.self, from: Data(blob.dropFirst(8).prefix(len))) else { return true }
        return loose.dirty != false
    }

    static func parseReplica(_ blob: Data) -> (ReplicaMeta, Data)? {
        let bytes = [UInt8](blob)
        guard bytes.count >= 8, Data(bytes[0..<4]) == magic else { return nil }
        let len = Int(bytes[4]) << 24 | Int(bytes[5]) << 16 | Int(bytes[6]) << 8 | Int(bytes[7])
        guard 8 + len <= bytes.count,
              let meta = try? decoder.decode(ReplicaMeta.self, from: Data(bytes[8..<(8 + len)])),
              meta.version == ReplicaMeta.currentVersion
        else { return nil }
        return (meta, Data(bytes[(8 + len)...]))
    }

    static func replayLog(_ log: Data, into stored: inout StoredReplica, keepUpdates: Bool = true) {
        let bytes = [UInt8](log)
        var i = 0
        while i + 5 <= bytes.count {
            let kind = bytes[i]
            let len = Int(bytes[i + 1]) << 24 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 8 | Int(bytes[i + 4])
            let start = i + 5
            guard start + len <= bytes.count else { break } // torn tail
            let payload = Data(bytes[start..<(start + len)])
            switch kind {
            case 1:
                stored.meta.dirty = true
                if keepUpdates { stored.updates.append(payload) }
            case 2:
                if keepUpdates { stored.updates.append(payload) }
            case 3:
                if let s = try? decoder.decode(ReplicaState.self, from: payload) {
                    stored.meta.dirty = s.dirty
                    stored.meta.knownServerSV = s.knownServerSV
                    stored.meta.noteCreatedAt = s.noteCreatedAt ?? stored.meta.noteCreatedAt
                    stored.meta.crdtEpoch = s.crdtEpoch ?? stored.meta.crdtEpoch
                    stored.meta.seenSeq = s.seenSeq ?? stored.meta.seenSeq
                    stored.meta.changeSeq = s.changeSeq ?? stored.meta.changeSeq
                }
            default:
                break
            }
            i = start + len
        }
    }

    static func u32(_ v: UInt32) -> Data {
        Data([UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)])
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()

    #if os(macOS)
    static let writeOptions: Data.WritingOptions = [.atomic]
    static var fileAttributes: [FileAttributeKey: Any]? { nil }
    #else
    static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    static var fileAttributes: [FileAttributeKey: Any]? { [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication] }
    #endif
}
