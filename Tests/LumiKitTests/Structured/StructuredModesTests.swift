import Foundation
import Testing
@testable import LumiKit

/// A LiveText that counts every write (Reading must never emit one).
private final class CountingText: LiveText {
    let inner: MemoryLiveText
    var applies = 0
    var undos = 0
    init(_ t: String) { inner = MemoryLiveText(t) }
    var text: String { inner.read() }
    func read() -> String { inner.read() }
    func apply(_ edits: [TextEdit]) {
        applies += 1
        inner.apply(edits)
    }
    func applySequential(_ edits: [TextEdit]) {
        applies += 1
        inner.applySequential(edits)
    }
    var opsFrontmatter: String { inner.opsFrontmatter }
    func subscribe(_ fn: @escaping (Bool) -> Void) -> LiveTextSubscription { inner.subscribe(fn) }
    var isEditable: Bool { true }
    func anchor(_ index: Int) -> LiveTextAnchor { inner.anchor(index) }
    var canUndo: Bool { true }
    func undo() { undos += 1 }
    func redo() { undos += 1 }
}

@Suite("Reading | Edit | Source for boards and canvases (SPEC-PARTE2 §5a)")
@MainActor
struct StructuredModesTests {
    static let everyKey: [StructuredKey] = {
        let names = ["j", "k", "h", "l", "J", "K", "H", "L", "Tab", "Enter", " ", "x", "d", "y", "D", "a", "A", "o", "O",
                     "e", "i", "r", "R", "u", "c", "f", "g", "G", "p", "<", ">", "Backspace", "Delete", "Escape",
                     "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "1", "2", "3", "+", "-", "0", "/", "n", "m", "q"]
        var out: [StructuredKey] = []
        for n in names {
            out.append(StructuredKey(n))
            out.append(StructuredKey(n, shift: true))
            out.append(StructuredKey(n, ctrl: true))
            out.append(StructuredKey(n, meta: true))
        }
        out.append(StructuredKey("z", meta: true))
        out.append(StructuredKey("z", shift: true, meta: true))
        return out
    }()

    /// Card texts with the checkbox state erased, sorted: what Reading
    /// must never change (moves reorder, toggles flip the box).
    static func cardTexts(_ text: String) -> [String] {
        Kanban.parse(text).lanes.flatMap(\.cards).map {
            $0.text.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
        }.sorted()
    }

    @Test("a board in Reading only moves cards and toggles them, whatever the keys and calls (owner 2026-12-02)")
    func kanbanReadingNeverEdits() throws {
        let text = try Fixtures.text("kanban/basic.md")
        let doc = CountingText(text)
        let m = KanbanBoardModel(doc: doc)
        m.readOnly = true
        #expect(!m.isEditable && m.canDrag() && m.canMoveCards)
        let lanes = Kanban.parse(text).lanes.map(\.title)
        for lane in 0..<max(1, m.lanes.count) {
            for card in -1..<3 {
                m.setCursor(KanbanCursor(lane: lane, card: card))
                for k in Self.everyKey {
                    m.handleKey(k)
                    if m.confirmKey != nil { m.handleKey(StructuredKey("y")) }
                }
            }
        }
        if let vm = m.lanes.first?.cards.first {
            m.requestDelete(vm)
            m.handleKey(StructuredKey("y"))
            m.startEdit(vm)
            m.setTitle(vm, "outro título")
        }
        m.moveLane(from: 0, toIndex: 1)
        m.commitEdit()
        #expect(Kanban.parse(doc.text).lanes.map(\.title) == lanes)
        #expect(Self.cardTexts(doc.text) == Self.cardTexts(text))
        #expect(m.editing == nil)
    }

    @Test("Reading: a card move and a toggle are one op each")
    func kanbanReadingMovesAndToggles() throws {
        let doc = CountingText(try Fixtures.text("kanban/basic.md"))
        let m = KanbanBoardModel(doc: doc)
        m.readOnly = true
        let vm = try #require(m.lanes.first?.cards.first)
        m.toggle(vm)
        #expect(doc.applies == 1)
        let again = try #require(m.lanes.first?.cards.first)
        m.moveCard(key: again.id, toLane: 1, toIndex: 0)
        #expect(doc.applies == 2)
    }

    @Test("the same board in Edit does edit (the guard is the mode)")
    func kanbanEditEdits() throws {
        let doc = CountingText(try Fixtures.text("kanban/basic.md"))
        let m = KanbanBoardModel(doc: doc)
        m.readOnly = false
        if let vm = m.lanes.first?.cards.first { m.toggle(vm) }
        #expect(doc.applies == 1)
    }

    @Test("a canvas in Reading never emits an edit")
    func canvasReadingNeverEdits() throws {
        let text = try Fixtures.text("canvas/obsidian.canvas")
        let doc = CountingText(text)
        let m = CanvasBoardModel(doc: doc)
        m.readOnly = true
        #expect(!m.isEditable)
        let ids = m.nodes.map(\.id)
        for id in ids.prefix(4) {
            m.select([id])
            for k in Self.everyKey { _ = m.handleKey(k) }
        }
        m.addText(at: CGPoint(x: 10, y: 10))
        m.select(ids)
        m.deleteSelection()
        #expect(doc.applies == 0 && doc.undos == 0)
        #expect(doc.text == text)
    }

    @Test("mode keys: i / e in Reading ask for Edit; unhandled Esc / q in Edit go back")
    func modeKeys() {
        #expect(StructuredModeKeys.before(StructuredKey("e"), reading: true) == .edit)
        #expect(StructuredModeKeys.before(StructuredKey("i"), reading: true) == .edit)
        #expect(StructuredModeKeys.before(StructuredKey("e"), reading: false) == nil)
        #expect(StructuredModeKeys.before(StructuredKey("e", meta: true), reading: true) == nil)
        #expect(StructuredModeKeys.after(StructuredKey("Escape"), reading: false, handled: false) == .reading)
        #expect(StructuredModeKeys.after(StructuredKey("q"), reading: false, handled: false) == .reading)
        // Something selected / a filter open: the board consumed Esc.
        #expect(StructuredModeKeys.after(StructuredKey("Escape"), reading: false, handled: true) == nil)
        #expect(StructuredModeKeys.after(StructuredKey("Escape"), reading: true, handled: false) == nil)
    }

    @Test("edit views per kind")
    func editViews() {
        #expect(NoteViewMode.editView(for: .kanban, markdown: .live) == .board)
        #expect(NoteViewMode.editView(for: .canvas, markdown: .live) == .canvas)
        #expect(NoteViewMode.editView(for: .markdown, markdown: .source) == .source)
        #expect(NoteViewMode.board.isStructuredEdit && !NoteViewMode.reading.isStructuredEdit)
    }

    @Test("opening for edit: a new canvas / board opens in its Edit view, never in Source")
    func openViews() {
        // `a plan.canvas`, `i` on an explorer entry, "open notes in: edit".
        #expect(NoteViewMode.openView(for: .canvas, edit: true, markdown: .live) == .canvas)
        #expect(NoteViewMode.openView(for: .kanban, edit: true, markdown: .source) == .board)
        #expect(!NoteViewMode.openView(for: .canvas, edit: true, markdown: .source).isEditing)
        #expect(NoteViewMode.openView(for: .markdown, edit: true, markdown: .source) == .source)
        for kind in [NoteKind.markdown, .kanban, .canvas] {
            #expect(NoteViewMode.openView(for: kind, edit: false, markdown: .live) == .reading)
        }
    }
}

@Suite("Mini canvas / board, kind glyphs")
struct StructuredMiniTests {
    @Test("canvas mini: nodes, groups first, edges, file titles, bounds")
    func canvasMini() throws {
        let mini = try #require(CanvasMini.make(try Fixtures.text("canvas/obsidian.canvas")))
        #expect(!mini.nodes.isEmpty)
        if let firstNonGroup = mini.nodes.firstIndex(where: { $0.type != .group }),
           let lastGroup = mini.nodes.lastIndex(where: { $0.type == .group }) {
            #expect(lastGroup < firstNonGroup)
        }
        for n in mini.nodes { #expect(mini.bounds.contains(CGPoint(x: n.rect.midX, y: n.rect.midY))) }
        for n in mini.nodes where n.type == .file { #expect(!n.title.contains("/") && !n.title.hasSuffix(".md")) }
        #expect(mini.hiddenNodes == 0)
        #expect(CanvasMini.make("not json") == nil)
    }

    @Test("huge canvases are capped")
    func caps() {
        var nodes: [String] = []
        var edges: [String] = []
        for i in 0..<400 {
            nodes.append(##"{"id":"n\##(i)","type":"text","text":"# Node \##(i)\nbody","x":\##(i * 10),"y":0,"width":100,"height":60}"##)
            if i > 0 { edges.append(#"{"id":"e\#(i)","fromNode":"n\#(i - 1)","toNode":"n\#(i)"}"#) }
        }
        let text = #"{"nodes":[\#(nodes.joined(separator: ","))],"edges":[\#(edges.joined(separator: ","))]}"#
        let mini = CanvasMini.make(text)!
        #expect(mini.nodes.count == CanvasMini.maxNodes)
        #expect(mini.hiddenNodes == 400 - CanvasMini.maxNodes)
        #expect(mini.edges.count <= CanvasMini.maxEdges)
        #expect(mini.nodes.first?.lines.first == "Node 0" || mini.nodes.first?.lines.isEmpty == false)
    }

    @Test("fit: the canvas fits the box, centred, never enlarged")
    func fit() {
        let (s, o) = CanvasMini.fit(CGRect(x: -100, y: -50, width: 1000, height: 500), into: CGSize(width: 300, height: 300), padding: 10)
        #expect(abs(s - 0.28) < 1e-9)
        let minX = -100 * s + o.x, maxX = 900 * s + o.x
        #expect(abs(minX - 10) < 1e-9 && abs(maxX - 290) < 1e-9)
        let small = CanvasMini.fit(CGRect(x: 0, y: 0, width: 10, height: 10), into: CGSize(width: 300, height: 300))
        #expect(small.scale == 1)
    }

    @Test("plain lines strip markdown")
    func plain() {
        #expect(CanvasMini.plainLines("# Title\n\n- [ ] task **bold** [link](x.md)\n```\ncode", max: 4) == ["Title", "☐ task bold link", "code"])
    }

    @Test("kanban mini: lanes and first cards")
    func kanbanMini() throws {
        let text = try Fixtures.text("kanban/basic.md")
        let mini = KanbanMini.make(text, maxLanes: 6, cardsPerLane: 2)
        let board = Kanban.parse(text)
        #expect(mini.lanes.count == min(6, board.lanes.count))
        for (l, lane) in zip(mini.lanes, board.lanes) {
            #expect(l.title == lane.title && l.count == lane.cards.count && l.cards.count == min(2, lane.cards.count))
        }
        #expect(StructuredMini.make(path: "b.md", text: text)?.kind == .kanban)
        #expect(StructuredMini.make(path: "a.md", text: "# plain") == nil)
    }

    @Test("kind glyphs and the same-title suffix")
    func kinds() {
        #expect(NoteKind.canvas.symbol == "rectangle.3.group")
        #expect(NoteKind.kanban.symbol == "rectangle.split.3x1")
        #expect(NoteKind.markdown.symbol == "doc.text")
        let names = NoteKind.disambiguated([("test", .markdown), ("test", .canvas), ("plan", .kanban), ("Test", .kanban)])
        #expect(names == ["test · note", "test · canvas", "plan", "Test · board"])
        #expect(NoteKind.disambiguated([("a", .markdown), ("a", .markdown)]) == ["a", "a"])
    }

    // MARK: - `-` always opens the explorer (SPEC-PARTE2 §5b)

    @Test("a focused canvas leaves `-` to the shell, in Reading and Edit, selected or not")
    @MainActor
    func canvasLeavesMinus() throws {
        let m = CanvasBoardModel(doc: CountingText(try Fixtures.text("canvas/obsidian.canvas")))
        for reading in [true, false] {
            m.readOnly = reading
            for sel in [[], [m.nodes[0].id]] {
                m.select(sel)
                let before = m.viewport
                #expect(m.handleKey(StructuredKey("-")) == false, "reading=\(reading) sel=\(sel.count)")
                #expect(m.viewport == before, "- must not zoom")
                #expect(StructuredModeKeys.before(StructuredKey("-"), reading: reading) == nil)
                #expect(StructuredModeKeys.after(StructuredKey("-"), reading: reading, handled: false) == nil)
            }
        }
        // …while `_` and `zo` zoom out, `+` and `zi` zoom in.
        m.readOnly = true
        let z0 = m.viewport.zoom
        #expect(m.handleKey(StructuredKey("+")))
        #expect(m.viewport.zoom > z0)
        #expect(m.handleKey(StructuredKey("z")))
        #expect(m.handleKey(StructuredKey("o")))
        #expect(m.handleKey(StructuredKey("_")))
        #expect(m.viewport.zoom < z0 * 1.01)
    }

    @Test("a focused board leaves `-` to the shell too")
    @MainActor
    func boardLeavesMinus() throws {
        let m = KanbanBoardModel(doc: CountingText(try Fixtures.text("kanban/basic.md")))
        for reading in [true, false] {
            m.readOnly = reading
            #expect(m.handleKey(StructuredKey("-")) == false, "reading=\(reading)")
        }
    }

    @Test("the shell maps `-` to the explorer in the contexts a structured note sits in")
    @MainActor
    func shellMinusOpensExplorer() {
        for ctx in [ShellKeymap.Context.reader, .preview] {
            var map = ShellKeymap()
            #expect(map.feed(.char("-"), context: ctx, now: 0) == .explore)
        }
    }
}
