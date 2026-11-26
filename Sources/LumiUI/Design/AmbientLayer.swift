import SwiftUI
import QuartzCore
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// Ambient motion in the render server (Phase 3 WP 0.9, research 07 P10).
//
// SwiftUI `repeatForever` loops are evaluated in-process on every display
// frame (120 Hz on ProMotion) for as long as the view lives, so an idle
// book home kept the main thread waking up. Every steady-state loop is now
// a Core Animation layer animation instead:
//  - the render server interpolates it, with no per-frame app work;
//  - it asks for <= 30 fps (`AmbientGate.frameRateRange`);
//  - it freezes in place (layer speed 0) when the window is occluded or
//    minimised, the app is inactive, Low Power Mode is on or the thermal
//    state is serious, and resumes from the same phase;
//  - it is removed entirely while the view has no window.
// Callers keep the SwiftUI path for `lumiMotionClock` frame renders and
// for "reduzido"/"suave", so offscreen renders stay deterministic.

/// When ambient loops may run, and how fast.
public enum AmbientGate {
    /// Ambient fields never need more than 30 fps (DESIGN-LANGUAGE:
    /// interaction motion runs at the display's rate, ambient does not).
    public static let frameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 24)

    public static func shouldRun(hasWindow: Bool, windowVisible: Bool, appActive: Bool,
                                 lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        hasWindow && windowVisible && appActive && !lowPower && thermal != .serious && thermal != .critical
    }
}

/// One looping property. Shifts are fractions of the view's size.
public enum AmbientTrack: Equatable, Sendable {
    case opacity(from: Double, to: Double)
    case scale(from: Double, to: Double)
    case shift(from: CGPoint, to: CGPoint)
    /// Rotation of the whole content about the view's centre (degrees,
    /// clockwise like SwiftUI's `rotationEffect`).
    case turn(from: Double, to: Double)
}

/// A loop: tracks sharing one duration and curve.
public struct AmbientLoop: Equatable, Sendable {
    public var tracks: [AmbientTrack]
    /// One way, in seconds.
    public var duration: Double
    public var autoreverses: Bool
    public var easeInOut: Bool

    public init(_ tracks: [AmbientTrack], duration: Double, autoreverses: Bool = true, easeInOut: Bool = true) {
        self.tracks = tracks
        self.duration = duration
        self.autoreverses = autoreverses
        self.easeInOut = easeInOut
    }

    /// Opacity breathing between 1 and `low` over `period` seconds.
    public static func breath(low: Double, period: Double) -> AmbientLoop {
        AmbientLoop([.opacity(from: 1, to: low)], duration: period / 2)
    }
}

/// What the layer draws. Fractions are of the view's size.
public enum AmbientShape: Equatable, Sendable {
    /// A filled circle filling the bounds.
    case circle(Color)
    /// A filled rectangle filling the bounds.
    case rect(Color)
    /// A horizontal gradient band `width` (fraction) wide from the leading
    /// edge, full height, with an optional glow (shadow) under it.
    case band([Color], width: CGFloat = 1, glow: Color? = nil, glowRadius: CGFloat = 0, glowY: CGFloat = 0)
    /// A radial bloom of `diameter` × max(width, height), centred at the
    /// view's centre moved by `center` (fractions of width / height).
    case bloom([Color], diameter: CGFloat, center: CGPoint)
}

// MARK: - SwiftUI surface

/// A Core Animation layer that draws `shape` and loops `loop`, gated by
/// `AmbientGate`. `mask`: optional rectangles (points, view coordinates)
/// the content is clipped to. Never hit-testable.
public struct AmbientLayer: View {
    let shape: AmbientShape
    let loop: AmbientLoop
    let mask: [CGRect]
    let maskRadius: CGFloat

    public init(_ shape: AmbientShape, loop: AmbientLoop, mask: [CGRect] = [], maskRadius: CGFloat = 0) {
        self.shape = shape
        self.loop = loop
        self.mask = mask
        self.maskRadius = maskRadius
    }

