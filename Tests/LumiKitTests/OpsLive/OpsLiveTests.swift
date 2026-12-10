import Foundation
import Testing
@testable import LumiKit

#if canImport(YSwift)
/// A collaborative document over a bare `LumiCRDT` that records which
/// origin each local transaction used.
@MainActor
final class OpOriginDocument: CollaborativeDocument {
    let crdt: LumiCRDT
    var updates: [Data] = []
    var origins: [LumiCRDT.LocalOrigin] = []
    var changeHandler: ((DocumentChange) -> Void)?
    var isEditable = true

    init(_ crdt: LumiCRDT) { self.crdt = crdt }

    var text: String { crdt.text }
    func applyLocal(_ edits: [TextEdit]) { run(edits, .editor) }
    func applyOp(_ edits: [TextEdit]) { run(edits, .op) }
    private func run(_ edits: [TextEdit], _ origin: LumiCRDT.LocalOrigin) {
        origins.append(origin)
        let r = crdt.applyLocal(edits, origin: origin)
        if !r.update.isEmpty { updates.append(r.update) }
    }
    func undo() -> Bool {
        guard let c = crdt.undo() else { return false }
        if !c.edits.isEmpty { changeHandler?(.undo(c.edits)) }
        return true
    }
    func redo() -> Bool {
        guard let c = crdt.redo() else { return false }
        if !c.edits.isEmpty { changeHandler?(.undo(c.edits)) }
        return true
    }
    func breakUndoGroup() { crdt.breakUndoGroup() }
}

@Suite("Ops live: one lumi:op transaction, undone as one step (SPEC-OPS §11)")
@MainActor
struct OpsLiveTests {
    static let board = "## A fazer\n\n- [ ] um\n- [ ] dois\n\n## Feito\n\n- [x] três\n"

    static func seeded(_ text: String) -> (LumiCRDT, OpOriginDocument) {
        let crdt = LumiCRDT()
        _ = crdt.initialiseFromFile(text)
        return (crdt, OpOriginDocument(crdt))
    }

    @Test("a card move is ONE lumi:op transaction and one undo step")
    func moveIsOneStep() throws {
        let (_, doc) = Self.seeded(Self.board)
        let live = DocumentLiveText(document: doc)
        let req = try #require(KanbanEdits.request(Self.board, .moveCard(lane: 0, card: 0, toLane: 1, toIndex: 1)))
        let r = try OpsLive.apply([req], to: live, kind: "board")
        #expect(r.changed)
        #expect(doc.origins == [.op])
        #expect(doc.updates.count == 1)
        #expect(doc.text == "## A fazer\n\n- [ ] dois\n\n## Feito\n\n- [x] três\n- [ ] um\n")
        #expect(live.read() == doc.text)
        #expect(doc.undo())
        #expect(doc.text == Self.board)
    }

    @Test("a batch of ops is one transaction and one undo step")
    func batchIsOneStep() throws {
        let (_, doc) = Self.seeded(Self.board)
        let live = DocumentLiveText(document: doc)
        let a = try #require(KanbanEdits.request(Self.board, .toggleCard(lane: 0, card: 0)))
        let b = OpRequest("lane.add", .obj(["title": .str("Revisão"), "index": .int(1)]))
        let r = try OpsLive.apply([a, b], to: live, kind: "board")
        #expect(r.outputs.count == 2)
        #expect(doc.updates.count == 1)
        #expect(doc.text.contains("- [x] um") && doc.text.contains("## Revisão"))
        #expect(doc.undo())
        #expect(doc.text == Self.board)
    }

