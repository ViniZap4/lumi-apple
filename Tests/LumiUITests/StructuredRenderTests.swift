#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of the Board and Canvas views (no window, nothing
/// takes focus). PNGs land in `LUMI_RENDER_DIR` when set; the layout
/// assertions run always.
@Suite("Structured views (offscreen)", .serialized)
@MainActor
struct StructuredRenderTests {
    static var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    }

    static func fixture(_ p: String) -> String {
        (try? String(contentsOf: fixtures.appendingPathComponent(p), encoding: .utf8)) ?? ""
    }

    static func host<V: View>(_ view: V, theme: LumiTheme, size: NSSize) -> NSHostingView<some View> {
        let root = view
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        h.frame = NSRect(origin: .zero, size: size)
        return h
    }

    static func settle(_ v: NSView, _ seconds: Double = 0.25) {
        v.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        v.layoutSubtreeIfNeeded()
    }

    static func png(_ v: NSView, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] else { return }
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    @Test("board: focused card (dark) and a drag mid-state (light)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func board(theme: LumiTheme) throws {
        let lt = MemoryLiveText(Self.fixture("kanban/basic.md"))
        let m = KanbanBoardModel(doc: lt)
        m.setCursor(KanbanCursor(lane: 0, card: 1))
        let size = NSSize(width: 1000, height: 560)
        let h = Self.host(KanbanBoardView(model: m, title: "Launch board", status: "2 editing", motion: false, onSource: {}), theme: theme, size: size)
        Self.settle(h)
        // Frames were measured by the layout pass.
        #expect(m.laneFrames.count == 3)
        #expect(m.cardFrames.count == 6)
        let mode = theme.tokens.isDark ? "dark" : "light"
        try Self.png(h, "board-focused-\(mode)")

        // Drag "Review #design tokens" over the second lane, below its card.
        let card = m.lanes[0].cards[1]
        let f = try #require(m.cardFrames[card.id])
        let lane1 = try #require(m.laneFrames[m.lanes[1].id])
        m.beginDrag(.init(kind: .card, key: card.id, fromLane: 0, fromIndex: 1, size: f.size,
                          grab: CGPoint(x: 40, y: 20), location: CGPoint(x: f.minX + 40, y: f.minY + 20)))
        m.updateDrag(to: CGPoint(x: lane1.midX + 30, y: lane1.minY + 140))
        #expect(m.drag?.toLane == 1 && m.drag?.toIndex == 1)
        Self.settle(h)
        try Self.png(h, "board-drag-\(mode)")
        m.endDrag()
        #expect(m.board.lanes[1].cards.map(\.text) == ["Kanban parser", "Review #design tokens @{2026-12-01}"])
        m.setCursor(KanbanCursor(lane: 0, card: 0))
        m.requestDelete(m.lanes[0].cards[0])
        Self.settle(h)
        try Self.png(h, "board-confirm-\(mode)")
    }

    static let metaBoard = """
    ---
    kanban-plugin: board
    lumi-wip:
      Fazendo: 1
    ---

    ## A fazer

    - [ ] Revisar #design tokens @{2026-12-01} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28
    \t- [ ] primeiro passo
    \t- [x] segundo passo
    - [ ] Escrever a [[Comece aqui|introdução]] @{2026-12-03} #p2 @bruno
    - [ ] Card sem metadados

    ## Fazendo

    - [ ] Kanban parser @{2026-12-20} #p3 [est:: 2]
    - [ ] Acima do limite WIP #docs

    ## Feito

    **Complete**
    - [x] Ship v0.1.0 ✅ 2026-11-30

    """

    @Test("board: metadata chips, quiet checkbox, WIP, detail panel (batch 1202)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func boardChips(theme: LumiTheme) throws {
        let lt = MemoryLiveText(Self.metaBoard)
        let m = KanbanBoardModel(doc: lt)
        m.setCursor(KanbanCursor(lane: 0, card: 1))
        let size = NSSize(width: 1180, height: 620)
        let h = Self.host(KanbanBoardView(model: m, title: "Sprint", motion: false, embedded: true)
                              .environment(\.lumiMotionClock, 30), theme: theme, size: size)
        Self.settle(h)
        #expect(m.cardFrames.count == 6)
        #expect(m.laneHeaderFrames.count == 3)
        let mode = theme.tokens.isDark ? "dark" : "light"
        try Self.png(h, "mac-board-chips-\(mode)")
        m.openDetail(m.lanes[0].cards[0])
        Self.settle(h)
        try Self.png(h, "mac-board-detail-\(mode)")
        m.closeDetail()
        // Mid-drag through the board-level gesture path: target from the
        // frames, the ghost under the pointer, the slot in lane 2.
        let d = try #require(m.dragTarget(at: CGPoint(x: (m.cardFrames[m.lanes[0].cards[2].id]?.midX ?? 0), y: (m.cardFrames[m.lanes[0].cards[2].id]?.midY ?? 0))))
        m.beginDrag(d)
        let lane1 = try #require(m.laneFrames[m.lanes[1].id])
        m.updateDrag(to: CGPoint(x: lane1.midX + 20, y: lane1.minY + 60))
        Self.settle(h)
        try Self.png(h, "mac-board-drag-\(mode)")
        #expect(m.drag?.toLane == 1 && m.drag?.toIndex == 0)
        m.endDrag()
        #expect(m.board.lanes[1].cards.first?.text == "Card sem metadados")
        m.startNew(lane: 0, index: m.lanes[0].total)
        Self.settle(h)
        try Self.png(h, "mac-board-quickadd-\(mode)")
        m.cancelEdit()
        m.requestDeleteLane(2)
        Self.settle(h)
        try Self.png(h, "mac-board-lane-delete-\(mode)")
    }

    static let overflowCanvas = """
    {
    	"nodes":[
    		{"id":"f1","type":"file","file":"test.md","x":0,"y":0,"width":360,"height":200},
    		{"id":"f2","type":"file","file":"plan.md","subpath":"#Riscos","x":420,"y":0,"width":320,"height":160},
    		{"id":"t1","type":"text","text":"Um texto curto","x":0,"y":260,"width":250,"height":60},
    		{"id":"t2","type":"text","text":"# Longo\\n\\n- um\\n- dois\\n- três\\n- quatro\\n- cinco\\n- seis\\n- sete","x":420,"y":220,"width":260,"height":140,"color":"5"}
    	],
    	"edges":[{"id":"e1","fromNode":"f1","fromSide":"right","toNode":"f2","toSide":"left"}]
    }
    """

    @Test("canvas: node content clips to its box with a fade; add bar, node bar, marquee (batch 1202)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func canvasClip(theme: LumiTheme) throws {
        let lt = MemoryLiveText(Self.overflowCanvas)
        let m = CanvasBoardModel(doc: lt)
        let long = (1...30).map { "- linha \($0) da nota de teste" }.joined(separator: "\n")
        m.setPreview("test.md", .ok("# test\n\n" + long))
        m.setPreview("plan.md#Riscos", .ok("## Riscos\n\n" + long))
        let size = NSSize(width: 1100, height: 640)
        let h = Self.host(CanvasBoardView(model: m, title: "Canvas", motion: false, embedded: true)
                              .environment(\.lumiMotionClock, 30), theme: theme, size: size)
        Self.settle(h, 0.4)
        // The overflow is measured: the file nodes report hidden content.
        #expect((m.nodeOverflow["f1"] ?? 0) > 100)
        #expect((m.nodeOverflow["t1"] ?? 1) == 0)
        let mode = theme.tokens.isDark ? "dark" : "light"
        try Self.png(h, "mac-canvas-clip-\(mode)")
        m.select(["f1"])
        let inside = CanvasGeometry.toScreen(m.viewport, CGPoint(x: 180, y: 120))
        m.wheel(CanvasGeometry.Wheel(deltaX: 0, deltaY: 160), at: inside)
        #expect((m.nodeScroll["f1"] ?? 0) > 0)
        Self.settle(h)
        try Self.png(h, "mac-canvas-selected-scrolled-\(mode)")
        m.emptyDragSelects = true
        let a = CanvasGeometry.toScreen(m.viewport, CGPoint(x: -40, y: 200))
        m.pointerDown(at: a)
        m.pointerMove(to: CanvasGeometry.toScreen(m.viewport, CGPoint(x: 700, y: 300)))
        Self.settle(h)
        try Self.png(h, "mac-canvas-marquee-\(mode)")
        m.pointerUp()
    }

    @Test("canvas: groups, cards, edges, selection (dark + light)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func canvas(theme: LumiTheme) throws {
        let lt = MemoryLiveText(Self.fixture("canvas/obsidian.canvas"))
        let m = CanvasBoardModel(doc: lt)
        m.setPreview("Projects/Roadmap.md", .ok("# Roadmap\n\n- [x] Kanban board\n- [ ] Canvas view\n- [ ] Hover preview\n\nShip **part 2** by December."))
        m.select(["b1c2d3e4f5a6b7c8"])
        let size = NSSize(width: 1100, height: 680)
        var jumped: Int?
        let h = Self.host(CanvasBoardView(model: m, title: "Launch plan", motion: false, onSource: {}, onSourceAt: { jumped = $0 }), theme: theme, size: size)
        Self.settle(h, 0.4)
        #expect(m.size == CGSize(width: 1100, height: 680))
        #expect(m.viewport.zoom > 0.5)
        let mode = theme.tokens.isDark ? "dark" : "light"
        try Self.png(h, "canvas-\(mode)")
        // Invalid JSON mid-edit (a peer dropped a quote on line 4):
        // pt-BR banner with the position, Abrir Source, Restaurar.
        let ns = lt.read() as NSString
        var lineStart = 0
        for _ in 0..<3 { lineStart = NSMaxRange(ns.lineRange(for: NSRange(location: lineStart, length: 0))) }
        let quote = ns.range(of: "\"", options: [], range: NSRange(location: lineStart, length: ns.length - lineStart))
        lt.remote([TextEdit(location: quote.location, length: 1, replacement: "")])
        Self.settle(h)
        #expect(m.invalid != nil && m.nodes.count == 5)
        #expect(m.invalidLocation != nil && m.canRestoreLastValid)
        #expect(CanvasInvalidBanner.headline(m.invalidLocation).hasPrefix("JSON inválido na linha"))
        try Self.png(h, "canvas-invalid-\(mode)")
        _ = jumped
    }
}
#endif
