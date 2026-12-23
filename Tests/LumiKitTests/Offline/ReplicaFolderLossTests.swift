import Testing
import Foundation
@testable import LumiKit

// SPEC-ENTERPRISE §8.8 and threat T24: a note this user can no longer see
// leaves no offline trace (no replica, no "conflito offline" copy, nothing
// offered for export); only a real deletion turns unsent edits into a copy.

private let lossVault = UUID(uuidString: "7A2504E0-4F89-11D3-9A0C-0305E82C3301")!

@Suite("ReplicaFolderLoss: tombstone reasons")
struct ReplicaFolderLossReasonTests {
    @Test("tombstone reason: absent and `deleted` copy; `hidden`, unknown and rekeyed-without-id never copy")
    func reasons() throws {
        let page = try JSONDecoder().decode(VaultChangesResponse.self, from: Data(#"""
        {"notes":[],"deleted":[{"id":"a","seq":1},{"id":"b","seq":2,"reason":"deleted"},
         {"id":"c","seq":3,"reason":"hidden"},{"id":"d","seq":4,"reason":"rekeyed","new_id":"n-7f3"},
         {"id":"e","seq":5,"reason":"something-new"},{"id":"f","seq":6,"reason":"rekeyed"}],"head":6,"more":false}
        """#.utf8))
        let reasons = page.deleted.map(\.goneReason)
        #expect(reasons == [.deleted, .deleted, .hidden, .rekeyed(newID: "n-7f3"), .hidden, .hidden])
        #expect(reasons.map(\.allowsConflictCopy) == [true, true, false, false, false, false])
        #expect(NoteGoneReason.unknown.allowsConflictCopy == false)
    }

    @Test("the newest tombstone for a note wins")
    func latestWins() {
        let deleted = [VaultChangesResponse.Deleted(id: "x", seq: 3, reason: "deleted"),
                       VaultChangesResponse.Deleted(id: "x", seq: 9, reason: "hidden"),
                       VaultChangesResponse.Deleted(id: "y", seq: 12)]
        #expect(NoteGoneReason.latest(for: "x", in: deleted) == .hidden)
        #expect(NoteGoneReason.latest(for: "y", in: deleted) == .deleted)
        #expect(NoteGoneReason.latest(for: "z", in: deleted) == nil)
    }

    @Test("/changes scan: pages until the tombstone, 410 and no tombstone answer unknown")
    func changesScan() async {
        let host = "gone-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host) { req in
            let q = req.url?.query ?? ""
            if req.url?.path.contains("/vaults/\(lossVault.uuidString.lowercased())/changes") != true { return (500, Data()) }
            if q.contains("after=1&") {
                return (200, Data(#"{"notes":[],"deleted":[{"id":"gone","seq":4}],"head":20,"more":true}"#.utf8))
            }
            if q.contains("after=4&") {
                return (200, Data(#"{"notes":[],"deleted":[{"id":"hid","seq":15,"reason":"hidden"}],"head":20,"more":false}"#.utf8))
            }
            return (500, Data())
        }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        #expect(await client.noteGoneReason(vaultID: lossVault, noteID: "hid", newerThan: 1) == .hidden)
        #expect(await client.noteGoneReason(vaultID: lossVault, noteID: "gone", newerThan: 1) == .deleted)
        #expect(await client.noteGoneReason(vaultID: lossVault, noteID: "never-seen", newerThan: 1) == .unknown)

        let host410 = "gone410-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host410) { _ in (410, Data(#"{"error":"resync_required","head":9}"#.utf8)) }
        let c410 = LumiAPIClient(baseURL: URL(string: "https://\(host410)")!, token: "t", session: HostRoutedURLProtocol.session)
        #expect(await c410.noteGoneReason(vaultID: lossVault, noteID: "x") == .unknown)
    }

    @Test("M1: a question with no answer is not an answer: a server error, a rate limit and no network ask again; a clear refusal says nothing",
          arguments: [(500, NoteGoneReason.unanswered), (503, .unanswered), (429, .unanswered), (401, .unanswered), (0, .unanswered), (403, .unknown), (404, .unknown)])
    func noAnswer(status: Int, reason: NoteGoneReason) async {
        let host = "mute-\(UUID().uuidString.prefix(8).lowercased()).test"
        if status > 0 { HostRoutedURLProtocol.route(host: host) { _ in (status, Data(#"{"error":"x"}"#.utf8)) } }
        let c = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        let got = await c.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 3)
        #expect(got == reason && !got.allowsConflictCopy)
    }

    /// A server that answers `/changes` with these pages, by their `after`.
    private func client(_ pages: [Int64: String]) -> LumiAPIClient {
        let host = "seen-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host) { req in
            let q = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "after" }?.value
            guard req.url?.path.hasSuffix("/changes") == true, let page = pages[Int64(q ?? "") ?? -1] else { return (410, Data(#"{"error":"resync_required","head":99}"#.utf8)) }
            return (200, Data(page.utf8))
        }
        return LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
    }

    private func row(_ id: String, _ seq: Int64) -> String {
        #"{"id":"\#(id)","vault_id":"\#(lossVault.uuidString.lowercased())","path":"\#(id).md","title":"t","change_seq":\#(seq)}"#
    }

    @Test("deleted, made again in another folder, then restricted: the old `deleted` explains nothing, so there is no copy")
    func oldDeletedSaysNothing() async {
        let old = #"{"notes":[],"deleted":[{"id":"n","seq":4}],"head":20,"more":false}"#
        let c = client([0: old, 11: #"{"notes":[],"deleted":[],"head":20,"more":false}"#])
        let seen = await c.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 11)
        #expect(seen == .unknown && !seen.allowsConflictCopy)
        // From before the last seen seq was kept: nothing says it is newer.
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n") == .unknown)
        // Older than what the server keeps: read from the start, same rule.
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 7) == .unknown)
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 3) == .deleted)
    }

    @Test("hidden or rekeyed, the id given to another note, and that one deleted: the first entry is the answer, so nothing is copied",
          arguments: [(#""reason":"hidden""#, NoteGoneReason.hidden), (#""reason":"rekeyed","new_id":"z""#, .rekeyed(newID: "z"))], [1, 2, 3])
    func theFirstEntryStandsAgainstALaterDeleted(_ c: (json: String, reason: NoteGoneReason), pages: Int) async {
        let left = #"{"id":"n","seq":8,\#(c.json)}"#, deleted = #"{"id":"n","seq":12,"reason":"deleted"}"#
        func page(_ notes: String, _ gone: String, more: Bool) -> String { #"{"notes":[\#(notes)],"deleted":[\#(gone)],"head":12,"more":\#(more)}"# }
        let api = switch pages {
        case 1: client([5: page("", deleted + "," + left, more: false)])
        case 2: client([5: page(row("n", 10), left, more: true), 10: page("", deleted, more: false)])
        default: client([5: page("", left, more: true), 8: page(row("n", 10), "", more: true), 10: page("", deleted, more: false)])
        }
        #expect(await api.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 5) == c.reason)
        // The entry is older than the last time the note was seen: only the deletion counts.
        #expect(await client([8: page("", left + "," + deleted, more: false)])
            .noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 8) == .deleted)
    }

    @Test("an old `hidden` of a note that is listed again: it is not gone", arguments: [true, false])
    func hiddenThenListed(onePage: Bool) async {
        let gone = #"{"id":"n","seq":4,"reason":"hidden"}"#
        let c = client(onePage ? [2: #"{"notes":[\#(row("n", 9))],"deleted":[\#(gone)],"head":9,"more":false}"#]
            : [2: #"{"notes":[],"deleted":[\#(gone)],"head":9,"more":true}"#, 4: #"{"notes":[\#(row("n", 9))],"deleted":[],"head":9,"more":false}"#])
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 2) == .listed)
    }

    @Test("a new id is followed also with no last seen seq: it loses no text")
    func rekeyedWithoutSeen() async {
        let c = client([0: #"{"notes":[],"deleted":[{"id":"n","seq":4,"reason":"rekeyed","new_id":"z"}],"head":9,"more":false}"#])
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n") == .rekeyed(newID: "z"))
    }

    @Test("a head behind what was seen: the server was restored; after the book followed it, entries count from there")
    func restoredReason() async {
        let c = client([100: #"{"notes":[],"deleted":[],"head":50,"more":false}"#, 0: #"{"notes":[],"deleted":[],"head":50,"more":false}"#,
                        50: #"{"notes":[],"deleted":[{"id":"n","seq":60}],"head":60,"more":false}"#])
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 100, bookAt: 100) == .restored)
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n", bookAt: 100) == .restored)
        #expect(await c.noteGoneReason(vaultID: lossVault, noteID: "n", newerThan: 100, bookAt: 50) == .deleted)
    }

    @Test("deleted and listed on one page, or on two: the note stays; listed and then deleted, it goes")
    func recreatedInOneGap() async throws {
        let kept = [RemoteNote(id: "n", vaultID: lossVault, path: "old.md", title: "t", createdAt: nil, updatedAt: nil)]
        let del = #"{"id":"n","seq":4}"#
        for c in [client([1: #"{"notes":[\#(row("n", 6))],"deleted":[\#(del)],"head":6,"more":false}"#]),
                  client([1: #"{"notes":[],"deleted":[\#(del)],"head":6,"more":true}"#, 4: #"{"notes":[\#(row("n", 6))],"deleted":[],"head":6,"more":false}"#])] {
            let out = try await CatchUp.run(client: c, vaultID: lossVault, cursor: 1)
            #expect(out.deleted.isEmpty && out.accessChanges.isEmpty && out.newCursor == 6 && out.noteSeqs == ["n": 6])
            #expect(CatchUp.apply(out, to: kept).map(\.path) == ["n.md"])
        }
        let c = client([1: #"{"notes":[\#(row("n", 3))],"deleted":[\#(del)],"head":4,"more":false}"#])
        let out = try await CatchUp.run(client: c, vaultID: lossVault, cursor: 1)
        #expect(out.deleted == ["n"] && out.upserts.isEmpty && CatchUp.apply(out, to: kept).isEmpty)
    }

    @Test("catch-up keeps non-deletion tombstones for the access pass")
    func catchUpCarriesAccessChanges() async throws {
        let host = "cuacc-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host) { _ in
            (200, Data(#"{"notes":[],"deleted":[{"id":"a","seq":2},{"id":"b","seq":3,"reason":"hidden"},{"id":"c","seq":4,"reason":"rekeyed","new_id":"z"}],"head":4,"more":false}"#.utf8))
        }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        let out = try await CatchUp.run(client: client, vaultID: lossVault, cursor: 1)
        #expect(out.deleted == ["a", "b", "c"])
        #expect(out.accessChanges.map(\.id) == ["b", "c"])
        #expect(!out.foldersChanged)
    }
}

#if canImport(YSwift)

@MainActor
private func lossSession(_ connector: FakeConnector, _ store: ReplicaStore, _ key: ReplicaKey) -> NoteSyncSession {
    let binding = ReplicaBinding(store: store, key: key, title: "Salários")
    binding.flushDelay = 0
    let s = NoteSyncSession(vaultID: key.vaultID, noteID: key.noteID, connector: connector, user: nil, replica: binding)
    s.backoff = { _ in 0.01 }
    s.probeDelay = 0.01
    return s
}

extension YrsSerial {
    @Suite("ReplicaFolderLoss: sessions and stores")
    @MainActor
    struct ReplicaFolderLossTests {
        let key = ReplicaKey(account: accountA, vaultID: lossVault, noteID: "salarios")

        /// Sync a replica once, then leave a pending offline edit on it.
        private func primePending(_ store: ReplicaStore, _ room: FakeRoom, edit: String = "draft ") async throws {
            let online = FakeConnector(room: room)
            let s = lossSession(online, store, key)
            s.start()
            #expect(await eventually { s.phase == .live })
            s.destroy()
            let offline = FakeConnector(room: room)
            offline.offline = true
            let o = lossSession(offline, store, key)
            o.applyLocal(Replica.ins(0, edit))
            o.destroy()
            #expect(store.load(key)?.meta.dirty == true)
        }

        @Test("4410 on a live socket: doc and replica dropped, no copy, no reconnect")
        func accessLostClose() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "confidencial")
            let connector = FakeConnector(room: room)
            let s = lossSession(connector, store, key)
            var reported: ReplicaConflict?
            s.onReplicaConflict = { reported = $0 }
            var changes: [DocumentChange] = []
            s.changeHandler = { changes.append($0) }
            s.start()
            #expect(await eventually { s.phase == .live })
            connector.offline = true
            s.applyLocal(Replica.ins(0, "unsent "))
            #expect(s.hasPendingLocalChanges)
            try #require(connector.transports.first).drop(code: 4410)
            #expect(await eventually { s.termination == .accessLost })
            #expect(s.text.isEmpty)
            #expect(!s.isEditable)
            #expect(!s.hasPendingLocalChanges)
            #expect(s.phase == .closed)
            #expect(reported == nil)
            #expect(!store.exists(key))
            #expect(store.takeUnsentRemoved() == 1)
            #expect(store.recovered().isEmpty)
            #expect(changes.last == .resync(""))
            connector.offline = false
            try? await Task.sleep(nanoseconds: 80_000_000)
            #expect(connector.transports.count == 1) // never reconnects
            #expect(connector.goneReasonReads == 0)
            s.destroy()
            #expect(!store.exists(key)) // destroy does not write it back
        }

        @Test("4404 with pending edits and a `hidden` tombstone: no copy, replica dropped")
        func hiddenTombstone() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            try await primePending(store, room)
            let connector = FakeConnector(room: room)
            connector.goneReason = .hidden
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            var reported: ReplicaConflict?
            s.onReplicaConflict = { reported = $0 }
            s.start()
            #expect(await eventually { s.termination == .accessLost })
            #expect(connector.goneReasonReads == 1)
            #expect(reported == nil)
            #expect(!store.exists(key))
            #expect(store.recovered().isEmpty)
            #expect(s.text.isEmpty)
            s.destroy()
        }

        @Test("lineage probe 404 with no newer reason: no copy, and the unsent text stays where it is")
        func unknownReasonKeeps() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            try await primePending(store, room)
            let connector = FakeConnector(room: room)
            connector.lineage = .notFound
            connector.goneReason = .unknown
            let s = lossSession(connector, store, key)
            var reported: ReplicaConflict?
            s.onReplicaConflict = { reported = $0 }
            s.start()
            #expect(await eventually { s.termination == .unexplained })
            #expect(reported == nil && store.recovered().isEmpty && connector.transports.isEmpty)
            #expect(!s.isEditable && s.hasPendingLocalChanges && s.text == "draft folha")
            s.destroy()
            let kept = try #require(store.load(key))
            #expect(kept.meta.dirty && LumiCRDT.materializeText(kept.updates) == "draft folha")
        }

        @Test("4404 with pending edits and a `deleted` tombstone (or none, old server): conflict copy")
        func deletedTombstoneCopies() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "lista")
            try await primePending(store, room)
            let connector = FakeConnector(room: room)
            connector.goneReason = .deleted
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            var reported: ReplicaConflict?
            s.onReplicaConflict = { reported = $0 }
            s.start()
            #expect(await eventually { s.termination == .notFound })
            #expect(reported?.reason == .noteDeleted)
            #expect(reported?.text == "draft lista")
            #expect(!store.exists(key))
            s.destroy()
        }

        @Test("a 404 of a note that is listed: asked again, and the unsent text goes to the server")
        func listedJoinsAgain() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            try await primePending(store, room)
            let connector = FakeConnector(room: room)
            connector.goneReason = .listed
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            s.start()
            #expect(await eventually { s.phase == .live && !s.hasPendingLocalChanges })
            #expect(s.termination == nil && s.text == "draft folha" && connector.goneReasonReads == 1)
            s.destroy()
        }

        @Test("the last seen seq is kept with the replica, and asked with")
        func seenIsKept() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            let first = FakeConnector(room: room)
            first.ticketEpoch = "e1"
            let s = lossSession(first, store, key)
            s.bookSeq = { 42 }
            s.start()
            #expect(await eventually { s.phase == .live })
            s.destroy()
            #expect(store.load(key)?.meta.seenSeq == 42)
            store.markSeen(account: accountA, vaultID: lossVault, ["salarios": 57, "outra": 60], epochs: ["salarios": "e1"])
            store.markSeen(account: accountA, vaultID: lossVault, ["salarios": 50], epochs: ["salarios": "e1"])
            for other in [["salarios": "e2"], [:]] { store.markSeen(account: accountA, vaultID: lossVault, ["salarios": 90], epochs: other) }
            #expect(store.load(key)?.meta.seenSeq == 57 && store.load(key)?.meta.dirty == false)
            let connector = FakeConnector(room: room)
            connector.modes = [.closeBeforeOpen(4404)]
            let again = lossSession(connector, store, key)
            again.bookSeq = { 58 }
            again.start()
            #expect(await eventually { again.termination == .notFound })
            #expect(connector.goneAsked.seen == 57 && connector.goneAsked.bookAt == 58)
            #expect(!store.exists(key), "deleted, and nothing unsent")
            again.destroy()
        }

        @Test("a restored server that does not have the note: also a sent text stays, and counts as unsent")
        func restoredKeepsClean() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            let s = lossSession(FakeConnector(room: room), store, key)
            s.start()
            #expect(await eventually { s.phase == .live })
            s.destroy()
            #expect(store.load(key)?.meta.dirty == false)
            let connector = FakeConnector(room: room)
            connector.goneReason = .restored
            connector.modes = [.closeBeforeOpen(4404)]
            let again = lossSession(connector, store, key)
            again.bookSeq = { 90 }
            again.start()
            #expect(await eventually { again.termination == .unexplained })
            #expect(again.replicaConflict == nil && again.text == "folha")
            again.destroy()
            #expect(store.load(key)?.meta.dirty == true && store.recovered().isEmpty)
        }

        /// A replica of a note that was synced, with nothing unsent.
        private func primeClean(_ store: ReplicaStore, _ room: FakeRoom) async throws {
            let s = lossSession(FakeConnector(room: room), store, key)
            s.start()
            #expect(await eventually { s.phase == .live })
            s.destroy()
            #expect(store.load(key)?.meta.dirty == false)
        }

        @Test("M1: gone, and the server does not say why: a sent text stays here too, out of sight")
        func cleanUnknownStays() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            try await primeClean(store, room)
            let connector = FakeConnector(room: room)
            connector.goneReason = .unknown
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            s.start()
            #expect(await eventually { s.termination == .unexplained })
            #expect(s.replicaConflict == nil && connector.goneReasonReads == 1)
            s.destroy()
            #expect(LumiCRDT.materializeText(try #require(store.load(key)).updates) == "folha" && store.recovered().isEmpty)
        }

        @Test("M1: gone, and `/changes` does not answer: nothing is erased, and the note is asked for again", arguments: [false, true])
        func unansweredAsksAgain(isDirty: Bool) async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            if isDirty { try await primePending(store, room) } else { try await primeClean(store, room) }
            let connector = FakeConnector(room: room)
            connector.goneReason = .unanswered
            connector.modes = [.closeBeforeOpen(4404), .closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key), log = DelayLog()
            s.backoff = { _ in 30 }
            s.slowBackoff = { log.note($0, 0.01) }
            s.start()
            #expect(await eventually { s.phase == .live && !s.hasPendingLocalChanges })
            #expect(log.items == [2, 3] && connector.goneReasonReads == 2 && s.termination == nil && s.replicaConflict == nil)
            #expect(s.text == (isDirty ? "draft folha" : "folha"))
            s.destroy()
            #expect(store.exists(key))
        }

        @Test("M1: `hidden` and `deleted` still erase a sent text, and make no copy of it", arguments: [NoteGoneReason.hidden, .deleted])
        func cleanGone(reason: NoteGoneReason) async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "folha")
            try await primeClean(store, room)
            let connector = FakeConnector(room: room)
            connector.goneReason = reason
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            s.start()
            #expect(await eventually { s.termination == (reason == .hidden ? .accessLost : .notFound) })
            #expect(s.replicaConflict == nil && !store.exists(key) && store.recovered().isEmpty)
            s.destroy()
        }

        @Test("M1: a sent text goes along to the new id, and does not count as unsent there")
        func cleanRekeyed() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "plano")
            try await primeClean(store, room)
            let connector = FakeConnector(room: room)
            connector.goneReason = .rekeyed(newID: "n-91ab")
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            s.start()
            #expect(await eventually { s.termination == .notFound })
            #expect(s.movedToNoteID == "n-91ab" && !store.exists(key))
            let moved = try #require(store.load(ReplicaKey(account: accountA, vaultID: lossVault, noteID: "n-91ab")))
            #expect(!moved.meta.dirty && LumiCRDT.materializeText(moved.updates) == "plano")
            s.destroy()
        }

        @Test("4404 without pending edits never reads /changes")
        func cleanGoneSkipsScan() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let connector = FakeConnector(room: FakeRoom(text: "x"))
            connector.goneReason = .hidden
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            s.start()
            #expect(await eventually { s.termination == .notFound })
            #expect(connector.goneReasonReads == 0)
            s.destroy()
        }

        @Test("4404 with a `rekeyed` tombstone: the replica moves to the new id with its pending edits")
        func rekeyedMoves() async throws {
            let store = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: store.root) }
            let room = FakeRoom(text: "plano")
            try await primePending(store, room)
            let connector = FakeConnector(room: room)
            connector.goneReason = .rekeyed(newID: "n-91ab")
            connector.modes = [.closeBeforeOpen(4404)]
            let s = lossSession(connector, store, key)
            var reported: ReplicaConflict?
            s.onReplicaConflict = { reported = $0 }
            s.start()
            #expect(await eventually { s.termination == .notFound })
            #expect(s.movedToNoteID == "n-91ab")
            #expect(reported == nil)
            #expect(!store.exists(key))
            let moved = try #require(store.load(ReplicaKey(account: accountA, vaultID: lossVault, noteID: "n-91ab")))
            #expect(moved.meta.dirty)
            #expect(LumiCRDT.materializeText(moved.updates) == "draft plano")
            s.destroy()
        }

        private func makeStore(_ connector: FakeConnector, _ replicas: ReplicaStore) -> RemoteVaultsStore {
            let store = RemoteVaultsStore(client: LumiAPIClient())
            store.makeConnector = { _ in connector }
            store.replicaStore = replicas
            store.setClient(store.apiClient, account: accountA)
            return store
        }

        private func note(_ id: String) -> RemoteNote {
            RemoteNote(id: id, vaultID: lossVault, path: "\(id).md", title: id, createdAt: nil, updatedAt: nil)
        }

        @Test("folder change: replicas absent from the new list go (pending too), nothing for export; open session loses access")
        func folderChangeDropsAbsent() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "segredo")
            try await primePending(replicas, room)
            let keep = ReplicaKey(account: accountA, vaultID: lossVault, noteID: "visivel")
            try replicas.save(ReplicaMeta(key: keep, dirty: true), state: room.doc.encodeStateAsUpdate())
            let otherAccount = ReplicaKey(account: accountB, vaultID: lossVault, noteID: "salarios")
            try replicas.save(ReplicaMeta(key: otherAccount), state: room.doc.encodeStateAsUpdate())

            let connector = FakeConnector(room: FakeRoom(text: "aberta"))
            let store = makeStore(connector, replicas)
            store.openLiveSession(vaultID: lossVault, noteID: "aberta", user: nil)
            let open = try #require(store.openSession)
            #expect(await eventually { open.phase == .live })

            let outcome = CatchUpOutcome(fullList: [note("visivel")], newCursor: 30, foldersChanged: true)
            let lost = store.applyAccessChanges(outcome, account: accountA, vaultID: lossVault)
            #expect(lost == ["salarios", "aberta"])
            #expect(open.termination == .accessLost)
            #expect(!replicas.exists(key))
            #expect(!replicas.exists(ReplicaKey(account: accountA, vaultID: lossVault, noteID: "aberta")))
            #expect(replicas.exists(keep))
            #expect(replicas.exists(otherAccount)) // another account's view is its own
            #expect(replicas.recovered().isEmpty)
            #expect(store.recoveredNotes.isEmpty)
            store.closeOpenNote()
            #expect(!replicas.exists(ReplicaKey(account: accountA, vaultID: lossVault, noteID: "aberta")))
        }

        @Test("folder change: a note the list leaves out without a clear answer keeps its unsent edits")
        func folderChangeKeepsUnsure() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            try await primePending(replicas, FakeRoom(text: "segredo"))
            let store = makeStore(FakeConnector(room: FakeRoom(text: "x")), replicas)
            #expect(store.knownNotes(account: accountA, vaultID: lossVault) == ["salarios"])
            var outcome = CatchUpOutcome(fullList: [note("visivel")], newCursor: 30, foldersChanged: true)
            outcome.unsure = ["salarios"]
            #expect(store.applyAccessChanges(outcome, account: accountA, vaultID: lossVault).isEmpty)
            #expect(replicas.load(key)?.meta.dirty == true)
        }

        @Test("a restored server: what it lacks stays, sent or not, and turns into a copy only when asked for")
        func restoredOutcome() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "segredo")
            try await primePending(replicas, room)
            let sent = ReplicaKey(account: accountA, vaultID: lossVault, noteID: "limpa")
            try replicas.save(ReplicaMeta(key: sent, title: "Limpa", path: "Notas/limpa.md"), state: room.doc.encodeStateAsUpdate())
            let store = makeStore(FakeConnector(room: FakeRoom(text: "x")), replicas)
            var out = CatchUpOutcome(fullList: [note("fica")], newCursor: 3)
            (out.restored, out.lacking, out.unsure) = (true, ["salarios", "limpa"], ["salarios", "limpa"])
            #expect(store.applyAccessChanges(out, account: accountA, vaultID: lossVault).isEmpty)
            #expect(Set(replicas.pending().map(\.key)) == [key, sent] && replicas.recovered().isEmpty)
            #expect(CatchUp.apply(out, to: [note("limpa"), note("fica")]).map(\.id) == ["fica", "limpa"])

            let copy = try #require(replicas.turnIntoCopy(sent, materialize: ReplicaText.materialize))
            #expect(copy.uploadable && copy.conflictTitle == "Limpa" && copy.path == "Notas/limpa.md")
            #expect(replicas.recovered().map(\.id) == [copy.id] && !replicas.exists(sent) && replicas.exists(key))
            // An open note would write its replica back: nothing is moved.
            let open = lossSession(FakeConnector(room: room), replicas, key)
            #expect(replicas.turnIntoCopy(key, materialize: ReplicaText.materialize) == nil && replicas.exists(key))
            open.destroy()
        }

        @Test("a restored server, a note that may be hidden: a sent text too is kept whole, out of every list, and comes back when it is listed", arguments: [true, false])
        func restoredWithheld(open: Bool) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "folha")
            var meta = ReplicaMeta(key: key, title: "Limpa", path: "salarios.md")
            (meta.seenSeq, meta.changeSeq) = (11, 9)
            try replicas.save(meta, state: room.doc.encodeStateAsUpdate())
            let store = makeStore(FakeConnector(room: room), replicas)
            #expect(store.lastSeen(account: accountA, vaultID: lossVault) == ["salarios": .init(book: 11, own: 9)])
            if open {
                store.openLiveSession(vaultID: lossVault, noteID: "salarios", user: nil, mode: .edit)
                #expect(await eventually { store.openSession?.phase == .live })
            }
            var out = CatchUpOutcome(fullList: [note("fica")], newCursor: 3)
            (out.restored, out.withheld, out.unsure, out.waiting, out.closing) = (true, ["salarios"], ["salarios"], ["salarios"], ["salarios"])
            #expect(store.applyAccessChanges(out, account: accountA, vaultID: lossVault).isEmpty)
            #expect(!replicas.exists(key) && replicas.pending().isEmpty && replicas.recovered().isEmpty)
            #expect(replicas.withheldCount(account: accountA) == 1 && store.stillOpen.isEmpty)
            #expect(CatchUp.apply(out, to: [note("salarios"), note("fica")]).map(\.id) == ["fica"])
            // Listed again, with the numbers of the server as it is now.
            var back = CatchUpOutcome(fullList: [note("salarios")], newCursor: 4)
            back.restored = true
            store.closeOpenNote()
            store.applyAccessChanges(back, account: accountA, vaultID: lossVault)
            let stored = try #require(replicas.load(key))
            #expect(ReplicaText.materialize(stored.updates) == "folha")
        }

        @Test("a note used here while its book is read on past it: after a restore its own last change counts, not the book's; not known, it is withheld",
              arguments: [(own: Int64?(5), isOffered: false), (own: 10, isOffered: true), (own: nil, isOffered: false)], [true, false])
        func ownChangeOnly(_ c: (own: Int64?, isOffered: Bool), stillOpen: Bool) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let host = "own-\(UUID().uuidString.prefix(8).lowercased()).test"
            let api = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
            let connector = FakeConnector(room: FakeRoom(text: "folha"))
            connector.ticketEpoch = "e1"
            let store = makeStore(connector, replicas)
            store.bookSeq = { _ in 12 }
            store.openLiveSession(vaultID: lossVault, noteID: "salarios", user: nil, mode: .edit)
            #expect(await eventually { store.openSession?.phase == .live })
            // The note is listed with its own number, and the book goes on to 12.
            let vault = lossVault.uuidString.lowercased(), seq = c.own.map { #","change_seq":\#($0)"# } ?? ""
            HostRoutedURLProtocol.route(host: host) { _ in
                (200, Data(#"{"notes":[{"id":"salarios","vault_id":"\#(vault)","path":"salarios.md","title":"t","crdt_epoch":"e1"\#(seq)}],"deleted":[],"head":12,"more":false}"#.utf8))
            }
            let page = try await CatchUp.run(client: api, vaultID: lossVault, cursor: 4)
            store.applyAccessChanges(page, account: accountA, vaultID: lossVault)
            // Typed, and the server has it: the session writes down how far
            // the book was read.
            store.openSession?.applyLocal(Replica.ins(0, "x"))
            #expect(await eventually { store.openSession?.hasPendingLocalChanges == false })
            if !stillOpen {
                store.closeOpenNote()
                #expect(await eventually { !replicas.isHeld(self.key) })
            }
            #expect(store.lastSeen(account: accountA, vaultID: lossVault) == ["salarios": .init(book: 12, own: c.own)])

            // Back to a backup at 8, without the note and with no entry about
            // it: a change of access by group writes none.
            HostRoutedURLProtocol.route(host: host) { req in
                let path = req.url?.path ?? ""
                if path.contains("/notes/") { return (404, Data(#"{"error":"not_found"}"#.utf8)) }
                if path.hasSuffix("/notes") { return (200, Data(#"{"notes":[],"limit":200,"offset":0}"#.utf8)) }
                return (200, Data(#"{"notes":[],"deleted":[],"head":8,"more":false}"#.utf8))
            }
            let back = try await CatchUp.run(client: api, vaultID: lossVault, cursor: 12, seen: { store.lastSeen(account: accountA, vaultID: lossVault) },
                                             known: { store.knownNotes(account: accountA, vaultID: lossVault) })
            #expect(back.restored && back.lacking == (c.isOffered ? ["salarios"] : []) && back.withheld == (c.isOffered ? [] : ["salarios"]))
            store.closeOpenNote()
        }

        @Test("withheld after a restore: a sent text is kept whole also when it could not be marked as unsent")
        func keptWhole() throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            for id in ["fica", "vai"] {
                try replicas.save(ReplicaMeta(key: ReplicaKey(account: accountA, vaultID: lossVault, noteID: id)), state: FakeRoom(text: id).doc.encodeStateAsUpdate())
            }
            replicas.withhold(account: accountA, vaultID: lossVault, noteIDs: ["fica", "vai"], whole: ["fica"])
            #expect(replicas.summaries().isEmpty && replicas.withheldKeys().map(\.noteID) == ["fica"])
            let key = ReplicaKey(account: accountA, vaultID: lossVault, noteID: "fica")
            #expect(replicas.giveBack(key) && replicas.load(key).flatMap { ReplicaText.materialize($0.updates) } == "fica")
        }

        @Test("a restored server lists the note: what was seen above its head counts from the head on")
        func seenStartsOver() throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            var meta = ReplicaMeta(key: key)
            (meta.seenSeq, meta.changeSeq) = (12, 11)
            try replicas.save(meta, state: FakeRoom(text: "folha").doc.encodeStateAsUpdate())
            let store = makeStore(FakeConnector(room: FakeRoom(text: "x")), replicas)
            var out = CatchUpOutcome(fullList: [note("salarios")], newCursor: 3)
            out.restored = true
            store.applyAccessChanges(out, account: accountA, vaultID: lossVault)
            #expect(replicas.load(key)?.meta.seenSeq == 3 && replicas.load(key)?.meta.changeSeq == 3 && replicas.load(key)?.meta.dirty == false)
        }

        @Test("N5: a list after a 410 leaves a sent note out: its text goes only when `/changes` says that it was deleted or hidden",
              arguments: [("deleted", false), ("hidden", false), ("old", true), ("silent", true), ("down", true)])
        func goneAfterResync(what: String, stays: Bool) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            var meta = ReplicaMeta(key: key, title: "Limpa")
            meta.seenSeq = 10
            try replicas.save(meta, state: FakeRoom(text: "folha").doc.encodeStateAsUpdate())
            let host = "why-\(UUID().uuidString.prefix(8).lowercased()).test"
            HostRoutedURLProtocol.route(host: host) { req in
                guard req.url?.path.hasSuffix("/changes") == true else { return (404, Data()) }
                if what == "down" { return (503, Data()) }
                if req.url?.query?.contains("after=0&") != true { return (410, Data(#"{"error":"resync_required","head":30}"#.utf8)) }
                let row = what == "silent" ? "" : #"{"id":"salarios","seq":\#(what == "old" ? 5 : 20),"reason":"\#(what == "hidden" ? "hidden" : "deleted")"}"#
                return (200, Data(#"{"notes":[],"deleted":[\#(row)],"head":30,"more":false}"#.utf8))
            }
            let store = RemoteVaultsStore(client: LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session))
            store.replicaStore = replicas
            store.setClient(store.apiClient, account: accountA)
            var out = CatchUpOutcome(fullList: [note("fica")], newCursor: 30)
            out.gone = ["salarios"]
            #expect(store.applyAccessChanges(out, account: accountA, vaultID: lossVault).isEmpty)
            #expect(replicas.exists(key), "not before the answer")
            await store.goneTask?.value
            #expect(replicas.exists(key) == stays && replicas.recovered().isEmpty)
        }

        // MARK: The id is given to another note

        /// The entry at 8 and a listing of the same id at 10, on one page or two.
        private func reusedID(_ reason: String, epoch: String?, pages: Int) async throws -> CatchUpOutcome {
            let host = "reused-\(UUID().uuidString.prefix(8).lowercased()).test", vault = lossVault.uuidString.lowercased()
            let its = epoch.map { #","crdt_epoch":"\#($0)""# } ?? ""
            let row = #"{"id":"salarios","vault_id":"\#(vault)","path":"Aberta/salarios.md","title":"Outra","change_seq":10\#(its)}"#
            let entry = #"{"id":"salarios","seq":8,"reason":"\#(reason)"\#(reason == "rekeyed" ? #","new_id":"novo""# : "")}"#
            HostRoutedURLProtocol.route(host: host) { req in
                let isFirst = req.url?.query?.contains("after=5&") == true || req.url?.query?.hasSuffix("after=5") == true
                let rows = pages == 1 || !isFirst ? row : "", entries = isFirst ? entry : ""
                return (200, Data(#"{"notes":[\#(rows)],"deleted":[\#(entries)],"head":10,"more":\#(pages == 2 && isFirst)}"#.utf8))
            }
            let api = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
            return try await CatchUp.run(client: api, vaultID: lossVault, cursor: 5)
        }

        /// The replica of the old note, history `e1`, with an unsent edit.
        private func oldNote(_ replicas: ReplicaStore, epoch: String? = "e1") throws {
            var meta = ReplicaMeta(key: key, path: "Era/salarios.md", crdtEpoch: epoch, dirty: true)
            (meta.seenSeq, meta.changeSeq) = (5, 5)
            try replicas.save(meta, state: FakeRoom(text: "segredo").doc.encodeStateAsUpdate())
        }

        @Test("a `hidden` entry still drops the replica when the id is listed again, unsent text included, with no copy; an unknown history is not the same one",
              arguments: [("e1", "e2"), (nil, "e2"), ("e1", nil), (nil, nil)] as [(String?, String?)], [1, 2])
        func aHiddenEntryStillDropsTheReplicaWhenTheIdIsListedAgain(_ epochs: (String?, String?), pages: Int) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            try oldNote(replicas, epoch: epochs.0)
            let store = makeStore(FakeConnector(room: FakeRoom(text: "x")), replicas)
            let out = try await reusedID("hidden", epoch: epochs.1, pages: pages)
            #expect(store.applyAccessChanges(out, account: accountA, vaultID: lossVault) == ["salarios"])
            #expect(!replicas.exists(key) && replicas.recovered().isEmpty && replicas.takeUnsentRemoved() == 1)
        }

        @Test("...also withheld, or in an open note, which then joins the new one", arguments: [true, false])
        func reusedIDElsewhere(open: Bool) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            try oldNote(replicas)
            let connector = FakeConnector(room: FakeRoom(text: "a outra"))
            connector.ticketEpoch = "e2"
            connector.offline = true
            let store = makeStore(connector, replicas)
            if open {
                store.openLiveSession(vaultID: lossVault, noteID: "salarios", user: nil)
                #expect(store.openSession?.text == "segredo")
            } else {
                replicas.withhold(account: accountA, vaultID: lossVault, noteIDs: ["salarios"])
                #expect(replicas.withheldKeys() == [key])
            }
            let out = try await reusedID("hidden", epoch: "e2", pages: 1)
            connector.offline = false
            store.applyAccessChanges(out, account: accountA, vaultID: lossVault)
            #expect(replicas.withheldKeys().isEmpty && replicas.recovered().isEmpty && replicas.pending().isEmpty)
            if open { #expect(await eventually { store.openSession?.phase == .live && store.openSession?.text == "a outra" }) }
            store.closeOpenNote()
            #expect(replicas.recovered().isEmpty)
        }

        @Test("the new note with the id stays listed, in place of the old one", arguments: [1, 2])
        func theNewNoteWithTheIdStaysListed(pages: Int) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            try oldNote(replicas)
            replicas.saveListing(BookListingCache(notes: ["salarios", "fica"].map(note), capabilities: nil), account: accountA, vaultID: lossVault)
            let store = makeStore(FakeConnector(room: FakeRoom(text: "x")), replicas)
            let out = try await reusedID("hidden", epoch: "e2", pages: pages)
            #expect(out.accessChanges.isEmpty && out.deleted.isEmpty && out.replaced.map(\.entry.seq) == [8] && out.replaced.map(\.epochs) == [["e2"]])
            #expect(CatchUp.apply(out, to: ["salarios", "fica"].map(note)).map(\.path) == ["Aberta/salarios.md", "fica.md"])
            store.applyAccessChanges(out, account: accountA, vaultID: lossVault)
            #expect(replicas.loadListing(account: accountA, vaultID: lossVault)?.notes.map(\.path) == ["Aberta/salarios.md", "fica.md"])
        }

        @Test("a note given back keeps its replica: the same history is listed after the entry", arguments: ["hidden", "rekeyed"], [1, 2])
        func aNoteGivenBackKeepsItsReplica(reason: String, pages: Int) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            try oldNote(replicas)
            let store = makeStore(FakeConnector(room: FakeRoom(text: "x")), replicas)
            let out = try await reusedID(reason, epoch: "e1", pages: pages)
            #expect(store.applyAccessChanges(out, account: accountA, vaultID: lossVault).isEmpty)
            let kept = try #require(replicas.load(key))
            #expect(kept.meta.dirty && kept.meta.seenSeq == 10 && kept.meta.changeSeq == 10 && ReplicaText.materialize(kept.updates) == "segredo")
        }

        @Test("a `rekeyed` entry moves the replica when its old id is listed as another note, closed or open", arguments: [true, false])
        func aRekeyedEntryStillMovesTheReplica(open: Bool) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            try oldNote(replicas)
            let connector = FakeConnector(room: FakeRoom(text: "a outra"))
            connector.offline = true
            let store = makeStore(connector, replicas)
            if open { store.openLiveSession(vaultID: lossVault, noteID: "salarios", user: nil) }
            let out = try await reusedID("rekeyed", epoch: "e2", pages: 1)
            store.applyAccessChanges(out, account: accountA, vaultID: lossVault)
            let new = try #require(replicas.load(ReplicaKey(account: accountA, vaultID: lossVault, noteID: "novo")))
            #expect(!replicas.exists(key) && new.meta.dirty && new.meta.seenSeq == 5 && ReplicaText.materialize(new.updates) == "segredo")
            #expect(replicas.recovered().isEmpty)
            if open { #expect(store.openSession?.termination == nil && store.openSession?.restoredFromReplica == false) }
            store.closeOpenNote()
        }

        // MARK: Waiting for an answer (B3)

        @Test("a rule leaves a note out: closed and unsent, it is out of every list and export at once; 200 brings it back, 404 drops it", arguments: [true, false])
        func waitingClosed(returns: Bool) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "segredo")
            try await primePending(replicas, room)
            let clean = ReplicaKey(account: accountA, vaultID: lossVault, noteID: "limpa")
            try replicas.save(ReplicaMeta(key: clean), state: room.doc.encodeStateAsUpdate())
            replicas.saveListing(BookListingCache(notes: ["salarios", "limpa", "fica"].map(note), capabilities: nil), account: accountA, vaultID: lossVault)
            let store = makeStore(FakeConnector(room: room), replicas)

            var out = CatchUpOutcome(fullList: [note("fica")], newCursor: 30, foldersChanged: true)
            out.waiting = ["salarios", "limpa"]
            #expect(store.applyAccessChanges(out, account: accountA, vaultID: lossVault).isEmpty)
            #expect(replicas.summaries().isEmpty && replicas.pending().isEmpty && replicas.load(key) == nil)
            #expect(replicas.strangers(account: accountA).isEmpty && replicas.unread(account: accountA).isEmpty && replicas.recovered().isEmpty)
            #expect(replicas.loadListing(account: accountA, vaultID: lossVault)?.notes.map(\.id) == ["fica"])
            #expect(replicas.owners() == [accountA], "still somebody's: a sign-out finds it")

            var next = CatchUpOutcome(newCursor: 30)
            if returns {
                (next.upserts, next.back) = ([note("salarios")], ["salarios"])
                store.applyAccessChanges(next, account: accountA, vaultID: lossVault)
                let back = try #require(replicas.load(key))
                #expect(back.meta.dirty && LumiCRDT.materializeText(back.updates) == "draft segredo")
                #expect(!replicas.exists(clean), "a cache is fetched again")
            } else {
                (next.gone, next.accessChanges) = (["salarios"], [.init(id: "salarios", seq: 0, reason: "hidden")])
                #expect(store.applyAccessChanges(next, account: accountA, vaultID: lossVault) == ["salarios"])
                #expect(!replicas.giveBack(key) && replicas.recovered().isEmpty)
                #expect(replicas.takeUnsentRemoved() == 1 && replicas.takeUnsentRemoved() == 0, "told once; the clean one had nothing unsent")
                #expect(try FileManager.default.subpathsOfDirectory(atPath: replicas.root.path).filter { $0.contains("withheld") }.isEmpty)
            }
        }

        @Test("a rule leaves an open note out: it stays while the server is asked, closes after, and its unsent text comes back with it")
        func waitingOpen() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let connector = FakeConnector(room: FakeRoom(text: "segredo"))
            let store = makeStore(connector, replicas)
            store.openLiveSession(vaultID: lossVault, noteID: "salarios", user: nil)
            let open = try #require(store.openSession)
            #expect(await eventually { open.phase == .live })
            connector.offline = true
            open.applyLocal(Replica.ins(0, "meu "))
            var out = CatchUpOutcome(fullList: [], newCursor: 30, foldersChanged: true)
            out.waiting = ["salarios"]
            store.applyAccessChanges(out, account: accountA, vaultID: lossVault)
            #expect(open.termination == nil && open.text == "meu segredo")
            var late = CatchUpOutcome(newCursor: 30)
            late.closing = ["salarios"]
            store.applyAccessChanges(late, account: accountA, vaultID: lossVault)
            #expect(open.termination == .accessLost && open.text.isEmpty)
            #expect(replicas.summaries().isEmpty && store.recoveredNotes.isEmpty)
            connector.offline = false
            var back = CatchUpOutcome(upserts: [note("salarios")], newCursor: 30)
            back.back = ["salarios"]
            store.applyAccessChanges(back, account: accountA, vaultID: lossVault)
            let again = try #require(store.openSession)
            #expect(again !== open && again.text == "meu segredo")
            store.closeOpenNote()
        }

        @Test("withheld: a sign-out wipe takes it with no offer; a fresh replica at its place takes its edits or leaves them apart")
        func withheldEdges() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "segredo")
            try await primePending(replicas, room)
            replicas.withhold(account: accountA, vaultID: lossVault, noteIDs: ["salarios"])
            try replicas.save(ReplicaMeta(key: key), state: room.doc.encodeStateAsUpdate())
            #expect(replicas.giveBack(key))
            let joined = replicas.load(key)?.meta.dirty == true, apart = !replicas.unread(account: accountA).isEmpty || !replicas.recovered().isEmpty
            #expect(joined || apart, "the edit is somewhere its author sees")

            try await primePending(replicas, FakeRoom(text: "outro"), edit: "de novo ")
            replicas.withhold(account: accountA, vaultID: lossVault, noteIDs: ["salarios"])
            let texts = replicas.purge(account: accountA, reason: .accountRemoved, materialize: ReplicaText.materialize).map(\.text)
            #expect(!texts.contains { $0.contains("de novo") })
            #expect(replicas.takeUnsentRemoved() == 1)
            #expect(try FileManager.default.subpathsOfDirectory(atPath: replicas.root.path).filter { $0.contains("withheld") }.isEmpty)
        }

        @Test("M1: withheld and nobody remembers it is owed: counted, and back when the server lists the note, with no word from the engine")
        func withheldFromDisk() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "segredo")
            try await primePending(replicas, room)
            replicas.withhold(account: accountA, vaultID: lossVault, noteIDs: ["salarios"])
            #expect(replicas.pending().isEmpty && replicas.withheldKeys() == [key])
            #expect(replicas.withheldCount(account: accountA, vaultID: lossVault) == 1 && replicas.withheldCount(account: accountA) == 1)
            #expect(replicas.withheldCount(account: accountB) == 0 && replicas.withheldCount(account: accountA, vaultID: UUID()) == 0)
            let store = makeStore(FakeConnector(room: room), replicas)
            store.applyAccessChanges(CatchUpOutcome(upserts: [note("outra")], newCursor: 31), account: accountA, vaultID: lossVault)
            #expect(replicas.load(key) == nil)
            store.applyAccessChanges(CatchUpOutcome(upserts: [note("salarios")], newCursor: 32), account: accountA, vaultID: lossVault)
            #expect(replicas.load(key)?.meta.dirty == true && store.stillWithheld.isEmpty)
            #expect(replicas.withheldKeys().isEmpty && replicas.withheldCount(account: accountA) == 0)
        }

        @Test("L3, M1: the disk refuses: the note stays open, or withheld, and the store says so; it is done when asked again")
        func diskRefuses() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let connector = FakeConnector(room: FakeRoom(text: "segredo"))
            let store = makeStore(connector, replicas)
            store.openLiveSession(vaultID: lossVault, noteID: "salarios", user: nil)
            let open = try #require(store.openSession)
            #expect(await eventually { open.phase == .live })
            connector.offline = true
            open.applyLocal(Replica.ins(0, "meu "))
            let dir = replicas.vaultDir(accountA, lossVault).path
            func lock(_ on: Bool) throws { try FileManager.default.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: dir) }
            defer { try? lock(false) }
            var closing = CatchUpOutcome(newCursor: 30)
            closing.closing = ["salarios"]
            try lock(true)
            store.applyAccessChanges(closing, account: accountA, vaultID: lossVault)
            // Written or not, an unsent text is never gone from both places.
            #expect(store.stillOpen == ["salarios"] && (open.text == "meu segredo" || open.termination == .accessLost))
            try lock(false)
            store.applyAccessChanges(closing, account: accountA, vaultID: lossVault)
            #expect(store.stillOpen.isEmpty && open.termination == .accessLost && replicas.withheldKeys() == [key])
            try lock(true)
            store.applyAccessChanges(CatchUpOutcome(upserts: [note("salarios")], newCursor: 31), account: accountA, vaultID: lossVault)
            #expect(store.stillWithheld == ["salarios"])
            try lock(false)
            store.applyAccessChanges(CatchUpOutcome(upserts: [note("salarios")], newCursor: 32), account: accountA, vaultID: lossVault)
            #expect(store.stillWithheld.isEmpty && replicas.withheldKeys().isEmpty)
            store.closeOpenNote()
        }

        @Test("vault.revoked: access lost drops pending replicas with no export; deleted or no reason offers it",
              arguments: [("removed", false), ("severed_unreadable", false), ("hidden", false),
                          ("deleted", true), ("", true)])
        func revokedReason(reason: String, export: Bool) async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "nota")
            try await primePending(replicas, room)
            #expect(RevokeReason.offersExport(reason.isEmpty ? nil : reason) == export)
            let store = makeStore(FakeConnector(room: room), replicas)
            let recovered = store.purgeReplicas(account: accountA, vaultID: lossVault, reason: .accessRevoked,
                                                offerExport: RevokeReason.offersExport(reason.isEmpty ? nil : reason))
            #expect(!replicas.exists(key))
            #expect(recovered.map(\.text) == (export ? ["draft nota"] : []))
            #expect(replicas.recovered().count == (export ? 1 : 0))
        }

        @Test("catch-up `hidden` tombstone drops the closed replica without a copy; `rekeyed` moves it")
        func catchUpTombstones() async throws {
            let replicas = ReplicaStore(root: tempReplicaRoot())
            defer { try? FileManager.default.removeItem(at: replicas.root) }
            let room = FakeRoom(text: "texto")
            try await primePending(replicas, room)
            let other = ReplicaKey(account: accountA, vaultID: lossVault, noteID: "movida")
            try replicas.save(ReplicaMeta(key: other, dirty: true), state: room.doc.encodeStateAsUpdate())
            let store = makeStore(FakeConnector(room: room), replicas)
            let outcome = CatchUpOutcome(deleted: ["salarios", "movida"], newCursor: 9, accessChanges: [
                .init(id: "salarios", seq: 8, reason: "hidden"),
                .init(id: "movida", seq: 9, reason: "rekeyed", newID: "n-77")])
            let lost = store.applyAccessChanges(outcome, account: accountA, vaultID: lossVault)
            #expect(lost == ["salarios"])
            #expect(!replicas.exists(key))
            #expect(replicas.recovered().isEmpty)
            #expect(!replicas.exists(other))
            let moved = try #require(replicas.load(ReplicaKey(account: accountA, vaultID: lossVault, noteID: "n-77")))
            #expect(moved.meta.dirty)
            #expect(LumiCRDT.materializeText(moved.updates) == "texto")
        }
    }
}

#endif
