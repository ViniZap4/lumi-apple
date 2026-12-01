import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// Modo zen (PHASE3-PROPOSAL §7). No top line, note bar, legend, status
// line or toolbar; on the Mac the traffic lights hide too (iTerm2's
// hidden title bar). The pointer in the top-left hot corner reveals the
// traffic lights and the corner dock (explorer, breadcrumb, sync dot) as
// a gentle dissolve on the glide spring; leaving hides them after 0.6 s.
// Reduce Motion: a ≤ 100 ms opacity dissolve. Typing never reveals.
//
// The state machine is LumiKit's `ZenReveal`; this file is the host:
// timer, persistence, the window bridge and the dock.

@Observable
@MainActor
final class ZenController {
    private(set) var reveal: ZenReveal
    @ObservationIgnored private let preferences: LumiPreferences
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// Right edge of the corner dock (window points), fed by its geometry.
    @ObservationIgnored var dockMaxX: Double = 0

    init(preferences: LumiPreferences) {
        self.preferences = preferences
        self.reveal = ZenReveal(isOn: preferences.zenMode)
    }

    var isOn: Bool { reveal.isOn }
    var isRevealed: Bool { reveal.isRevealed }

    func toggle() { set(!isOn) }

    func set(_ on: Bool) {
        var r = reveal
        let effect = r.set(on: on)
        reveal = r
        run(effect)
        if preferences.zenMode != on { preferences.zenMode = on }
    }

    /// Pointer position in window points, top-left origin; nil = it left
    /// the window. Assigns only on a real change, so pointer moves don't
    /// invalidate the views that read the state.
    func pointer(x: Double?, y: Double?) {
        var r = reveal
        let effect = r.pointer(x: x, y: y, dockMaxX: dockMaxX)
        if r != reveal { reveal = r }
        run(effect)
    }

    private func run(_ effect: ZenReveal.Effect) {
        switch effect {
        case .none:
            break
        case .reveal, .cancelHide, .hideNow:
            hideTask?.cancel()
            hideTask = nil
        case .scheduleHide:
            hideTask?.cancel()
            hideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(ZenReveal.hideDelay))
                guard let self, !Task.isCancelled else { return }
                var r = self.reveal
                r.hideTimerFired()
                self.reveal = r
                self.hideTask = nil
            }
        }
    }
}

extension AppState {
    /// The dissolve for the zen chrome: the glide spring, or a ≤ 100 ms
    /// linear opacity fade under Reduce Motion (never instant: feedback
    /// stays perceivable, PHASE3 C14).
    var zenDissolve: Animation {
        animation(.travel) ?? .linear(duration: ZenReveal.reducedDissolve)
    }
}

/// Removes a bar while zen is on (takes no space).
struct ZenHidden: ViewModifier {
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        if !appState.zen.isOn { content }
    }
}

extension View {
    func zenHidden() -> some View { modifier(ZenHidden()) }
}

