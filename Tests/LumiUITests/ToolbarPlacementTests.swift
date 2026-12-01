#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing

/// The shell's window toolbar (App `ShellMain`): the explorer button and
/// the breadcrumb on the left, the note actions and the sync dot on the
/// right. The window hides its title (`.hiddenTitleBar`), and with no
/// title `.primaryAction` is laid out right after `.navigation` — every
/// item packed on the left (owner report, 2026-12-01). A flexible
/// `ToolbarSpacer` before an `.automatic` item puts it on the trailing
/// edge. Offscreen: the window is never ordered in.
@Suite("Window toolbar placement (offscreen)", .serialized)
@MainActor
struct ToolbarPlacementTests {
    struct Bar: View {
        let spacer: Bool
        var body: some View {
            Color.clear.frame(width: 900, height: 300)
                .toolbar {
                    ToolbarItem(placement: .navigation) { Text("explorer / book / note") }
                    if spacer {
                        ToolbarSpacer(.flexible)
                        ToolbarItem(placement: .automatic) { Text("actions · sync") }
                    } else {
                        ToolbarItem(placement: .primaryAction) { Text("actions · sync") }
                    }
                }
        }
    }

    /// Window-x of the toolbar items' hosted views, in toolbar order.
    private func itemXs(spacer: Bool) -> [CGFloat] {
        _ = NSApplication.shared
        let hc = NSHostingController(rootView: Bar(spacer: spacer))
        hc.sceneBridgingOptions = [.toolbars]
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 300),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.contentViewController = hc
        for _ in 0..<20 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            w.contentView?.layoutSubtreeIfNeeded()
        }
        defer { w.close() }
        return (w.toolbar?.items ?? []).compactMap { item in
            guard let v = item.view ?? findHosted(for: item, in: w) else { return nil }
            return v.convert(v.bounds, to: nil).minX
        }
    }

    /// SwiftUI items have no `view`; find their viewer by identifier order.
    private func findHosted(for item: NSToolbarItem, in w: NSWindow) -> NSView? {
        guard !(item.itemIdentifier == .flexibleSpace), let frame = w.contentView?.superview else { return nil }
        var viewers: [NSView] = []
        func walk(_ v: NSView) {
            if String(describing: type(of: v)).hasPrefix("ToolbarItemHostingView") { viewers.append(v) }
            v.subviews.forEach(walk)
        }
        walk(frame)
        let hosted = (w.toolbar?.items ?? []).filter { $0.itemIdentifier != .flexibleSpace }
        guard let i = hosted.firstIndex(where: { $0 === item }) else { return nil }
        let sorted = viewers.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        return i < sorted.count ? sorted[i] : nil
    }

    @Test("with the title hidden, the actions sit on the trailing edge")
    func actionsTrailing() {
        let xs = itemXs(spacer: true)
        #expect(xs.count == 2)
        // Left group near the traffic lights, actions past the middle.
        #expect((xs.first ?? 999) < 200)
        #expect((xs.last ?? 0) > 600)
    }
}
#endif
