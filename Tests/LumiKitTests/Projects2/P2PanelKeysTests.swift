import Foundation
import Testing
@testable import LumiKit

/// LUMI-241: with the panel focused the keyboard continues from the
/// property rows into the body (scroll), and `J`/`K` hop between them.
@MainActor
@Suite("Projects v2 panel keys (LUMI-241, LUMI-242 layer)")
struct P2PanelKeysTests {
    static func open() async throws -> (P2ViewModel, () -> [P2PanelScroll]) {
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
        var log: [P2PanelScroll] = []
        vm.panelScroller = { log.append($0) }
        vm.openPanel()
        return (vm, { log })
    }

    @Test("j walks the property rows, then enters the body and scrolls it")
    func jEntersBody() async throws {
        let (vm, log) = try await Self.open()
        let n = vm.panelFields.count
        #expect(n >= 2 && vm.panelFocused && !vm.panelInBody)
        for _ in 0..<(n - 1) { #expect(vm.handleKey("j")) }
        #expect(vm.panelField == n - 1 && !vm.panelInBody)
        #expect(vm.handleKey("j"))
        #expect(vm.panelInBody && log().isEmpty)
        #expect(vm.handleKey("j"))
        #expect(log() == [.lines(1)])
        #expect(vm.handleKey("k"))
        #expect(vm.handleKey("<C-d>"))
        #expect(vm.handleKey("<C-u>"))
        #expect(vm.handleKey("G"))
        #expect(log() == [.lines(1), .lines(-1), .half(1), .half(-1), .bottom])
    }

    @Test("J enters the body, K returns to the rows; Esc still closes")
    func hop() async throws {
        let (vm, _) = try await Self.open()
        #expect(vm.handleKey("J"))
        #expect(vm.panelInBody)
        #expect(vm.handleKey("K"))
        #expect(!vm.panelInBody)
        #expect(vm.handleKey("<Esc>"))
        #expect(!vm.panelOpen && !vm.panelInBody)
    }

    @Test("J/K stay the board's card moves while the board has focus")
    func boardKeepsJK() async throws {
        let (vm, _) = try await Self.open()
        vm.resolve("<Tab>")   // reset chord
        let r = vm.resolve("J")
        #expect(r?.command == "panel.body")
        vm.panelFocusedForTest(false)
        #expect(vm.resolve("J")?.command == "board.card.move")
    }

    @Test("a body checkbox (click or hint) advances that task on the issue note and reloads the body")
    func taskToggle() async throws {
        let (vm, _) = try await Self.open()
        let mem = try #require(vm.backend as? MemoryProjectBackend)
        let path = try #require(vm.panelPath)
        let note = "---\ntitle: x\n---\n# O que conferir\n\n- [ ] um\n- [ ] dois\n"
        mem.texts[path] = note
        vm.panelBody = ProjectText.stripFrontmatter(note)
        vm.togglePanelTask(1)
        for _ in 0..<50 where mem.texts[path] == note { try await Task.sleep(nanoseconds: 20_000_000) }
        let after = try #require(mem.texts[path])
        #expect(after.contains("- [ ] um") && !after.contains("- [ ] dois"), Comment(rawValue: after))
        #expect(vm.panelBody.contains("- [ ] um") && !vm.panelBody.contains("- [ ] dois"))
    }

    @Test("hint layer follows the focus")
    func layer() async throws {
        let (vm, _) = try await Self.open()
        #expect(vm.hintLayer == .panel)
        vm.panelFocusedForTest(false)
        #expect(vm.hintLayer == .window)
        vm.closePanel()
        #expect(vm.hintLayer == .window)
    }
}

extension P2ViewModel {
    func panelFocusedForTest(_ v: Bool) { panelFocused = v }
}
