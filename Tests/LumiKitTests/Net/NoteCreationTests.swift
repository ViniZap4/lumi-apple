import Foundation
import Testing
@testable import LumiKit

/// A new note in a folder: its text is never anywhere else on the server.
@MainActor
@Suite("New note in a folder: at its final path from the first request")
struct NoteCreationTests {
    let host = "c-\(UUID().uuidString.prefix(8).lowercased()).test"
    let vault = UUID()
    var ana: AccountKey { AccountKey(serverURL: "https://" + host, username: "ana") }
    var client: LumiAPIClient { QueueServer.client(ana) }
    static let secret = "SEGREDO"

    /// The path that a request names: the op's argument, or a move's field.
    nonisolated static func path(_ q: QueueServer.Asked) -> String? {
        guard let o = try? JV.parse(data: Data(q.body.utf8)) else { return nil }
        let p = o["ops"]?.arr.first?["args"]?["path"] ?? o["path"]
        return p.flatMap { $0.isStr ? $0.s.str : nil }
    }

    /// A note's row.
    nonisolated static func row(_ vault: UUID, _ path: String, epoch: String? = nil) -> Result<(Int, String), URLError> {
        .success((201, #"{"id":"n1","vault_id":"\#(vault.uuidString.lowercased())","path":"\#(path)","title":"Ata"\#(epoch.map { #","crdt_epoch":"\#($0)""# } ?? "")}"#))
    }

    /// A server with the executor, where these paths are taken, or that
    /// refuses with `error`.
    func serve(taken: Set<String> = [], error: String? = nil) {
        QueueServer.answer(host) { q in
            guard q.path.hasSuffix("/ops"), let path = Self.path(q) else { return .success((200, "[]")) }
            if let code = error ?? (taken.contains(path) ? "conflict" : nil) {
                return .success((code == "conflict" ? 409 : 403, #"{"results":[{"ok":false,"op":"note.create","error":{"code":"\#(code)"}}]}"#))
            }
            return .success((200, #"{"changeset_id":"c","results":[{"ok":true,"op":"note.create","result":{"path":"\#(path)"},"steps":[{"note":"\#(path)","id":"n1","create":true,"crdt_epoch":"e1"}]}]}"#))
        }
    }

    /// Without the executor. `folders`: the status of the restricted-folder
    /// routes.
    func serveOld(folders: Int) {
        let vault = vault
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/folders") { return .success((folders, "[]")) }
            if q.path.hasSuffix("/notes") { return Self.row(vault, Self.path(q) ?? "ata.md") }
            if q.path.hasSuffix("/notes/n1") { return Self.row(vault, Self.path(q) ?? "?") }
            return .success((404, "Cannot POST"))
        }
    }

    /// The path in every request that carries the text.
    func carried() -> [String] {
        QueueServer.asked(host).filter { $0.body.contains(Self.secret) }.map { Self.path($0) ?? "no path: " + $0.path }
    }

    @Test("the only request that carries text names the final path", arguments: [nil, "board"] as [String?])
    func oneRequest(board: String?) async throws {
        serve()
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vault)
        let before = QueueServer.asked(host).count
        let made = try await store.createNote(title: "Ata Nova", body: Self.secret + " da ata\n",
                                              frontmatter: board.map { ["kanban-plugin": $0] }, folder: "Fechada/Sub")
        #expect(carried() == ["Fechada/Sub/ata-nova.md"])
        #expect(QueueServer.asked(host).count == before + 1, "nothing after it either")
        #expect(made.path == "Fechada/Sub/ata-nova.md" && made.id == "n1" && made.crdtEpoch == "e1" && made.title == "Ata Nova")
        #expect(store.notes.map(\.id) == ["n1"])
        let last = try #require(QueueServer.asked(host).last)
        #expect(last.op == "note.create")
        let args = try #require(try JV.parse(data: Data(last.body.utf8))["ops"]?.arr.first?["args"])
        #expect(args["rules"]?.b == false, "a folder rule neither names nor fills it")
        #expect(args["text"]?.s.str == "SEGREDO da ata\n")
        #expect(args["meta"]?["title"]?.s.str == "Ata Nova")
        #expect(args["meta"]?["kanban-plugin"]?.s.str == board)
    }

    @Test("a canvas is made empty in its folder, and its text goes to that note; on any failure the canvas stays and one sentence says so",
          arguments: [200, 403, 500, 504, 0])
    func canvas(status: Int) async throws {
        let vault = vault, body = #"{"nodes":[{"id":"a","type":"text","text":"SEGREDO"}],"edges":[]}"#
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/ops") {
                return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"Fechada/mapa.canvas"},"steps":[{"id":"mapa.canvas","create":true}]}]}"#))
            }
            if q.path.hasSuffix("/diff") {
                // 0: the answer is lost.
                if status == 0 { return .failure(URLError(.networkConnectionLost)) }
                return .success((status, status == 200 ? #"{"id":"mapa.canvas","vault_id":"\#(vault.uuidString.lowercased())","path":"Fechada/mapa.canvas","text":"","vector_clock":""}"# : #"{"error":"\#(status == 403 ? "forbidden" : "internal")"}"#))
            }
            return .success((204, ""))
        }
        var failure: LumiAPIError?
        do {
            let made = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Mapa", body: body, kind: "canvas")
            #expect(made.path == "Fechada/mapa.canvas")
        } catch { failure = error }
        let unconfirmed = LumiAPIError.server(status: 422, code: "canvas_unconfirmed", detail: L("errors.canvas_unconfirmed"))
        #expect(failure == (status == 200 ? nil : unconfirmed))
        if let failure {
            #expect(failure.localizedMessage() == L("errors.canvas_unconfirmed"))
            #expect(WriteAnswer.of(failure) != .later, "nothing makes a second one on its own")
        }
        let asked = QueueServer.asked(host), book = "/api/vaults/\(vault.uuidString.lowercased())"
        // The method is not logged, so every request is named: a DELETE
        // would be one more, to the note itself.
        #expect(asked.map(\.path) == [book + "/ops", book + "/notes/mapa.canvas/diff"])
        #expect(asked.first?.op == "note.create" && asked.first.flatMap(Self.path) == "Fechada/mapa.canvas")
        #expect(asked.first?.body.contains(Self.secret) == false && asked.last?.body.contains(Self.secret) == true)
    }

