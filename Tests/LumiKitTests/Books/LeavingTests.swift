import Foundation
import Testing
@testable import LumiKit

/// What stays and what goes when an account or a book leaves, and when a
/// registry file cannot be read.
@MainActor
@Suite("Leaving: registries that fail to read, titles left behind")
struct LeavingTests {
    let dir = tempDir()
    func at(_ d: String) -> Date { ISO8601DateFormatter().date(from: d)! }
    var ana: Account { Account(serverURL: "https://a.test", username: "ana", userID: "1", displayName: "Ana", addedAt: at("2026-10-01T00:00:00Z")) }
    var bia: Account { Account(serverURL: "https://a.test", username: "bia", userID: "2", displayName: "Bia", addedAt: at("2026-10-02T00:00:00Z")) }

    func signedIn() throws -> (AccountsStore, InMemoryTokenStore, URL) {
        let url = dir.appendingPathComponent("accounts.yaml")
        try AccountsRegistryFile(fileURL: url).mutate { $0 = [self.ana, self.bia] }
        let defaults = freshDefaults(), tokens = InMemoryTokenStore(["https://a.test#ana": "t1", "https://a.test#bia": "t2"])
        defaults.set(["https://a.test#ana": Date(), "https://a.test#bia": Date()], forKey: AccountsStore.signedInAtKey)
        let store = AccountsStore(fileURL: url, defaults: defaults, tokens: tokens, urlSession: HostRoutedURLProtocol.session)
        store.load()
        #expect(store.accounts.count == 2 && store.isWhole)
        return (store, tokens, url)
    }

    nonisolated static let broken: [(String, Data)] = [
        ("blank", Data()), ("only spaces", Data("\n  \n".utf8)), ("not UTF-8", Data([0x61, 0xff, 0xfe])),
        ("a row without its username", Data("version: 3\naccounts:\n  - server: https://a.test\n".utf8)),
    ]

    @Test("an accounts file that cannot be read signs nobody out", arguments: broken)
    func accountsBroken(_ name: String, _ data: Data) throws {
        let (store, tokens, url) = try signedIn()
        var left = 0
        store.onLeft = { _, _ in left += 1 }
        try data.write(to: url)
        store.reload(force: true)
        #expect(left == 0 && !store.isWhole)
        #expect(tokens.token(account: "https://a.test#ana") == "t1" && tokens.token(account: "https://a.test#bia") == "t2")
    }

    @Test("a file that is not UTF-8 is never written over; after a blank one the other accounts are written back")
    func notOverwritten() throws {
        let (store, _, url) = try signedIn()
        try Data([0x61, 0xff]).write(to: url)
        #expect(throws: AccountsRegistryFile.Failure.self) { try store.registry.mutate { $0 = [] } }
        #expect(try Data(contentsOf: url) == Data([0x61, 0xff]))
        try Data().write(to: url)
        _ = try store.adoptLinkedSession(ana.key, response: SessionResponse(token: "n", expiresAt: at("2027-01-01T00:00:00Z"),
                                                                            user: UserDTO(id: "1", username: "ana", displayName: "Ana")))
        #expect(store.registry.read().document?.accounts.map(\.username) == ["ana", "bia"])
    }

    @Test("signed out or removed in the Terminal: the app is told, so it can clean up")
    func left() async throws {
        let (store, _, _) = try signedIn()
        var left: [String] = []
        store.onLeft = { left.append($0.username + ($1 ? " removed" : " out")) }
        try store.registry.mutate { list in
            list.removeAll { $0.username == "bia" }
            list[0].signedOutAt = Date().addingTimeInterval(60)
        }
        store.reload(force: true)
        #expect(left == ["bia removed", "ana out"])
        for t in store.pendingRevocations { await t.value }
    }

    @Test("a books file that is blank or not UTF-8 keeps the list, and says it is not whole")
    func booksBroken() throws {
        let url = dir.appendingPathComponent("books.yaml")
        let reg = BooksRegistry(fileURL: url, defaults: freshDefaults(), bookmarks: InMemoryBookmarkStore())
        reg.reload()
        #expect(!reg.isWhole)
        #expect(reg.addLocal(name: "A", path: "/tmp/a", bookmark: nil) != nil)
        reg.reload()
        #expect(reg.isWhole)
        try Data().write(to: url)
        reg.reload()
        #expect(reg.books.count == 1 && !reg.isWhole)
        try Data([0x61, 0xff]).write(to: url)
        reg.reload()
        #expect(reg.books.count == 1 && !reg.isWhole && reg.readOnlyReason != nil)
        #expect(reg.addLocal(name: "B", path: "/tmp/b", bookmark: nil) == nil)
        #expect(try Data(contentsOf: url) == Data([0x61, 0xff]))
    }

    // MARK: titles

    @Test("a book that left leaves no layout, last note, recent or tab, also in other books' layouts")
    func traces() {
        let layouts = PaneLayoutStore(url: dir.appendingPathComponent("panes.json"))
        let memory = BookMemoryStore(url: dir.appendingPathComponent("memory.json"))
        let recents = InicioRecentsStore(url: dir.appendingPathComponent("recents.json"))
        let defaults = freshDefaults()
        for b in ["b1", "b2"] {
            layouts.save(PaneTree(.note(path: "\(b).md", view: .reading)), forBook: b)
            memory.noteOpened("\(b).md", inBook: b)
            recents.noteOpened(InicioRecent(bookID: b, path: "\(b).md", title: b, kind: .markdown, openedAt: Date()))
            defaults.set(["x": "y"], forKey: "lumi.projectTabs." + b)
            defaults.set(["x": "y"], forKey: "lumi.calendarPanes." + b)
            defaults.set("list", forKey: "lumi:display:\(b):Projetos/x.md")
        }
        var mixed = PaneTree(.note(path: "b2.md", view: .reading))
        mixed.split(.horizontal, content: .note(path: "Segredo.md", view: .reading), book: "b1")
        #expect(mixed.foreignBooks == ["b1"])
        layouts.save(mixed, forBook: "b2")
        DeviceTraces(layouts: layouts, memory: memory, recents: recents, defaults: defaults).forget(["b1"])
        let onDisk = PaneLayoutStore(url: dir.appendingPathComponent("panes.json"))
        #expect(onDisk.layout(forBook: "b1") == nil && onDisk.layout(forBook: "b2")?.foreignBooks == [])
        #expect(onDisk.layout(forBook: "b2")?.ownNotePanes.count == 1)
        #expect(memory.lastNote(forBook: "b1") == nil && memory.lastNote(forBook: "b2") == "b2.md")
        #expect(recents.all.map(\.bookID) == ["b2"])
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("lumi.") || $0.hasPrefix("lumi:") }.sorted()
            == ["lumi.calendarPanes.b2", "lumi.projectTabs.b2", "lumi:display:b2:Projetos/x.md"])
        DeviceTraces(layouts: layouts, memory: memory, recents: recents, defaults: defaults).sweep(listed: [])
        #expect(layouts.layout(forBook: "b2") == nil && recents.all.isEmpty)
    }
}
