import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

@Suite("Sign-in provider marks")
@MainActor
struct ProviderMarkTests {
    @Test("every mark has its drawing, whole and inside its square", arguments: SSO.ProviderMark.allCases)
    func drawn(_ mark: SSO.ProviderMark) throws {
        let art = try #require(ProviderMarkView.art[mark])
        let shapes: [SSO.ProviderMark: Int] = [.microsoft: 4, .google: 4]
        #expect(art.shapes.count == shapes[mark] ?? 1, "a path that could not be read is left out")
        let square = CGRect(x: 0, y: 0, width: art.box, height: art.box).insetBy(dx: -0.1, dy: -0.1)
        var all = CGRect.null
        for s in art.shapes { all = all.union(s.path.boundingRect) }
        #expect(square.contains(all))
        #expect(max(all.width, all.height) > art.box * 0.5)
    }

    @Test("arcs go the way SVG says")
    func arcs() throws {
        // The ring of the key: two halves of a circle at (7, 6.2).
        let ring = try #require(SVGPath.parse("M10 6.2a3 3 0 1 1-6 0 3 3 0 0 1 6 0")).boundingRect
        for (got, want) in [(ring.minX, 4), (ring.minY, 3.2), (ring.width, 6), (ring.height, 6)] { #expect(abs(got - want) < 0.02) }
        // A quarter: the short way, over or under the chord.
        let over = try #require(SVGPath.parse("M0 0A10 10 0 0 1 10 10z")), under = try #require(SVGPath.parse("M0 0A10 10 0 0 0 10 10z"))
        #expect(over.contains(CGPoint(x: 6, y: 4)) && !over.contains(CGPoint(x: 4, y: 6)))
        #expect(under.contains(CGPoint(x: 4, y: 6)) && !under.contains(CGPoint(x: 6, y: 4)))
    }

    @Test("numbers run together, and what is not known is refused")
    func reading() {
        #expect(SVGPath.parse("M1 1h9v9H1z")?.boundingRect == CGRect(x: 1, y: 1, width: 9, height: 9))
        #expect(SVGPath.parse("M.5.5l-1-.5")?.boundingRect == CGRect(x: -0.5, y: 0, width: 1, height: 0.5))
        for bad in ["", "1 2", "M1", "M1 1Q2 2 3 3", "M1 1L2", "M1 1z4", "M1 1a3 3 45 0 1 2 2", "M1 1#"] { #expect(SVGPath.parse(bad) == nil, "\(bad)") }
    }
}
