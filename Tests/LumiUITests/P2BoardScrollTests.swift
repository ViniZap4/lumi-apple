#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The Quadro keeps the focused card visible: j through a long column must
/// scroll the board (one scroller for the flow board, SPEC-QUADRO-VIVO §3;
/// offscreen, nothing takes focus).
@Suite("Projects v2 Quadro scroll (offscreen)", .serialized)
@MainActor
struct P2BoardScrollTests {
    static func model(cards: Int, cols: [String] = ["todo"]) async throws -> P2ViewModel {
        var t = P2ProjectRenderTests.texts()
        for k in t.keys where k.hasPrefix("Issues/") { t[k] = nil }
        for i in 0..<cards {
            let st = cols[i % cols.count]
            t["Issues/LUMI-\(200 + i) Card \(i).md"] = """
            ---
            key: LUMI-\(200 + i)
            lumi: issue
            priority: p2
            projects:
              - "[[lumi-apple]]"
            rank: a\(String(format: "%04d", i))
            status: \(st)
            title: Card \(i)
            type: task
            ---
            # Card \(i)
            """
        }
        let yaml = try String(contentsOf: P2ProjectRenderTests.dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: t, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/Visão geral.md", config: cfg)
        await vm.reload()
        vm.setView(.board)
        return vm
    }

    static func allViews(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(allViews) }

    static func spin(_ v: NSView, _ s: Double = 0.3) {
        v.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(s))
        v.layoutSubtreeIfNeeded()
    }

    @Test("j down a 40-card column keeps the focused card inside the column's visible rect")
    func vertical() async throws {
        let vm = try await Self.model(cards: 40)
        let size = NSSize(width: 1200, height: 700)
        let root = P2ProjectView(model: vm)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.lumiMotionPolicy, .reduced)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        Self.spin(h)
        let scrollers = Self.allViews(h).compactMap { $0 as? NSScrollView }
        print("SCROLLERS", scrollers.map { ($0.frame, $0.documentView?.frame ?? .zero) })
        #expect(vm.columns.contains { $0.rows.count >= 40 })
        for _ in 0..<30 { #expect(vm.handleKey("j")); Self.spin(h, 0.05) }
        Self.spin(h, 0.4)
        // the vertical scroller whose document is tall
        let tall = Self.allViews(h).compactMap { $0 as? NSScrollView }.filter { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 50 }
        print("TALL", tall.map { ($0.frame, $0.documentView?.frame ?? .zero, $0.contentView.bounds) })
        #expect(!tall.isEmpty, "the column must be a bounded scroller")
        let sc = try #require(tall.first)
        let vis = sc.contentView.bounds
        #expect(vis.minY > 0 || sc.documentView?.isFlipped == false, "the column scrolled")
        // The 31st card (index 30) must be in the visible rect.
        let doc = try #require(sc.documentView)
        let y = Self.yOfCard(vm.cursorPath.flatMap { p in vm.columns.first { $0.rows.count >= 40 }?.rows.firstIndex { $0.path == p } } ?? 30, in: doc)
        print("CARD30", y as Any, "VIS", vis)
        let r = try #require(y)
        // the pitch is an estimate (headers, padding): the card's middle is in view
        #expect(r.midY >= vis.minY && r.midY <= vis.maxY)
    }

    @Test("l across columns scrolls the board horizontally to the last column")
    func horizontal() async throws {
        let vm = try await Self.model(cards: 12, cols: ["backlog", "todo", "doing", "done", "blocked", "review"])
        let size = NSSize(width: 520, height: 600)
        let root = P2ProjectView(model: vm)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.lumiMotionPolicy, .reduced)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        Self.spin(h)
        for _ in 0..<(vm.columns.count + 1) { _ = vm.handleKey("l"); Self.spin(h, 0.1) }
        Self.spin(h, 0.4)
        let outer = try #require(Self.allViews(h).compactMap { $0 as? NSScrollView }.first { ($0.documentView?.frame.width ?? 0) > $0.frame.width + 50 })
        let o = outer.contentView.bounds
        let doc = try #require(outer.documentView)
        print("HORIZ", vm.boardCol, vm.columns.count, o, doc.frame)
        #expect(o.maxX >= doc.frame.width - 40, "last column is in view")
    }

    /// The Nth card's frame in document coordinates, from the row pitch.
    static func yOfCard(_ n: Int, in doc: NSView, of count: Int = 40) -> CGRect? {
        let p = doc.frame.height / CGFloat(count)
        return CGRect(x: 0, y: CGFloat(n) * p, width: doc.frame.width, height: p)
    }
}
#endif
