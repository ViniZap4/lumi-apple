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
