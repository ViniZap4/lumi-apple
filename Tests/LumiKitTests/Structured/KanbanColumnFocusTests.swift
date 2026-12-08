import Testing
import Foundation
@testable import LumiKit

/// LUMI-221: h/l keep the card height (clamped) instead of jumping to the
/// first card, and coming back restores the height the user chose.
@Suite("Kanban h/l keep the card height")
@MainActor
struct KanbanColumnFocusTests {
    static let md = """
    ---

    kanban-plugin: board

    ---

    ## A

    - [ ] a1
    - [ ] a2
    - [ ] a3
    - [ ] a4

    ## B

    - [ ] b1
    - [ ] b2

    ## C

    - [ ] c1
    - [ ] c2
    - [ ] c3
    - [ ] c4

    """

    @Test("same height across lanes, clamped in a short lane, restored when back")
    func sameHeight() {
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.md))
        m.setCursor(KanbanCursor(lane: 0, card: 0))
        for _ in 0..<2 { _ = m.handleKey(StructuredKey("j")) }
        #expect(m.cur == KanbanCursor(lane: 0, card: 2))
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 1, card: 1), "B has two cards: clamped, not the first")
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 2, card: 1), "C unvisited: the index in B (clamped), not the old sticky row")
        _ = m.handleKey(StructuredKey("h"))
        _ = m.handleKey(StructuredKey("h"))
        #expect(m.cur == KanbanCursor(lane: 0, card: 2))
        _ = m.handleKey(StructuredKey("k"))
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 1, card: 1))
        _ = m.handleKey(StructuredKey("k"))
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 2, card: 1), "C remembers c2")
    }

    @Test("each lane remembers its last focused card id; unvisited lanes use the index")
    func perLaneMemory() {
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.md))
        m.setCursor(KanbanCursor(lane: 0, card: 1))          // a2
        _ = m.handleKey(StructuredKey("l"))                    // B unvisited: index 1
        #expect(m.cur == KanbanCursor(lane: 1, card: 1))
        _ = m.handleKey(StructuredKey("k"))                    // b1
        _ = m.handleKey(StructuredKey("h"))
        #expect(m.cur == KanbanCursor(lane: 0, card: 1), "A returns to a2")
        _ = m.handleKey(StructuredKey("j"))                    // a3
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 1, card: 0), "B returns to b1, not index 2")
        _ = m.handleKey(StructuredKey("l"))                    // C unvisited, index 0
        #expect(m.cur == KanbanCursor(lane: 2, card: 0))
        _ = m.handleKey(StructuredKey("G"))                    // c4
        _ = m.handleKey(StructuredKey("h"))
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 2, card: 3), "G updates the memory")
    }

    @Test("a remembered card that left the lane falls back to the index")
    func memoryFallback() {
        let lt = MemoryLiveText(Self.md)
        let m = KanbanBoardModel(doc: lt)
        m.setCursor(KanbanCursor(lane: 1, card: 1))            // b2
        m.setCursor(KanbanCursor(lane: 0, card: 2))            // a3
        lt.replaceExternally(Self.md.replacingOccurrences(of: "- [ ] b2\n", with: ""))
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 1, card: 0), "b2 is gone: clamp index 2 to the single card")
    }
}
