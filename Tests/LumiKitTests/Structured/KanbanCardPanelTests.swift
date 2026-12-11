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
        // the issue panel's rows: properties (the lane, the due date) → daqui
        // vai para → the description (the live editor) → notes → actions
        #expect(m.panelRows(vm) == [.field("status"), .field("due"), .flow("Feito"), .body, .note("Specs/Quadro vivo"),
                                    .action("link"), .action("create"), .action("promote")])
        #expect(m.detailFocused && m.detailCurrentRow == .field("status"))
    }

    @Test("j / Enter / p act on the row under the cursor; Tab hands the keys back to the board")
    func keys() throws {
        let (m, doc) = try Self.model()
        var opened: [(String, Bool)] = []
        m.onOpenNote = { opened.append(($0, $1)) }
        // J: the description; Enter goes into its editor
        #expect(m.handleKey(StructuredKey("J")))
        #expect(m.detailCurrentRow == .body)
        let token = m.detailEditRequest
        #expect(m.handleKey(StructuredKey("Enter")))
        #expect(m.detailEditing && m.detailEditRequest == token + 1)
        m.leaveCardBody()
        #expect(!m.detailEditing && m.detailFocused && m.detailCurrentRow == .body)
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
        _ = doc
    }

    @Test("properties: Enter edits one in place; priority takes 1-3; z a shows the empty ones")
    func properties() throws {
        let (m, doc) = try Self.model()
        let vm = try #require(m.detailCard)
        #expect(m.cardFields(vm).map(\.key) == ["status", "due"])
        #expect(m.cardFields(vm).map(\.label) == ["Status", "Prazo"])
        #expect(m.cardHiddenFields(vm) == 7)
        #expect(m.handleKey(StructuredKey("z")) && m.handleKey(StructuredKey("a")))
        #expect(m.detailPropsExpanded && m.cardHiddenFields(vm) == 0)
        #expect(m.cardFields(vm).map(\.key) == ["status", "due", "time", "remind", "recurrence", "priority", "assignee", "labels", "est"])
        // to the priority chip, Enter: the in-place editor; 2 sets it
        m.editCardField(vm, "priority")
        #expect(m.detailAsk == .field("priority"))
        #expect(m.handleKey(StructuredKey("2")))
        #expect(m.detailAsk == nil)
        #expect(doc.read().contains("p2") || m.detailCard?.meta.priority == "p2", Comment(rawValue: doc.read()))
        // x on a property row completes the card (the issue panel's project.item.toggle)
        let after = try #require(m.detailCard)
        let i = try #require(m.panelRows(after).firstIndex(of: .field("due")))
        while m.detailRow < i { #expect(m.handleKey(StructuredKey("j"))) }
        #expect(m.handleKey(StructuredKey("x")))
        #expect(doc.read().contains("- [x] Revisar"), Comment(rawValue: doc.read()))
    }

    @Test("daqui vai para: the lane's neighbours without a flow; a flow row moves the card and the panel follows")
    func flow() throws {
        let (m, doc) = try Self.model()
        let vm = try #require(m.detailCard)
        let t = try #require(m.cardFlowTargets(vm))
        #expect(t.forward == ["Feito"] && t.ret.isEmpty && t.start)
        m.moveCardToStage(vm, "Feito")
        let feito = try #require(doc.read().range(of: "## Feito"))
        #expect(doc.read()[feito.upperBound...].contains("Revisar"), Comment(rawValue: doc.read()))
        let moved = try #require(m.detailCard)
        #expect(m.cardFlowTargets(moved)?.ret == ["A fazer"])
    }

    @Test("a day typed the way people say it")
    func dayInput() {
        let today = "2026-12-08"
        #expect(CardFieldInput.day("hoje", today: today) == .some("2026-12-08"))
        #expect(CardFieldInput.day("Amanhã", today: today) == .some("2026-12-09"))
        #expect(CardFieldInput.day("tomorrow", today: today) == .some("2026-12-09"))
        #expect(CardFieldInput.day("+3", today: today) == .some("2026-12-11"))
        #expect(CardFieldInput.day("2w", today: today) == .some("2026-12-22"))
        #expect(CardFieldInput.day("24/12", today: today) == .some("2026-12-24"))
        #expect(CardFieldInput.day("1/2/2027", today: today) == .some("2027-02-01"))
        #expect(CardFieldInput.day("2026-12-31", today: today) == .some("2026-12-31"))
        #expect(CardFieldInput.day("", today: today) == .some(nil))
        #expect(CardFieldInput.day("31/2", today: today) == nil)
        #expect(CardFieldInput.day("3", today: today) == nil)
        #expect(CardFieldInput.day("quando der", today: today) == nil)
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
