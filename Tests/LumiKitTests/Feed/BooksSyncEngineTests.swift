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

    @Test("a server restored from a backup: the cursor goes down, nothing goes for being absent, and nothing is sent unasked")
    func restoredServer() async throws {
        let (engine, key, host, book) = try await counted()
        #expect(engine.cursor(book.id) > 3)
        engine.knownNotes = { _ in ["fica", "so-aqui"] }
        engine.lastSeen = { _ in ["fica": .init(book: 5, own: 5), "so-aqui": .init(book: 5, own: 5)] }
        var outcomes: [CatchUpOutcome] = []
        engine.onNotesChanged = { _, o in if let o { outcomes.append(o) } }
        let vid = self.vid
        @Sendable func row(_ id: String) -> String { #"{"id":"\#(id)","vault_id":"\#(vid)","path":"\#(id).md","title":"t"}"# }
        @Sendable func answer(head: Int, _ ids: [String]) -> @Sendable (URLRequest) -> (Int, Data) {
            { req in
                let path = req.url?.path ?? "", rows = ids.map(row).joined(separator: ",")
                if path.hasSuffix("/changes") {
                    let behind = req.url?.query?.contains("after=3&") == true && head > 3
                    return (200, Data(#"{"notes":[\#(behind ? rows : "")],"deleted":[],"head":\#(head),"more":false}"#.utf8))
                }
                if path.hasSuffix("/notes") { return (200, Data(#"{"notes":[\#(rows)],"limit":200,"offset":0}"#.utf8)) }
                if path.contains("/notes/") { return (404, Data(#"{"error":"not_found"}"#.utf8)) }
                return (200, Data(#"{"id":"\#(vid)","slug":"w","name":"W","created_by":"\#(vid)","head":\#(head)}"#.utf8))
            }
        }
        HostRoutedURLProtocol.route(host: host, answer(head: 3, ["fica"]))
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: 3)), from: key)
        let out = try #require(outcomes.last)
        #expect(outcomes.count == 1 && out.restored && out.newCursor == 3 && engine.cursor(book.id) == 3)
        #expect(out.lacking == ["so-aqui"] && out.unsure == ["so-aqui"])
        #expect(out.gone.isEmpty && out.deleted.isEmpty && out.accessChanges.isEmpty && out.waiting.isEmpty)
        #expect(engine.lackingNotes(book.id) == ["so-aqui"] && engine.owed[book.id]?.hasQuestions == false)
        // Asked for by itself it is a 404, which says nothing new.
        await engine.settle(book.id)
        #expect(outcomes.count == 1)
        // A folder rule later: the note is still the person's.
        await engine.resyncAfterFolderChange(book.id)
        let rule = try #require(outcomes.last)
        #expect(rule.foldersChanged && rule.unsure == ["so-aqui"] && rule.accessChanges.isEmpty && rule.waiting.isEmpty)
        #expect(engine.lackingNotes(book.id) == ["so-aqui"])
        #expect(await engine.standing(book.id, note: "so-aqui") == .lacks)
        // Somebody put it back.
        HostRoutedURLProtocol.route(host: host, answer(head: 4, ["so-aqui"]))
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: 4)), from: key)
        #expect(engine.lackingNotes(book.id).isEmpty && engine.owed.isEmpty && engine.cursor(book.id) == 4)
    }

    @Test("a restore whose reading failed halfway is remembered, also when the head is past the old cursor by the next try")
    func interruptedRestore() async throws {
        let (engine, key, host, book) = try await counted()
        let was = engine.cursor(book.id), vid = self.vid
        engine.knownNotes = { _ in ["so-aqui"] }
        engine.lastSeen = { _ in ["so-aqui": .init(book: was, own: was)] }
        var outcomes: [CatchUpOutcome] = []
        engine.onNotesChanged = { _, o in if let o { outcomes.append(o) } }
        @Sendable func answer(head: Int64, listing: Int) -> @Sendable (URLRequest) -> (Int, Data) {
            { req in
                let path = req.url?.path ?? ""
                if path.hasSuffix("/changes") { return (200, Data(#"{"notes":[],"deleted":[],"head":\#(head),"more":false}"#.utf8)) }
                if path.hasSuffix("/notes") { return (listing, Data(#"{"notes":[],"limit":200,"offset":0}"#.utf8)) }
                if path.contains("/notes/") { return (404, Data(#"{"error":"not_found"}"#.utf8)) }
                return (200, Data(#"{"id":"\#(vid)","slug":"w","name":"W","created_by":"\#(vid)","head":\#(head)}"#.utf8))
            }
        }
        HostRoutedURLProtocol.route(host: host, answer(head: 3, listing: 403))
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: 3)), from: key)
        #expect(outcomes.isEmpty && engine.cursor(book.id) == was && engine.owed[book.id]?.behind == true)
        HostRoutedURLProtocol.route(host: host, answer(head: was + 5, listing: 200))
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: was + 5)), from: key)
        #expect(outcomes.contains { $0.restored } && engine.lackingNotes(book.id) == ["so-aqui"])
        #expect(engine.cursor(book.id) == was + 5 && engine.owed[book.id]?.behind == nil)
    }

    // MARK: Hidden, or only here? (CRDT protocol §12.6)

    /// A server restored at `head`, with none of the notes: what `/changes`
    /// says from 0; nil: an error. `cut`: it threw old entries away.
    private func restore(_ host: String, head: Int64 = 3, _ deleted: String?, cut: Bool = false, note: Int = 404) {
        let vid = self.vid
        HostRoutedURLProtocol.route(host: host) { req in
            let path = req.url?.path ?? "", query = req.url?.query ?? ""
            if path.hasSuffix("/changes") {
                if query.contains("after=0&") || query.contains("after=1&") {
                    guard let deleted else { return (503, Data()) }
                    if cut, query.contains("after=1&") { return (410, Data(#"{"error":"resync_required","head":\#(head)}"#.utf8)) }
                    return (200, Data(#"{"notes":[],"deleted":[\#(deleted)],"head":\#(head),"more":false}"#.utf8))
                }
                return (200, Data(#"{"notes":[],"deleted":[],"head":\#(head),"more":false}"#.utf8))
            }
            if path.hasSuffix("/notes") { return (200, Data(#"{"notes":[],"limit":200,"offset":0}"#.utf8)) }
            if path.contains("/notes/") {
                return (note, Data((note == 200 ? #"{"id":"n","vault_id":"\#(vid)","path":"n.md","title":"t"}"# : #"{"error":"not_found"}"#).utf8))
            }
            return (200, Data(#"{"id":"\#(vid)","slug":"w","name":"W","created_by":"\#(vid)","head":\#(head)}"#.utf8))
        }
    }

    /// The engine after a restore at head 3 of a book with the note `n`.
    private func lost(seen: Int64?, _ deleted: String?, cut: Bool = false) async throws -> (BooksSyncEngine, AccountKey, String, Book, () -> [CatchUpOutcome]) {
        let (engine, key, host, book) = try await counted()
        engine.knownNotes = { _ in ["n"] }
        engine.lastSeen = { _ in seen.map { ["n": .init(book: $0, own: $0)] } ?? [:] }
        final class Box { var all: [CatchUpOutcome] = [] }
        let box = Box()
        engine.onNotesChanged = { _, o in if let o { box.all.append(o) } }
        restore(host, deleted, cut: cut)
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: 3)), from: key)
        return (engine, key, host, book, { box.all })
    }

    @Test("restore, hidden before the backup: out of sight, not erased and never offered",
          arguments: [(Int64?(2), "", false), (nil, "", false), (5, #"{"id":"n","seq":2,"reason":"hidden"}"#, false),
                      (5, #"{"id":"n","seq":2,"reason":"rekeyed","new_id":"z"}"#, false), (5, #"{"id":"n","seq":2,"reason":"new word"}"#, false),
                      (5, "", true)])
    func hiddenBeforeBackup(seen: Int64?, entry: String, cut: Bool) async throws {
        let (engine, _, _, book, outcomes) = try await lost(seen: seen, entry, cut: cut)
        let out = try #require(outcomes().last)
        #expect(out.restored && out.lacking.isEmpty && out.withheld == ["n"] && out.waiting == ["n"] && out.closing == ["n"])
        #expect(out.gone.isEmpty && out.accessChanges.isEmpty, "nothing is erased")
        #expect(engine.lackingNotes(book.id).isEmpty && engine.waitingNotes(book.id) == ["n"])
        #expect(await engine.standing(book.id, note: "n") == .withheld)
        // A 404 later is not a reason to erase it, nor is a folder rule or the next launch.
        #expect(engine.owed[book.id]?.hasQuestions == false)
        await engine.resyncAfterFolderChange(book.id)
        engine.hideWaiting(withheld: [ReplicaKey(account: try #require(book.accountKey), vaultID: try #require(book.vaultUUID), noteID: "n")])
        #expect(outcomes().allSatisfy { $0.gone.isEmpty && $0.accessChanges.isEmpty } && outcomes().last?.waiting == ["n"])
        #expect(engine.owed[book.id]?.withheld == ["n"] && engine.owed[book.id]?.notes.isEmpty == true)
    }

    @Test("restore, hidden after it: the entry counts from the lower head on, and the note goes")
    func hiddenAfterBackup() async throws {
        let (engine, _, _, book, outcomes) = try await lost(seen: 9, #"{"id":"n","seq":4,"reason":"hidden"}"#)
        let out = try #require(outcomes().last)
        #expect(out.accessChanges.map(\.id) == ["n"] && out.lacking.isEmpty && out.withheld.isEmpty)
        #expect(engine.lackingNotes(book.id).isEmpty && engine.waitingNotes(book.id).isEmpty)
    }

    @Test("restore, seen above the head and no entry, or only an old `deleted`: only here, and offered", arguments: ["", #"{"id":"n","seq":2}"#])
    func onlyHere(entry: String) async throws {
        let (engine, _, _, book, outcomes) = try await lost(seen: 5, entry)
        #expect(outcomes().last?.lacking == ["n"] && outcomes().last?.waiting.isEmpty == true)
        #expect(engine.lackingNotes(book.id) == ["n"] && engine.waitingNotes(book.id).isEmpty)
        #expect(await engine.standing(book.id, note: "n") == .lacks)
    }

    @Test("restore, `/changes` fails: out of sight and not decided; the next answer decides, by the head it went back to",
          arguments: [(Int64(5), true), (2, false)])
    func changesFail(seen: Int64, offered: Bool) async throws {
        let (engine, _, host, book, outcomes) = try await lost(seen: seen, nil)
        #expect(outcomes().last?.withheld == ["n"] && outcomes().last?.accessChanges.isEmpty == true && outcomes().last?.gone.isEmpty == true)
        #expect(engine.owed[book.id]?.undecided == ["n": .init(book: seen, own: seen)] && engine.owed[book.id]?.hasQuestions == true)
        await engine.settle(book.id)
        #expect(outcomes().count == 1 && engine.waitingNotes(book.id) == ["n"])
        // The server is past what was seen by now: that proves nothing.
        restore(host, head: 40, "")
        await engine.settle(book.id)
        #expect(engine.lackingNotes(book.id) == (offered ? ["n"] : []) && engine.waitingNotes(book.id) == (offered ? [] : ["n"]))
        #expect(engine.owed[book.id]?.undecided == nil && (outcomes().last?.back == ["n"]) == offered)
    }

    @Test("`/changes` fails first: the note's own last change is what is remembered, not the book's", arguments: [(Int64(2), false), (5, true)])
    func undecidedKeepsOwn(own: Int64, offered: Bool) async throws {
        let (engine, key, host, book) = try await counted()
        engine.knownNotes = { _ in ["n"] }
        engine.lastSeen = { _ in ["n": .init(book: 9, own: own)] }
        restore(host, nil)
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: 3)), from: key)
        #expect(engine.owed[book.id]?.undecided == ["n": .init(book: 9, own: own)])
        engine.lastSeen = nil
        restore(host, "")
        await engine.settle(book.id)
        #expect(engine.lackingNotes(book.id) == (offered ? ["n"] : []))
    }

    @Test("texts withheld on disk that nobody remembers why (the book went to another server and back): a 404 does not erase them")
    func forgottenWithheld() async throws {
        let (engine, key, host, book) = try await counted()
        var outcomes: [CatchUpOutcome] = []
        engine.onNotesChanged = { _, o in if let o { outcomes.append(o) } }
        engine.hideWaiting(withheld: [ReplicaKey(account: key, vaultID: try #require(book.vaultUUID), noteID: "n")])
        #expect(outcomes.last?.waiting == ["n"] && outcomes.last?.withheld == ["n"])
        restore(host, head: 9, #"{"id":"n","seq":2,"reason":"hidden"}"#)
        await engine.settle(book.id)
        #expect(outcomes.allSatisfy { $0.gone.isEmpty && $0.accessChanges.isEmpty && $0.lacking.isEmpty })
        #expect(engine.waitingNotes(book.id) == ["n"] && engine.owed[book.id]?.hasQuestions == false)
    }

    @Test("a folder rule had put it out of sight before the restore: not offered, also when the changes failed first", arguments: [true, false])
    func shutBefore(fails: Bool) async throws {
        let (engine, key, host, book) = try await counted()
        engine.knownNotes = { _ in ["n"] }
        engine.lastSeen = { _ in ["n": .init(book: 5, own: 5)] }
        engine.hideWaiting(withheld: [ReplicaKey(account: key, vaultID: try #require(book.vaultUUID), noteID: "n")])
        restore(host, fails ? nil : "")
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: 3)), from: key)
        restore(host, "")
        await engine.settle(book.id)
        #expect(engine.lackingNotes(book.id).isEmpty && engine.waitingNotes(book.id) == ["n"])
    }

    @Test("Send as new asks again at the last moment: hidden since, it is withheld; no answer, nothing is sent; there again, it is said")
    func askedAtTheLastMoment() async throws {
        let (engine, _, host, book, outcomes) = try await lost(seen: 5, "")
        #expect(engine.lackingNotes(book.id) == ["n"])
        restore(host, nil)
        #expect(await engine.standing(book.id, note: "n") == .noAnswer && engine.lackingNotes(book.id) == ["n"])
        restore(host, #"{"id":"n","seq":4,"reason":"hidden"}"#)
        #expect(await engine.standing(book.id, note: "n") == .withheld)
        #expect(engine.lackingNotes(book.id).isEmpty && engine.waitingNotes(book.id) == ["n"] && outcomes().last?.closing == ["n"])
        restore(host, "")
        #expect(await engine.standing(book.id, note: "n") == .withheld, "not offered again")
        restore(host, "", note: 200)
        #expect(await engine.standing(book.id, note: "n") == .isThere)
    }

    @Test("an old head on the feed alone changes nothing: `/changes` tells")
    func oldHello() async throws {
        let (engine, key, host, book) = try await counted()
        serve(host) { _ in 200 }
        await engine.runCatchUp(book.id)
        var restored = 0
        engine.onNotesChanged = { _, o in if o?.restored == true { restored += 1 } }
        await engine.handle(.event(.vaultHead(vaultID: vid, seq: 2)), from: key)
        #expect(engine.cursor(book.id) == 9 && restored == 0 && engine.catchUp[book.id]?.head == 9)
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
