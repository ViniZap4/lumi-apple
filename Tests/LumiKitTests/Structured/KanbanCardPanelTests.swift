import Foundation
import Testing
@testable import LumiKit

/// LUMI-272: the card panel (a card without its own note) is the same
/// panel as a note issue: its tasks once, in the body, interactive; rows
/// tasks → notas de apoio → actions; `x` cycles, Enter opens a note or
/// runs an action, `p` asks before promoting.
@MainActor
@Suite("Card panel (LUMI-272)")
struct KanbanCardPanelTests {
    static let board = """
    ---
    kanban-plugin: board
    ---

    ## A fazer

    - [ ] Revisar @{2026-12-12}
    \tDescrição com **negrito**.
    \t- [ ] um 📅 2026-12-01
    \t- [x] dois
    \tVeja [[Specs/Quadro vivo]].

    ## Feito

    """

    static func model() throws -> (KanbanBoardModel, MemoryLiveText) {
        let doc = MemoryLiveText(board)
        let m = KanbanBoardModel(doc: doc)
        m.todayProvider = { "2026-12-08" }
        m.notes = [CanvasNoteRef(path: "Specs/Quadro vivo.md", title: "Quadro vivo"), CanvasNoteRef(path: "Notas/Outra.md")]
        m.openDetail(try #require(m.lanes.first?.cards.first))
        return (m, doc)
    }

    @Test("tasks once, cleaned, in the body; supporting notes from the links; row order")
    func rows() throws {
        let (m, _) = try Self.model()
        let vm = try #require(m.detailCard)
        let tasks = m.panelTasks(vm)
        #expect(tasks.map(\.text) == ["um", "dois"])
        #expect(tasks[0].late && tasks[0].chips.first?.field == "due")
        let seg = m.panelSegments(vm, tasks: tasks)
        #expect(seg.first == .prose("Descrição com **negrito**."))
        #expect(seg.contains(.task(0)) && seg.contains(.task(1)))
        #expect(m.supportNotes(vm) == ["Specs/Quadro vivo"])
        #expect(m.supportPath("Specs/Quadro vivo") == "Specs/Quadro vivo.md")
        #expect(m.panelRows(vm) == [.task(0), .task(1), .note("Specs/Quadro vivo"), .action("link"), .action("create"), .action("promote")])
        #expect(m.detailFocused && m.detailCurrentRow == .task(0))
    }

    @Test("j / x / Enter / p act on the row under the cursor; Tab hands the keys back to the board")
    func keys() throws {
        let (m, doc) = try Self.model()
        var opened: [(String, Bool)] = []
        m.onOpenNote = { opened.append(($0, $1)) }
        #expect(m.handleKey(StructuredKey("x")))
        #expect(doc.read().contains("\t- [/] um"), Comment(rawValue: doc.read()))
        #expect(m.detailCard != nil)
        #expect(m.handleKey(StructuredKey("j")))
        #expect(m.handleKey(StructuredKey("j")))
        #expect(m.detailCurrentRow == .note("Specs/Quadro vivo"))
        #expect(m.handleKey(StructuredKey("Enter")))
        #expect(opened.first?.0 == "Specs/Quadro vivo.md" && opened.first?.1 == false)
        #expect(m.handleKey(StructuredKey("p")))
        #expect(m.detailAsk == .promote)
        #expect(m.handleKey(StructuredKey("Escape")))
        #expect(m.detailAsk == nil && m.detailCard != nil)
        #expect(m.handleKey(StructuredKey("Tab")))
        #expect(!m.detailFocused && m.detailCard != nil)
    }

    @Test("linking an existing note appends one wikilink line (once)")
    func link() throws {
        let (m, doc) = try Self.model()
        let vm = try #require(m.detailCard)
        #expect(m.linkNote(vm, path: "Notas/Outra.md"))
        #expect(doc.read().contains("[[Notas/Outra]]"))
        let vm2 = try #require(m.detailCard)
        #expect(m.supportNotes(vm2) == ["Specs/Quadro vivo", "Notas/Outra"])
        #expect(!m.linkNote(vm2, path: "Notas/Outra.md"))
    }
}
