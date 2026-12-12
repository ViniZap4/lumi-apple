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

    public init(draft: String = "", replyTo: String? = nil, seen: String? = nil) {
        self.draft = draft
        self.replyTo = replyTo
        self.seen = seen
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
        try? data.write(to: u, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
