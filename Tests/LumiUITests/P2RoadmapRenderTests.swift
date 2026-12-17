#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// SPEC-NAVEGACAO-PROJETOS N4 / N5, offscreen (no window shown, nothing
/// takes focus), Reduce Motion on: the Roadmap with its cursor bar, `f`
/// labels on every bar and on the bar's controls, the grouping picker,
/// a folded Lista header and the narrow menu chip.
@Suite("Projects v2 N4 Roadmap and N5 polish (offscreen)", .serialized)
@MainActor
struct P2RoadmapRenderTests {
    static func model() async throws -> P2ViewModel {
        var texts = P2ProjectRenderTests.texts()
        let epic = "Issues/LUMI-11 Projetos v2.md"
        texts[epic] = texts[epic]!.replacingOccurrences(of: "rank: \"n\"\n", with: "rank: \"n\"\nstart: 2026-12-02\ndue: 2026-12-20\n")
        let bug = "Issues/LUMI-94 swift test completo estoura o tempo nas suítes de render.md"
        texts[bug] = texts[bug]!.replacingOccurrences(of: "lumi: issue\n", with: "lumi: issue\nstart: 2026-12-08\ndue: 2026-12-10\n")
        let yaml = try String(contentsOf: P2ProjectRenderTests.dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/lumi-apple.md", config: cfg)
        vm.onceStore = nil
        await vm.reload()
        return vm
    }

    static func host(_ vm: P2ViewModel, bag: HintTargetsRenderTests.Bag, width: CGFloat = 980, narrow: Bool = false) -> NSHostingView<some View> {
        let size = NSSize(width: width, height: 560)
        let root = P2ProjectView(model: vm, narrow: narrow)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.colorScheme, .dark)
            .environment(\.lumiMotionPolicy, .reduced)
            .environment(\.lumiHints, HintTargetsRenderTests.registrar(bag))
            .coordinateSpace(.named("hint.test"))
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        h.appearance = NSAppearance(named: .darkAqua)
        h.frame = NSRect(origin: .zero, size: size)
        return h
    }

    static func window(_ h: NSView) -> NSWindow {
        let win = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        return win
    }

    @Test("Roadmap: bars with a visible cursor on load, an f label per bar, j moves it, Tab opens the panel")
    func roadmap() async throws {
        let vm = try await Self.model()
        let bag = HintTargetsRenderTests.Bag()
        let h = Self.host(vm, bag: bag)
        let win = Self.window(h)
        _ = win
        #expect(vm.handleKey("5"))
        await vm.loadRoadmap()
        #expect(vm.view == .roadmap && vm.roadBars.count >= 2)
        #expect(vm.cursorPath == vm.roadBars.first?.path, "a visible cursor on load")
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n4-roadmap")
        let id = ObjectIdentifier(vm).hashValue
        for b in vm.roadBars { #expect(bag.actions["p2.\(id).bar.\(b.path)"] != nil, "f reaches \(b.title)") }
        for v in P2ViewID.allCases { #expect(bag.actions["p2.\(id).view.\(v.rawValue)"] != nil, "f reaches the \(v) label") }
        // the hint action moves the cursor, keys keep working (no focus loss)
        bag.actions["p2.\(id).bar.\(vm.roadBars[1].path)"]?()
        #expect(vm.cursorPath == vm.roadBars[1].path && !vm.panelFocused)
        vm.handleKey("k")
        #expect(vm.cursorPath == vm.roadBars[0].path)
        vm.click(vm.roadBars.first { $0.kind == .issue }!.path)
        #expect(vm.handleKey("<Tab>"))
        #expect(vm.panelOpen)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n4-roadmap-panel")
        vm.handleKey("<Esc>")
        vm.handleKey("-")
        P2ProjectRenderTests.settle(h)
        #expect(vm.roadZoom == .months)
    }

    @Test("N5: the grouping picker, a folded Lista header and the narrow menu chip")
    func polish() async throws {
        let vm = try await Self.model()
        let bag = HintTargetsRenderTests.Bag()
        let h = Self.host(vm, bag: bag)
        let win = Self.window(h)
        _ = win
        vm.setView(.list)
        vm.handleKey("s"); vm.handleKey("g")
        #expect(vm.groupPicker != nil)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n5-group-picker")
        let id = ObjectIdentifier(vm).hashValue
        #expect(bag.actions["p2.\(id).group.pick.0"] != nil)
        vm.handleKey("<Esc>")
        vm.handleKey("h")
        #expect(vm.cursorPath?.hasPrefix("h:") == true)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n5-list-folded")

        let bag2 = HintTargetsRenderTests.Bag()
        let narrow = Self.host(vm, bag: bag2, width: 560, narrow: true)
        let win2 = Self.window(narrow)
        _ = win2
        P2ProjectRenderTests.settle(narrow)
        try P2ProjectRenderTests.png(narrow, "n5-narrow-chip")
        let chip = try #require(bag2.actions["p2.\(id).views"], "the chip has an f label")
        #expect(bag2.actions["p2.\(id).view.board"] == nil, "the six labels folded into the chip")
        chip()
        #expect(vm.viewPicker != nil)
    }
}
#endif
