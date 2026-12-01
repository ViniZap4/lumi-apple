import Testing
import Foundation
import LumiKit
@testable import LumiUI

@Suite("Editor tables — Tab/Enter, Space | chords, grid requests")
@MainActor
struct TableEditingTests {
    private let table = "intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nend"

    private func controller(_ text: String, vim: Bool = true) -> (VimController, FakeDocument, FakeSurface) {
        let doc = FakeDocument(text)
        let c = VimController(document: doc, vimEnabled: vim)
        c.bindDocument()
        let surface = FakeSurface(text)
        c.surface = surface
        return (c, doc, surface)
    }

    private func put(_ c: VimController, at needle: String) {
        let loc = (c.buffer.text as NSString).range(of: needle).location
        c.revealUTF16Offset(loc)
    }

    @Test("insert-mode Tab moves to the next cell and re-aligns as one ranged transaction")
    func insertTab() {
        let (c, doc, surface) = controller(table)
        put(c, at: "1 |")
        c.send(.character("i"))
        c.send(.tab)
        #expect(doc.text == "intro\n\n| a   | b   |\n| --- | --- |\n| 1   | 2   |\n\nend")
        #expect(surface.storage as String == doc.text)
        // One local op list, several small hunks — never the whole text.
        #expect(doc.localOps.count == 1)
        #expect(doc.localOps[0].allSatisfy { $0.length < 4 && $0.replacement.count < 6 })
        #expect(c.cursorUTF16Offset == (doc.text as NSString).range(of: "2").location)
        #expect(c.state.mode == .insert)
    }

    @Test("Tab in the last cell appends a row; Enter goes down; Shift-Tab goes back")
    func appendAndMove() {
        let (c, doc, _) = controller(table)
        put(c, at: "2 |")
        c.send(.character("i"))
        c.send(.tab)
        #expect(doc.text.contains("| 1   | 2   |\n|     |     |\n\nend"))
        c.insertTyped("x")
        c.tableKey(.previous)
        // Back on the "2" cell.
        #expect(c.cursorUTF16Offset == (doc.text as NSString).range(of: "2   |").location)
        c.send(.return)
        #expect(doc.text.contains("| x   |     |"))
        #expect(doc.text.components(separatedBy: "\n").filter { $0.hasPrefix("|") }.count == 4)
        // Enter on the last row appends another.
        c.send(.return)
        #expect(doc.text.components(separatedBy: "\n").filter { $0.hasPrefix("|") }.count == 5)
    }

    @Test("normal-mode Tab / Enter keep their vim meaning")
    func normalModeUntouched() {
        let (c, doc, _) = controller(table)
        put(c, at: "1 |")
        c.send(.return)
        #expect(doc.text == table)
        #expect(doc.localOps.isEmpty)
    }

    @Test("outside a table Tab inserts as usual")
    func outsideTable() {
        let (c, doc, _) = controller(table)
        c.send(.character("i"))
        c.send(.tab)
        #expect(doc.text.hasPrefix("\t") || doc.text.hasPrefix(" "))
    }

    @Test("modeless editing: Tab moves between cells")
    func modeless() {
        let (c, doc, surface) = controller(table, vim: false)
        surface.setUserSelection(NSRange(location: (table as NSString).range(of: "1 |").location, length: 0))
        #expect(c.tableKey(.next))
        #expect(doc.text.contains("| 1   | 2   |"))
        #expect(surface.currentSelection.location == (doc.text as NSString).range(of: "2   |").location)
    }

    @Test("Space | chords run table commands; outside a table they do nothing")
    func chords() {
        let (c, doc, _) = controller(table)
        c.applyVimrc(nil)
        put(c, at: "1 |")
        for ch in " |o" { c.send(.character(ch)) }
        #expect(doc.text.contains("| 1   | 2   |\n|     |     |"))
        put(c, at: "b ")
        for ch in " |>" { c.send(.character(ch)) }
        #expect(doc.text.contains("| --- | --: |"))
        for ch in " |D" { c.send(.character(ch)) }
        #expect(!doc.text.contains("| b"))
        let before = doc.text
        c.revealUTF16Offset(0)
        for ch in " |o" { c.send(.character(ch)) }
        #expect(doc.text == before)
    }

    @Test("a grid cell typed into is one undo group; the next gesture starts another")
    func gridUndoGroups() {
        let (c, doc, _) = controller(table)
        let breaks0 = doc.groupBreaks
        let anchor = TableAnchor.offset((table as NSString).range(of: "| a").location)
        c.performTableRequest(TableRequest(anchor: anchor, op: .setCell(.init(row: 1, col: 0), "1x")), undoGroup: "cell")
        let breaks1 = doc.groupBreaks
        c.performTableRequest(TableRequest(anchor: anchor, op: .setCell(.init(row: 1, col: 0), "1xy")), undoGroup: "cell")
        #expect(doc.groupBreaks == breaks1)
        #expect(breaks1 > breaks0)
        #expect(doc.text.contains("| 1xy | 2 |"))
        c.performTableRequest(TableRequest(anchor: anchor, op: .navigate(from: .init(row: 1, col: 0), .next)), undoGroup: nil)
        #expect(doc.groupBreaks > breaks1)
        #expect(doc.text.contains("| 1xy | 2   |"))
    }

    @Test("a remote edit between grid keystrokes is kept and the cursor survives")
    func remoteBetween() {
        let (c, doc, _) = controller(table)
        let anchor = TableAnchor.offset((table as NSString).range(of: "| a").location)
        c.performTableRequest(TableRequest(anchor: anchor, op: .setCell(.init(row: 1, col: 1), "2z")), undoGroup: "cell")
        doc.remote([TextEdit(location: 0, length: 0, replacement: "peer ")])
        #expect(c.buffer.text.hasPrefix("peer intro"))
        let anchor2 = TableAnchor.offset((c.buffer.text as NSString).range(of: "| a").location)
        c.performTableRequest(TableRequest(anchor: anchor2, op: .setCell(.init(row: 1, col: 1), "2zz")), undoGroup: "cell")
        #expect(doc.text == "peer intro\n\n| a | b |\n|---|---|\n| 1 | 2zz |\n\nend")
    }
}
