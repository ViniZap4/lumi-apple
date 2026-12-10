#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The projects v2 views, offscreen (no window, nothing takes focus): a
/// fixture copy of a small model-2 book (Tests/LumiUITests/Fixtures/p2book)
/// reads as Lista, Quadro and Árvore; PNGs land in `LUMI_RENDER_DIR`.
@Suite("Projects v2 views (offscreen)", .serialized)
@MainActor
struct P2ProjectRenderTests {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/p2book")

    static func texts() -> [String: String] {
        var out: [String: String] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "md" else { continue }
            let rel = String(u.path.dropFirst(dir.path.count + 1))
            out[rel] = try? String(contentsOf: u, encoding: .utf8)
        }
        return out
    }

    static func model(scope: String) async throws -> P2ViewModel {
        let yaml = try String(contentsOf: dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        let cfg = P2Config.parseYAML(yaml)
        #expect(cfg.isModel2)
        let mem = MemoryProjectBackend(texts: texts(), today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: scope, config: cfg)
        await vm.reload()
        return vm
    }

    static func host(_ vm: P2ViewModel, theme: LumiTheme) -> NSHostingView<some View> {
        let size = NSSize(width: 980, height: 620)
        let root = P2ProjectView(model: vm)
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .environment(\.lumiMotionPolicy, .reduced)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        h.frame = NSRect(origin: .zero, size: size)
        return h
    }

    static func settle(_ v: NSView) {
        v.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        v.layoutSubtreeIfNeeded()
    }

    static func png(_ v: NSView, _ name: String) throws {
        guard let d = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] else { return }
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: d).appendingPathComponent(name + ".png"))
    }

    @Test("Lista, Quadro and Árvore of the overview render the fixture book", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func views(theme: LumiTheme) async throws {
        let vm = try await Self.model(scope: "Projetos/Visão geral.md")
        #expect(vm.isOverview)
        let tag = theme.tokens.isDark ? "dark" : "light"
        let h = Self.host(vm, theme: theme)

        // Lista, grouped by status: headers and rows.
        #expect(vm.lines.contains { $0.row != nil })
        Self.settle(h)
        try Self.png(h, "p2-list-\(tag)")

        // Quadro: a column per status, cards by rank.
        vm.setView(.board)
        #expect(!vm.columns.isEmpty)
        #expect(vm.columns.flatMap(\.rows).count > 3)
        Self.settle(h)
        try Self.png(h, "p2-board-\(tag)")

        // Árvore: the epic with its children, indented.
        vm.setView(.tree)
        #expect(vm.lines.contains { $0.depth > 0 })
        Self.settle(h)
        try Self.png(h, "p2-tree-\(tag)")

        // Group by project (`s g`), capture line open.
        vm.setView(.list)
        vm.query = ""
        vm.resolve("s"); vm.resolve("g")
        vm.beginCapture(child: false)
        vm.capture = "!bug p2 +lumi-apple um título"
        Self.settle(h)
        try Self.png(h, "p2-capture-\(tag)")
    }

    @Test("a project scope lists only its issues; keys move the cursor and switch views")
    func scoped() async throws {
        let vm = try await Self.model(scope: "Projetos/lumi-apple.md")
        #expect(!vm.isOverview)
        let rows = vm.lines.compactMap { $0.row }
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.projects.contains("Projetos/lumi-apple.md") })
        let first = vm.cursorPath
        #expect(vm.handleKey("j"))
        #expect(vm.cursorPath != first || rows.count == 1)
        #expect(vm.handleKey("2"))
        #expect(vm.view == .board)
        // On the board a lone digit waits for a motion (`3l`), then takes
        // the tab (SPEC-QUADRO-VIVO §12).
        #expect(vm.handleKey("3"))
        // The tab lands after the chord timeout (800 ms) on the main actor;
        // poll so a busy full run does not race a fixed sleep.
        let deadline = Date().addingTimeInterval(30)
        while vm.view != .tree, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        #expect(vm.view == .tree)
        // A shell chord is never consumed: Space leader, panes, palette.
        #expect(!vm.handleKey("<Space>"))
        // `<C-w>` is held for `<C-w> P`; a key that is not the view's is
        // replayed whole to the shell.
        var replayed: [String] = []
        vm.onReplay = { replayed = $0 }
        #expect(vm.handleKey("<C-w>"))
        #expect(vm.handleKey("="))
        #expect(replayed == ["<C-w>", "="], "got \(replayed)")
    }
}
#endif
