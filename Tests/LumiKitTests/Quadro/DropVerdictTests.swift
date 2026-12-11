import Foundation
import Testing
@testable import LumiKit

/// Flow board drag (SPEC-QUADRO-VIVO §3 "while dragging", §4.1): in-flow
/// stages highlight, out-of-flow ones warn under free / confirm and refuse
/// under block; cancel / reopen are never policed.
@Suite("Flow board drop verdicts")
struct DropVerdictTests {
    static let list: [P2Status] = [
        P2Status(id: "todo", name: "A fazer", category: "todo", step: 0, to: ["doing"]),
        P2Status(id: "doing", name: "Fazendo", category: "in_progress", step: 1, to: ["review"]),
        P2Status(id: "review", name: "Revisão", category: "in_progress", step: 2, to: ["done", "doing"]),
        P2Status(id: "done", name: "Feito", category: "done", step: 3, to: []),
        P2Status(id: "canceled", name: "Cancelado", category: "canceled"),
    ]

    @Test("same stage, in flow, out of flow per policy")
    func verdicts() {
        let l = Self.list
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.free, from: "todo", to: "todo") == .same)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.free, from: "todo", to: "doing") == .inFlow)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.free, from: "todo", to: "done") == .offFlow)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.confirm, from: "todo", to: "done") == .offFlow)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.block, from: "todo", to: "done") == .blocked)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.block, from: "todo", to: "doing") == .inFlow)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.block, from: "review", to: "doing") == .inFlow)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.free, from: "todo", to: "~other") == .blocked)
    }

    @Test("cancel and reopen are never refused, even under block")
    func neverTrap() {
        let l = Self.list
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.block, from: "doing", to: "canceled") != .blocked)
        #expect(P2DropVerdict.of(l, policy: QVFlowPolicy.block, from: "canceled", to: "todo") != .blocked)
    }
}

/// The same verdicts on a note board with `lumi-flow` (SPEC-QUADRO-VIVO
/// §2.2): a drag ends through `endFlowDrag`, the keyboard's policy.
@Suite("Note board flow drag")
@MainActor
struct KanbanFlowDragTests {
    static func board(_ policy: String) -> String {
        "---\nkanban-plugin: board\nlumi-flow:\n  steps: [ [A fazer], [Fazendo], [Feito] ]\n  to: {A fazer: [Fazendo], Fazendo: [Feito]}\n  policy: \(policy)\n---\n\n" +
            "## A fazer\n\n- [ ] um\n- [ ] dois\n\n## Fazendo\n\n## Feito\n\n"
    }

    static func drag(_ m: KanbanBoardModel, to lane: Int) {
        let key = m.lanes[0].cards[0].id
        var d = KanbanBoardModel.Drag(kind: .card, key: key, fromLane: 0, fromIndex: 0, size: CGSize(width: 10, height: 10),
                                      grab: .zero, location: .zero)
        d.toLane = lane
        d.toIndex = 0
        m.beginDrag(d)
    }

    @Test("block refuses an out-of-flow drop and keeps the card; in flow moves")
    func block() throws {
        let doc = MemoryLiveText(Self.board("block"))
        let m = KanbanBoardModel(doc: doc)
        try #require(m.flow != nil)
        #expect(m.laneDropVerdict(from: 0, to: 1) == .inFlow)
        #expect(m.laneDropVerdict(from: 0, to: 2) == .blocked)
        Self.drag(m, to: 2)
        #expect(m.endFlowDrag() == 2)
        #expect(m.lanes[2].cards.isEmpty)
        Self.drag(m, to: 1)
        #expect(m.endFlowDrag() == nil)
        #expect(m.lanes[1].cards.count == 1)
    }

    @Test("free moves out of flow with a warning, never trapping the card")
    func free() throws {
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.board("free")))
        try #require(m.flow != nil)
        #expect(m.laneDropVerdict(from: 0, to: 2) == .offFlow)
        Self.drag(m, to: 2)
        #expect(m.endFlowDrag() == nil)
        #expect(m.lanes[2].cards.count == 1)
    }
}
