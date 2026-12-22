import Testing
@testable import LumiKit

/// Project boards (projects v2): moves, Enter and new cards go to the
/// host's issue hooks; a card that links no issue stays a plain card.
@Suite("Kanban project hooks")
@MainActor
struct KanbanProjectHooksTests {
    static let board = """
    ---
    kanban-plugin: board
    ---

    ## A fazer

    - [ ] [APP-1 Login](<../notas/APP-1 Login.md>) ^a1
    - [ ] Solto

    ## Fazendo


    """

    @Test("move, open and add reach the hooks; plain cards move as text")
    func hooks() {
        let lt = MemoryLiveText(Self.board)
        let m = KanbanBoardModel(doc: lt)
        var giveBack: (() -> Void)?
        var moves: [(String, String, Int)] = [], opened: [String] = [], added: [(String, String, Int)] = []
        m.project = KanbanProjectHooks(
            move: { text, lane, i in
                guard text.contains("APP-") else { return false }
                moves.append((text, lane, i)); return true
            },
            openIssue: { text in
                guard text.contains("APP-") else { return false }
                opened.append(text); return true
            },
            add: { t, lane, i, failed in added.append((t, lane, i)); giveBack = failed; return true })
        let issue = m.lanes[0].cards[0]
        m.moveCard(key: issue.id, toLane: 1, toIndex: 0)
        #expect(moves.count == 1 && moves[0].1 == "Fazendo")
        #expect(lt.read() == Self.board) // the host's op edits the text, not the board
        let plain = m.lanes[0].cards[1]
        m.moveCard(key: plain.id, toLane: 1, toIndex: 0)
        #expect(lt.read() != Self.board)
        #expect(m.lanes[1].cards.first?.card.text == "Solto")
        m.startNew(lane: 0, index: 1)
        m.draft = "Nova tela"
        m.commitEdit()
        #expect(added.count == 1 && added[0].0 == "Nova tela" && added[0].1 == "A fazer" && added[0].2 == 1)
        #expect(!lt.read().contains("Nova tela"))
        // it could not be kept anywhere: the title is back in its field
        giveBack?()
        #expect(m.draft == "Nova tela")
        m.cancelEdit()
        m.setCursor(KanbanCursor(lane: 0, card: 0))
        _ = m.handleKey(StructuredKey("Enter"))
        #expect(opened.count == 1)
    }
}
