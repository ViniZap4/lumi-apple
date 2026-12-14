import Foundation
import Testing
@testable import LumiKit

@MainActor
@Suite("Projects v2 Quadro — scroll target follows focus")
struct P2BoardScrollTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LumiUITests/Fixtures/p2book")

    @Test("hjkl moves the target to the focused column and card; off the board there is none")
    func targetFollowsFocus() async throws {
        let yaml = try String(contentsOf: Self.dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        var texts: [String: String] = [:]
        let e = FileManager.default.enumerator(at: Self.dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "md" else { continue }
            texts[String(u.path.dropFirst(Self.dir.path.count + 1))] = try? String(contentsOf: u, encoding: .utf8)
        }
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/lumi-apple.md", config: cfg)
        await vm.reload()
        vm.setView(.list)
        #expect(vm.boardScrollTarget == nil)  // Lista
        vm.setView(.board)
        let t = try #require(vm.boardScrollTarget)
        #expect(t.path == vm.cursorPath)
        #expect(t.column == vm.columns[vm.boardCol].id)
        let before = t.column
        _ = vm.handleKey("l")
        if let t2 = vm.boardScrollTarget, vm.columns.count > 1 { #expect(t2.column != before || vm.boardCol == vm.columns.count - 1) }
    }
}

@MainActor
@Suite("Projects v2 Quadro — column moves keep the height; filter opens the backlog")
struct P2BoardNavTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LumiUITests/Fixtures/p2book")

    static func board() async throws -> P2ViewModel {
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
        return vm
    }

    @Test("landing: the remembered card if still there, else the index clamped")
    func landing() async throws {
        let vm = try await Self.board()
        let rows = try #require(vm.columns.first { $0.rows.count >= 2 }).rows
        #expect(P2ViewModel.landingPath(remembered: rows[0].path, rows: rows, fromIndex: 1) == rows[0].path)
        #expect(P2ViewModel.landingPath(remembered: "gone.md", rows: rows, fromIndex: 99) == rows[rows.count - 1].path)
        #expect(P2ViewModel.landingPath(remembered: nil, rows: rows, fromIndex: 0) == rows[0].path)
        #expect(P2ViewModel.landingPath(remembered: nil, rows: [], fromIndex: 0) == nil)
    }

    @Test("each column remembers its last focused card across h/l")
    func perColumnMemory() async throws {
        let vm = try await Self.board()
        func id(_ n: String) -> Int { vm.columns.firstIndex { $0.id == n }! }
        let todo = id("todo"), done = id("done")
        let rt = vm.columns[todo].rows, rd = vm.columns[done].rows
        vm.click(rd[1].path)                                  // done: 2nd card
        for _ in 0..<3 { _ = vm.handleKey("h") }
        #expect(vm.boardCol == todo)
        #expect(vm.cursorPath == rt[0].path, "todo unvisited: index of the 1-card review column, not the sticky row")
        _ = vm.handleKey("j")
        #expect(vm.cursorPath == rt[1].path)
        for _ in 0..<3 { _ = vm.handleKey("l") }
        #expect(vm.cursorPath == rd[1].path, "done returns to the card last focused there")
        _ = vm.handleKey("k")                                 // done[0]
        for _ in 0..<3 { _ = vm.handleKey("h") }
        #expect(vm.cursorPath == rt[1].path, "todo returns to its last card")
        _ = vm.handleKey("g"); _ = vm.handleKey("g")          // todo[0] remembered
        for _ in 0..<3 { _ = vm.handleKey("l") }
        for _ in 0..<3 { _ = vm.handleKey("h") }
        #expect(vm.cursorPath == rt[0].path, "gg updates the memory")
        // the remembered card leaves the column: fall back to the index
        vm.columnMemory[vm.columns[done].id] = "gone.md"
        vm.click(rt[1].path)
        for _ in 0..<3 { _ = vm.handleKey("l") }
        #expect(vm.cursorPath == rd[0].path)
    }

    @Test("a / filter opens the collapsed backlog column and the cursor reaches its matches")
    func filterOpensBacklog() async throws {
        let vm = try await Self.board()
        let backlog = try #require(vm.columns.firstIndex { $0.category == P2Category.backlog && !$0.rows.isEmpty })
        #expect(vm.columns[backlog].collapsed)
        let title = vm.columns[backlog].rows[0].title
        vm.query = title
        vm.rebuild()
        let b = try #require(vm.columns.firstIndex { $0.category == P2Category.backlog })
        #expect(!vm.columns[b].collapsed)
        #expect(vm.columns[b].rows.contains { $0.title == title })
        #expect(vm.cursorPath == vm.columns[b].rows.first { $0.title == title }?.path || vm.boardCol == b)
        vm.query = ""
        vm.rebuild()
        #expect(vm.columns[b].collapsed)
    }
}

