#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
@testable import LumiUI

/// The shell's window toolbar (App `ShellMain`): the explorer button and
/// the breadcrumb on the left, after the traffic lights; the note actions
/// and the sync dot on the right. The window hides its title
/// (`.hiddenTitleBar`), and with no title `.primaryAction` is laid out
/// right after `.navigation` — every item packed on the left (owner
/// report, 2026-12-01). A flexible `ToolbarSpacer` before an `.automatic`
/// item puts it on the trailing edge. Items AppKit lays out while the
/// lights are hidden stay under them (x ≈ 0) once they come back; the
/// leading item's `clearsTrafficLights()` pads its content past them.
/// Offscreen: the window is never ordered in.
@Suite("Window toolbar placement (offscreen)", .serialized)
@MainActor
struct ToolbarPlacementTests {
    @Observable @MainActor final class Model { var on = true }

    /// Window-x of a view's content (AppKit), captured after layout.
    final class Box { var minX: CGFloat = .nan }
    struct Marker: NSViewRepresentable {
        let box: Box
        func makeNSView(context: Context) -> MarkerView { let v = MarkerView(); v.box = box; return v }
        func updateNSView(_ v: MarkerView, context: Context) { v.box = box }
    }
    final class MarkerView: NSView {
        var box: Box?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func record() { box?.minX = convert(bounds, to: nil).minX }
    }

    struct Bar: View {
        let model: Model
        let leading: Box
        let trailing: Box
        var body: some View {
            Color.clear.frame(width: 900, height: 300)
                .toolbar {
                    if model.on {
                        ToolbarItem(placement: .navigation) {
                            Text("explorer / book / note")
                                .background(Marker(box: leading))
                                .padding(.horizontal, 6)
                                .clearsTrafficLights()
                        }
                        ToolbarSpacer(.flexible)
                        ToolbarItem(placement: .automatic) {
                            Text("actions · sync").background(Marker(box: trailing))
                        }
                    }
                }
        }
    }

    private struct Harness {
        let window: NSWindow
        let model: Model
        let leading = Box()
        let trailing = Box()
    }

    private func makeWindow() -> Harness {
        _ = NSApplication.shared
        let model = Model()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 300),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        let h = Harness(window: w, model: model)
        let hc = NSHostingController(rootView: Bar(model: model, leading: h.leading, trailing: h.trailing))
        hc.sceneBridgingOptions = [.toolbars]
        w.isReleasedWhenClosed = false
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.contentViewController = hc
        pump(h)
        return h
    }

    private func pump(_ h: Harness) {
        for _ in 0..<25 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            h.window.contentView?.layoutSubtreeIfNeeded()
            h.window.contentView?.superview?.layoutSubtreeIfNeeded()
        }
        func walk(_ v: NSView) {
            (v as? MarkerView)?.record()
            v.subviews.forEach(walk)
        }
        if let frame = h.window.contentView?.superview { walk(frame) }
    }

    private func zoomMaxX(_ w: NSWindow) -> CGFloat {
        let z = w.standardWindowButton(.zoomButton)!
        return z.convert(z.bounds, to: nil).maxX
    }

    @Test("the leading item starts after the traffic lights; the actions sit on the trailing edge")
    func leadingAfterLightsActionsTrailing() {
        let h = makeWindow()
        defer { h.window.close() }
        let zoom = zoomMaxX(h.window)
        #expect(zoom > 40)
        #expect(h.leading.minX >= zoom + 8, "leading \(h.leading.minX) vs zoom \(zoom)")
        // Actions past the middle, the leading group well left of them.
        #expect(h.trailing.minX > 600)
        #expect(h.leading.minX < 200)
    }

    @Test("items laid out while the lights were hidden still clear them once they come back")
    func clearsLightsAfterHiddenRelayout() {
        let h = makeWindow()
        defer { h.window.close() }
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for b in buttons { h.window.standardWindowButton(b)?.isHidden = true }
        h.model.on = false
        pump(h)
        h.model.on = true
        pump(h)
        for b in buttons { h.window.standardWindowButton(b)?.isHidden = false }
        pump(h)
        let zoom = zoomMaxX(h.window)
        #expect(h.leading.minX >= zoom + 8, "leading \(h.leading.minX) vs zoom \(zoom)")
    }

    @Test("no lights (full screen, hidden): no inset")
    func noLightsNoInset() {
        let h = makeWindow()
        defer { h.window.close() }
        #expect(TrafficLights.leadingInset(in: h.window) == zoomMaxX(h.window) + TrafficLights.gap)
        h.window.standardWindowButton(.zoomButton)?.isHidden = true
        #expect(TrafficLights.leadingInset(in: h.window) == 0)
        #expect(TrafficLights.leadingInset(in: nil) == 0)
    }
}
#endif
