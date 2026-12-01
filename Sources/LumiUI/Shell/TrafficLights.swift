#if canImport(AppKit)
import AppKit
import SwiftUI

/// The window's traffic lights (close / minimise / zoom) and the room the
/// chrome leaves for them.
///
/// The shell hides the window title (`.hiddenTitleBar`), so its toolbar's
/// leading item and the zen corner dock sit in the title bar strip next to
/// the lights. AppKit lays toolbar items out around the lights it sees as
/// *visible* at layout time: items laid out while the lights were hidden
/// keep x ≈ 0 under them once they come back, until the next full relayout
/// (owner report, 2026-12-01). Full screen has no lights: no inset.
@MainActor
public enum TrafficLights {
    /// Gap between the zoom button and the first chrome item (AppKit's own
    /// toolbar spacing: zoom maxX 79 → first item at 92).
    public static let gap: CGFloat = 12

    /// Right edge of the zoom button in window coordinates (x from the
    /// left), or nil when the window shows no lights: full screen, a
    /// window without them, or lights hidden.
    public static func zoomMaxX(in window: NSWindow?, includeTransparent: Bool = false) -> CGFloat? {
        guard let window, !isFullScreen(window),
              let zoom = window.standardWindowButton(.zoomButton), zoom.window === window,
              !zoom.isHiddenOrHasHiddenAncestor
        else { return nil }
        if !includeTransparent, zoom.alphaValue < 0.01 { return nil }
        return zoom.convert(zoom.bounds, to: nil).maxX
    }

    /// Where chrome after the lights may start (window x), 0 without them.
    public static func leadingInset(in window: NSWindow?, includeTransparent: Bool = false) -> CGFloat {
        zoomMaxX(in: window, includeTransparent: includeTransparent).map { $0 + gap } ?? 0
    }

    /// Full screen, or the toolbar's own full-screen window (its items
    /// move there; it has no lights of its own).
    public static func isFullScreen(_ window: NSWindow) -> Bool {
        if window.styleMask.contains(.fullScreen) { return true }
        if String(describing: type(of: window)).contains("FullScreen") { return true }
        if let parent = window.parent, parent.styleMask.contains(.fullScreen) { return true }
        return false
    }
}

/// Keeps a leading toolbar item clear of the traffic lights: when AppKit
/// left it under them, a leading pad moves its content past the zoom
/// button (0 otherwise, and in full screen).
struct TrafficLightClearance: ViewModifier {
    @State private var extra: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.leading, extra)
            // After the pad: the probe spans the whole item, so its minX
            // is where AppKit put the item, whatever the pad.
            .background {
                TrafficLightProbe { needed in
                    if abs(needed - extra) > 0.5 { extra = needed }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

extension View {
    /// For a window toolbar's leading item: never under the traffic lights.
    public func clearsTrafficLights() -> some View { modifier(TrafficLightClearance()) }
}

/// Measures, in AppKit, how far the item's origin sits left of where the
/// lights end.
struct TrafficLightProbe: NSViewRepresentable {
    var onNeeded: (CGFloat) -> Void

    func makeNSView(context: Context) -> TrafficLightProbeView {
        let v = TrafficLightProbeView()
        v.onNeeded = onNeeded
        return v
    }

    func updateNSView(_ v: TrafficLightProbeView, context: Context) {
        v.onNeeded = onNeeded
        v.scheduleCheck()
    }

    static func dismantleNSView(_ v: TrafficLightProbeView, coordinator: ()) {
        v.teardown()
    }
}

final class TrafficLightProbeView: NSView {
    var onNeeded: ((CGFloat) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var kvo: [NSKeyValueObservation] = []
    private var scheduled = false
    private(set) var lastNeeded: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        teardown()
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didEndLiveResizeNotification] {
            for target in [window, window.parent].compactMap({ $0 }) {
                observers.append(center.addObserver(forName: name, object: target, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scheduleCheck() }
                })
            }
        }
        // The item moves with its viewer and the toolbar view.
        var v: NSView? = superview
        var depth = 0
        while let s = v, depth < 12 {
            depth += 1
            s.postsFrameChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: s, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleCheck() }
            })
            if String(describing: type(of: s)) == "NSToolbarView" { break }
            v = s.superview
        }
        // The lights coming back (hidden → shown) or moving.
        if let zoom = window.standardWindowButton(.zoomButton) {
            kvo.append(zoom.observe(\.isHidden) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleCheck() }
            })
            kvo.append(zoom.observe(\.frame) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleCheck() }
            })
        }
        scheduleCheck()
    }

    override func layout() {
        super.layout()
        scheduleCheck()
    }

    func scheduleCheck() {
        guard !scheduled else { return }
        scheduled = true
        // A run-loop source, not the main queue: it also runs inside a
        // nested run loop (live resize, menus).
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduled = false
                self.check()
            }
        }
    }

    func check() {
        guard let window else { return }
        let inset = TrafficLights.leadingInset(in: window)
        let minX = convert(bounds, to: nil).minX
        let needed = max(0, (inset - minX).rounded(.up))
        guard abs(needed - lastNeeded) > 0.5 else { return }
        lastNeeded = needed
        onNeeded?(needed)
    }

    func teardown() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        kvo = []
    }
}
#endif
