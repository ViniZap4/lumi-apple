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
    nonisolated static func row(_ vault: UUID, _ path: String) -> Result<(Int, String), URLError> {
        .success((201, #"{"id":"n1","vault_id":"\#(vault.uuidString.lowercased())","path":"\#(path)","title":"Ata"}"#))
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
        // It had them a moment ago: this 404 says nothing.
        serveOld(folders: 404)
        await #expect(throws: LumiAPIError.self) {
            _ = try await client.createNote(vaultID: vault, folder: "Fechada", title: "Ata", body: Self.secret)
        }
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

    @Test("the copy of a note with a new history waits, unrefused, until the note is listed")
    func newHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-create-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let replicas = ReplicaStore(root: root), store = RemoteVaultsStore(client: client)
        store.replicaStore = replicas
        store.setClient(client, account: ana)
        serve()
        await store.selectVault(vault)
        try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: "n1"), title: "a", path: "Aberta/a.md",
                                                 text: Self.secret, reason: .lineageChanged, uploadable: true))
        await store.uploadRecoveredNotes()
        #expect(carried().isEmpty && replicas.recovered().count == 1 && replicas.recovered().first?.refused == nil)
        // Listed, and somewhere else than it was: the server gives `n1`.
        _ = try await store.createNote(title: "a", folder: "Fechada")
        await store.uploadRecoveredNotes()
        #expect(carried() == ["Fechada/a-conflito-offline.md"] && replicas.recovered().isEmpty)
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
}
