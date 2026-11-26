#if canImport(AppKit)
import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import LumiUI

/// Ambient loops live in Core Animation (WP 0.9): capped at 30 fps,
/// frozen when the gate closes, gone without a window.
@Suite("AmbientLayer — render-server loops, <= 30 fps, gated")
@MainActor
struct AmbientLayerTests {
    static let bloom = AmbientLoop([.shift(from: .zero, to: CGPoint(x: 0.10, y: 0.06)), .turn(from: 0, to: 8)], duration: 48)

    @Test("the gate runs only in a visible window of the active app, outside Low Power and serious thermal states")
    func gate() {
        #expect(AmbientGate.shouldRun(hasWindow: true, windowVisible: true, appActive: true, lowPower: false, thermal: .nominal))
        #expect(AmbientGate.shouldRun(hasWindow: true, windowVisible: true, appActive: true, lowPower: false, thermal: .fair))
        #expect(!AmbientGate.shouldRun(hasWindow: false, windowVisible: true, appActive: true, lowPower: false, thermal: .nominal))
        #expect(!AmbientGate.shouldRun(hasWindow: true, windowVisible: false, appActive: true, lowPower: false, thermal: .nominal))
        #expect(!AmbientGate.shouldRun(hasWindow: true, windowVisible: true, appActive: false, lowPower: false, thermal: .nominal))
        #expect(!AmbientGate.shouldRun(hasWindow: true, windowVisible: true, appActive: true, lowPower: true, thermal: .nominal))
        #expect(!AmbientGate.shouldRun(hasWindow: true, windowVisible: true, appActive: true, lowPower: false, thermal: .serious))
        #expect(!AmbientGate.shouldRun(hasWindow: true, windowVisible: true, appActive: true, lowPower: false, thermal: .critical))
    }

    @Test("every animation loops forever and asks for at most 30 fps")
    func frameRateCap() {
        let set = AmbientLayerHostView.animations(for: Self.bloom, size: CGSize(width: 1000, height: 600))
        let all = set.pivot.map(\.1) + set.content.map(\.1)
        #expect(all.count == 3)
        for a in all {
            #expect(a.preferredFrameRateRange.maximum <= 30)
            #expect(a.preferredFrameRateRange.preferred.map { $0 <= 30 } ?? true)
            #expect(a.repeatCount == .infinity)
            #expect(a.autoreverses)
            #expect(a.duration == 48)
        }
        // Shifts are fractions of the size; the turn goes on the pivot.
        let x = set.content.first { $0.0.hasSuffix("translation.x") }?.1
        #expect((x?.toValue as? Double) == 100)
        let y = set.content.first { $0.0.hasSuffix("translation.y") }?.1
        #expect((y?.toValue as? Double) == 36)
        #expect(set.pivot.first?.0.hasSuffix("rotation.z") == true)
    }

    @Test("breath = opacity 1 → low over half the period, autoreversing")
    func breath() {
        let loop = AmbientLoop.breath(low: 0.35, period: 1.6)
        #expect(loop.tracks == [.opacity(from: 1, to: 0.35)])
        #expect(loop.duration == 0.8)
        #expect(loop.autoreverses)
    }

    @Test("no window: no animations installed; gate open: installed and advancing; gate closed: frozen in place")
    func lifecycle() throws {
        let v = AmbientLayerHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        v.configure(shape: ResolvedAmbientShape(kind: .circle, colors: [CGColor(gray: 0.5, alpha: 1)]),
                    loop: AmbientLoop([.opacity(from: 1, to: 0.3), .scale(from: 1, to: 0.85)], duration: 0.8))
        v.evaluate()
        #expect(!v.installed)
        #expect(v.content.animationKeys() == nil)

        v.gateOverride = true
        #expect(v.installed)
        #expect(v.running)
        #expect(v.root.speed == 1)
        let keys = try #require(v.content.animationKeys())
        #expect(Set(keys) == ["lumi.ambient.opacity", "lumi.ambient.transform.scale"])

        // Occluded / inactive: same animations, clock stopped (no frames).
        v.gateOverride = false
        #expect(v.installed)
        #expect(!v.running)
        #expect(v.root.speed == 0)
        #expect(v.content.animationKeys()?.count == 2)

        // Back: resumes from the frozen phase.
        v.gateOverride = true
        #expect(v.running)
        #expect(v.root.speed == 1)

        // Out of the window: removed entirely.
        v.gateOverride = nil
        #expect(!v.installed)
        #expect(v.content.animationKeys() == nil)
        #expect(v.root.speed == 1)
    }

    @Test("a resize rebuilds fractional shifts for the new size")
    func resizeRebuilds() throws {
        let v = AmbientLayerHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        v.configure(shape: ResolvedAmbientShape(kind: .band(width: 0.4, glowRadius: 0, glowY: 0), colors: [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 1)]),
                    loop: AmbientLoop([.shift(from: CGPoint(x: -1, y: 0), to: CGPoint(x: 1.4, y: 0))], duration: 1.2, autoreverses: false, easeInOut: false))
        v.gateOverride = true
        let a = try #require(v.content.animation(forKey: "lumi.ambient.transform.translation.x") as? CABasicAnimation)
        #expect((a.toValue as? Double) == 280)
        v.setFrameSize(NSSize(width: 400, height: 100))
        let b = try #require(v.content.animation(forKey: "lumi.ambient.transform.translation.x") as? CABasicAnimation)
        #expect((b.toValue as? Double) == 560)
        #expect(v.content.frame.width == 160)
        // Same phase: the rebuilt loop keeps the original start time, so a
        // window resize never snaps the drift back to its beginning.
        #expect(a.beginTime > 0)
        #expect(b.beginTime == a.beginTime)
    }

    @Test("hosted breathing animates the fader layer, never the SwiftUI host's own layer")
    func hosted() throws {
        let v = AmbientLayerHostView(frame: CGRect(x: 0, y: 0, width: 120, height: 40))
        v.configureHosted(AnyView(Color.red), loop: .breath(low: 0.6, period: 2.4))
        v.gateOverride = true
        let fader = try #require(v.subviews.first?.layer)
        #expect(fader.animationKeys() == ["lumi.ambient.opacity"])
        #expect(v.layer?.animationKeys() == nil)
        v.gateOverride = false
        #expect(fader.speed == 0)
    }

    @Test("a shape of another kind swaps the content layer and re-installs the loop on it")
    func shapeKindChange() {
        let v = AmbientLayerHostView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let loop = AmbientLoop.breath(low: 0.5, period: 2)
        v.configure(shape: ResolvedAmbientShape(kind: .circle, colors: [CGColor(gray: 1, alpha: 1)]), loop: loop)
        v.gateOverride = true
        #expect(v.content is CAShapeLayer)
        v.configure(shape: ResolvedAmbientShape(kind: .rect, colors: [CGColor(gray: 1, alpha: 1)]), loop: loop)
        #expect(!(v.content is CAShapeLayer))
        #expect(v.content.animationKeys() == ["lumi.ambient.opacity"])
    }

    @Test("the view is never hit-testable")
    func noHitTest() {
        let v = AmbientLayerHostView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(v.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }
}
#endif
