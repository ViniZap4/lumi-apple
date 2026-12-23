import Foundation
import Testing
@testable import LumiKit

/// `books.yaml` and `accounts.yaml` as a newer lumi writes them, or cut
/// short (SPEC-LIVROS §2.3, §8.3). The same cases as the terminal's: both
/// write the same bytes. Only on temp folders.
@MainActor
@Suite("Shared files: keys of a newer lumi and damaged files")
struct RegistryKeysTests {
    let dir = makeTempDir("registry-keys")

    static let books = BooksFile.headerComment + "\n" + """
    version: 1
    active: "b1"
    books:
      - id: "b1"
        name: "One"
        kind: bound
        server_url: "https://s.example"
        account: "ana"
        vault_id: "v1"
        path: null
        sort: 10
        added_at: null
        last_opened_at: null
        disclosure:
          server: "https://s.example"
          at: null
          files: 2
          bytes: 3
          scope: all
        colour: "teal"
        view:
          kind: grid
          wide: true
      - id: "b2"
        name: "Two"
        kind: local
        server_url: null
        account: null
        vault_id: null
        path: null
        sort: 20
        added_at: null
        last_opened_at: null
        colour: "pink"
    groups:
      - Work
      - Home

    """

    static let accounts = AccountsFile.headerComment + "\n" + """
    version: 3
    accounts:
      - server: "https://a.example"
        username: "ana"
        user_id: null
        display_name: "Ana"
        web_origin: null
        added_at: 2026-01-01T00:00:00Z
        expires_at: null
        signed_out_at: null
        avatar: "x"
        colours:
          - teal
      - server: "https://b.example"
        username: "bob"
        user_id: null
        display_name: ""
        web_origin: null
        added_at: 2026-01-02T00:00:00Z
        expires_at: null
        signed_out_at: null
    default: "ana"

    """

    func books(_ text: String) throws -> BooksRegistry {
        let url = dir.appendingPathComponent("books.yaml")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let reg = BooksRegistry(fileURL: url, defaults: freshDefaults(), bookmarks: InMemoryBookmarkStore())
        reg.reload()
        return reg
    }

