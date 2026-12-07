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
        #expect(m.cur == KanbanCursor(lane: 2, card: 2), "back to the chosen height")
        _ = m.handleKey(StructuredKey("h"))
        _ = m.handleKey(StructuredKey("h"))
        #expect(m.cur == KanbanCursor(lane: 0, card: 2))
        _ = m.handleKey(StructuredKey("k"))
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 1, card: 1))
        _ = m.handleKey(StructuredKey("k"))
        _ = m.handleKey(StructuredKey("l"))
        #expect(m.cur == KanbanCursor(lane: 2, card: 0))
    }
}
