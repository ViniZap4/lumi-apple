import Foundation

/// In-memory form of `accounts.yaml`.
public struct AccountsDocument: Sendable, Equatable {
    /// Format version found on disk (1 when the file had none). The writer
    /// always emits `AccountsFile.currentVersion`.
    public var sourceVersion: Int
    public var accounts: [Account]
    /// Rows without a server or a username: we cannot tell whose they are.
    public var unreadRows: Int
    /// The line the first of them starts on.
    public var unreadLine: Int
    /// False for a file without `accounts:`, which v3 always has: it is
    /// blank or was cut short.
    public var hasList = true
    /// The first line with something this version cannot write back; 0 when
    /// there is none.
    public var unkeptLine = 0
    /// YAML of the keys of the file this version does not know. None of a
    /// v1 or v2 file is kept: those held secrets.
    public var extra = ""

    public init(sourceVersion: Int = AccountsFile.currentVersion, accounts: [Account] = [], unreadRows: Int = 0, unreadLine: Int = 0) {
        self.sourceVersion = sourceVersion
        self.accounts = accounts
        self.unreadRows = unreadRows
        self.unreadLine = unreadLine
    }
}

/// Byte-exact codec for the shared account registry (SPEC-LIVROS §8.3).
///
/// The app and the TUI emit identical bytes for the same document; both
/// test against `Tests/Fixtures/accounts/accounts.v3.yaml`. Writer rules:
///
/// 1. Header comment, `version: 3`, `accounts:` (`accounts: []` when empty).
/// 2. One `  - server: …` item per account, the other keys indented four
///    spaces, in the fixed order server, username, user_id, display_name,
///    web_origin, added_at, expires_at, signed_out_at.
/// 3. Accounts sorted by `added_at` (whole seconds), then `server`, then
///    `username`, both bytewise.
/// 4. `server`, `username`, `display_name` always double-quoted;
///    `web_origin` quoted or `null`; `user_id` bare when a canonical
///    lowercase UUID, quoted otherwise, `null` when empty.
/// 5. Escaping, timestamps, LF and the single trailing LF as in books.yaml.
/// 6. Keys this version does not know come after the known ones, as in
///    books.yaml; those of a v1 or v2 file do not.
///
/// The reader is tolerant and also reads the TUI's v1/v2 files (yaml.v3
/// output, `server` or `server_url`, `token:` ignored — the app never reads
/// a TUI token).
public enum AccountsFile {
    public static let currentVersion = 3
    public static let headerComment = "# ~/.config/lumi/accounts.yaml — lumi account registry, no secrets. Format: SPEC-LIVROS §8.3."

    public typealias DecodeError = BooksFile.DecodeError

    static let fileKeys: Set<String> = ["version", "accounts"]
    /// `token` is known and never written.
    static let rowKeys: Set<String> = ["server", "server_url", "username", "user_id", "display_name", "web_origin", "token",
                                       "added_at", "expires_at", "signed_out_at"]

    // MARK: Encode

    public static func encode(_ accounts: [Account], extra: String = "") -> String {
        var out: [String] = [headerComment, "version: \(currentVersion)"]
        let sorted = canonicalOrder(accounts)
        if sorted.isEmpty {
            out.append("accounts: []")
        } else {
            out.append("accounts:")
            for a in sorted {
                out.append("  - server: \(BooksFile.quoted(a.serverURL))")
                out.append("    username: \(BooksFile.quoted(a.username))")
                out.append("    user_id: \(a.userID.isEmpty ? "null" : BooksFile.idToken(a.userID))")
                out.append("    display_name: \(BooksFile.quoted(a.displayName))")
                out.append("    web_origin: \(a.webOrigin.flatMap { $0.isEmpty ? nil : BooksFile.quoted($0) } ?? "null")")
                out.append("    added_at: \(BooksFile.stamp(a.addedAt))")
                out.append("    expires_at: \(a.expiresAt.map(BooksFile.timestamp) ?? "null")")
                out.append("    signed_out_at: \(a.signedOutAt.map(BooksFile.timestamp) ?? "null")")
                out += RegistryYAML.lines(a.extra, indent: "    ")
            }
        }
        out += RegistryYAML.lines(extra, indent: "")
        return out.joined(separator: "\n") + "\n"
    }

    /// Canonical ordering: added_at (whole seconds), server, username.
    public static func canonicalOrder(_ accounts: [Account]) -> [Account] {
        accounts.sorted { l, r in
            let ls = floor(l.addedAt.timeIntervalSince1970), rs = floor(r.addedAt.timeIntervalSince1970)
            if ls != rs { return ls < rs }
            if l.serverURL != r.serverURL { return bytewiseLess(l.serverURL, r.serverURL) }
            return bytewiseLess(l.username, r.username)
        }
    }

    static func bytewiseLess(_ a: String, _ b: String) -> Bool {
        Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
    }

    // MARK: Decode

    public static func decode(_ text: String) throws(DecodeError) -> AccountsDocument {
        let file = try RegistryYAML.parse(text)
        var doc = AccountsDocument()
        doc.unkeptLine = file.unkeptLine
        guard let root = file.root else {
            doc.hasList = false
            return doc
        }
        let source = try BooksFile.version(root) ?? 1
        if source > currentVersion { throw .unsupportedVersion(source) }
        doc.sourceVersion = source
        let keeps = source == currentVersion
        if keeps { doc.extra = root.rest(fileKeys) }
        guard let items = try BooksFile.list(root, "accounts") else {
            doc.hasList = false
            return doc
        }

        var out: [Account] = []
        var index: [AccountKey: Int] = [:]
        for item in items {
            var row = RegistryYAML.Mapping()
            if case let .map(m, _) = item.node { row = m }
            var address = try row.text("server")
            if address == nil { address = try row.text("server_url") }
            guard let server = address, !server.isEmpty,
                  let user = try row.text("username"), !user.isEmpty else {
                if doc.unreadRows == 0 { doc.unreadLine = item.line }
                doc.unreadRows += 1
                continue
            }
            var acc = Account(
                serverURL: server,
                username: user,
                userID: try row.text("user_id").map(BooksFile.normalizeID) ?? "",
                displayName: try row.text("display_name") ?? "",
                addedAt: try row.text("added_at").flatMap(parseTime) ?? BooksFile.noDate,
                expiresAt: try row.text("expires_at").flatMap(parseTime),
                webOrigin: try row.text("web_origin").flatMap { $0.isEmpty ? nil : $0 },
                signedOutAt: try row.text("signed_out_at").flatMap(parseTime)
            )
            if keeps { acc.extra = row.rest(rowKeys) }
            // Duplicate key: the later added_at wins; a tie goes to the
            // later row in the file.
            if let i = index[acc.key] {
                if floor(acc.addedAt.timeIntervalSince1970) >= floor(out[i].addedAt.timeIntervalSince1970) {
                    out[i] = acc
                }
            } else {
                index[acc.key] = out.count
                out.append(acc)
            }
        }
        doc.accounts = canonicalOrder(out)
        return doc
    }

    /// Timestamps truncated to whole seconds, so a decoded document
    /// compares equal to what the writer emits. Go's zero time (year 1,
    /// from an old yaml.v3 writer) reads as absent.
    static func parseTime(_ s: String) -> Date? {
        guard let d = BooksFile.parseTimestamp(s) else { return nil }
        let t = floor(d.timeIntervalSince1970)
        if t < -62_000_000_000 { return nil }
        return Date(timeIntervalSince1970: t)
    }
}
