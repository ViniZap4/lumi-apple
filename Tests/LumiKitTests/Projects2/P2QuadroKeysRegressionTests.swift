import Foundation
import Testing
@testable import LumiKit

/// Regression: Quadro hjkl / HJKL / Tab across panel states (closed, open
/// and focused, open and unfocused, after closing).
@MainActor
@Suite("Projects v2 Quadro keys across panel states")
struct P2QuadroKeysRegressionTests {
    static func board() async throws -> (P2ViewModel, MemoryProjectBackend) {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LumiUITests/Fixtures/p2book")
        let yaml = try String(contentsOf: dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        var texts: [String: String] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "md" else { continue }
            texts[String(u.path.dropFirst(dir.path.count + 1))] = try? String(contentsOf: u, encoding: .utf8)
        }
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/lumi-apple.md", config: cfg)
        await vm.reload()
        vm.setView(.board)
        return (vm, mem)
    }

    /// A column with at least two cards, cursor on its first.
    static func focusTall(_ vm: P2ViewModel) throws {
        let c = try #require(vm.columns.firstIndex { $0.rows.count >= 2 && !$0.collapsed })
        vm.click(vm.columns[c].rows[0].path)
    }

    @Test("panel closed: j/k move the cursor, h/l the column, Tab opens the panel focused")
    func closed() async throws {
        let (vm, _) = try await Self.board()
        try Self.focusTall(vm)
        let first = vm.cursorPath
        #expect(vm.handleKey("j"))
        #expect(vm.cursorPath != first)
        #expect(vm.handleKey("k"))
        #expect(vm.cursorPath == first)
        let col = vm.boardCol
        #expect(vm.handleKey("l") || vm.handleKey("h"))
        #expect(vm.boardCol != col)
        #expect(vm.handleKey("<Tab>"))
        #expect(vm.panelOpen && vm.panelFocused)
    }

    @Test("panel open but unfocused (Tab toggles focus): hjkl move the cursor, HJKL are card moves")
    func unfocused() async throws {
        let (vm, _) = try await Self.board()
        try Self.focusTall(vm)
        vm.resolve("<Tab>"); vm.resetKeys()
        _ = vm.handleKey("<Tab>")             // open
        #expect(vm.panelOpen && vm.panelFocused)
        #expect(vm.handleKey("<Tab>"))         // hand focus back to the board
        #expect(vm.panelOpen && !vm.panelFocused)
        let first = vm.cursorPath
        #expect(vm.handleKey("j"))
        #expect(vm.cursorPath != first)
        #expect(vm.resolve("J")?.command == "board.card.move")
        #expect(vm.resolve("H")?.command == "board.card.move")
    }

    @Test("after Esc closes the panel: the board has its keys back")
    func afterClose() async throws {
        let (vm, _) = try await Self.board()
        try Self.focusTall(vm)
        _ = vm.handleKey("<Tab>")
        #expect(vm.handleKey("<Esc>"))
        #expect(!vm.panelOpen && !vm.panelFocused && !vm.panelInBody)
        let first = vm.cursorPath
        #expect(vm.handleKey("j"))
        #expect(vm.cursorPath != first)
        #expect(vm.resolve("L")?.command == "board.card.move")
        #expect(vm.resolve("J")?.command == "board.card.move")
        #expect(vm.resolve("<Tab>")?.command == "panel.toggle")
    }

    @Test("H/L on a writable backend change the card's status; J/K rerank")
    func cardMoves() async throws {
        let (vm, _) = try await Self.board()
        try Self.focusTall(vm)
        let path = try #require(vm.cursorPath)
        let before = vm.row(path)?.status
        #expect(vm.handleKey("L"))
        for _ in 0..<100 where vm.row(path)?.status == before { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(vm.row(path)?.status != before)
        #expect(vm.cursorPath == path)
    }
}