    func accounts(_ text: String) throws -> AccountsRegistryFile {
        let url = dir.appendingPathComponent("accounts.yaml")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return AccountsRegistryFile(fileURL: url)
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    static func cut(_ s: String, from: String, to: String) throws -> String {
        let a = try #require(s.range(of: from)), b = try #require(s.range(of: to))
        return String(s[..<a.lowerBound] + s[b.lowerBound...])
    }

    // MARK: books.yaml

    @Test("books: read and written again, the same bytes")
    func booksRoundTrip() throws {
        #expect(BooksFile.encode(try BooksFile.decode(Self.books)) == Self.books)
        let flow = BooksFile.headerComment + "\nversion: 1\nactive: null\nbooks: []\ngroups: {a: 1}\n"
        #expect(BooksFile.encode(try BooksFile.decode(flow)) == flow)
    }

    @Test("books: what the newer lumi wrote meanwhile stays, whatever changes here")
    func booksKept() throws {
        let reg = try books(Self.books)
        #expect(reg.books.count == 2 && reg.readOnlyReason == nil)
        let now = Self.books.replacingOccurrences(of: "teal", with: "gold").replacingOccurrences(of: "scope: all", with: "scope: some")
        try now.write(to: reg.fileURL, atomically: true, encoding: .utf8)
        #expect(reg.rename("b1", to: "First"))
        #expect(reg.remove("b2"))
        let want = try Self.cut(now, from: "  - id: \"b2\"", to: "groups:").replacingOccurrences(of: "\"One\"", with: "\"First\"")
        #expect(try read(reg.fileURL) == want)
    }

    @Test("books: a file without its list is kept, and the person is told", arguments: [
        "", " \n\n", BooksFile.headerComment + "\n", "null\n", BooksFile.headerComment + "\nversion: 1\n",
        BooksFile.headerComment + "\nversion: 1\nactive: null\nbooks:\n", "version: 1\nactive: x\n",
    ])
    func booksDamaged(_ text: String) throws {
        let reg = try books(text)
        #expect(reg.readOnlyReason == L("books.registry.damaged") && !reg.isWhole)
        #expect(reg.addLocal(name: "One", path: "/tmp/one", bookmark: nil) == nil)
        #expect(try read(reg.fileURL) == text)
    }

    @Test("books: YAML that could not be written back is shown and never written over", arguments: [
        "    colour: &c teal\n", "    colour: !x teal\n", "    text: >\n      a\n      b\n",
    ])
    func booksUnkept(_ line: String) throws {
        let text = BooksFile.headerComment + "\nversion: 1\nactive: null\nbooks:\n  - id: \"b1\"\n    name: \"One\"\n    kind: local\n    path: null\n    sort: 10\n" + line
        let reg = try books(text)
        #expect(reg.books.map(\.name) == ["One"] && reg.readOnlyReason?.contains("linha 10,") == true)
        #expect(!reg.rename("b1", to: "Two"))
        #expect(try read(reg.fileURL) == text)
    }

    // MARK: accounts.yaml

    @Test("accounts: what the newer lumi wrote meanwhile stays, in the file and in the rows")
    func accountsKept() throws {
        #expect(AccountsFile.encode(try AccountsFile.decode(Self.accounts).accounts, extra: "default: \"ana\"") == Self.accounts)
        let reg = try accounts(Self.accounts)
        var mine = try #require(reg.read().document).accounts
        let now = Self.accounts.replacingOccurrences(of: "avatar: \"x\"", with: "avatar: \"y\"")
        try now.write(to: reg.fileURL, atomically: true, encoding: .utf8)
        mine.removeAll { $0.username == "bob" }
        mine[0].displayName = "Ana B"
        let left = mine
        try reg.mutate { $0 = left }
        let want = try Self.cut(now, from: "  - server: \"https://b", to: "default:").replacingOccurrences(of: "\"Ana\"", with: "\"Ana B\"")
        #expect(try read(reg.fileURL) == want)
        try reg.mutate { $0 = [] }
        #expect(try read(reg.fileURL) == AccountsFile.headerComment + "\nversion: 3\naccounts: []\ndefault: \"ana\"\n")
    }

    @Test("accounts: a token never comes back through the keys that are kept", arguments: [
        "version: 3\naccounts:\n  - server: https://a.example\n    username: ana\n    token: SECRET\n    avatar: x\n",
        "version: 2\nrefresh: SECRET\naccounts:\n  - server: https://a.example\n    username: ana\n    refresh: SECRET\n",
        "accounts:\n  - server: https://a.example\n    username: ana\n    token: SECRET\n    refresh: SECRET\n",
    ])
    func noToken(_ text: String) throws {
        let reg = try accounts(text)
        try reg.mutate { $0[0].displayName = "Ana" }
        let got = try read(reg.fileURL)
        #expect(!got.contains("SECRET") && got.contains("\"Ana\""))
        #expect(got.contains("avatar: x") == text.contains("avatar"))
    }

    @Test("accounts: a merged row may carry a token: shown, never written")
    func mergedRow() throws {
        let text = "version: 3\naccounts:\n  - <<: {token: SECRET, avatar: x}\n    server: https://a.example\n    username: ana\n"
        let reg = try accounts(text)
        #expect(reg.read().readOnlyReason != nil)
        #expect(throws: AccountsRegistryFile.Failure.self) { try reg.mutate { $0 = [] } }
        #expect(try read(reg.fileURL) == text)
    }

    @Test("accounts: a file cut short says nothing about who left, and other keys in it are not lost")
    func accountsCut() throws {
        let cut = try accounts(AccountsFile.headerComment + "\nversion: 3\n")
        #expect(cut.read().document == nil && cut.read().readOnlyReason == nil)
        let more = try accounts("version: 3\ndefault: \"ana\"\n")
        #expect(more.read().document == nil && more.read().readOnlyReason == L("account.registry.no_list"))
        #expect(throws: AccountsRegistryFile.Failure.self) { try more.mutate { $0 = [] } }
    }
}

/// One program keeps a mirror folder (SPEC-LIVROS §2.3.1).
@MainActor
@Suite("Mirror folders that another program keeps")
struct MirrorKeeperTests {
    let dir = makeTempDir("mirror-keeper")

