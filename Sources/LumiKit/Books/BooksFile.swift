import Foundation

/// In-memory form of `books.yaml`.
public struct BooksDocument: Sendable, Equatable {
    public var version: Int
    /// TUI-only active pointer. Apple keeps its own active book in
    /// `UserDefaults['lumi.activeBookID']` but MUST preserve this field
    /// verbatim when it rewrites the file.
    public var active: String?
    public var books: [Book]
    /// Rows without an id: they are not in `books`, and a rewrite would
    /// drop them.
    public var unreadRows = 0
    /// The line the first of them starts on.
    public var unreadLine = 0
    /// False for a file without `books:`, which lumi always writes: it is
    /// blank or was cut short.
    public var hasList = true
    /// The first line with something this version cannot write back; 0 when
    /// there is none.
    public var unkeptLine = 0
    /// YAML of the keys of the file this version does not know.
    public var extra = ""

    public init(version: Int = BooksFile.currentVersion, active: String? = nil, books: [Book] = []) {
        self.version = version
        self.active = active
        self.books = books
    }
}

/// Byte-exact codec for the shared book registry (SPEC-LIVROS §2.3).
///
/// The Apple client and the TUI must emit identical bytes for the same
/// document; both test against `Tests/Fixtures/books/books.v1.yaml`. The
/// canonical writer rules are:
///
/// 1. First line is the header comment (`headerComment`), then
///    `version: 1`, `active: …`, `books:`.
/// 2. `books: []` when the list is empty; otherwise one `  - id: …` item
///    per book with the remaining keys indented four spaces, in the fixed
///    order id, name, kind, server_url, account, vault_id, path, sort,
///    added_at, last_opened_at.
/// 3. Books sorted by `sort` ascending, then `id` bytewise.
/// 4. `id`, `vault_id`, `active`: bare when the value is a canonical
///    lowercase UUID, otherwise a double-quoted string. `kind` bare.
///    `sort` bare integer. `name`, `server_url`, `account`, `path` always
///    double-quoted.
/// 5. Double-quoted escaping: `\` → `\\`, `"` → `\"`, LF → `\n`, TAB → `\t`,
///    CR → `\r`, any other U+0000–U+001F or U+007F → `\u00XX` (uppercase
///    hex). Everything else is raw UTF-8.
/// 6. Timestamps in UTC, `YYYY-MM-DDTHH:MM:SSZ` (fractional seconds
///    truncated). Absent optional values are the literal `null`.
/// 7. LF line endings, exactly one trailing LF.
/// 8. A key this version does not know, of the file, of a row or of its
///    `disclosure`, comes after the known ones of the same level, in the
///    order of the file (`extra`).
///
/// The reader is tolerant: comments, CRLF, a BOM, single-quoted or bare
/// scalars, `~`, timezone offsets and fractional seconds are all accepted
/// and normalised on the next write.
public enum BooksFile {
    public static let currentVersion = 1
    public static let headerComment = "# ~/.config/lumi/books.yaml — lumi book registry. Format: SPEC-LIVROS §2.3."

    public enum DecodeError: Error, Equatable, Sendable {
        /// File declares a newer schema. Callers must treat the registry as
        /// read-only so an old client never truncates fields it can't see.
        case unsupportedVersion(Int)
        case malformed(line: Int, reason: String)
    }

    static let fileKeys: Set<String> = ["version", "active", "books"]
    static let rowKeys: Set<String> = ["id", "name", "kind", "server_url", "account", "vault_id", "path", "sort", "added_at",
                                       "last_opened_at", "placement", "disclosure"]
    static let disclosureKeys: Set<String> = ["server", "at", "files", "bytes"]

    /// A time the file does not have (`null`): Go's zero time.
    public static let noDate = Date(timeIntervalSince1970: -62_135_596_800)

    // MARK: Encode

    public static func encode(_ doc: BooksDocument) -> String {
        var out: [String] = []
        out.append(headerComment)
        out.append("version: \(doc.version)")
        out.append("active: \(doc.active.map(idToken) ?? "null")")
        let sorted = doc.books.sorted(by: Book.registryOrder)
        if sorted.isEmpty {
            out.append("books: []")
        } else {
            out.append("books:")
            for b in sorted {
                out.append("  - id: \(idToken(b.id))")
                out.append("    name: \(quoted(b.name))")
                out.append("    kind: \(b.kind.rawValue)")
                out.append("    server_url: \(b.serverURL.map(quoted) ?? "null")")
                out.append("    account: \(b.account.map(quoted) ?? "null")")
                out.append("    vault_id: \(b.vaultID.map(idToken) ?? "null")")
                out.append("    path: \(b.path.map(quoted) ?? "null")")
                out.append("    sort: \(b.sort)")
                out.append("    added_at: \(stamp(b.addedAt))")
                out.append("    last_opened_at: \(b.lastOpenedAt.map(timestamp) ?? "null")")
                if let p = b.placement, !p.isEmpty { out.append("    placement: \(quoted(p))") }
                if let d = b.disclosure {
                    out.append("    disclosure:")
                    out.append("      server: \(d.server.map(quoted) ?? "null")")
                    out.append("      at: \(stamp(d.at))")
                    out.append("      files: \(d.files)")
                    out.append("      bytes: \(d.bytes)")
                    out += RegistryYAML.lines(d.extra, indent: "      ")
                }
                out += RegistryYAML.lines(b.extra, indent: "    ")
            }
        }
        out += RegistryYAML.lines(doc.extra, indent: "")
        return out.joined(separator: "\n") + "\n"
    }

