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

    /// SPEC-NAVEGACAO-PROJETOS N1, Reduce Motion on (the host's policy):
    /// the bar of six, the `v` picker, an "em breve" body and a refused
    /// key all land in place, with the notice and no animation pending.
    @Test("N1: the bar of six, the v picker and an em breve body (Reduce Motion)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func navigation(theme: LumiTheme) async throws {
        let vm = try await Self.model(scope: "Projetos/lumi-apple.md")
        let tag = theme.tokens.isDark ? "dark" : "light"
        let h = Self.host(vm, theme: theme)
        #expect(vm.view == .board)
        Self.settle(h)
        try Self.png(h, "n1-bar-\(tag)")
        #expect(vm.handleKey("v"))
        #expect(vm.viewPicker != nil)
        Self.settle(h)
        try Self.png(h, "n1-view-picker-\(tag)")
        #expect(vm.handleKey("4"))
        #expect(vm.view == .cycle && vm.viewPicker == nil)
        Self.settle(h)
        try Self.png(h, "n1-soon-cycle-\(tag)")
        // a refused key under Reduce Motion: no shake, the notice shows
        vm.setView(.board)
        for _ in 0..<12 { vm.handleKey("h") }
        #expect(vm.notice == L("projects2.edge.first_column"))
        Self.settle(h)
        try Self.png(h, "n1-edge-notice-\(tag)")
    }

    /// SPEC-NAVEGACAO-PROJETOS N2, Reduce Motion on: the panel makes room
    /// in Lista too (§4), the window keys cross body ↔ panel in place, and
    /// full screen refuses `Ctrl-w l` with its notice and no shake.
    @Test("N2: the panel inset in Lista, the window moves and the zoom refusal (Reduce Motion)", arguments: [LumiTheme.tokyoNight])
    func panelAsWindow(theme: LumiTheme) async throws {
        let vm = try await Self.model(scope: "Projetos/lumi-apple.md")
        let h = Self.host(vm, theme: theme)
        vm.setView(.list)
        #expect(vm.handleKey("<Tab>"))
        #expect(vm.panelOpen && vm.panelFocused)
        Self.settle(h)
        #expect(!vm.panelSheet)   // 980 pt: docked at the side
        try Self.png(h, "n2-list-panel")
        #expect(vm.windowMove(.left))   // docked right: h goes back to the body
        #expect(!vm.panelFocused)
        #expect(!vm.windowMove(.left))  // the body's left is a neighbour pane
        #expect(vm.windowMove(.right) && vm.panelFocused)
        vm.setPanelZoom(true)
        let before = vm.refusal.panel
        #expect(vm.windowMove(.right))
        #expect(vm.notice == L("projects2.notice.no_window") && vm.refusal.panel == before &+ 1)
        Self.settle(h)
        try Self.png(h, "n2-zoom-refused")
    }

    @Test("a project scope lists only its issues; keys move the cursor and switch views")
    func scoped() async throws {
        let vm = try await Self.model(scope: "Projetos/lumi-apple.md")
        #expect(!vm.isOverview)
        #expect(vm.view == .board)   // a project opens on the Quadro (§2)
        vm.setView(.list)
        let rows = vm.lines.compactMap { $0.row }
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.projects.contains("Projetos/lumi-apple.md") })
        let first = vm.cursorPath
        #expect(vm.handleKey("j"))
        #expect(vm.cursorPath != first || rows.count == 1)
        // `1`–`6` switch at once in every view (§2, no wait on the Quadro)
        #expect(vm.handleKey("1"))
        #expect(vm.view == .board)
        #expect(vm.handleKey("3"))
        #expect(vm.view == .tree)
        // A shell chord is never consumed: Space leader, panes, palette.
        #expect(!vm.handleKey("<Space>"))
        // `<C-w>` is held for `<C-w> P`; a whole shell chord is handed to
        // the shell.
        var replayed: [String] = []
        vm.onReplay = { replayed = $0 }
        #expect(vm.handleKey("<C-w>"))
        #expect(vm.handleKey("="))
        #expect(replayed == ["<C-w>", "="], "got \(replayed)")
    }
}
#endif
