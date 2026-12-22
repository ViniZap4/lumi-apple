import Foundation

// What one device remembers about a note's conversations (SPEC-QUADRO-VIVO
// §10.5, decision D4): the composer's draft with its reply target, and the
// read marker behind the new-activity dot. Never synced. It has its own
// root (`Application Support/lumi/notestate`), laid out like the replicas
// (`a-<account>/<vault>/`, local books under `local/<folder>/`), and every
// LGPD wipe removes it: sign-out, `session.ended`, `vault.revoked`,
// account removal and a book leaving this device (`wipe`).

/// `(server, account, book, note)`; a local book has no account and is
/// named by its folder.
public struct NoteStateKey: Hashable, Sendable {
    public var account: AccountKey?
    /// The vault id (bound) or the book's folder path (local).
    public var book: String
    /// The note's path in the book.
    public var note: String

    public init(account: AccountKey?, book: String, note: String) {
        self.account = account
        self.book = book
        self.note = note
    }

    /// A note of a bound book.
    public init(account: AccountKey, vault: UUID, note: String) {
        self.init(account: account, book: vault.uuidString.lowercased(), note: note)
    }
}

public struct NoteDeviceState: Codable, Equatable, Sendable {
    public var draft = ""
    /// The draft replies to this thread root (nil: a new thread).
    public var replyTo: String?
    /// The read marker, "YYYY-MM-DD HH:MM" (nil: never opened here).
    public var seen: String?
    /// The note, only while there is a draft (file names are hashes): an
    /// export says where the text was meant for.
    public var path: String?

    public init(draft: String = "", replyTo: String? = nil, seen: String? = nil, path: String? = nil) {
        self.draft = draft
        self.replyTo = replyTo
        self.seen = seen
        self.path = path
    }
}

public struct NoteStateStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// Beside the replicas (`Application Support/lumi/notestate`).
    public static let shared = NoteStateStore(root: ReplicaStore.defaultRoot().deletingLastPathComponent()
        .appendingPathComponent("notestate", isDirectory: true))

    func accountDir(_ a: AccountKey) -> URL {
        root.appendingPathComponent("a-" + ReplicaStore.hex(a.keychainAccount, 32), isDirectory: true)
    }

    func localDir(_ book: String) -> URL {
        root.appendingPathComponent("local", isDirectory: true).appendingPathComponent(ReplicaStore.hex(book, 32), isDirectory: true)
    }

    /// The LGPD wipe of an account (or one of its books).
    public func wipe(account: AccountKey, vault: UUID? = nil) {
        let dir = vault.map { accountDir(account).appendingPathComponent($0.uuidString.lowercased(), isDirectory: true) } ?? accountDir(account)
        try? FileManager.default.removeItem(at: dir)
    }

    /// A local book left this device (its folder path).
    public func wipe(localBook: String) {
        try? FileManager.default.removeItem(at: localDir(localBook))
    }

    /// A draft nobody sent, with where it lives.
    public struct Draft: Sendable, Equatable {
        public var vaultID: UUID
        public var state: NoteDeviceState
        let url: URL
        public var id: String { url.lastPathComponent }
    }

    /// Every draft on this device, local books and accounts that are not
    /// listed any more included.
    public func draftCount() -> Int {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return 0 }
        var n = 0
        for case let u as URL in walker where u.pathExtension == "json" {
            if let data = try? Data(contentsOf: u), let s = try? JSONDecoder().decode(NoteDeviceState.self, from: data), !s.draft.isEmpty { n += 1 }
        }
        return n
    }

    private func states(account: AccountKey, vault: UUID?) -> [Draft] {
        let fm = FileManager.default
        let dir = accountDir(account)
        let vaults = vault.map { [$0.uuidString.lowercased()] } ?? ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
        return vaults.sorted().flatMap { name -> [Draft] in
            guard let id = UUID(uuidString: name) else { return [] }
            let files = (try? fm.contentsOfDirectory(at: dir.appendingPathComponent(name, isDirectory: true), includingPropertiesForKeys: nil)) ?? []
            return files.sorted { $0.path < $1.path }.compactMap { u in
                guard let data = try? Data(contentsOf: u), let s = try? JSONDecoder().decode(NoteDeviceState.self, from: data) else { return nil }
                return Draft(vaultID: id, state: s, url: u)
            }
        }
    }

    /// The comment drafts of an account (or one of its books).
    public func drafts(account: AccountKey, vault: UUID? = nil) -> [Draft] {
        states(account: account, vault: vault).filter { !$0.state.draft.isEmpty }
    }

    public func remove(_ d: Draft) { try? FileManager.default.removeItem(at: d.url) }

    /// Sign-out: read markers go; drafts wait for the same account, as its
    /// unsent notes do.
    public func keepDrafts(account: AccountKey, vault: UUID? = nil) {
        for s in states(account: account, vault: vault) {
            guard !s.state.draft.isEmpty else { remove(s); continue }
            var kept = s.state
            kept.seen = nil
            if let data = try? JSONEncoder().encode(kept) { try? data.write(to: s.url, options: Self.options) }
        }
    }

    /// A local book left this device: its folder keeps the drafts.
    public func keepDrafts(localBook: String) {
        for u in (try? FileManager.default.contentsOfDirectory(at: localDir(localBook), includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: u), var s = try? JSONDecoder().decode(NoteDeviceState.self, from: data), !s.draft.isEmpty else {
                try? FileManager.default.removeItem(at: u)
                continue
            }
            s.seen = nil
            if let data = try? JSONEncoder().encode(s) { try? data.write(to: u, options: Self.options) }
        }
    }

    /// A draft that was sent or changed after its pane moved on: the stored
    /// one goes only when it is still that text.
    public func clearDraft(_ k: NoteStateKey, ifIs body: String) {
        var s = load(k)
        guard !s.draft.isEmpty, s.draft.trimmingCharacters(in: .whitespacesAndNewlines) == body else { return }
        s.draft = ""
        s.replyTo = nil
        s.path = nil
        save(k, s)
    }

    static let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    func url(_ k: NoteStateKey) -> URL {
        let dir: URL
        if let a = k.account, let vault = UUID(uuidString: k.book) {
            dir = accountDir(a).appendingPathComponent(vault.uuidString.lowercased(), isDirectory: true)
        } else {
            dir = localDir(k.book)
        }
        return dir.appendingPathComponent(ReplicaStore.hex(k.note, 40) + ".note.json")
    }

    public func load(_ k: NoteStateKey) -> NoteDeviceState {
        guard let data = try? Data(contentsOf: url(k)), let s = try? JSONDecoder().decode(NoteDeviceState.self, from: data) else {
            return NoteDeviceState()
        }
        return s
    }

    public func save(_ k: NoteStateKey, _ s: NoteDeviceState) {
        let u = url(k)
        if s == NoteDeviceState() {
            try? FileManager.default.removeItem(at: u)
            return
        }
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? data.write(to: u, options: Self.options)
    }

    /// The minute now, as comments write it (book-floating, device zone).
    public static func minute(_ now: Date = Date(), tz: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: now)
    }
}