    static func stamp(_ date: Date) -> String { date == noDate ? "null" : timestamp(date) }

    public static func timestamp(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let whole = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: whole)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    static func idToken(_ s: String) -> String {
        isCanonicalUUID(s) ? s : quoted(s)
    }

    static func isCanonicalUUID(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard bytes.count == 36 else { return false }
        for (i, c) in bytes.enumerated() {
            if i == 8 || i == 13 || i == 18 || i == 23 {
                if c != UInt8(ascii: "-") { return false }
            } else {
                let isDigit = c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9")
                let isHex = c >= UInt8(ascii: "a") && c <= UInt8(ascii: "f")
                if !(isDigit || isHex) { return false }
            }
        }
        return true
    }

    static func quoted(_ s: String) -> String {
        var r = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\\": r += "\\\\"
            case "\"": r += "\\\""
            case "\n": r += "\\n"
            case "\t": r += "\\t"
            case "\r": r += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    r += String(format: "\\u%04X", scalar.value)
                } else {
                    r.unicodeScalars.append(scalar)
                }
            }
        }
        return r + "\""
    }

    // MARK: Decode

    public static func decode(_ text: String) throws(DecodeError) -> BooksDocument {
        let file = try RegistryYAML.parse(text)
        var doc = BooksDocument()
        doc.unkeptLine = file.unkeptLine
        guard let root = file.root else {
            doc.hasList = false
            return doc
        }
        doc.version = try version(root) ?? currentVersion
        if doc.version > currentVersion { throw .unsupportedVersion(doc.version) }
        doc.active = try root.text("active").map(normalizeID)
        doc.extra = root.rest(fileKeys)
        guard let items = try list(root, "books") else {
            doc.hasList = false
            return doc
        }
        for (i, item) in items.enumerated() {
            guard case let .map(row, _) = item.node, let id = try row.text("id"), !id.isEmpty else {
                if doc.unreadRows == 0 { doc.unreadLine = item.line }
                doc.unreadRows += 1
                continue
            }
            let serverURL = try row.text("server_url").map(ServerURL.normalizedOrRaw)
            let kindName = try row.text("kind")
            let kind = kindName.flatMap(Book.Kind.init(rawValue:))
            // A kind of a newer lumi would be written back as another one.
            if kindName != nil, kind == nil, doc.unkeptLine == 0 { doc.unkeptLine = row["kind"]?.line ?? item.line }
            var book = Book(
                id: normalizeID(id),
                name: try row.text("name") ?? "",
                kind: kind ?? (serverURL == nil ? .local : .bound),
                serverURL: serverURL,
                account: try row.text("account"),
                vaultID: try row.text("vault_id").map(normalizeID),
                path: try row.text("path"),
                sort: try row.text("sort").flatMap { Int($0) } ?? (i + 1) * 10,
                addedAt: try row.text("added_at").flatMap(parseTimestamp) ?? noDate,
                lastOpenedAt: try row.text("last_opened_at").flatMap(parseTimestamp),
                placement: try row.text("placement").flatMap { $0.isEmpty ? nil : $0 },
                disclosure: try disclosure(row)
            )
            book.extra = row.rest(rowKeys)
            book.keeper = keeper(row)
            doc.books.append(book)
        }
        doc.books.sort(by: Book.registryOrder)
        return doc
    }

    static func version(_ root: RegistryYAML.Mapping) throws(DecodeError) -> Int? {
        guard let p = root["version"] else { return nil }
        guard let v = try root.text("version"), let n = Int(v) else {
            throw .malformed(line: p.line, reason: "version must be an integer")
        }
        return n
    }

    /// The rows under `key`; nil when the file has no such list.
    static func list(_ root: RegistryYAML.Mapping, _ key: String) throws(DecodeError) -> [RegistryYAML.Item]? {
        guard let p = root[key], !p.value.isNull else { return nil }
        guard case let .list(items, _) = p.value else { throw .malformed(line: p.line, reason: "\(key) must be a list") }
        return items
    }

    /// Who keeps the row's folder (§2.3.1). It stays in `extra`, where the
    /// writer finds it; a value that is no name counts as another program's.
    private static func keeper(_ row: RegistryYAML.Mapping) -> String? {
        guard let p = row["keeper"], !p.value.isNull else { return nil }
        guard case let .scalar(v, _) = p.value else { return "?" }
        return v.isEmpty ? "?" : v
    }

    private static func disclosure(_ row: RegistryYAML.Mapping) throws(DecodeError) -> BookDisclosure? {
        guard let p = row["disclosure"], !p.value.isNull else { return nil }
        if case .unkept = p.value { return nil }
        guard case let .map(m, _) = p.value else { throw .malformed(line: p.line, reason: "disclosure must have keys") }
        var d = BookDisclosure(
            server: try m.text("server").map(ServerURL.normalizedOrRaw),
            at: try m.text("at").flatMap(parseTimestamp) ?? noDate,
            files: try m.text("files").flatMap { Int($0) } ?? 0,
            bytes: try m.text("bytes").flatMap { Int64($0) } ?? 0
        )
        d.extra = m.rest(disclosureKeys)
        return d
    }

    /// Lowercase UUID-shaped ids so the writer can emit them bare.
    static func normalizeID(_ s: String) -> String {
        if UUID(uuidString: s) != nil { return s.lowercased() }
        return s
    }

    public static func parseTimestamp(_ s: String) -> Date? {
        if let d = try? Date(s, strategy: .iso8601) { return d }
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let d = try? fractional.parse(s) { return d }
        // Space separator / offset variants: fall back to ISO8601DateFormatter.
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
