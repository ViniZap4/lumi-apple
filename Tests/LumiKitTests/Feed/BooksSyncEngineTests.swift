import Foundation
import Testing
@testable import LumiKit

@MainActor
@Suite("BooksSyncEngine — reconcile on hello, catch-up on vault.head, session end")
struct BooksSyncEngineTests {
    private let vid = "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f"

    private func setup(feed: [FakeFeedProtocol.Reply]) throws -> (BooksSyncEngine, AccountKey, String) {
        let host = "eng-\(UUID().uuidString.prefix(8).lowercased()).test"
        let server = "https://\(host)"
        let vid = self.vid
        HostRoutedURLProtocol.route(host: host) { req in
            let path = req.url?.path ?? ""
            if path == "/api/vaults" {
                return (200, Data(#"{"vaults":[{"id":"\#(vid)","slug":"w","name":"Work","created_by":"\#(UUID().uuidString)","head":5,"can_edit":true}]}"#.utf8))
            }
            if path.hasSuffix("/changes") {
                let after = req.url?.query?.contains("after=5") == true ? 6 : 5
                return (200, Data(#"{"notes":[],"deleted":[],"head":\#(after),"more":false}"#.utf8))
            }
            return (404, Data())
        }
        FakeFeedProtocol.script(host: host, feed)
        let defaults = freshDefaults()
        let tokens = InMemoryTokenStore(["\(server)#alice": "tok"])
        let acc = Account(serverURL: server, username: "alice", userID: "1", displayName: "A", addedAt: Date())
        defaults.set(try JSONEncoder.accounts.encode([acc]), forKey: AccountsStore.defaultsKey)
        let accounts = AccountsStore(fileURL: tempAccountsURL(), defaults: defaults, tokens: tokens, urlSession: HostRoutedURLProtocol.session)
        accounts.load()
        let registry = BooksRegistry(fileURL: tempDir().appendingPathComponent("books.yaml"), defaults: defaults,
                                     bookmarks: InMemoryBookmarkStore())
        var cfg = FeedConnection.Config()
        cfg.watchdogInterval = .milliseconds(50)
        cfg.sleep = { d in try await Task.sleep(for: min(d, .seconds(30))) }
        let engine = BooksSyncEngine(accounts: accounts, registry: registry, defaults: defaults,
                                     feedSession: FakeFeedProtocol.session, feedConfig: cfg)
        return (engine, acc.key, host)
    }

    @Test("H2: session.ended before the answer of our own sign-out wipes nothing; after signing in again it counts", arguments: ["app", "everywhere", "remove"])
    func ownSignOut(_ how: String) async throws {
        let (engine, key, host) = try setup(feed: [])
        var ended = 0
        engine.onSessionEnded = { _ in ended += 1 }
        let accounts = engine.accounts
        // The server ends the session and says so on the feed first.
        HostRoutedURLProtocol.route(host: host) { req in
            if req.url?.path.hasSuffix("/logout") == true {
                let done = DispatchSemaphore(value: 0)
                Task { @MainActor in
                    await engine.handle(.event(.sessionEnded(reason: "logout")), from: key)
                    done.signal()
                }
                done.wait()
            }
            return (204, Data())
        }
        switch how {
        case "app": await accounts.signOut(key)
        case "everywhere": await accounts.signOutEverywhereOnThisMac(key)
        default: await accounts.remove(key)
        }
        #expect(ended == 0)
        await engine.handle(.event(.sessionEnded(reason: "logout")), from: key)
        #expect(ended == 0, "late events too")
        _ = try accounts.adoptLinkedSession(key, response: SessionResponse(token: "n", expiresAt: Date().addingTimeInterval(9999),
                                                                          user: UserDTO(id: "1", username: "alice", displayName: "A")))
        await engine.handle(.event(.sessionEnded(reason: "revoked")), from: key)
        #expect(ended == 1)
    }

    private func waitUntil(_ cond: () -> Bool) async {
        for _ in 0..<200 where !cond() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("hello → book added and up to date; vault.head → catch-up to the new head")
    func helloAndHead() async throws {
        let hello = "event: hello\ndata: {\"protocol\":1,\"vaults\":[{\"vault_id\":\"\(vid)\",\"seq\":5,\"role\":\"Editor\",\"can_edit\":true}]}\n\n"
        let head = "event: vault.head\ndata: {\"vault_id\":\"\(vid)\",\"seq\":6}\n\n"
        let (engine, key, _) = try setup(feed: [FakeFeedProtocol.Reply(chunks: [Data(hello.utf8)], hold: true)])
        await engine.syncAccounts()
        let book = try #require(engine.registry.book(vaultID: vid))
        #expect(book.accountKey == key)
        await waitUntil { engine.feedState[key] == .open && engine.cursor(book.id) == 5 }
        #expect(engine.status(for: book) == .upToDate)
        await engine.handle(.event(FeedEvent.decode(SSEEvent(event: "vault.head", data: String(head.split(separator: "\n")[1].dropFirst(6))))!), from: key)
        #expect(engine.cursor(book.id) == 6)
        #expect(engine.status(for: book) == .upToDate)
        await engine.stopAll()
    }

    @Test("events for a vault bound through another account are ignored (alternate)")
    func ignoresAlternate() async throws {
        let (engine, key, _) = try setup(feed: [])
        await engine.syncAccounts()
        await engine.stopAll()
        let book = try #require(engine.registry.book(vaultID: vid))
        let other = AccountKey(serverURL: "https://other.test", username: "alice")
        await engine.handle(.event(.vaultRevoked(vaultID: vid, reason: "removed")), from: other)
        #expect(!engine.revoked.contains(book.id))
        await engine.handle(.event(.vaultRevoked(vaultID: vid, reason: "removed")), from: key)
        #expect(engine.revoked.contains(book.id))
        #expect(engine.status(for: book) == .error(reason: "você não tem mais acesso a este livro"))
    }

    @Test("session.ended → account needs sign-in, book shows Sign in")
    func sessionEnded() async throws {
        let (engine, key, _) = try setup(feed: [FakeFeedProtocol.Reply(chunks: [try Fixtures.data("feed/stream.session-ended.sse")])])
        await engine.syncAccounts()
        await waitUntil { engine.feedState[key] == .authDead }
        let book = try #require(engine.registry.book(vaultID: vid))
        #expect(!engine.accounts.state(key).isSignedIn)
        if case .needsSignIn = engine.status(for: book) {} else { Issue.record("expected needsSignIn, got \(engine.status(for: book))") }
        await engine.stopAll()
    }

    @Test("AI events route to the host: ai.confirm, ai.changeset, vault.updated ai_policy, hello")
    func aiEvents() async throws {
        let (engine, key, _) = try setup(feed: [])
        await engine.syncAccounts()
        await engine.stopAll()
        let book = try #require(engine.registry.book(vaultID: vid))
        var confirms: [String] = [], changesets: [String] = [], policies: [String] = [], hellos: [AccountKey] = []
        engine.onAIConfirm = { k, e in if k == key { confirms.append(e.confirmationID) } }
        engine.onAIChangeset = { _, e in changesets.append(e.changesetID) }
        engine.onAIPolicyChanged = { policies.append($0.id) }
        engine.onFeedHello = { hellos.append($0) }
        await engine.handle(.event(.aiConfirm(AIConfirmEvent(confirmationID: "lcf_1", vaultID: vid, tokenName: "t", ops: [], notes: [], reasons: ["destructive"], expiresAt: nil))), from: key)
        await engine.handle(.event(.aiChangeset(AIChangesetEvent(vaultID: vid, changesetID: "cs_1", origin: "ai:mcp", userID: "1", tokenName: "t", ops: [], notes: []))), from: key)
        await engine.handle(.event(.vaultUpdated(vaultID: vid, fields: ["name"])), from: key)
        await engine.handle(.event(.vaultUpdated(vaultID: vid, fields: ["ai_policy"])), from: key)
        await engine.handle(.event(.hello(FeedHello(protocolVersion: 1, serverTime: nil, userID: "1", vaults: [FeedVaultHead(vaultID: vid, seq: 5, role: "Admin", canEdit: true)]))), from: key)
        #expect(confirms == ["lcf_1"])
        #expect(changesets == ["cs_1"])
        #expect(policies == [book.id])
        #expect(hellos == [key])
    }

    // MARK: Notes a folder rule left out (B3)

    /// A book of several pages, with what single notes answer; nil: no
    /// list either.
    private func serve(_ host: String, listed: String? = nil, _ answers: @escaping @Sendable (String) -> Int, list: Bool = true) {
        let vid = self.vid
        @Sendable func row(_ id: String) -> String { #"{"id":"\#(id)","vault_id":"\#(vid)","path":"\#(id).md","title":"t"}"# }
        HostRoutedURLProtocol.route(host: host) { req in
            let url = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
            func q(_ n: String) -> Int { Int(url.queryItems?.first { $0.name == n }?.value ?? "") ?? 0 }
            if url.path.hasSuffix("/changes") { return (200, Data(#"{"notes":[],"deleted":[],"head":9,"more":false}"#.utf8)) }
            if url.path.hasSuffix("/notes") {
                guard list else { return (500, Data()) }
                var rows = (q("offset")..<max(q("offset"), min(250, q("offset") + q("limit")))).map { row("n\($0)") }
                if let listed, q("offset") > 0 { rows.append(row(listed)) }
                return (200, Data(#"{"notes":[\#(rows.joined(separator: ","))],"limit":\#(q("limit")),"offset":\#(q("offset"))}"#.utf8))
            }
            if let r = url.path.range(of: "/notes/") {
                let id = String(url.path[r.upperBound...]), status = answers(id)
                return (status, Data((status == 200 ? row(id) : #"{"error":"\#(status == 404 ? "not_found" : "x")"}"#).utf8))
            }
            return (200, Data(#"{"id":"\#(vid)","slug":"w","name":"W","created_by":"\#(UUID().uuidString)","head":9}"#.utf8))
        }
    }

    @Test("a folder rule: what the list leaves out waits on disk before the cursor moves; each answer settles its own note")
    func ruleWaits() async throws {
        let (engine, key, host) = try setup(feed: [])
        await engine.syncAccounts()
        await engine.stopAll()
        let book = try #require(engine.registry.book(vaultID: vid))
        engine.retryDelay = { _ in 3600 }
        engine.knownNotes = { _ in ["n1", "volta", "some", "mudo"] }
        var outcomes: [CatchUpOutcome] = [], onDisk: [Bool] = [], rules: [String] = []
        engine.onFoldersChanged = { rules.append($0) }
        engine.onNotesChanged = { id, o in
            if let o { outcomes.append(o) }
            onDisk.append(!engine.waitingNotes(id).isEmpty)
        }
        serve(host) { ["volta": 200, "some": 404][$0] ?? 500 }
        await engine.resyncAfterFolderChange(book.id)
        #expect(rules == [book.id] && outcomes.count == 2)
        let first = try #require(outcomes.first), second = try #require(outcomes.last)
        #expect(first.foldersChanged && first.waiting == ["volta", "some", "mudo"] && first.gone.isEmpty && onDisk.first == true)
        #expect(second.back == ["volta"] && second.upserts.map(\.id) == ["volta"])
        #expect(second.gone == ["some"] && second.accessChanges.map(\.id) == ["some"] && second.closing == ["mudo"])
        #expect(engine.owed[book.id] == .init(list: false, notes: ["mudo": true]))
        // `hello` asks again; a note already closed is not closed twice.
        await engine.settle(book.id)
        #expect(outcomes.count == 2)
        serve(host) { _ in 200 }
        await engine.settle(book.id)
        #expect(outcomes.count == 3 && outcomes.last?.back == ["mudo"] && engine.owed[book.id] == nil)
        _ = key
    }

    @Test("the list itself fails: owed, also for the next launch, until it is read; the cursor stays")
    func ruleOwed() async throws {
        let (engine, _, host) = try setup(feed: [])
        await engine.syncAccounts()
        await engine.stopAll()
        let book = try #require(engine.registry.book(vaultID: vid))
        engine.retryDelay = { _ in 3600 }
        engine.knownNotes = { _ in ["some"] }
        var outcomes: [CatchUpOutcome] = []
        engine.onNotesChanged = { _, o in if let o { outcomes.append(o) } }
        let cursor = engine.cursor(book.id)
        serve(host, { _ in 404 }, list: false)
        await engine.resyncAfterFolderChange(book.id)
        #expect(outcomes.isEmpty && engine.owed[book.id]?.list == true && engine.cursor(book.id) == cursor)
        serve(host) { _ in 404 }
        await engine.settle(book.id)
        #expect(engine.owed[book.id] == nil && outcomes.last?.gone == ["some"] && engine.cursor(book.id) == 9)
        // The book leaves: nothing of what it owed stays.
        serve(host) { _ in 500 }
        await engine.resyncAfterFolderChange(book.id)
        #expect(engine.waitingNotes(book.id) == ["some"])
        engine.forgetBook(book.id)
        #expect(engine.owed.isEmpty)
    }

    private func counted() async throws -> (BooksSyncEngine, AccountKey, String, Book) {
        let (engine, key, host) = try setup(feed: [])
        await engine.syncAccounts()
        await engine.stopAll()
        engine.retryDelay = { _ in 3600 }
        return (engine, key, host, try #require(engine.registry.book(vaultID: vid)))
    }

    @Test("M1: texts on disk that nobody remembers to ask about are asked about, for their own account only")
    func withheldOnDisk() async throws {
        let (engine, key, host, book) = try await counted()
        let vault = try #require(UUID(uuidString: vid))
        var outcomes: [CatchUpOutcome] = []
        engine.onNotesChanged = { _, o in if let o { outcomes.append(o) } }
        engine.hideWaiting(withheld: [ReplicaKey(account: AccountKey(serverURL: key.serverURL, username: "bia"), vaultID: vault, noteID: "dela")])
        #expect(engine.owed.isEmpty && outcomes.isEmpty)
        engine.hideWaiting(withheld: [ReplicaKey(account: key, vaultID: vault, noteID: "minha")])
        #expect(engine.waitingNotes(book.id) == ["minha"] && outcomes.last?.waiting == ["minha"])
        serve(host) { _ in 200 }
        await engine.settle(book.id)
        #expect(outcomes.last?.back == ["minha"] && engine.owed.isEmpty)
        // Its file did not move: asked about again, and in sight meanwhile.
        engine.notDone(book.id, open: [], withheld: ["minha"])
        #expect(engine.owed[book.id]?.notes == ["minha": false] && engine.waitingNotes(book.id).isEmpty)
        await engine.settle(book.id)
        #expect(outcomes.last?.back == ["minha"] && engine.owed.isEmpty)
    }

    @Test("L3: a note that could not be closed is closed on the next round")
    func closedAgain() async throws {
        let (engine, _, host, book) = try await counted()
        engine.knownNotes = { _ in ["mudo"] }
        var closing: [Set<String>] = []
        engine.onNotesChanged = { id, o in
            guard let o, !o.closing.isEmpty else { return }
            closing.append(o.closing)
            if closing.count == 1 { engine.notDone(id, open: o.closing, withheld: []) }
        }
        serve(host) { _ in 500 }
        await engine.resyncAfterFolderChange(book.id)
        await engine.settle(book.id)
        await engine.settle(book.id)
        #expect(closing == [["mudo"], ["mudo"]])
    }

    @Test("M1: a list that leaves the book out does not forget what it owes; nothing is asked until it is back")
    func revokedOwes() async throws {
        let (engine, _, host, book) = try await counted()
        engine.knownNotes = { _ in ["mudo"] }
        serve(host) { _ in 500 }
        await engine.resyncAfterFolderChange(book.id)
        HostRoutedURLProtocol.route(host: host) { _ in (200, Data(#"{"vaults":[]}"#.utf8)) }
        await engine.refreshListings()
        #expect(engine.revoked == [book.id] && engine.owed[book.id]?.notes == ["mudo": true])
        serve(host) { _ in 404 }
        await engine.settle(book.id)
        #expect(engine.owed[book.id]?.notes == ["mudo": true], "a 404 of a book that is out of reach says nothing about the note")
    }

    @Test("M6: the account leaves while the server answers: the answer changes nothing", arguments: ["/notes", "/changes"])
    func leftMeanwhile(route: String) async throws {
        let (engine, key, host, book) = try await counted()
        var outcomes = 0
        engine.onNotesChanged = { _, _ in outcomes += 1 }
        let cursor = engine.cursor(book.id), vid = self.vid
        HostRoutedURLProtocol.route(host: host) { req in
            let path = req.url?.path ?? ""
            guard path.hasSuffix(route) else { return (200, Data(#"{"id":"\#(vid)","slug":"w","name":"W","created_by":"\#(vid)","head":9}"#.utf8)) }
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                engine.accounts.markNeedsSignIn(key, reason: "x")
                done.signal()
            }
            done.wait()
            return (200, Data(#"{"notes":[],"deleted":[],"head":9,"more":false,"limit":200,"offset":0}"#.utf8))
        }
        if route == "/notes" { await engine.resyncAfterFolderChange(book.id) } else { await engine.runCatchUp(book.id) }
        #expect(outcomes == 0 && engine.cursor(book.id) == cursor)
        #expect(engine.catchUp[book.id]?.phase != .running)
    }
}
