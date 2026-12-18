import CoreGraphics
import Testing
import LumiKit
@testable import LumiUI

/// The ruler never cuts names to stubs (owner 2026-12-18: "Spr…24",
/// "S…5"): the window drops labels from its edges first (5 → 3 → 1); the
/// viewed name always shows in full.
@Suite("Ruler labels fit before they truncate")
struct P2RulerFitTests {
    static let long: [(name: String, active: Bool)] =
        (1...23).map { ("Sprint \($0)", false) } + [("Sprint 24", false), ("Sprint 25", false), ("2026-12 sem 1", true),
                                                     ("Sprint 27", false), ("Sprint 28", false)]

    @Test("long names at ~1000 pt: three labels, each in full in its slot")
    func narrows() {
        let width: CGFloat = 1010, viewed = 25
        let l = P2RulerFit.labels(Self.long, viewed: viewed, width: width)
        #expect(l == 3)
        let w = ProjNavCycles.window(n: Self.long.count, viewed: viewed, labels: l)!
        let slot = width * CGFloat(ProjNavCycles.labelShare / 100) / CGFloat(l)
        for i in w.first...w.last where i != viewed {
            #expect(P2RulerFit.width(Self.long[i].name, active: Self.long[i].active) <= slot - 8, "\(Self.long[i].name)")
        }
    }

    @Test("short names keep five labels; a very narrow track falls to the stepper")
    func keepsAndFalls() {
        let short = (1...30).map { ("S\($0)", $0 == 26) }
        #expect(P2RulerFit.labels(short, viewed: 25, width: 1010) == 5)
        #expect(P2RulerFit.labels(Self.long, viewed: 25, width: 300) == 1)
    }

    @Test("the cut, when it happens, keeps at least \"Sprint…24\"")
    func minimum() {
        #expect(P2RulerFit.minLabel > 50)
    }
}
