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

    @Test("landing row is the desired height clamped to the column")
    func landing() {
        #expect(P2ViewModel.landingRow(desired: 2, count: 5) == 2)
        #expect(P2ViewModel.landingRow(desired: 4, count: 2) == 1)
        #expect(P2ViewModel.landingRow(desired: 0, count: 3) == 0)
    }

    @Test("h/l land on the same height, not the first card, and coming back restores it")
    func sameHeight() async throws {
        let vm = try await Self.board()
        let cols = vm.columns.enumerated().filter { !$0.element.collapsed && $0.element.rows.count >= 2 }.map(\.offset)
        let first = try #require(cols.first)
        let next = try #require(vm.columns.indices.first { $0 > first && !vm.columns[$0].collapsed && vm.columns[$0].rows.count >= 2 })
        // every column between must be non-empty for a single l to reach it; walk there with l
        vm.click(vm.columns[first].rows[0].path)
        _ = vm.handleKey("j")
        #expect(vm.cursorPath == vm.columns[first].rows[1].path)
        var guardN = 0
        while vm.boardCol != next, guardN < 12 { _ = vm.handleKey("l"); guardN += 1 }
        #expect(vm.boardCol == next)
        #expect(vm.cursorPath == vm.columns[next].rows[1].path, "second card, not the first")
        while vm.boardCol != first, guardN < 24 { _ = vm.handleKey("h"); guardN += 1 }
        #expect(vm.cursorPath == vm.columns[first].rows[1].path)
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
