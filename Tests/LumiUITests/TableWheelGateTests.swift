import Testing
@testable import LumiUI

/// LUMI-197: scrolling over a table must not get stuck in it.
@Suite("Table wheel gate")
struct TableWheelGateTests {
    typealias G = TableWheelGate

    func route(_ g: inout G, _ phase: G.Phase, _ momentum: G.Phase = .none, dx: Double = 0, dy: Double = 0,
               left: Bool = true, right: Bool = true) -> G.Owner {
        g.route(phase: phase, momentum: momentum, dx: dx, dy: dy, canLeft: left, canRight: right)
    }

    @Test("a vertical wheel over a horizontally scrolling table scrolls the note")
    func vertical() {
        var g = G()
        #expect(route(&g, .none, dy: -8) == .note)
        #expect(route(&g, .began, dx: 0.2, dy: -3) == .note)
        #expect(route(&g, .changed, dy: -9) == .note)
    }

    @Test("a clearly horizontal gesture scrolls the table, through its momentum")
    func horizontal() {
        var g = G()
        #expect(route(&g, .began, dx: -6, dy: 0.5) == .table)
        #expect(route(&g, .changed, dx: -9, dy: 4) == .table)
        #expect(route(&g, .ended) == .table)
        #expect(route(&g, .none, .began, dx: -3) == .table)
        #expect(route(&g, .none, .ended) == .table)
        #expect(route(&g, .none, .changed, dy: -4) == .note)
    }

    @Test("diagonal gestures do not lock onto the table")
    func diagonal() {
        var g = G()
        #expect(route(&g, .began, dx: -5, dy: 4) == .note)
        #expect(route(&g, .changed, dx: -9, dy: 1) == .note)
    }

    @Test("at the edge, scrolling passes through to the note")
    func edge() {
        var g = G()
        // Content already at its left edge (cannot move right): dx > 0 is the note's.
        #expect(route(&g, .began, dx: 6, right: false) == .note)
        var h = G()
        #expect(route(&h, .began, dx: -6, left: false) == .note)
        // The other way still works from that edge.
        var k = G()
        #expect(route(&k, .began, dx: -6, left: true, right: false) == .table)
    }

    @Test("a mouse wheel decides per event")
    func mouse() {
        var g = G()
        #expect(route(&g, .none, dx: -4, dy: 0) == .table)
        #expect(route(&g, .none, dy: -4) == .note)
    }
}