    public var body: some View {
        AmbientLayerRepresentable(shape: shape, loop: loop, mask: mask, maskRadius: maskRadius)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Hosts arbitrary SwiftUI `content` in a layer whose opacity loops in the
/// render server (the CA form of `lumiBreathing`). Laid out by SwiftUI
/// through a hidden copy, so the content keeps its own size; `bleed`
/// leaves room for shadows outside the frame.
struct AmbientHostedBreathing<Content: View>: View {
    let content: Content
    let loop: AmbientLoop
    var bleed: CGFloat = 16
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content
            .hidden()
            .overlay {
                AmbientHostedRepresentable(
                    content: AnyView(content.padding(bleed).environment(\.theme, theme).environment(\.colorScheme, colorScheme)),
                    loop: loop
                )
                .padding(-bleed)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

#if canImport(AppKit)
typealias AmbientPlatformView = NSView
typealias AmbientRepresentable = NSViewRepresentable
#elseif canImport(UIKit)
typealias AmbientPlatformView = UIView
typealias AmbientRepresentable = UIViewRepresentable
#endif

struct AmbientLayerRepresentable: AmbientRepresentable {
    let shape: AmbientShape
    let loop: AmbientLoop
    let mask: [CGRect]
    let maskRadius: CGFloat

    #if canImport(AppKit)
    func makeNSView(context: Context) -> AmbientLayerHostView { make(context) }
    func updateNSView(_ view: AmbientLayerHostView, context: Context) { update(view, context) }
    #else
    func makeUIView(context: Context) -> AmbientLayerHostView { make(context) }
    func updateUIView(_ view: AmbientLayerHostView, context: Context) { update(view, context) }
    #endif

    private func make(_ context: Context) -> AmbientLayerHostView {
        let v = AmbientLayerHostView()
        update(v, context)
        return v
    }

    private func update(_ view: AmbientLayerHostView, _ context: Context) {
        view.configure(shape: ResolvedAmbientShape(shape, in: context.environment), loop: loop, mask: mask, maskRadius: maskRadius)
    }
}

struct AmbientHostedRepresentable: AmbientRepresentable {
    let content: AnyView
    let loop: AmbientLoop

    #if canImport(AppKit)
    func makeNSView(context: Context) -> AmbientLayerHostView { make() }
    func updateNSView(_ view: AmbientLayerHostView, context: Context) { view.configureHosted(content, loop: loop) }
    #else
    func makeUIView(context: Context) -> AmbientLayerHostView { make() }
    func updateUIView(_ view: AmbientLayerHostView, context: Context) { view.configureHosted(content, loop: loop) }
    #endif

    private func make() -> AmbientLayerHostView {
        let v = AmbientLayerHostView()
        v.configureHosted(content, loop: loop)
        return v
    }
}

/// `AmbientShape` with its colours resolved for the current environment.
struct ResolvedAmbientShape: Equatable {
    enum Kind: Equatable {
        case circle, rect, band(width: CGFloat, glowRadius: CGFloat, glowY: CGFloat), bloom(diameter: CGFloat, center: CGPoint)
    }

    var kind: Kind
    var colors: [CGColor]
    var glow: CGColor?

    init(kind: Kind, colors: [CGColor], glow: CGColor? = nil) {
        self.kind = kind
        self.colors = colors
        self.glow = glow
    }

    init(_ shape: AmbientShape, in env: EnvironmentValues) {
        func cg(_ c: Color) -> CGColor { c.resolve(in: env).cgColor }
        switch shape {
        case let .circle(c): self.init(kind: .circle, colors: [cg(c)])
        case let .rect(c): self.init(kind: .rect, colors: [cg(c)])
        case let .band(cs, width, glow, radius, y):
            self.init(kind: .band(width: width, glowRadius: radius, glowY: y), colors: cs.map(cg), glow: glow.map(cg))
        case let .bloom(cs, diameter, center):
            self.init(kind: .bloom(diameter: diameter, center: center), colors: cs.map(cg))
        }
    }
}

// MARK: - The layer host

/// Layer tree: `root` (the clock: paused with speed 0) → `pivot` (bounds
/// = view bounds; `turn` tracks, `mask`) → `content` (the shape; opacity,
/// scale and shift tracks). In hosted mode the hosting view sits in
/// `fader`, whose layer takes the opacity tracks.
@MainActor
final class AmbientLayerHostView: AmbientPlatformView {
    let root = CALayer()
    let pivot = CALayer()
    private(set) var content = CALayer()
    private var shape: ResolvedAmbientShape?
    private var loop: AmbientLoop?
    private var maskRects: [CGRect] = []
    private var maskRadius: CGFloat = 0
    private var fader: AmbientPlatformView?
    #if canImport(AppKit)
    private var hosting: NSHostingView<AnyView>?
    #else
    private var hosting: UIHostingController<AnyView>?
    #endif
    private var observers: [NSObjectProtocol] = []
    /// Animations are installed (the view is in a window).
    private(set) var installed = false
    /// Installed and currently advancing (not frozen).
    private(set) var running = false
    private var builtFor: CGSize = .zero
    /// Local start time of the current loops (content / fader time), so
    /// a resize rebuild keeps the phase instead of snapping back to 0.
    private var phaseStart: (pivot: CFTimeInterval, content: CFTimeInterval)?
    /// Tests: force the gate open / closed regardless of window state.
    var gateOverride: Bool? { didSet { evaluate() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if canImport(AppKit)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(root)
        #else
        isUserInteractionEnabled = false
        layer.masksToBounds = false
        layer.addSublayer(root)
        #endif
        root.addSublayer(pivot)
        pivot.addSublayer(content)
        disableImplicitActions(root)
        disableImplicitActions(pivot)
        disableImplicitActions(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    private func disableImplicitActions(_ l: CALayer) {
        l.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "opacity": NSNull(),
                     "transform": NSNull(), "contents": NSNull(), "path": NSNull(), "colors": NSNull(),
                     "backgroundColor": NSNull(), "fillColor": NSNull(), "shadowColor": NSNull(), "mask": NSNull()]
    }

    // MARK: Configuration

    func configure(shape: ResolvedAmbientShape, loop: AmbientLoop, mask: [CGRect] = [], maskRadius: CGFloat = 0) {
        let shapeChanged = shape != self.shape
        let loopChanged = loop != self.loop
        let maskChanged = mask != maskRects || maskRadius != self.maskRadius
        guard shapeChanged || loopChanged || maskChanged else { return }
        // A new content layer carries no animations: rebuild them too.
        var replaced = false
        if self.shape.map({ !Self.sameLayerClass($0.kind, shape.kind) }) ?? true {
            replaceContentLayer(for: shape.kind)
            replaced = true
        }
        self.shape = shape
        self.loop = loop
        maskRects = mask
        self.maskRadius = maskRadius
        layoutLayers()
        if loopChanged || replaced { rebuildAnimations() }
    }

    func configureHosted(_ view: AnyView, loop: AmbientLoop) {
        if let hosting {
            hosting.rootView = view
        } else {
            let fader = AmbientPlatformView(frame: bounds)
            #if canImport(AppKit)
            fader.wantsLayer = true
            fader.autoresizingMask = [.width, .height]
            let h = NSHostingView(rootView: view)
            h.sizingOptions = []
            h.frame = fader.bounds
            h.autoresizingMask = [.width, .height]
            fader.addSubview(h)
            #else
            fader.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            fader.isUserInteractionEnabled = false
            let h = UIHostingController(rootView: view)
            h.view.backgroundColor = .clear
            h.view.frame = fader.bounds
            h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            fader.addSubview(h.view)
            #endif
            addSubview(fader)
            self.fader = fader
            hosting = h
            root.isHidden = true
        }
        let changed = loop != self.loop
        self.loop = loop
        if changed { rebuildAnimations() }
    }

    private static func sameLayerClass(_ a: ResolvedAmbientShape.Kind, _ b: ResolvedAmbientShape.Kind) -> Bool {
        switch (a, b) {
        case (.circle, .circle), (.rect, .rect), (.band, .band), (.bloom, .bloom): return true
        default: return false
        }
    }

    private func replaceContentLayer(for kind: ResolvedAmbientShape.Kind) {
        let new: CALayer
        switch kind {
        case .circle: new = CAShapeLayer()
        case .rect: new = CALayer()
        case .band, .bloom: new = CAGradientLayer()
        }
        disableImplicitActions(new)
        pivot.replaceSublayer(content, with: new)
        content = new
        updateContentsScale()
    }

    // MARK: Layout

    #if canImport(AppKit)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        layoutLayers()
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutLayers()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeEnvironment()
        updateContentsScale()
        evaluate()
    }
    #else
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        layoutLayers()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        observeEnvironment()
        updateContentsScale()
        evaluate()
    }
    #endif

    private func updateContentsScale() {
        #if canImport(AppKit)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        #else
        let scale = window?.screen.scale ?? 2
        #endif
        for l in [root, pivot, content] { l.contentsScale = scale }
    }

    private func layoutLayers() {
        let b = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.frame = b
        pivot.frame = b
        guard let shape else { return }
        switch shape.kind {
        case .circle:
            content.frame = b
            if let s = content as? CAShapeLayer {
                s.path = CGPath(ellipseIn: b, transform: nil)
                s.fillColor = shape.colors.first
            }
        case .rect:
            content.frame = b
            content.backgroundColor = shape.colors.first
        case let .band(width, glowRadius, glowY):
            content.frame = CGRect(x: 0, y: 0, width: b.width * width, height: b.height)
            if let g = content as? CAGradientLayer {
                g.colors = shape.colors
                g.startPoint = CGPoint(x: 0, y: 0.5)
                g.endPoint = CGPoint(x: 1, y: 0.5)
            }
            if let glow = shape.glow, glowRadius > 0 {
                content.shadowColor = glow
                content.shadowOpacity = 1
                content.shadowRadius = glowRadius
                content.shadowOffset = CGSize(width: 0, height: glowY)
            } else {
                content.shadowOpacity = 0
            }
        case let .bloom(diameter, center):
            let d = max(b.width, b.height) * diameter
            content.frame = CGRect(x: b.midX + center.x * b.width - d / 2, y: b.midY + center.y * b.height - d / 2, width: d, height: d)
            if let g = content as? CAGradientLayer {
                g.type = .radial
                g.colors = shape.colors
                g.startPoint = CGPoint(x: 0.5, y: 0.5)
                g.endPoint = CGPoint(x: 1, y: 1)
            }
        }
        if maskRects.isEmpty {
            pivot.mask = nil
        } else {
            let m = (pivot.mask as? CAShapeLayer) ?? CAShapeLayer()
            disableImplicitActions(m)
            let path = CGMutablePath()
            for r in maskRects {
                let radius = min(maskRadius, r.width / 2, r.height / 2)
                path.addRoundedRect(in: r, cornerWidth: radius, cornerHeight: radius)
            }
            m.frame = b
            m.path = path
            m.fillColor = CGColor(gray: 0, alpha: 1)
            pivot.mask = m
        }
        // Shift tracks are in fractions of the size: rebuild on resize.
        if installed, b.size != builtFor { rebuildAnimations(keepPhase: true) }
    }

    // MARK: Animations

    /// The CA animations for `loop` at `size`, by target: `pivot` takes
    /// turns, the content (or fader) the rest.
    static func animations(for loop: AmbientLoop, size: CGSize) -> (pivot: [(String, CABasicAnimation)], content: [(String, CABasicAnimation)]) {
        func basic(_ key: String, _ from: Double, _ to: Double) -> (String, CABasicAnimation) {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.toValue = to
            a.duration = loop.duration
            a.autoreverses = loop.autoreverses
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: loop.easeInOut ? .easeInEaseOut : .linear)
            a.preferredFrameRateRange = AmbientGate.frameRateRange
            a.isRemovedOnCompletion = false
            a.beginTime = 0
            return ("lumi.ambient." + key, a)
        }
        var p: [(String, CABasicAnimation)] = []
        var c: [(String, CABasicAnimation)] = []
        for t in loop.tracks {
            switch t {
            case let .opacity(from, to): c.append(basic("opacity", from, to))
            case let .scale(from, to): c.append(basic("transform.scale", from, to))
            case let .shift(from, to):
                if from.x != 0 || to.x != 0 { c.append(basic("transform.translation.x", from.x * size.width, to.x * size.width)) }
                if from.y != 0 || to.y != 0 { c.append(basic("transform.translation.y", from.y * size.height, to.y * size.height)) }
            case let .turn(from, to):
                p.append(basic("transform.rotation.z", from * .pi / 180, to * .pi / 180))
            }
        }
        return (p, c)
    }

    /// The fader's layer (hosted mode); `CALayer?` on both platforms.
    private var faderLayer: CALayer? {
        guard let fader else { return nil }
        let l: CALayer? = fader.layer
        return l
    }

    private var contentTarget: CALayer? { faderLayer ?? content }

    private func removeAnimations() {
        for l in [pivot, content] { l.removeAllAnimations() }
        faderLayer?.removeAllAnimations()
        installed = false
        running = false
        phaseStart = nil
        thaw()
    }

    private func rebuildAnimations(keepPhase: Bool = false) {
        guard installed, let loop else { return }
        let wasRunning = running
        for l in [pivot, content] { l.removeAllAnimations() }
        contentTarget?.removeAllAnimations()
        thaw()
        let size = bounds.size
        let set = Self.animations(for: loop, size: size)
        let now = CACurrentMediaTime()
        let start: (pivot: CFTimeInterval, content: CFTimeInterval)
        if keepPhase, let phaseStart {
            start = phaseStart
        } else {
            start = (pivot.convertTime(now, from: nil), (contentTarget ?? content).convertTime(now, from: nil))
            phaseStart = start
        }
        for (k, a) in set.pivot {
            a.beginTime = start.pivot
            pivot.add(a, forKey: k)
        }
        if let target = contentTarget {
            for (k, a) in set.content {
                a.beginTime = start.content
                target.add(a, forKey: k)
            }
        }
        builtFor = size
        running = true
        if !wasRunning { freeze() }
    }

    /// Freeze every loop where it is (QA1673): no frames, same phase.
    private func freeze() {
        for l in clockLayers where l.speed != 0 {
            let t = l.convertTime(CACurrentMediaTime(), from: nil)
            l.speed = 0
            l.timeOffset = t
        }
        running = false
    }

    private func thaw() {
        for l in clockLayers where l.speed == 0 {
            let paused = l.timeOffset
            l.speed = 1
            l.timeOffset = 0
            l.beginTime = 0
            l.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) - paused
        }
        if installed { running = true }
    }

    /// The layers whose clock gates the loops (the root of each subtree
    /// that carries animations).
    private var clockLayers: [CALayer] {
        var out = [root]
        if let l = faderLayer { out.append(l) }
        return out
    }

    // MARK: Gate

    private func observeEnvironment() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        guard window != nil else { return }
        let center = NotificationCenter.default
        var names: [(Notification.Name, AnyObject?)] = [
            (ProcessInfo.thermalStateDidChangeNotification, nil),
            (Notification.Name.NSProcessInfoPowerStateDidChange, nil),
        ]
        #if canImport(AppKit)
        names += [
            (NSWindow.didChangeOcclusionStateNotification, window),
            (NSApplication.didBecomeActiveNotification, nil),
            (NSApplication.didResignActiveNotification, nil),
        ]
        #else
        names += [
            (UIApplication.didBecomeActiveNotification, nil),
            (UIApplication.willResignActiveNotification, nil),
            (UIApplication.didEnterBackgroundNotification, nil),
        ]
        #endif
        for (name, object) in names {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.evaluate() }
            })
        }
    }

    private var gateOpen: Bool {
        if let gateOverride { return gateOverride }
        let info = ProcessInfo.processInfo
        #if canImport(AppKit)
        guard let window else { return false }
        return AmbientGate.shouldRun(hasWindow: true, windowVisible: window.occlusionState.contains(.visible),
                                     appActive: NSApp?.isActive ?? false, lowPower: info.isLowPowerModeEnabled,
                                     thermal: info.thermalState)
        #else
        guard window != nil else { return false }
        return AmbientGate.shouldRun(hasWindow: true, windowVisible: true,
                                     appActive: UIApplication.shared.applicationState == .active,
                                     lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState)
        #endif
    }

    private var inHierarchy: Bool { gateOverride != nil || window != nil }

    func evaluate() {
        guard inHierarchy, loop != nil else {
            if installed { removeAnimations() }
            return
        }
        if !installed {
            installed = true
            running = false
            rebuildAnimations() // installs, frozen unless the gate is open
        }
        if gateOpen {
            if !running { thaw() }
        } else if running {
            freeze()
        }
    }
}
