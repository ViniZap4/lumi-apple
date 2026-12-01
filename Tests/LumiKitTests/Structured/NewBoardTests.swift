import Testing
import Foundation
@testable import LumiKit

/// "Novo quadro" / `Space n k` (owner 2026-12-01: no client could create a
/// Kanban board, so Kanban could not be tested anywhere).
@Suite("Kanban — new board")
struct NewBoardTests {
    /// Byte-identical to web `newBoardBody()` (lib/kanban/kanban.ts).
    static let webBody = "## A fazer\n\n\n\n## Fazendo\n\n\n\n## Feito\n\n\n\n\n\n%% kanban:settings\n```\n{\"kanban-plugin\":\"board\"}\n```\n%%"

    @Test func bodyMatchesTheWebAndParsesAsThreeEmptyLanes() {
        let body = Kanban.newBoardBody()
        #expect(body == Self.webBody)
        let b = Kanban.parse(body)
        #expect(b.lanes.map(\.title) == Kanban.newBoardLanes)
        #expect(b.lanes.allSatisfy { $0.cards.isEmpty })
        #expect(b.settings != nil)
        #expect(Kanban.serialize(b) == body)
        #expect(Kanban.build(lanes: [.init("A")]) == "---\n\nkanban-plugin: board\n\n---\n\n" + Kanban.buildBody(lanes: [.init("A")]))
    }

    @Test func aFreshBoardTakesAddMoveToggleAsRangedEdits() {
        var t = Kanban.newBoardBody()
        func run(_ op: KanbanOp) { t = RangedEdits.apply(KanbanEdits.plan(Kanban.parse(t), op), to: t) }
        run(.addCard(lane: 0, index: 0, text: "Primeiro"))
        run(.addCard(lane: 0, index: 1, text: "Segundo"))
        run(.moveCard(lane: 0, card: 0, toLane: 1, toIndex: 0))
        run(.toggleCard(lane: 1, card: 0))
        let b = Kanban.parse(t)
        #expect(b.lanes.map { $0.cards.map(\.text) } == [["Segundo"], ["Primeiro"], []])
        #expect(t.contains("## Fazendo\n\n- [x] Primeiro\n"))
        #expect(t.hasSuffix("%% kanban:settings\n```\n{\"kanban-plugin\":\"board\"}\n```\n%%"))
    }

    @Test func localBoardFileIsABoard() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-newboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try FileOperations.createBoard(in: dir, title: "Sprint 1")
        #expect(url.lastPathComponent == "sprint-1.md")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix("---\nid: sprint-1\n"))
        #expect(text.contains("\nkanban-plugin: board\n---\n\n## A fazer\n"))
        #expect(Kanban.isKanbanText(text))
        #expect(NoteKind.resolve(path: "sprint-1.md", text: text) == .kanban)
        #expect(Kanban.parse(text).lanes.map(\.title) == Kanban.newBoardLanes)
        #expect(throws: FileOperations.Error.self) { try FileOperations.createBoard(in: dir, title: "x.canvas") }
        #expect(throws: FileOperations.Error.self) { try FileOperations.createBoard(in: dir, title: "  ") }
    }

    @Test func createRequestCarriesTheBoardFrontmatter() throws {
        let req = CreateNoteRequest(title: "Q", body: Kanban.newBoardBody(), tags: [], frontmatter: ["kanban-plugin": "board"])
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any]
        #expect((obj?["frontmatter"] as? [String: String]) == ["kanban-plugin": "board"])
        #expect(obj?["kind"] == nil)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CreateNoteRequest(title: "n", body: "", tags: []))) as? [String: Any]
        #expect(plain?["frontmatter"] == nil)
    }

    @Test func leaderSequences() {
        #expect(LeaderCommand.forPaletteQuery("nk") == .newBoard)
        #expect(LeaderCommand.forPaletteQuery("nn") == .newNote)
        #expect(LeaderCommand.forPaletteQuery("n") == nil)
        #expect(LeaderCommand.forPaletteQuery("nkx") == nil)
        #expect(LeaderCommand.forPaletteQuery("kanban") == nil)
        #expect(LeaderCommand.newBoard.hint == "␣nk")
    }

    @Test func spaceNKInTheEditorEmitsLumiNK() {
        var st = VimState()
        st.addDefaultLeaderMaps()
        var b = TextBuffer(text: "abc", cursor: 0)
        var last: VimEffect?
        for k in VimInput.parse(notation: "<Space>nk")! {
            let r = VimEngine.handle(k, state: st, buffer: b, at: 0)
            st = r.state; b = r.buffer
            if let e = r.effect { last = e }
        }
        #expect(last == .host("lumi nk"))
        #expect(b.cursor == 0)
    }
}