    @Test("a taken name gets a number, still in the folder")
    func takenName() async throws {
        serve(taken: ["Fechada/ata.md", "Fechada/ata-2.md"])
        let made = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Ata", body: Self.secret)
        #expect(made.path == "Fechada/ata-3.md")
        #expect(carried() == ["Fechada/ata.md", "Fechada/ata-2.md", "Fechada/ata-3.md"])
    }

    @Test("the same request still running is not a taken name: no second note, and it is asked again later")
    func stillRunning() async throws {
        QueueServer.answer(host) { _ in
            .success((409, #"{"error":"conflict","details":{"reason":"a request with this idempotency_key is still running"}}"#))
        }
        let later = LumiAPIError.server(status: 503, code: "still_running", detail: L("errors.still_running"))
        await #expect(throws: later) {
            _ = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Ata", body: Self.secret)
        }
        #expect(WriteAnswer.of(later) == .later)
        #expect(carried() == ["Fechada/ata.md"])
    }

    @Test("refused: nothing goes to the root instead")
    func refused() async throws {
        serve(error: "folder_denied")
        do {
            _ = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Ata", body: Self.secret)
            Issue.record("created")
        } catch {
            guard case .server(403, "folder_denied", _) = error else { Issue.record(error); return }
        }
        #expect(carried() == ["Fechada/ata.md"])
    }

    @Test("without the executor, a server with restricted folders gets no text at the root; an older one creates and moves")
    func noExecutor() async throws {
        for status in [200, 403, 500] {
            serveOld(folders: status)
            await #expect(throws: LumiAPIError.server(status: 422, code: "unsupported", detail: L("errors.no_create_in_folder"))) {
                _ = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Ata", body: Self.secret)
            }
        }
        // It had them a moment ago: this 404 says nothing, so not for good.
        serveOld(folders: 404)
        let later = LumiAPIError.server(status: 503, code: "folders_unknown", detail: L("errors.folders_unknown"))
        await #expect(throws: later) {
            _ = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Ata", body: Self.secret)
        }
        #expect(WriteAnswer.of(later) == .later)
        #expect(!QueueServer.asked(host).contains { $0.path.hasSuffix("/notes") })
    }

    @Test("an older server creates and moves, but not in a book known to have folder rules")
    func olderServer() async throws {
        serveOld(folders: 404)
        await #expect(throws: LumiAPIError.server(status: 422, code: "unsupported", detail: L("errors.no_create_in_folder"))) {
            _ = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Ata", body: Self.secret, hasRules: true)
        }
        #expect(!QueueServer.asked(host).contains { $0.path.hasSuffix("/notes") })
        let made = try await client.createNote(vaultID: vault, folder: "Aberta", title: "Ata", body: Self.secret)
        #expect(made.path == "Aberta/ata.md")
    }

    @Test("a note is created in the book it was typed for, whatever is open")
    func namedBook() async throws {
        serve()
        let store = RemoteVaultsStore(client: client), other = UUID()
        await store.selectVault(other)
        _ = try await store.createNote(title: "Ata", folder: "Fechada", in: vault)
        #expect(QueueServer.asked(host).last?.path == "/api/vaults/\(vault.uuidString.lowercased())/ops")
        #expect(store.notes.isEmpty, "not in the other book's list")
    }

    @Test("the copy of a note with a new history waits, unrefused, until the server says where the note is")
    func newHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-create-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let replicas = ReplicaStore(root: root), store = RemoteVaultsStore(client: client)
        store.replicaStore = replicas
        store.setClient(client, account: ana)
        serve()
        await store.selectVault(vault)
        try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: "n1"), title: "a", path: "Aberta/a.md",
                                                 text: Self.secret, reason: .lineageChanged, uploadable: true, epoch: "e1"))
        await store.uploadRecoveredNotes()
        #expect(carried().isEmpty && replicas.recovered().count == 1 && replicas.recovered().first?.refused == nil)
        // The same note, and somewhere else than it was.
        let book = vault
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/notes/n1") { return Self.row(book, "Fechada/a.md", epoch: "e1") }
            return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"\#(Self.path(q) ?? "?")"},"steps":[{"id":"n2","create":true}]}]}"#))
        }
        await store.uploadRecoveredNotes()
        #expect(carried() == ["Fechada/a-conflito-offline.md"] && replicas.recovered().isEmpty)
    }

    @Test("the copy of a note that is not listed: asked about; it goes where the note is, stays here with the reason when it is gone, and waits on no answer",
          arguments: [200, 404, 500])
    func newHistoryNotListed(status: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-create-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let replicas = ReplicaStore(root: root), store = RemoteVaultsStore(client: client), vault = vault
        store.replicaStore = replicas
        store.setClient(client, account: ana)
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/notes/x") {
                return status == 200 ? Self.row(vault, "Fechada/x.md", epoch: "e1") : .success((status, #"{"error":"\#(status == 404 ? "not_found" : "internal")"}"#))
            }
            if q.path.hasSuffix("/ops") {
                return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"\#(Self.path(q) ?? "?")"},"steps":[{"id":"n2","create":true}]}]}"#))
            }
            return .success((200, "[]"))
        }
        await store.selectVault(vault)
        try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: "x"), title: "x", path: "Aberta/x.md",
                                                 text: Self.secret, reason: .lineageChanged, uploadable: true, epoch: "e1"))
        await store.uploadRecoveredNotes()
        #expect(carried() == (status == 200 ? ["Fechada/x-conflito-offline.md"] : []), "never where it was")
        #expect(replicas.recovered().count == (status == 200 ? 0 : 1))
        #expect(replicas.recovered().first?.refused == (status == 404 ? L("sync.conflict.no_folder") : nil))
    }

    @Test("a listed note with the id is another one, or it is not known: the text never goes to its folder, whether listed here or by the server",
          arguments: [("e1", "e2"), (nil, "e2"), ("e1", nil), (nil, nil)] as [(String?, String?)])
    func recoveredTextIsNeverUploadedIntoAnotherNotesFolder(mine: String?, listed: String?) async throws {
        let (store, replicas, root) = try await withCopy("Era/a.md", reason: .lineageChanged, listed: "Aberta/a.md", epoch: mine, listedEpoch: listed)
        defer { try? FileManager.default.removeItem(at: root) }
        await store.uploadRecoveredNotes()
        #expect(carried().isEmpty && creations().isEmpty)
        let left = try #require(replicas.recovered().first)
        #expect(left.text == Self.secret && left.refused == L("sync.conflict.no_folder") && left.epoch == mine)
        // Deleted for sure: to the folder where it was, not where the other is.
        serve()
        try replicas.saveRecovered(RecoveredNote(id: left.id, key: ReplicaKey(account: ana, vaultID: vault, noteID: "a"), title: "a", path: "Era/a.md",
                                                 text: Self.secret, reason: .noteDeleted, uploadable: true, epoch: mine))
        await store.uploadRecoveredNotes()
        #expect(carried() == ["Era/a-conflito-offline.md"])
    }

    @Test("the list here still has the note where it was, and the server has moved on: that place is not used either")
    func staleRow() async throws {
        let (store, replicas, root) = try await withCopy("Aberta/a.md", reason: .lineageChanged, listed: "Aberta/a.md", epoch: "e1", listedEpoch: "e1")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault
        QueueServer.answer(host) { $0.path.hasSuffix("/notes/a") ? Self.row(vault, "Outra/a.md", epoch: "e2") : .success((200, "[]")) }
        await store.uploadRecoveredNotes()
        #expect(creations().isEmpty && replicas.recovered().first?.refused == L("sync.conflict.no_folder"))
    }

    @Test("a conflict copy goes to the folder of its note, as listed now or as it was; with none known it stays here")
    func conflictCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-create-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let replicas = ReplicaStore(root: root), store = RemoteVaultsStore(client: client)
        store.replicaStore = replicas
        store.setClient(client, account: ana)
        serve()
        await store.selectVault(vault)
        for (id, path) in [("a", "Fechada/a.md"), ("b", nil)] {
            try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: id), title: id, path: path,
                                                     text: Self.secret + id, reason: .noteDeleted, uploadable: true))
        }
        await store.uploadRecoveredNotes()
        #expect(carried() == ["Fechada/a-conflito-offline.md"])
        #expect(replicas.recovered().map(\.noteID) == ["b"] && replicas.recovered().first?.refused != nil)
    }

    // MARK: one copy, however many tries

    /// A store with the copy of note `a`, which was at `path`.
    func withCopy(_ path: String?, reason: RecoveredNote.Reason = .noteDeleted, listed: String? = nil,
                  epoch: String? = nil, listedEpoch: String? = nil) async throws -> (RemoteVaultsStore, ReplicaStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-create-\(UUID().uuidString)", isDirectory: true)
        let replicas = ReplicaStore(root: root), store = RemoteVaultsStore(client: client), id = vault.uuidString.lowercased()
        store.replicaStore = replicas
        store.setClient(client, account: ana)
        let its = listedEpoch.map { #","crdt_epoch":"\#($0)""# } ?? ""
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/notes/a"), let listed {
                return .success((200, #"{"id":"a","vault_id":"\#(id)","path":"\#(listed)","title":"a"\#(its)}"#))
            }
            if q.path == "/api/vaults" { return .success((200, #"{"vaults":[]}"#)) }
            if q.path.hasSuffix("/members") { return .success((200, #"{"members":[]}"#)) }
            if q.path.hasSuffix("/notes"), let listed {
                return .success((200, #"{"notes":[{"id":"a","vault_id":"\#(id)","path":"\#(listed)","title":"a"\#(its)}],"limit":100,"offset":0}"#))
            }
            return .success((200, "[]"))
        }
        if listed != nil {
            _ = try await store.loadForPane(vaultID: vault)
            try #require(store.notes.map(\.id) == ["a"])
        } else {
            await store.selectVault(vault)
        }
        try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: "a"), title: "a", path: path,
                                                 text: Self.secret, reason: reason, uploadable: true, epoch: epoch))
        return (store, replicas, root)
    }

    func creations() -> [QueueServer.Asked] { QueueServer.asked(host).filter { $0.op == "note.create" } }

    @Test("a copy with no answer is asked for again with the same key and path, also after the app is opened again", arguments: ["Fechada/a.md", "a.md"])
    func sameRequestAgain(path: String) async throws {
        let (store, replicas, root) = try await withCopy(path)
        defer { try? FileManager.default.removeItem(at: root) }
        QueueServer.answer(host) { _ in .failure(URLError(.networkConnectionLost)) }
        await store.uploadRecoveredNotes()
        let first = try #require(creations().last), kept = try #require(replicas.recovered().first)
        #expect(kept.refused == nil && kept.sent == NoteCreationTry(key: first.key, path: Self.path(first) ?? "?"))
        // Another process: only the file remembers.
        let again = RemoteVaultsStore(client: client)
        again.replicaStore = ReplicaStore(root: root)
        again.setClient(client, account: ana)
        serve()
        await again.selectVault(vault)
        await again.uploadRecoveredNotes()
        #expect(Set(creations().map(\.key)).count == 1 && Set(creations().map(\.body)).count == 1)
        #expect(replicas.recovered().isEmpty)
    }

    @Test("M4: the copy of a canvas goes as a canvas, with its text in the note that was made")
    func canvasCopy() async throws {
        let (store, replicas, root) = try await withCopy("Fechada/mapa.canvas", reason: .serverRestored)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/ops") {
                return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"Fechada/a.canvas"},"steps":[{"id":"a.canvas","create":true}]}]}"#))
            }
            if q.path.hasSuffix("/diff") {
                return .success((200, #"{"id":"a.canvas","vault_id":"\#(vault.uuidString.lowercased())","path":"Fechada/a.canvas","text":"","vector_clock":""}"#))
            }
            return .success((200, "[]"))
        }
        await store.uploadRecoveredNotes()
        let made = try #require(creations().first)
        #expect(creations().count == 1 && Self.path(made) == "Fechada/a.canvas" && made.body.contains(#""kind":"canvas""#))
        #expect(QueueServer.asked(host).filter { $0.body.contains(Self.secret) }.map { String($0.path.split(separator: "/").last ?? "") } == ["diff"])
        #expect(replicas.recovered().isEmpty)
    }

    @Test("a request that never left is not waited for: the next one is new")
    func neverLeft() async throws {
        let (store, replicas, root) = try await withCopy("Fechada/a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        QueueServer.answer(host) { _ in .failure(URLError(.notConnectedToInternet)) }
        await store.uploadRecoveredNotes()
        #expect(creations().count > 0 && replicas.recovered().count == 1)
        #expect(replicas.recovered().first?.sent == nil && replicas.recovered().first?.refused == nil)
    }

    @Test("when the first request cannot be asked about, no second note is made: the copy stays here and says so",
          arguments: ["conflict", "idempotency_mismatch", "not_found", "moved"])
    func mayHaveArrived(why: String) async throws {
        let (store, replicas, root) = try await withCopy(why == "moved" ? "Aberta/a.md" : "Fechada/a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        var rec = try #require(replicas.recovered().first)
        let key = ULID.make()
        rec.sent = NoteCreationTry(key: key, path: "Fechada/a-conflito-offline.md")
        try replicas.saveRecovered(rec)
        QueueServer.answer(host) { _ in .success((why == "not_found" ? 404 : 409, #"{"results":[{"ok":false,"op":"note.create","error":{"code":"\#(why)"}}]}"#)) }
        await store.uploadRecoveredNotes()
        #expect(creations().map(\.key) == (why == "moved" ? [] : [key]))
        let left = try #require(replicas.recovered().first)
        #expect(left.refused == L("sync.recovery.may_have_arrived") && left.mayHaveArrived == true && left.text == Self.secret)
    }

    @Test("the server forgot the key (24 h): nothing is sent, and it says that it may have arrived", arguments: [-24.0, -23.1, 24])
    func forgottenKey(hours: Double) async throws {
        let (store, replicas, root) = try await withCopy("Fechada/a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        var rec = try #require(replicas.recovered().first)
        rec.sent = NoteCreationTry(key: ULID.make(now: Date().addingTimeInterval(hours * 3600)), path: "Fechada/a-conflito-offline.md")
        try replicas.saveRecovered(rec)
        serve()
        await store.uploadRecoveredNotes()
        #expect(carried().isEmpty)
        let left = try #require(replicas.recovered().first)
        #expect(left.mayHaveArrived == true && left.refused == L("sync.recovery.may_have_arrived"))
    }

    @Test("the time in a key")
    func keyTime() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try #require(ULID.date(of: ULID.make(now: now))) == now)
        #expect(ULID.date(of: "k1") == nil && ULID.date(of: String(repeating: "u", count: 26)) == nil)
        func sent(_ hours: Double) -> NoteCreationTry { NoteCreationTry(key: ULID.make(now: now.addingTimeInterval(-hours * 3600)), path: "a.md") }
        #expect(sent(22.9).isRemembered(now: now) && !sent(23.1).isRemembered(now: now))
    }

    @Test("two runs at once: the second takes the copy as the first left it, with the same key, and one note is made")
    func twoRuns() async throws {
        let (store, replicas, root) = try await withCopy("Fechada/a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: "b"), title: "b", path: "Fechada/b.md",
                                                 text: Self.secret, reason: .noteDeleted, createdAt: Date().addingTimeInterval(5), uploadable: true))
        let host = host
        QueueServer.answer(host) { q in
            guard let path = Self.path(q) else { return .success((200, "[]")) }
            let times = QueueServer.asked(host).count { Self.path($0) == path }
            // `a` is slow: by its answer the other run has lost the one to `b`.
            if times == 1 { return path.contains("/a-") ? .success((503, "down")) : .failure(URLError(.timedOut)) }
            return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"\#(path)"},"steps":[{"id":"n-\#(path)","create":true}]}]}"#))
        }
        async let one: Void = store.uploadRecoveredNotes()
        async let two: Void = store.uploadRecoveredNotes()
        _ = await (one, two)
        let ofB = creations().filter { Self.path($0) == "Fechada/b-conflito-offline.md" }
        #expect(ofB.count == 2 && Set(ofB.map(\.key)).count == 1)
        #expect(replicas.recovered().isEmpty)
    }

    @Test("a lost answer, then a server without the executor in the same call: the request is kept, and nothing goes another way")
    func lostThenMissing() async throws {
        let (store, replicas, root) = try await withCopy("a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = host
        QueueServer.answer(host) { _ in
            QueueServer.asked(host).count { $0.op == "note.create" } == 1 ? .failure(URLError(.networkConnectionLost)) : .success((404, "Cannot POST"))
        }
        await store.uploadRecoveredNotes()
        #expect(creations().count == 2 && Set(creations().map(\.key)).count == 1)
        #expect(carried().count == 2, "not by the plain route")
        let left = try #require(replicas.recovered().first)
        #expect(left.sent?.key == creations().first?.key && left.refused == nil && left.mayBeThere)
    }

    @Test("a server that never had the executor, whatever it answers: the plain route, nothing kept", arguments: [404, 405, 501])
    func neverHadIt(status: Int) async throws {
        let (store, replicas, root) = try await withCopy("a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault
        QueueServer.answer(host) { $0.path.hasSuffix("/ops") ? .success((status, "")) : Self.row(vault, "a-conflito-offline.md") }
        await store.uploadRecoveredNotes()
        #expect(replicas.recovered().isEmpty && creations().count == 1)
    }

    @Test("a lost answer, then a clear no: it says no, and that the text may be there")
    func lostThenRefused() async throws {
        let (store, replicas, root) = try await withCopy("Fechada/a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = host
        QueueServer.answer(host) { _ in
            QueueServer.asked(host).count { $0.op == "note.create" } == 1 ? .failure(URLError(.networkConnectionLost))
                : .success((403, #"{"results":[{"ok":false,"op":"note.create","error":{"code":"folder_denied"}}]}"#))
        }
        await store.uploadRecoveredNotes()
        let left = try #require(replicas.recovered().first)
        #expect(left.refused != nil && left.mayHaveArrived == true && left.sent == nil)
    }

    @Test("a clear no at once does not say so; a copy still waiting for its answer does, in the export too")
    func exportSaysSo() async throws {
        let (store, replicas, root) = try await withCopy("Fechada/a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        serve(error: "folder_denied")
        await store.uploadRecoveredNotes()
        var rec = try #require(replicas.recovered().first)
        #expect(rec.refused != nil && !rec.mayBeThere)
        rec.sent = NoteCreationTry(key: ULID.make(), path: "Fechada/a-conflito-offline.md")
        let file = try #require(try ReplicaStore.export([rec], to: root.appendingPathComponent("out")).first)
        #expect(try String(contentsOf: file, encoding: .utf8).contains(L("sync.recovery.may_have_arrived")))
    }

    @Test("a server that does not know `rules` refused, and made nothing: again without it at the root, never in a folder", arguments: ["a.md", "Fechada/a.md"])
    func withoutRulesArg(path: String) async throws {
        let (store, replicas, root) = try await withCopy(path)
        defer { try? FileManager.default.removeItem(at: root) }
        QueueServer.answer(host) { q in
            if q.body.contains(#""rules""#) {
                return .success((422, #"{"error":"invalid_args","message_pt":"Argumentos inválidos.","details":{"op_index":0,"errors":["args: unexpected property \"rules\""]}}"#))
            }
            return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"a-conflito-offline.md"},"steps":[{"id":"n2","create":true}]}]}"#))
        }
        await store.uploadRecoveredNotes()
        if path == "a.md" {
            #expect(creations().compactMap(Self.path) == ["a-conflito-offline.md", "a-conflito-offline.md"] && replicas.recovered().isEmpty)
            #expect(Set(creations().map(\.key)).count == 2)
        } else {
            #expect(creations().count == 1 && replicas.recovered().first?.refused == L("errors.no_create_in_folder"))
        }
    }

    @Test("a taken name on the first try still gets a number, with its own key")
    func takenThenKept() async throws {
        let (store, replicas, root) = try await withCopy("Fechada/a.md")
        defer { try? FileManager.default.removeItem(at: root) }
        serve(taken: ["Fechada/a-conflito-offline.md"])
        await store.uploadRecoveredNotes()
        #expect(carried() == ["Fechada/a-conflito-offline.md", "Fechada/a-conflito-offline-2.md"])
        #expect(Set(creations().map(\.key)).count == 2 && replicas.recovered().isEmpty)
    }

    @Test("a listed note with an empty path is at the root: its copy goes there")
    func emptyPath() async throws {
        let (store, replicas, root) = try await withCopy(nil, reason: .lineageChanged, listed: "", epoch: "e1", listedEpoch: "e1")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = vault
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/notes/a") { return Self.row(vault, "", epoch: "e1") }
            return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"\#(Self.path(q) ?? "?")"},"steps":[{"id":"n2","create":true}]}]}"#))
        }
        await store.uploadRecoveredNotes()
        #expect(carried() == ["a-conflito-offline.md"] && replicas.recovered().isEmpty)
    }
}