    @Test("undo reverts only the user's own op, never a peer's edit")
    func undoSkipsPeers() throws {
        let (crdt, doc) = Self.seeded(Self.board)
        let peer = LumiCRDT()
        _ = try peer.applyRemote(update: crdt.encodeStateAsUpdate())
        let live = DocumentLiveText(document: doc)
        try OpsLive.apply([#require(KanbanEdits.request(Self.board, .toggleCard(lane: 0, card: 1)))], to: live, kind: "board")
        // The peer appends a card in "Feito".
        let peerEdit = TextEdit(location: (peer.text as NSString).length, length: 0, replacement: "- [ ] quatro\n")
        _ = try crdt.applyRemote(update: peer.applyLocal([peerEdit]).update)
        #expect(doc.text.contains("- [x] dois") && doc.text.hasSuffix("- [ ] quatro\n"))
        #expect(doc.undo())
        #expect(doc.text == Self.board + "- [ ] quatro\n")
    }

    @Test("a canvas model write goes through the planner as one lumi:op")
    func canvasRun() throws {
        let text = "{\n\t\"nodes\":[\n\t\t{\"id\":\"a\",\"type\":\"text\",\"text\":\"A\",\"x\":0,\"y\":0,\"width\":250,\"height\":60}\n\t],\n\t\"edges\":[]\n}"
        let (_, doc) = Self.seeded(text)
        let live = DocumentLiveText(document: doc)
        let ops = CanvasBoardModel.updateOps(["a": [("x", .number(40.4)), ("y", .number(9.5))]])
        let r = try OpsLive.apply(ops, to: live, kind: "canvas")
        #expect(r.changed && doc.origins == [.op])
        #expect(doc.text.contains("\"x\":40,\"y\":10"))
        #expect(doc.undo())
        #expect(doc.text == text)
    }
}
#endif

@Suite("Ops live: addresses and task toggles")
struct OpsLiveAddressTests {
    @Test("duplicate lane titles are addressed as {title, i}")
    func duplicateLanes() throws {
        let text = "## X\n\n- a\n\n## X\n\n- b\n"
        let req = try #require(KanbanEdits.request(text, .toggleCard(lane: 1, card: 0)))
        #expect(req.args["card"]?["lane"]?.s == "X")
        let r = try OpsLive.plan([req], text: text, ctx: OpsLive.context(kind: "board", frontmatter: "external"))
        #expect(r.text == "## X\n\n- a\n\n## X\n\n- [x] b\n")
        let mv = try #require(KanbanEdits.request(text, .moveCard(lane: 0, card: 0, toLane: 1, toIndex: 0)))
        #expect(mv.args["to_lane"]?["i"]?.n == 1)
    }

    @Test("the reader's N-th task toggles through task.toggle")
    func readerToggle() throws {
        let src = "# T\n\n- [ ] a\n- [ ] b\n"
        let edits = try #require(MarkdownTasks.toggleEdits(in: src, index: 1))
        #expect(TextEdit.apply(edits, to: src) == "# T\n\n- [ ] a\n- [/] b\n") // the click cycle (SPEC-QUADRO-VIVO §9.1)
    }

    @Test("sprint notes stamp ✅ today (inline frontmatter)")
    func sprintStamp() throws {
        let src = "---\nlumi: sprint\n---\n- [/] a\n"
        let edits = try #require(MarkdownTasks.toggleEdits(in: src, index: 0))
        let out = TextEdit.apply(edits, to: src)
        #expect(out.hasPrefix("---\nlumi: sprint\n---\n- [x] a ✅ "))
    }

    @Test("a task in a blockquote keeps the single-character toggle")
    func blockquoteFallback() throws {
        let src = "> - [ ] citado\n"
        let edits = try #require(MarkdownTasks.toggleEdits(in: src, index: 0))
        #expect(TextEdit.apply(edits, to: src) == "> - [/] citado\n")
    }

    @Test("Live Preview task boxes use the planner too")
    func liveBox() throws {
        let src = "- [x] feito\n"
        let edits = try #require(LivePreview.taskToggleOp(src, at: 2))
        #expect(TextEdit.apply(edits, to: src) == "- [ ] feito\n")
    }
}
