import Testing
@testable import LumiUI

/// The canvas pans on scroll events only when it is the thing under the
/// pointer: never while an overlay (the floating explorer, the palette)
/// covers it, and never from a gesture or its momentum that began
/// somewhere else (owner report 2026-12-03: the canvas drifted on its own,
/// even with the explorer open over it).
@Suite("Canvas wheel gate")
@MainActor
struct CanvasWheelGateTests {
    typealias P = CanvasWheelGate.Phase

    func take(_ g: inout CanvasWheelGate, phase: P, momentum: P, inside: Bool, covered: Bool) -> Bool {
        g.accept(phase: phase, momentum: momentum, inside: inside, covered: covered)
    }

    @Test("a gesture over the canvas pans, through its momentum")
    func owned() {
        var g = CanvasWheelGate()
        #expect(take(&g, phase: .began, momentum: .none, inside: true, covered: false))
        #expect(take(&g, phase: .changed, momentum: .none, inside: true, covered: false))
        #expect(take(&g, phase: .ended, momentum: .none, inside: true, covered: false))
        #expect(take(&g, phase: .none, momentum: .began, inside: true, covered: false))
        // Momentum keeps going after the pointer left the canvas.
        #expect(take(&g, phase: .none, momentum: .changed, inside: false, covered: false))
        #expect(take(&g, phase: .none, momentum: .ended, inside: false, covered: false))
        // Over: a stray momentum event is not ours.
        #expect(!take(&g, phase: .none, momentum: .changed, inside: true, covered: false))
    }

    @Test("with an overlay up, nothing pans the canvas — not a new gesture, not momentum")
    func covered() {
        var g = CanvasWheelGate()
        #expect(!take(&g, phase: .began, momentum: .none, inside: true, covered: true))
        #expect(!take(&g, phase: .changed, momentum: .none, inside: true, covered: true))
        #expect(!take(&g, phase: .none, momentum: .changed, inside: true, covered: true))
        #expect(!take(&g, phase: .none, momentum: .none, inside: true, covered: true))
        // A pan in flight stops the moment the explorer opens.
        var h = CanvasWheelGate()
        #expect(take(&h, phase: .began, momentum: .none, inside: true, covered: false))
        #expect(!take(&h, phase: .none, momentum: .changed, inside: true, covered: true))
        #expect(!take(&h, phase: .none, momentum: .changed, inside: true, covered: false))
    }

    @Test("a gesture or momentum that began elsewhere (another pane, the explorer) never pans it")
    func foreign() {
        var g = CanvasWheelGate()
        // Began outside, then the pointer slid onto the canvas.
        #expect(!take(&g, phase: .began, momentum: .none, inside: false, covered: false))
        #expect(!take(&g, phase: .changed, momentum: .none, inside: true, covered: false))
        #expect(!take(&g, phase: .none, momentum: .changed, inside: true, covered: false))
        // Momentum with no gesture seen at all.
        var h = CanvasWheelGate()
        #expect(!take(&h, phase: .none, momentum: .began, inside: true, covered: false))
        #expect(!take(&h, phase: .none, momentum: .changed, inside: true, covered: false))
    }

    @Test("a plain mouse wheel (no phases) pans when over the canvas and uncovered")
    func mouseWheel() {
        var g = CanvasWheelGate()
        #expect(take(&g, phase: .none, momentum: .none, inside: true, covered: false))
        #expect(!take(&g, phase: .none, momentum: .none, inside: false, covered: false))
    }
}
