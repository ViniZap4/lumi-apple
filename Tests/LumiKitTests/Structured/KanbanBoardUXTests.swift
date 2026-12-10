import Testing
import Foundation
import CoreGraphics
import Observation
@testable import LumiKit

/// Batch 2026-12-02: the drag freeze (#21), metadata chips (#20) and the
/// card detail panel's ops.
@Suite("Kanban board UX (batch 1202)")
@MainActor
struct KanbanBoardUXTests {
    static let rich = """
    ---
    kanban-plugin: board
    lumi-wip:
      Fazendo: 1
    ---

    ## A fazer

    - [ ] Revisar #design tokens @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28
    \t- [ ] primeiro passo
    \t- [x] segundo passo
    - [ ] Plain card

    ## Fazendo

    - [ ] Kanban parser @{2026-12-01}
    - [ ] Over the limit

    ## Feito

    **Complete**
    - [x] Ship v0.1.0 ✅ 2026-11-30

    """

    // MARK: - Chips

    @Test("tokens parse into chips; the title drops them; the trailing run is kept for edits")
    func meta() {
        let b = Kanban.parse(Self.rich)
        let m = KanbanCardMeta.parse(b.lanes[0].cards[0].text)
        #expect(m.title == "Revisar tokens")
        #expect(m.due == "2026-12-10" && m.time == "14:00" && m.priority == "p1")
        #expect(m.tags == ["design"] && m.assignees == ["ana.souza"] && m.estimate == 3 && m.created == "2026-11-28")
        #expect(m.editableTitle == "Revisar #design tokens")
        #expect(m.tokenSuffix == " @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28")
        #expect(m.subtasks == (1, 2))
        #expect(m.body == "- [ ] primeiro passo\n- [x] segundo passo")
        let done = KanbanCardMeta.parse(b.lanes[2].cards[0].text)
        #expect(done.title == "Ship v0.1.0" && done.done == "2026-11-30" && !done.hasChips)
    }

    @Test("due labels and levels are pt-BR and relative to today")
    func dueLabels() {
        let t = "2026-12-02"
        #expect(KanbanCardMeta.dueLabel("2026-12-02", today: t) == "hoje")
        #expect(KanbanCardMeta.dueLabel("2026-12-03", today: t) == "amanhã")
        #expect(KanbanCardMeta.dueLabel("2026-12-01", today: t) == "ontem")
        #expect(KanbanCardMeta.dueLabel("2026-12-12", today: t) == "12 dez")
        #expect(KanbanCardMeta.dueLabel("2027-01-05", today: t) == "5 jan 2027")
        #expect(KanbanCardMeta.dueLevel("2026-11-30", today: t) == .overdue)
        #expect(KanbanCardMeta.dueLevel("2026-12-04", today: t) == .soon)
        #expect(KanbanCardMeta.dueLevel("2026-12-05", today: t) == .later)
        #expect(KanbanCardMeta.estimateLabel(3) == "3 pts" && KanbanCardMeta.estimateLabel(1) == "1 pt")
        #expect(KanbanCardMeta.estimateLabel(2.5) == "2,5 pts")
        #expect(KanbanCardMeta.initials("ana.souza") == "AS" && KanbanCardMeta.initials("bob") == "BO")
    }