    func folder(_ path: String) throws -> URL {
        let url = dir.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func mark(_ folder: URL, _ text: String = "{\"v\":1,\"keeper\":\"tui\"}") throws {
        let url = folder.appendingPathComponent(MirrorKeeper.markPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test("a mark in the folder, above it or inside it")
    func marks() throws {
        let book = try folder("a/book"), inner = try folder("a/book/x/y")
        #expect(MirrorKeeper.other(book, rows: [], deep: true) == nil)
        try mark(book)
        #expect(MirrorKeeper.other(book, rows: [], deep: false) == .init(place: .same, keeper: "tui"))
        #expect(MirrorKeeper.other(inner, rows: [], deep: false) == .init(place: .above, keeper: "tui"))
        #expect(MirrorKeeper.other(dir.appendingPathComponent("a"), rows: [], deep: true) == .init(place: .inside, keeper: "tui"))
        #expect(MirrorKeeper.other(dir.appendingPathComponent("a"), rows: [], deep: false) == nil)
    }

    @Test("a mark that cannot be understood counts, without a name", arguments: ["", "{", "{\"v\":2,\"keeper\":\"tui\"}", "[]"])
    func unreadable(_ text: String) throws {
        let book = try folder("book")
        try mark(book, text)
        #expect(MirrorKeeper.other(book, rows: [], deep: false) == .init(place: .same, keeper: ""))
    }

    @Test("rows of the list: the same folder through a link, one around it, one inside it, a neighbour")
    func rows() throws {
        let book = try folder("a/book")
        _ = try folder("a/book/in")
        _ = try folder("a/book2")
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: book)
        func found(_ path: String) -> MirrorKeeper.Found.Place? {
            MirrorKeeper.other(book, rows: [.init(keeper: "desktop", path: dir.path + "/" + path)], deep: false)?.place
        }
        #expect(found("a/book") == .same && found("link") == .same)
        #expect(found("a") == .above && found("a/book/in") == .inside)
        #expect(found("a/book2") == nil)
    }

    @Test("a name out of the file is never shown")
    func names() {
        let said = MirrorKeeper.Found(place: .same, keeper: "evil\nname").message
        #expect(!said.contains("evil") && said.contains(L("books.keeper.name.other")))
    }

    @Test("a pass over such a folder reads, writes and sends nothing")
    func pass() async throws {
        let root = try folder("book"), cache = try folder("cache")
        try mark(root)
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        let hub = FolderMirrorHub(cacheDir: cache) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        hub.trigger("book")
        await hub.idle()
        #expect(hub.lastResult["book"] == .failure(.otherKeeper(.init(place: .same, keeper: "tui"))))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("a.md").path))
        hub.stopAll()
    }

    @Test("a row that another program keeps is not changed here, and its keeper stays in the file")
    func list() throws {
        let url = dir.appendingPathComponent("books.yaml")
        let row = "  - id: \"b1\"\n    name: \"One\"\n    kind: local\n    server_url: null\n    account: null\n    vault_id: null\n"
            + "    path: \"/tmp/one\"\n    keeper: \"desktop\"\n    sort: 10\n    added_at: null\n    last_opened_at: null\n"
        try (BooksFile.headerComment + "\nversion: 1\nactive: null\nbooks:\n" + row).write(to: url, atomically: true, encoding: .utf8)
        let reg = BooksRegistry(fileURL: url, defaults: freshDefaults(), bookmarks: InMemoryBookmarkStore())
        reg.reload()
        #expect(reg.keptElsewhere == [.init(keeper: "desktop", path: "/tmp/one")])
        #expect(!reg.rename("b1", to: "Two") && !reg.remove("b1"))
        #expect(reg.keptElsewhereReason("b1") != nil)
        #expect(reg.addLocal(name: "Mine", path: "/tmp/mine", bookmark: nil) != nil)
        let now = try BooksFile.decode(String(contentsOf: url, encoding: .utf8))
        #expect(now.books.first { $0.id == "b1" }?.keeper == "desktop" && now.books.count == 2)
    }
}
