#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
@testable import LumiUI

/// Modo zen's window surface (owner report, 2026-12-01: "no modo zen não
/// quero essa barra no topo"): the note runs up under the transparent
/// title bar and nothing clips it — no scroll pocket (macOS 26's edge
/// effect band) over the first line; the corner dock overlays the page
/// past the traffic lights. Offscreen: the window is never ordered in.
@Suite("Zen surface (offscreen)", .serialized)
@MainActor
struct ZenSurfaceTests {
    @Observable @MainActor final class Reveal { var on = false }

    struct Reader: NSViewRepresentable {
        func makeNSView(context: Context) -> NSScrollView {
            let s = NSScrollView()
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 2000))
            tv.string = "Main Document Title\n" + (1..<80).map { "line \($0)" }.joined(separator: "\n")
            tv.font = .systemFont(ofSize: 24, weight: .bold)
            tv.textContainerInset = NSSize(width: 24, height: 6)
            s.documentView = tv
            s.hasVerticalScroller = true
            s.automaticallyAdjustsContentInsets = false
            s.contentInsets = NSEdgeInsets()
            return s
        }
        func updateNSView(_ v: NSScrollView, context: Context) {}
    }

    struct Zen: View {
        let reveal: Reveal
        let dockLeading: CGFloat
        var body: some View {
            Reader()
                .frame(minWidth: 700, minHeight: 400)
                .ignoresSafeArea(.container, edges: .top)
                .overlay(alignment: .topLeading) {
                    Text("explorer · book / note · Sair do zen")
                        .padding(.horizontal, 6)
                        .frame(height: 28)
                        .background(Color.gray.opacity(0.2))
                        .padding(.leading, dockLeading)
                        .opacity(reveal.on ? 1 : 0)
                        .ignoresSafeArea(edges: .top)
                }
        }
    }

    private func pump(_ w: NSWindow) {
        for _ in 0..<20 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            w.contentView?.layoutSubtreeIfNeeded()
        }
    }

    private func find<T: NSView>(_ t: T.Type, in v: NSView) -> T? {
        (v as? T) ?? v.subviews.lazy.compactMap { find(t, in: $0) }.first
    }

    @Test("zen on: no pocket over the first line, which sits in the title bar strip; the dock overlays")
    func noStrip() throws {
        _ = NSApplication.shared
        let reveal = Reveal()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        let inset = TrafficLights.leadingInset(in: w, includeTransparent: true)
        let hc = NSHostingController(rootView: Zen(reveal: reveal, dockLeading: inset))
        w.contentViewController = hc
        defer { w.close() }
        pump(w)
        let root = try #require(w.contentView?.superview)
        // The scroll view reaches the window's top edge (under the strip).
        let scroll = try #require(find(NSScrollView.self, in: root))
        let top = scroll.convert(scroll.bounds, to: nil).maxY
        #expect(top >= w.frame.height - 1, "scroll top \(top) vs window \(w.frame.height)")
        if scroll.responds(to: NSSelectorFromString("setAllowedPocketEdges:")) {
            #expect(ZenWindowSurface.pocketCount(in: root) > 0, "AppKit adds a pocket under the title bar")
        }

        ZenWindowSurface.apply(true, to: w)
        pump(w)
        #expect(ZenWindowSurface.pocketCount(in: root) == 0)
        #expect(w.titlebarSeparatorStyle == .none)
        // The first line is drawn inside the title bar strip: nothing
        // pushes it down.
        let tv = try #require(find(NSTextView.self, in: root))
        let firstLine = tv.convert(NSRect(x: 0, y: 0, width: 10, height: 30), to: nil)
        #expect(firstLine.maxY >= w.frame.height - 1)
        try png(root, "zen-hidden")

        // Reveal: the dock fades in over the page, past the lights.
        reveal.on = true
        pump(w)
        #expect(inset >= (w.standardWindowButton(.zoomButton).map { $0.convert($0.bounds, to: nil).maxX } ?? 0))
        #expect(scroll.convert(scroll.bounds, to: nil).maxY >= w.frame.height - 1, "the reveal never pushes the page")
        try png(root, "zen-revealed")

        // Leaving zen restores AppKit's default.
        ZenWindowSurface.apply(false, to: w)
        #expect(w.titlebarSeparatorStyle == .automatic)
    }

    private func png(_ v: NSView, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] else { return }
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
}
#endif
