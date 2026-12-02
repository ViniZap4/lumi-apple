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

    /// The real strip over a page whose text runs under the title bar.
    struct StripHost: View {
        let reveal: Reveal
        let height: CGFloat
        var body: some View {
            Reader()
                .frame(minWidth: 700, minHeight: 400)
                .ignoresSafeArea(.container, edges: .top)
                .overlay(alignment: .top) {
                    ZenRevealStrip(isRevealed: reveal.on, height: height, animation: nil)
                        .ignoresSafeArea(edges: .top)
                }
                // Reference swatch: the theme background as the page
                // draws it (the shell's chrome colour).
                .overlay(alignment: .bottomTrailing) {
                    LumiTheme.tokyoNight.tokens.background.frame(width: 60, height: 40)
                }
                .environment(\.theme, LumiTheme.tokyoNight.tokens)
        }
    }

    /// Owner report, 2026-12-01: the revealed strip was transparent, the
    /// note scrolled visibly behind the lights and the dock. Revealed, it
    /// is opaque chrome (theme background, hairline under it) over the
    /// whole width; hidden, the page shows through untouched; it never
    /// moves the page.
    @Test("revealed strip is opaque chrome with a hairline; hidden it is not there")
    func revealedStripIsOpaque() throws {
        _ = NSApplication.shared
        let reveal = Reveal()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        let titlebar = w.frame.height - w.contentLayoutRect.maxY
        let height = ZenRevealStrip.height(titlebar: titlebar)
        #expect(height >= titlebar && height >= 28)
        let hc = NSHostingController(rootView: StripHost(reveal: reveal, height: height))
        w.contentViewController = hc
        defer { w.close() }
        ZenWindowSurface.apply(true, to: w)
        pump(w)
        let root = try #require(w.contentView?.superview)
        let scroll = try #require(find(NSScrollView.self, in: root))
        let scrollTop = scroll.convert(scroll.bounds, to: nil).maxY

        func near(_ a: NSColor, _ b: NSColor, _ tol: CGFloat) -> Bool {
            abs(a.redComponent - b.redComponent) < tol && abs(a.greenComponent - b.greenComponent) < tol
                && abs(a.blueComponent - b.blueComponent) < tol
        }
        func snapshot() throws -> NSBitmapImageRep {
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            return rep
        }
        func color(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> NSColor? {
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            return rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
        }
        // Share of the band (past the traffic lights, above the hairline)
        // that is exactly `ref`.
        func share(_ rep: NSBitmapImageRep, of ref: NSColor) -> Double {
            var total = 0, same = 0
            var y: CGFloat = 2
            while y < height - 2 {
                var x: CGFloat = 100
                while x < root.bounds.width - 20 {
                    if let c = color(rep, x, y) {
                        total += 1
                        if near(c, ref, 0.004) { same += 1 }
                    }
                    x += 2
                }
                y += 1
            }
            return total > 0 ? Double(same) / Double(total) : 0
        }

        // Revealed: the band is one opaque colour, the theme's chrome.
        reveal.on = true
        pump(w)
        let shown = try snapshot()
        try png(root, "zen-strip-revealed")
        let chrome = try #require(color(shown, root.bounds.width - 30, height / 2))
        let swatch = try #require(color(shown, root.bounds.width - 30, root.bounds.height - 20))
        #expect(near(chrome, swatch, 0.004), "strip colour \(chrome) is not the theme background \(swatch)")
        let opaque = share(shown, of: chrome)
        #expect(opaque > 0.999, "revealed strip lets the page through (share \(opaque))")
        // The hairline under it (the normal top bar's).
        let line = try #require(color(shown, root.bounds.width / 2, height - 0.25))
        #expect(!near(line, chrome, 0.01), "no hairline under the revealed strip")
        #expect(scroll.convert(scroll.bounds, to: nil).maxY == scrollTop, "the strip moved the page")

        // Hidden: the page's first line shows through the band (no strip),
        // and clicks there reach the page.
        reveal.on = false
        pump(w)
        try png(root, "zen-strip-hidden")
        let through = share(try snapshot(), of: chrome)
        #expect(through < 0.97, "hidden strip still covers the page (share \(through))")
        let probe = CGPoint(x: 300, y: w.frame.height - height / 2)
        let hit = root.hitTest(root.convert(probe, from: nil))
        #expect(hit.map { $0 === scroll || $0.isDescendant(of: scroll) } ?? false, "hidden strip takes clicks: \(String(describing: hit))")
        ZenWindowSurface.apply(false, to: w)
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
