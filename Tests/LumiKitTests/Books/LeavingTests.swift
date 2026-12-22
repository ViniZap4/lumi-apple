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

    @Test("M1: with a row that cannot be read nothing is written, so that account is not lost when another one signs in")
    func unreadRowIsKept() throws {
        let (store, tokens, url) = try signedIn()
        let whole = try String(contentsOf: url, encoding: .utf8)
        // bia's row lost its username; ana's is fine
        let hurt = whole.replacingOccurrences(of: "bia", with: "")
        #expect(hurt != whole)
        try hurt.write(to: url, atomically: true, encoding: .utf8)
        store.reload(force: true)
        let line = try #require(hurt.components(separatedBy: "\n").lastIndex { $0.hasPrefix("  - ") }) + 1
        #expect(!store.isWhole)
        #expect(store.readOnlyReason?.contains("accounts.yaml") == true && store.readOnlyReason?.contains("\(line)") == true)
        #expect(throws: AccountsRegistryFile.Failure.self) { try store.registry.mutate { $0.append(self.ana) } }
        let key = AccountKey(serverURL: "https://b.test", username: "caio")
        _ = try store.adoptLinkedSession(key, response: SessionResponse(token: "c", expiresAt: at("2027-01-01T00:00:00Z"),
                                                                        user: UserDTO(id: "3", username: "caio", displayName: "Caio")))
        #expect(try String(contentsOf: url, encoding: .utf8) == hurt)
        var left = 0
        store.onLeft = { _, _ in left += 1 }
        store.reload(force: true)
        #expect(store.account(key) != nil, "signed in, although the file could not take it")
        // the file is fixed: caio was never removed, and is written now
        try whole.write(to: url, atomically: true, encoding: .utf8)
        store.reload(force: true)
        #expect(left == 0 && store.readOnlyReason == nil)
        #expect(["t1", "t2"] == ["ana", "bia"].map { tokens.token(account: "https://a.test#" + $0) } && tokens.token(account: key.keychainAccount) == "c")
        #expect(Set(store.registry.read().document?.accounts.map(\.username) ?? []) == ["ana", "bia", "caio"])
        store.reload(force: true)
        #expect(left == 0 && store.accounts.count == 3)
    }

    @Test("L11: a books file with a row without an id is shown and never written over")
    func bookWithoutID() throws {
        let url = dir.appendingPathComponent("books.yaml")
        let reg = BooksRegistry(fileURL: url, defaults: freshDefaults(), bookmarks: InMemoryBookmarkStore())
        #expect(reg.addLocal(name: "A", path: "/tmp/a", bookmark: nil) != nil)
        let hurt = try String(contentsOf: url, encoding: .utf8) + "  - name: \"Sem id\"\n    kind: local\n    path: \"/tmp/c\"\n"
        try hurt.write(to: url, atomically: true, encoding: .utf8)
        reg.reload()
        let line = try #require(hurt.components(separatedBy: "\n").firstIndex { $0.contains("Sem id") }) + 1
        #expect(reg.books.map(\.name) == ["A"] && !reg.isWhole)
        #expect(reg.readOnlyReason?.contains("books.yaml") == true && reg.readOnlyReason?.contains("\(line)") == true)
        #expect(reg.addLocal(name: "B", path: "/tmp/b", bookmark: nil) == nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == hurt)
    }

    func session(_ a: Account, until: String) -> SessionResponse {
        SessionResponse(token: "n", expiresAt: at(until), user: UserDTO(id: a.userID, username: a.username, displayName: a.displayName))
    }

    @Test("N5: a write that failed once is forgotten after a good one")
    func reasonIsCleared() throws {
        let (store, _, _) = try signedIn()
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        _ = try store.adoptLinkedSession(ana.key, response: session(ana, until: "2027-01-01T00:00:00Z"))
        #expect(store.readOnlyReason != nil)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        _ = try store.adoptLinkedSession(ana.key, response: session(ana, until: "2027-02-01T00:00:00Z"))
        #expect(store.readOnlyReason == nil)
    }

    @Test("N7: a sign-out or a removal the file could not take says so")
    func notWritten() async throws {
        let (store, _, url) = try signedIn()
        let whole = try Data(contentsOf: url)
        try (whole + Data("  - server: https://c.test\n".utf8)).write(to: url)
        #expect(await !store.signOutEverywhereOnThisMac(ana.key) && store.readOnlyReason != nil)
        #expect(await !store.remove(bia.key))
        try whole.write(to: url)
        #expect(await store.signOutEverywhereOnThisMac(ana.key) && store.readOnlyReason == nil)
    }

    @Test("N5, N7, N8, N9, L2, L5, L6, L8: the app's side")
    func appSide() throws {
        let off = "Shell/AppState+Offline.swift"
        let out = try Self.function("performSignOut(", in: off)
        let close = try #require(out.range(of: "accountTraces(key)")), ask = try #require(out.range(of: "await accounts.signOutEverywhereOnThisMac(key)"))
        #expect(close.lowerBound < ask.lowerBound && out.contains("account.signed_out_not_written"))
        let remove = try Self.function("performRemoveAccount(", in: off)
        #expect(remove.contains("reload(force: true)") && remove.contains("account.remove.blocked") && remove.contains("account.removed_not_written"))
        let traces = try #require(remove.range(of: "forgetTraces(ids)")), gone = try #require(remove.range(of: "accounts.remove(key)"))
        #expect(traces.lowerBound < gone.lowerBound)
        #expect(try Self.function("wireOfflineHooks(", in: off).contains("sync.purge.waits"))
        let count = try Self.function("unsentCounts(", in: "Shell/AppState+Leaving.swift")
        #expect(count.contains("foreignStores.values") && count.contains("heldViews("))
        let purge = try Self.function("purgeOffline(", in: off), keep = try #require(purge.range(of: "Departure.rescue("))
        #expect(purge.range(of: "letGo(").map { keep.lowerBound < $0.lowerBound } == true)
        #expect(out.contains("guard leaveTexts(key") && remove.contains("guard leaveTexts(key"))
        #expect(try Self.function("forgetTraces(", in: "Shell/AppState+Leaving.swift").contains("if w.holdsStuckText { continue }"))
        #expect(try Self.function("sweepTraces(", in: "Shell/AppState+Leaving.swift").contains("LeftBehind.places("))
        #expect(try BookSettingsFileTests.appSource("RootView.swift").contains(".onAppear { appState.reloadUnsentList() }"))
        #expect(try BookSettingsFileTests.appSource("Shell/KeyRouter.swift").contains("stroke.isRepeat = event.isARepeat"))
    }

    @Test("N10: signing in again while the file cannot be written: an account whose row is there can still be removed elsewhere")
    func unwrittenOnlyMissing() throws {
        let (store, _, url) = try signedIn()
        let whole = try String(contentsOf: url, encoding: .utf8)
        try (whole + "  - server: https://c.test\n").write(to: url, atomically: true, encoding: .utf8)
        store.reload(force: true)
        _ = try store.adoptLinkedSession(ana.key, response: session(ana, until: "2027-01-01T00:00:00Z"))
        var left: [String] = []
        store.onLeft = { left.append($0.username + ($1 ? " removed" : " out")) }
        try AccountsRegistryFile(fileURL: dir.appendingPathComponent("b.yaml")).mutate { $0 = [self.bia] }
        try Data(contentsOf: dir.appendingPathComponent("b.yaml")).write(to: url)
        store.reload(force: true)
        #expect(left == ["ana removed"] && store.accounts.map(\.username) == ["bia"])
    }

    // MARK: call sites

    /// Every Swift file of the app target, by its path under App/Sources.
    static func appSources() throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/Sources")
        var out: [String: String] = [:]
        for case let u as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! where u.pathExtension == "swift" {
            out[String(u.path.dropFirst(root.path.count + 1))] = try String(contentsOf: u, encoding: .utf8)
        }
        return out
    }

    @Test("the app leaves an account or a book only through the functions that keep or offer its texts", arguments: [
        ("books.remove(", ["Shell/AppState+Leaving.swift"]), ("books.unlink(", ["Shell/AppState+Leaving.swift"]),
        ("sync.switchServer(", ["Shell/AppState+Leaving.swift"]), ("accounts.signOut(", ["Shell/AppState+Offline.swift"]),
        ("accounts.signOutEverywhereOnThisMac(", ["Shell/AppState+Offline.swift"]), ("accounts.remove(", ["Shell/AppState+Offline.swift"]),
        ("sync.onSessionEnded = ", ["Shell/AppState+Offline.swift"]), ("sync.onAccessRevoked = ", ["Shell/AppState+Offline.swift"]),
        ("accounts.onLeft = ", ["Shell/AppState+Offline.swift"]), ("unsent.executor = ", ["Shell/AppState+Leaving.swift"]),
        (".purgeReplicas(", ["Shell/AppState+Offline.swift"]),
    ])
    func callSites(_ call: String, _ allowed: [String]) throws {
        let files = try Self.appSources()
        #expect(files.count > 50)
        #expect(files.filter { $0.value.replacingOccurrences(of: "draft.books.", with: "").contains(call) }.keys.sorted() == allowed)
    }

    /// The body of one function of the app.
    static func function(_ name: String, in file: String) throws -> String {
        let s = try BookSettingsFileTests.appSource(file)
        let start = try #require(s.range(of: "func " + name)), rest = s[start.lowerBound...]
        return String(rest[..<(rest.range(of: "\n    }\n")?.upperBound ?? rest.endIndex)])
    }

    @Test("M4: a book removed or unlinked leaves no title and no pane; signing out keeps first and asks before erasing")
    func leavingOrder() throws {
        for f in ["removeBook(", "unlinkBook("] { #expect(try Self.function(f, in: "Shell/AppState+Leaving.swift").contains("forgetTraces([book.id], removed: book.vaultUUID)"), "\(f)") }
        #expect(try Self.function("forgetTraces(", in: "Shell/AppState+Leaving.swift").contains("closeCrossBookPanes(of: ids)"))
        #expect(try Self.function("switchServer(", in: "Shell/AppState+Leaving.swift").contains("closeCrossBookPanes(of: [bookID])"))
        let out = try Self.function("performSignOut(", in: "Shell/AppState+Offline.swift")
        #expect(out.contains("texts: SignOutTexts = .keep"))
        let keep = try #require(out.range(of: "guard leaveTexts(key")), leave = try #require(out.range(of: "accounts.signOut(key)"))
        #expect(keep.lowerBound < leave.lowerBound)
        for f in ["requestSignOut(", "requestRemoveAccount("] { #expect(try Self.function(f, in: "Shell/AppState+Offline.swift").contains("unsentCounts(key)"), "\(f)") }
        #expect(try Self.function("requestSignOutEverywhere(", in: "Shell/AppState+SharedLogin.swift").contains("unsentCounts(key)"))
    }

    @Test("what is withheld is counted before a book or an account leaves; notes that changed reach the panes beside another book too")
    func withheldCounted() throws {
        #expect(try Self.function("unsentCounts(", in: "Shell/AppState+Leaving.swift").contains("withheldCount(account: key, vaultID: vaultID)"))
        #expect(try Self.function("switchServer(", in: "Shell/AppState+Leaving.swift").contains("withheldCount(account: from, vaultID: vault)"))
        #expect(try Self.function("switchServer(", in: "Shell/AppState+Leaving.swift").contains("if withheld > 0, !anyway"), "asked, never refused")
        for (f, act) in [("removeBook(", "books.remove("), ("unlinkBook(", "books.unlink(")] {
            let s = try Self.function(f, in: "Shell/AppState+Leaving.swift")
            let ask = try #require(s.range(of: "if !anyway, asksWithheld(")), done = try #require(s.range(of: act))
            #expect(ask.lowerBound < done.lowerBound, "M3: \(f) asks before anything leaves")
        }
        let detail = try BookSettingsFileTests.appSource("RemoteVaultDetailView.swift")
        #expect(detail.contains("delete_book.message\") + withheldWarning") && detail.contains("appState.bookWithheld(book)"), "deleting on the server says it before")
        #expect(try Self.function("notesChanged(", in: "AppState.swift").contains("for store in stores(of: bookID)"))
        #expect(try Self.function("notesChanged(", in: "AppState.swift").contains("if all.last === self"), "one notice for many windows")
        #expect(try Self.function("knownNotes(", in: "AppState.swift").contains("stores(of: bookID)"))
        #expect(try Self.function("stores(of", in: "AppState.swift").contains("foreignStores[bookID]"))
        #expect(try Self.function("foreignStore(", in: "Shell/AppState+CrossBook.swift").contains("hidesWaiting(in: s)"))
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