/// The corner dock revealed by the hot corner: what the toolbar holds,
/// plus what the hidden note bar would offer the writer (view mode, the
/// split preview) and the way out of zen.
struct ZenCornerDock: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    private var canWrite: Bool {
        appState.selectedEntry != nil || appState.can("note.write")
    }

    var body: some View {
        let zen = appState.zen
        HStack(spacing: 6) {
            ExplorerButton()
            ShellBreadcrumb()
            ShellSyncDot()
            if appState.isNoteOpen {
                divider
                NoteModeSwitch(views: appState.openNoteViews, selection: appState.noteViewMode,
                               canEdit: canWrite) { appState.setNoteViewMode($0) }
                    .help("Reading ⇄ editing (⌘E) · ⌥⌘L Live · ⌥⌘S Source")
                let split = appState.splitPreviewShown && appState.noteViewMode == .source
                Button { appState.toggleSplitPreview() } label: {
                    Image(systemName: split ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                        .font(.system(size: 13))
                        .foregroundStyle(split ? theme.primary : theme.textDim)
                        .frame(width: 26, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5).fill(split ? theme.primary.opacity(0.12) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canWrite)
                .help("Preview beside source (\\p · ⌥⌘P)")
                .accessibilityLabel("Preview beside source")
            }
            divider
            Button("Sair do zen") { zen.set(false) }
                .controlSize(.small)
                .help("Sair do modo zen (:zen)")
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .padding(.leading, 72)
        .onGeometryChange(for: Double.self) { Double($0.frame(in: .global).maxX) } action: { zen.dockMaxX = $0 }
        .opacity(zen.isRevealed ? 1 : 0)
        .allowsHitTesting(zen.isRevealed)
        .accessibilityHidden(!zen.isRevealed)
        .animation(appState.zenDissolve, value: zen.isRevealed)
    }

    private var divider: some View {
        Rectangle().fill(theme.border.opacity(0.6)).frame(width: 1, height: 16).padding(.horizontal, 2)
    }
}

/// The shell's zen hook: hides the window toolbar, adds the corner dock
/// and (Mac) the window bridge. Everything else zen hides is `zenHidden()`.
struct ZenChrome: ViewModifier {
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        let zen = appState.zen
        content
            #if os(macOS)
            // Not `.toolbar(.hidden)`: on macOS 15+ that drops the whole
            // title bar, traffic lights included, and they never come back.
            // The toolbar's items are removed instead (RootView).
            .background {
                ZenWindowBridge(isOn: zen.isOn, buttonsVisible: zen.reveal.showsWindowButtons,
                                reduced: !appState.motionEnabled) { x, y in zen.pointer(x: x, y: y) }
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
            #endif
            .overlay(alignment: .topLeading) {
                if zen.isOn {
                    ZenCornerDock()
                        .ignoresSafeArea(edges: .top)
                }
            }
    }
}

#if os(macOS)
/// Click-through bridge to the NSWindow: hides / shows the traffic
/// lights and tracks the pointer for the hot corner (only while zen is on).
struct ZenWindowBridge: NSViewRepresentable {
    var isOn: Bool
    var buttonsVisible: Bool
    var reduced: Bool
    var onPointer: (Double?, Double?) -> Void

    func makeNSView(context: Context) -> ZenTrackingView {
        let v = ZenTrackingView()
        v.onPointer = onPointer
        return v
    }

    func updateNSView(_ v: ZenTrackingView, context: Context) {
        v.onPointer = onPointer
        v.update(isOn: isOn, buttonsVisible: buttonsVisible, reduced: reduced)
    }

    static func dismantleNSView(_ v: ZenTrackingView, coordinator: ()) {
        v.teardown()
    }
}

final class ZenTrackingView: NSView {
    var onPointer: ((Double?, Double?) -> Void)?
    private var isOn = false
    private var buttonsVisible = true
    private var reduced = false
    private var tracking: NSTrackingArea?
    private var observers: [NSObjectProtocol] = []
    /// Local mouse-moved monitor: the title bar strip sits above the
    /// hosting view, so a tracking area alone never sees the hot corner.
    private var monitor: Any?

    private static let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    // Never takes a click or a key.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }

    func update(isOn: Bool, buttonsVisible: Bool, reduced: Bool) {
        let changed = isOn != self.isOn || buttonsVisible != self.buttonsVisible
        self.isOn = isOn
        self.buttonsVisible = buttonsVisible
        self.reduced = reduced
        updateTracking()
        // After SwiftUI's own titlebar pass (hiding the toolbar relays it out).
        if changed { DispatchQueue.main.async { [weak self] in self?.applyButtons(animated: true) } }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        guard let window else { return }
        // AppKit re-shows the standard buttons on some relayouts.
        for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didExitFullScreenNotification, NSWindow.didEndLiveResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyButtons(animated: false) }
            })
        }
        updateTracking()
        applyButtons(animated: false)
    }

    func teardown() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let t = tracking { removeTrackingArea(t) }
        tracking = nil
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        isOn = false
        buttonsVisible = true
        applyButtons(animated: false)
    }

    private func updateTracking() {
        if isOn, monitor == nil {
            window?.acceptsMouseMovedEvents = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                MainActor.assumeIsolated { self?.monitored(event) }
                return event
            }
        } else if !isOn, let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        if isOn, tracking == nil {
            let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(t)
            tracking = t
        } else if !isOn, let t = tracking {
            removeTrackingArea(t)
            tracking = nil
        }
    }

    override func mouseMoved(with event: NSEvent) { report(event) }
    override func mouseEntered(with event: NSEvent) { report(event) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil, nil) }

    private func monitored(_ event: NSEvent) {
        guard isOn, let window, event.window === window else { return }
        let p = event.locationInWindow
        let h = window.frame.height
        if p.x < 0 || p.y < 0 || p.x > window.frame.width || p.y > h {
            onPointer?(nil, nil)
        } else {
            onPointer?(Double(p.x), Double(h - p.y))
        }
    }

    private func report(_ event: NSEvent) {
        guard isOn, let window else { return }
        // Window coordinates, flipped to a top-left origin (the content
        // view is full size, so the title bar strip is included).
        let p = event.locationInWindow
        onPointer?(Double(p.x), Double(window.frame.height - p.y))
    }

    /// Hides the traffic lights by opacity only, disabled so they take no
    /// click. Never `isHidden`: the title bar lays the toolbar out around
    /// the *visible* buttons, so toolbar items re-added while they were
    /// hidden (leaving zen) landed under them at x = 0.
    private func applyButtons(animated: Bool) {
        guard let window else { return }
        let show = !isOn || buttonsVisible
        let views = Self.buttons.compactMap { window.standardWindowButton($0) }
        for b in views {
            if b.isHidden { b.isHidden = false }
            b.isEnabled = show
        }
        if !animated {
            for b in views { b.alphaValue = show ? 1 : 0 }
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            if reduced {
                ctx.duration = ZenReveal.reducedDissolve
                ctx.timingFunction = CAMediaTimingFunction(name: .linear)
            } else {
                // The glide spring's feel (its 3.4 % overshoot is irrelevant
                // for an opacity): a soft ease-out over its settle time.
                ctx.duration = LumiSpring.glide.settleDuration
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            }
            for b in views { b.animator().alphaValue = show ? 1 : 0 }
        }
    }
}
#endif
