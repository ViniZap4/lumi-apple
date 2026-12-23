import Foundation

/// One row of the shared book registry (`~/.config/lumi/books.yaml`,
/// SPEC-LIVROS §2.3). "Book" is the UI name for a vault; nothing changes on
/// the server side.
///
/// Identifiers (`id`, `vaultID`) are kept as strings so the file round-trips
/// byte for byte with the TUI even if a hand edit introduces a non-canonical
/// UUID spelling.
public struct Book: Sendable, Hashable, Identifiable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// Folder on this device only. No server, no feed.
        case local
        /// Pinned to exactly one (server_url, account, vault_id).
        case bound
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var serverURL: String?
    /// Username of the account on `serverURL`.
    public var account: String?
    public var vaultID: String?
    /// Mirror folder (`~/`-relative when inside home). nil for remote-only.
    public var path: String?
    /// User order; steps of 10.
    public var sort: Int
    public var addedAt: Date
    public var lastOpenedAt: Date?
    /// Where the book's files live relative to the server (SPEC-LIVROS-SERVIDORES
    /// §3.1). Written only when set; preserved verbatim.
    public var placement: String?
    /// The accepted first-upload disclosure (§3.4); counts only.
    public var disclosure: BookDisclosure?
    /// YAML of the keys of the row this version does not know, written back
    /// as they are on disk (§2.3). `keeper` is one of them.
    public internal(set) var extra = ""
    /// The program that keeps the row's folder (§2.3.1): `apple`, `tui`,
    /// `desktop`; nil when the row does not say.
    public internal(set) var keeper: String?

    /// Another program's row: shown, but never mirrored, changed or removed.
    public var isKeptElsewhere: Bool { keeper.map { $0 != DeviceLink.appClient } ?? false }

    public init(
        id: String,
        name: String,
        kind: Kind,
        serverURL: String? = nil,
        account: String? = nil,
        vaultID: String? = nil,
        path: String? = nil,
        sort: Int,
        addedAt: Date,
        lastOpenedAt: Date? = nil,
        placement: String? = nil,
        disclosure: BookDisclosure? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.serverURL = serverURL
        self.account = account
        self.vaultID = vaultID
        self.path = path
        self.sort = sort
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.placement = placement
        self.disclosure = disclosure
    }

    /// Account key this book syncs through, when bound.
    public var accountKey: AccountKey? {
        guard kind == .bound, let serverURL, let account else { return nil }
        return AccountKey(serverURL: serverURL, username: account)
    }

    /// Parsed server vault id, when bound and well-formed.
    public var vaultUUID: UUID? {
        vaultID.flatMap(UUID.init(uuidString:))
    }

    /// Canonical registry order: `sort`, then `id` (bytewise).
    public static func registryOrder(_ a: Book, _ b: Book) -> Bool {
        if a.sort != b.sort { return a.sort < b.sort }
        return Array(a.id.utf8).lexicographicallyPrecedes(Array(b.id.utf8))
    }
}

/// The `disclosure` block of a book entry in books.yaml.
public struct BookDisclosure: Sendable, Hashable, Codable {
    public var server: String?
    public var at: Date
    public var files: Int
    public var bytes: Int64
    /// YAML of the keys this version does not know.
    public internal(set) var extra = ""

    public init(server: String?, at: Date, files: Int, bytes: Int64) {
        self.server = server
        self.at = at
        self.files = files
        self.bytes = bytes
    }
}

/// Identity of an account on this client: `(server_url, username)`
/// (SPEC-LIVROS §2.2). Several accounts per server are allowed.
public struct AccountKey: Sendable, Hashable, Codable, Comparable, CustomStringConvertible {
    public let serverURL: String
    public let username: String

    public init(serverURL: String, username: String) {
        self.serverURL = ServerURL.normalizedOrRaw(serverURL)
        self.username = username
    }

    /// Keychain account attribute: `"<server_url>#<username>"`.
    public var keychainAccount: String { "\(serverURL)#\(username)" }

    public var description: String { "\(username)@\(ServerURL.displayHost(serverURL))" }

    /// How the account reads in sign-out copy (SPEC-LIVROS §8.1, owner
    /// decision 2026-12-11): `@user`, plus the host when another account
    /// in `keys` shares the username (`@vini (lumi.work.com)`).
    public func display(among keys: [AccountKey]) -> String {
        let name = "@" + username
        let clash = keys.contains {
            $0.serverURL != serverURL && $0.username.caseInsensitiveCompare(username) == .orderedSame
        }
        return clash ? "\(name) (\(ServerURL.displayHost(serverURL)))" : name
    }

    public static func < (lhs: AccountKey, rhs: AccountKey) -> Bool {
        if lhs.serverURL != rhs.serverURL { return lhs.serverURL < rhs.serverURL }
        return lhs.username < rhs.username
    }
}
