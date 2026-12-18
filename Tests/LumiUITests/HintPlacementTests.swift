import CoreGraphics
import Testing
@testable import LumiUI

/// SPEC-NAVEGACAO §3.6: a hint label never hides the target's first
/// characters (owner 2026-12-18: "S" over "Revisão", "A" over "Feito").
@Suite("Hint labels sit beside their target")
struct HintPlacementTests {
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    let label = HintPlacement.size("S")

    @Test("inline target with room on its left: the label sits in the gutter, clear of the text")
    func gutter() {
        let pill = CGRect(x: 300, y: 200, width: 70, height: 18)   // "Revisão"
        let f = HintPlacement.frame(for: pill, label: label, in: bounds)
        #expect(f.maxX <= pill.minX)
        #expect(abs(f.midY - pill.midY) < 0.5)
    }

    @Test("a two-letter label in the gutter is wider and still clear")
    func twoLetters() {
        let link = CGRect(x: 120, y: 80, width: 40, height: 16)
        let f = HintPlacement.frame(for: link, label: HintPlacement.size("GS"), in: bounds)
        #expect(f.maxX <= link.minX)
        #expect(f.width > label.width)
    }

    @Test("target at the left edge: the label goes above its first characters")
    func edge() {
        let t = CGRect(x: 2, y: 200, width: 60, height: 18)
        let f = HintPlacement.frame(for: t, label: label, in: bounds)
        #expect(f.maxY <= t.minY)
        #expect(f.minX >= bounds.minX)
    }

    @Test("top-left corner of the window: the label goes under the target, still clear")
    func corner() {
        let t = CGRect(x: 0, y: 0, width: 60, height: 18)
        let f = HintPlacement.frame(for: t, label: label, in: bounds)
        #expect(f.minY >= t.maxY)
        #expect(bounds.contains(f))
    }

    @Test("a card takes the label on its top-left corner, half above the border")
    func card() {
        let card = CGRect(x: 100, y: 100, width: 240, height: 90)
        let f = HintPlacement.frame(for: card, label: label, in: bounds)
        #expect(f.midY <= card.minY + 0.5)
        #expect(f.minX < card.minX + 8)
    }
}
