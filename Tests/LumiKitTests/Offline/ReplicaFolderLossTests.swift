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
            if q.contains("after=0&") {
                return (200, Data(#"{"notes":[],"deleted":[{"id":"gone","seq":4}],"head":20,"more":true}"#.utf8))
            }
            if q.contains("after=4&") {
                return (200, Data(#"{"notes":[],"deleted":[{"id":"hid","seq":15,"reason":"hidden"}],"head":20,"more":false}"#.utf8))
            }
            return (500, Data())
        }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        #expect(await client.noteGoneReason(vaultID: lossVault, noteID: "hid") == .hidden)
        #expect(await client.noteGoneReason(vaultID: lossVault, noteID: "gone") == .deleted)
        #expect(await client.noteGoneReason(vaultID: lossVault, noteID: "never-seen") == .unknown)

        let host410 = "gone410-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host410) { _ in (410, Data(#"{"error":"resync_required","head":9}"#.utf8)) }
        let c410 = LumiAPIClient(baseURL: URL(string: "https://\(host410)")!, token: "t", session: HostRoutedURLProtocol.session)
        #expect(await c410.noteGoneReason(vaultID: lossVault, noteID: "x") == .unknown)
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

        @Test("lineage probe 404 with an unknown reason (410, no tombstone): no copy")
        func unknownReasonNoCopy() async throws {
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
            #expect(await eventually { s.termination == .accessLost })
            #expect(reported == nil)
            #expect(connector.transports.isEmpty)
            #expect(!store.exists(key))
            s.destroy()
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