    @Test("WIP limits come from the local file's frontmatter")
    func wip() {
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.rich))
        #expect(m.lanes[1].wip == 1 && m.lanes[0].wip == nil)
        #expect(KanbanBoardModel.wipLevel(count: 2, limit: 1) == .over)
        #expect(KanbanBoardModel.wipLevel(count: 1, limit: 1) == .at)
        #expect(KanbanBoardModel.wipLevel(count: 0, limit: 1) == .under)
        #expect(KanbanBoardModel.wipLevel(count: 3, limit: nil) == nil)
        m.setWip(lane: 0, limit: 3)
        #expect(m.lanes[0].wip == 3)
        #expect(m.text.contains("A fazer: 3"))
        m.doc.undo()
        #expect(m.text == Self.rich)
    }

    // MARK: - Drag (#21)

    private func framed(_ m: KanbanBoardModel) {
        for (i, l) in m.lanes.enumerated() {
            m.laneFrames[l.id] = CGRect(x: Double(i) * 300, y: 0, width: 280, height: 600)
            m.laneHeaderFrames[l.id] = CGRect(x: Double(i) * 300 + 10, y: 10, width: 260, height: 24)
            for (j, c) in l.cards.enumerated() { m.cardFrames[c.id] = CGRect(x: Double(i) * 300 + 8, y: 60 + Double(j) * 70, width: 264, height: 60) }
        }
    }

    @Test("the board finds the drag target from the frames (card first, then lane header)")
    func dragTarget() throws {
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.rich))
        framed(m)
        let card = try #require(m.dragTarget(at: CGPoint(x: 320, y: 140)))
        #expect(card.kind == .card && card.fromLane == 1 && card.fromIndex == 1)
        #expect(card.grab == CGPoint(x: 12, y: 10))
        let lane = try #require(m.dragTarget(at: CGPoint(x: 640, y: 20)))
        #expect(lane.kind == .lane && lane.fromLane == 2)
        #expect(m.dragTarget(at: CGPoint(x: 290, y: 400)) == nil)
    }

    @Test("pointer frames never touch the observed drag; only a new slot does; drop is one transaction")
    func dragIsCheap() throws {
        let lt = MemoryLiveText(Self.rich)
        let m = KanbanBoardModel(doc: lt)
        framed(m)
        var writes = 0
        let sub = lt.subscribe { if !$0 { writes += 1 } }
        defer { sub.cancel() }
        let d = try #require(m.dragTarget(at: CGPoint(x: 20, y: 70)))
        m.beginDrag(d)
        // Track the board's observed state: a pointer move inside the
        // same slot must not invalidate it.
        final class Flag: @unchecked Sendable { var on = false }
        let flag = Flag()
        withObservationTracking { _ = m.drag; _ = m.lanes } onChange: { flag.on = true }
        for y in stride(from: 70.0, to: 90.0, by: 1) {
            #expect(!m.needsRetarget(CGPoint(x: 20, y: y)))
            m.updateDrag(to: CGPoint(x: 20, y: y))
        }
        #expect(!flag.on)
        #expect(m.pointer.location == CGPoint(x: 20, y: 89))
        #expect(writes == 0)
        // Into lane 1 (between its cards): the slot changes once.
        #expect(m.needsRetarget(CGPoint(x: 330, y: 120)))
        #expect(m.updateDrag(to: CGPoint(x: 330, y: 120)))
        #expect(flag.on)
        #expect(m.drag?.toLane == 1 && m.drag?.toIndex == 1)
        #expect(writes == 0) // nothing is written while dragging
        m.endDrag()
        #expect(writes == 1)
        #expect(m.board.lanes[1].cards.map { KanbanCardMeta.parse($0.text).title } == ["Kanban parser", "Revisar tokens", "Over the limit"])
        lt.undo()
        #expect(lt.read() == Self.rich)
    }

    // MARK: - Detail panel ops

    @Test("each detail field is one op and one undo step; tokens keep their place")
    func detailOps() throws {
        let lt = MemoryLiveText(Self.rich)
        let m = KanbanBoardModel(doc: lt)
        var writes = 0
        let sub = lt.subscribe { if !$0 { writes += 1 } }
        defer { sub.cancel() }
        m.openDetail(m.lanes[0].cards[1])
        var vm = try #require(m.detailCard)
        #expect(m.setMeta(vm, KanbanMetaChange(due: .some("2026-12-24"), priority: .some("p2"), addTags: ["ux"])))
        #expect(writes == 1)
        vm = try #require(m.detailCard) // the panel follows the edited card
        #expect(vm.meta.due == "2026-12-24" && vm.meta.priority == "p2" && vm.meta.tags == ["ux"])
        #expect(m.setTitle(vm, "Plain card, renamed"))
        vm = try #require(m.detailCard)
        #expect(vm.card.text == "Plain card, renamed @{2026-12-24} #p2 #ux")
        #expect(m.setBody(vm, "- [ ] sub"))
        vm = try #require(m.detailCard)
        #expect(m.toggleSubtask(vm, 0))
        vm = try #require(m.detailCard)
        #expect(vm.meta.subtasks == (1, 1))
        #expect(writes == 4)
        lt.undo()
        #expect(m.detailCard.map { $0.meta.subtasks == (0, 1) } == true)
        lt.undo(); lt.undo(); lt.undo()
        #expect(lt.read() == Self.rich)
    }

    @Test("archive moves the card under ## Archive and closes the panel; delete removes it")
    func archiveDelete() throws {
        let lt = MemoryLiveText(Self.rich)
        let m = KanbanBoardModel(doc: lt)
        m.openDetail(m.lanes[0].cards[1])
        m.archive(try #require(m.detailCard))
        #expect(m.detailCard == nil)
        #expect(lt.read().contains("## Archive"))
        #expect(m.board.lanes[0].cards.count == 1)
        m.openDetail(m.lanes[1].cards[0])
        m.delete(try #require(m.detailCard))
        #expect(m.board.lanes[1].cards.map(\.text) == ["Over the limit"])
    }

    @Test("Enter opens the detail focused; Tab hands the keys back and the panel follows j/k; Esc closes")
    func detailKeys() {
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.rich))
        _ = m.handleKey(StructuredKey("Enter"))
        #expect(m.detailCard?.meta.title == "Revisar tokens")
        #expect(m.detailFocused)
        _ = m.handleKey(StructuredKey("Tab"))
        #expect(!m.detailFocused && m.detailCard != nil)
        _ = m.handleKey(StructuredKey("j"))
        #expect(m.detailCard?.meta.title == "Plain card")
        #expect(m.handleKey(StructuredKey("Escape")))
        #expect(m.detailCard == nil)
        _ = m.handleKey(StructuredKey("i"))
        #expect(m.editing == .card(key: m.focusedCard!.id, anchor: nil))
    }

    @Test("quick add: Enter adds and keeps the field open for the next card")
    func quickAdd() {
        let lt = MemoryLiveText(Self.rich)
        let m = KanbanBoardModel(doc: lt)
        m.startNew(lane: 0, index: 2)
        m.draft = "Um @{2026-12-05}"
        m.commitEdit(keepAdding: true)
        #expect(m.editing == .new(lane: 0, laneStart: nil, index: 3))
        m.draft = "Dois"
        m.commitEdit(keepAdding: true)
        m.cancelEdit()
        #expect(m.editing == nil)
        #expect(m.board.lanes[0].cards.suffix(2).map(\.text) == ["Um @{2026-12-05}", "Dois"])
        #expect(m.lanes[0].cards[2].meta.due == "2026-12-05")
    }

    @Test("deleting a lane asks first")
    func laneDelete() {
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.rich))
        m.requestDeleteLane(2)
        #expect(m.confirmLane == 2 && m.board.lanes.count == 3)
        _ = m.handleKey(StructuredKey("n"))
        #expect(m.confirmLane == nil && m.board.lanes.count == 3)
        m.requestDeleteLane(2)
        _ = m.handleKey(StructuredKey("y"))
        #expect(m.board.lanes.map(\.title) == ["A fazer", "Fazendo"])
    }
}
