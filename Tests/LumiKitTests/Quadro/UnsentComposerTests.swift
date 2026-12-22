import Foundation
import Testing
@testable import LumiKit

/// The composer and the capture line never let go of a text before it is
/// somewhere safe (SPEC-QUADRO-VIVO §10.5, SPEC-PROJECTS-V2 §6.1).
@MainActor
@Suite("Unsent text: the composer and the capture line")
struct UnsentComposerTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-composer-\(UUID().uuidString)", isDirectory: true)
    let host = "c-\(UUID().uuidString.prefix(8).lowercased()).test"
    let vault = UUID()
    var ana: AccountKey { AccountKey(serverURL: "https://" + host, username: "ana") }

    func center() -> UnsentCenter {
        let c = UnsentCenter(store: UnsentStore(root: root.appendingPathComponent("unsent")))
        c.executor = { OpsExecutorClient(client: QueueServer.client($0), maxAttempts: 1) }
        return c
    }

    func conversation(_ center: UnsentCenter, _ note: String = "Issues/LUMI-1.md") -> NoteConversation {
        let c = NoteConversation(store: NoteStateStore(root: root.appendingPathComponent("notestate")))
        c.bind(path: note, key: NoteStateKey(account: ana, vault: vault, note: note))
        c.update(text: NoteConversationTests.text)
        c.canComment = true
        c.me = "ana"
        c.unsent = center
        let ana = ana, vault = vault
        c.queue = { path, op, args in
            UnsentOp(kind: .comment, account: ana, vaultID: vault, note: "id-" + path, path: path, op: op,
                     args: .obj(pairs: args.map { (GS($0.0), $0.1) }), text: args.first { $0.0 == "body" }!.1.s.str,
                     re: args.first { $0.0 == "re" }?.1.s.str)
        }
        return c
    }

    func until(_ f: () -> Bool) async { for _ in 0..<300 where !f() { try? await Task.sleep(for: .milliseconds(10)) } }

    @Test("a comment without a connection waits in its thread, counted on the line; it goes when the server answers")
    func waits() async {
        let q = center(), c = conversation(q)
        var said: [String] = []
        c.onFlash = { t, _ in said.append(t) }
        c.open(compose: true, reply: "c2")
        c.draft = "Minha resposta"
        c.send()
        #expect(c.draft.isEmpty && !c.composing)
        await until { !said.isEmpty }
        #expect(said == [L("note.compose.waiting")])
        #expect(c.conv.pending == 1 && c.conv.refused == 0)
        #expect(c.thread("c2").map(c.queued(in:))?.map(\.text) == ["Minha resposta"] && c.queuedAlone.isEmpty)
        QueueServer.answer(host) { _ in QueueServer.ok() }
        await q.send(ana)
        #expect(c.conv.pending == 0)
    }

    @Test("a refused comment stays with its reason, on every sheet of the book, until it is sent or discarded")
    func refused() async {
        QueueServer.answer(host) { _ in .success((403, #"{"error":"capability_missing"}"#)) }
        let q = center(), c = conversation(q), other = conversation(q, "Issues/LUMI-2.md")
        c.open(compose: true)
        c.draft = "Texto"
        c.send()
        await until { c.conv.refused == 1 }
        #expect(c.conv.pending == 0 && c.conv.show && c.queuedAlone.map(\.text) == ["Texto"])
        #expect(NoteLine.parts(c.conv, relative: { $0 }).contains { $0.text == L("note.conv.refused", 1) })
        #expect(other.refusedElsewhere.map(\.text) == ["Texto"] && other.conv.refused == 0)
        c.discard(c.queued[0])
        #expect(c.conv.refused == 0 && other.refusedElsewhere.isEmpty)
    }

    @Test("a comment that cannot be kept on the device stays in the composer")
    func notKept() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("unsent"))   // a file where the folder goes
        let c = conversation(center())
        var said: [String] = []
        c.onFlash = { t, _ in said.append(t) }
        c.open(compose: true)
        c.draft = "Texto"
        c.send()
        #expect(c.draft == "Texto" && c.composing && said == [L("sync.unsent.not_kept")])
        // the book passed to another account: the same
        c.queue = { _, _, _ in throw ProjectError(L("sync.unsent.moved")) }
        c.send()
        #expect(c.draft == "Texto" && said.last == L("sync.unsent.moved"))
    }

    @Test("a local book: the pane moved on while the comment was written, and only that note's draft goes")
    func movedOn() async {
        let c = conversation(center())
        c.queue = nil
        var land: CheckedContinuation<Void, Never>?
        c.run = { _, _, _ in await withCheckedContinuation { land = $0 }; return "tok" }
        c.open(compose: true)
        c.draft = "Primeira"
        c.send()
        await until { land != nil }
        let one = c.key!, two = NoteStateKey(account: ana, vault: vault, note: "Issues/LUMI-2.md")
        c.bind(path: "Issues/LUMI-2.md", key: two)
        c.update(text: NoteConversationTests.text)
        c.open(compose: true, reply: "c1")
        c.draft = "Segunda"
        c.flush()
        #expect(c.store?.load(one).draft == "Primeira")
        land?.resume()
        await until { c.store?.load(one).draft == "" }
        #expect(c.store?.load(one).draft == "")
        #expect(c.draft == "Segunda" && c.replyTo == "c1")
    }

    // MARK: capture

    func project() async throws -> P2ViewModel {
        let vm = try await IssuePropsAndReorderTests.board()
        vm.unsent = center()
        vm.unsentScope = (ana, vault)
        let ana = ana, vault = vault
        vm.queueIssue = { line, call in UnsentOp(kind: .issue, account: ana, vaultID: vault, op: call.op, args: call.args, text: line) }
        return vm
    }

    @Test("a captured issue without a connection waits in the project; refused, it stays with its reason")
    func capture() async throws {
        let vm = try await project()
        vm.beginCapture(child: false)
        vm.capture = "Nova tela !alta"
        vm.submitCapture()
        await vm.lastWrite?.value
        #expect(vm.unsentIssues.map(\.text) == ["Nova tela !alta"])
        QueueServer.answer(host) { _ in .success((400, #"{"error":"validation_failed"}"#)) }
        await vm.unsent?.send(ana)
        #expect(vm.unsentIssues.first?.refused != nil)
        QueueServer.answer(host) { _ in QueueServer.ok(#"{"path":"Issues/LUMI-9.md","key":"LUMI-9"}"#) }
        await vm.unsent?.retry(vm.unsentIssues[0].id)
        #expect(vm.unsentIssues.isEmpty)
    }

    @Test("L6: a line and bodies typed in a project and not saved are counted, become recovered texts, and leave the view")
    func held() async throws {
        let vm = try await project()
        #expect(vm.held.isEmpty)
        vm.beginCapture(child: false)
        vm.capture = "Linha aberta"
        vm.heldCapture = "Linha que voltou"
        vm.heldBody = ["Issues/LUMI-2.md": "Corpo que voltou", "Issues/LUMI-3.md": "  "]
        #expect(vm.held == [.init(text: "Linha aberta"), .init(text: "Linha que voltou"), .init(path: "Issues/LUMI-2.md", text: "Corpo que voltou")])
        let kept = vm.held.map { RecoveredNote($0, account: ana, vaultID: vault, reason: .sessionEnded) }
        #expect(kept.map(\.kind) == [.issue, .issue, nil] && kept[2].title == "LUMI-2" && kept.allSatisfy { !$0.uploadable })
        vm.drop(vm.held[2])
        vm.drop(vm.held[0])
        #expect(vm.held.map(\.text) == ["Linha que voltou"] && vm.mode == .normal, "each leaves alone")
        vm.dropHeld()
        #expect(vm.held.isEmpty && vm.capture.isEmpty && vm.mode == .normal)
    }

    @Test("a capture that fails in a local book gives the line back")
    func captureLocal() async throws {
        let vm = try await project()
        vm.queueIssue = { _, _ in nil }
        (vm.backend as? MemoryProjectBackend)?.texts = [:]
        vm.beginCapture(child: false)
        vm.capture = "Nova tela >NAO-1"
        vm.submitCapture()
        await vm.lastWrite?.value
        #expect(vm.capture == "Nova tela >NAO-1" && vm.mode == .capture(child: false))
    }
}
