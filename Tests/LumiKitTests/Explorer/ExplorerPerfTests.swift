import Testing
import Foundation
@testable import LumiKit

/// LUMI-214: j/k in a 200-1000 note folder. The column body must be O(n)
/// per cursor move (the display names were recomputed per row: O(n^2)).
/// Budget proxy: docs/PERF-BUDGETS.md keystroke -> paint p95 <= 8.3 ms;
/// the model work of one move (column derivation) must stay a small
/// fraction of that for 1000 entries.
@Suite("Explorer — cursor move cost (LUMI-214)", .serialized)
struct ExplorerPerfTests {
    private func entries(_ n: Int) -> [ExplorerEntry] {
        (0..<n).map { i in
            ExplorerEntry(kind: .note, key: "n:\(i)", name: "LUMI-\(i) Issue titulo \(i % 7)", path: "Issues/2026/12/LUMI-\(i).md")
        }
    }

    @Test("display names: one kind lookup per note, not per row")
    func kindLookups() {
        let es = entries(1000)
        var calls = 0
        let names = ExplorerDisplayNames.make(es) { _ in calls += 1; return .markdown }
        #expect(calls == 1000)
        #expect(names.count == 1000)
    }

    @Test("display names suffix a title shared by two kinds")
    func suffix() {
        let es = [ExplorerEntry(kind: .note, key: "a", name: "test", path: "test.md"),
                  ExplorerEntry(kind: .note, key: "b", name: "test", path: "test.canvas"),
                  ExplorerEntry(kind: .folder, key: "d", name: "x", path: "x")]
        let names = ExplorerDisplayNames.make(es) { $0.path.hasSuffix(".canvas") ? .canvas : .markdown }
        #expect(names["a"] == "test · note")
        #expect(names["b"] == "test · canvas")
    }

    @Test("1000 entries: column derivation per cursor move stays under the keystroke budget")
    func moveBudget() {
        let notes = (0..<1000).map { ExplorerNote(id: "i\($0)", path: "Issues/2026/12/LUMI-\($0) x.md") }
        var nav = MillerNav(tree: NoteTree.build(notes, extraFolders: ["Issues", "Issues/2026", "Issues/2026/12"]))
        _ = nav.right(); _ = nav.right(); _ = nav.right()
        let clock = ContinuousClock()
        func step() -> Double {
            let t = clock.measure {
                nav.move(1)
                let es = nav.entries
                _ = nav.cursor
                _ = ExplorerDisplayNames.make(es) { _ in .markdown }
                _ = nav.current
            }
            return Double(t.components.attoseconds) / 1e15
        }
        // Warm-up (caches, first allocations), then three rounds of 60
        // moves; the verdict is the median round's p95, so one round
        // slowed by a sibling suite on a busy machine does not decide.
        // The budget itself is unchanged.
        for _ in 0..<20 { _ = step() }
        var p95s: [Double] = []
        for _ in 0..<3 {
            var samples = (0..<60).map { _ in step() }
            samples.sort()
            p95s.append(samples[Int(Double(samples.count) * 0.95) - 1])
        }
        p95s.sort()
        let p95 = p95s[1]
        print("explorer move p95 ms (median of 3 rounds):", p95, p95s)
        #expect(p95 <= 8.3)
    }

    @Test("the old per-row derivation is quadratic; the once-per-body one is not")
    func quadraticVsLinear() {
        let es = entries(1000)
        let clock = ContinuousClock()
        _ = ExplorerDisplayNames.make(es) { _ in .markdown } // warm-up
        // Best of 3 each: a preempted run does not decide.
        let once = (0..<3).map { _ in clock.measure { _ = ExplorerDisplayNames.make(es) { _ in .markdown } } }.min()!
        // The old shape: every visible row (about 40) re-derived all names.
        let perRow = (0..<3).map { _ in clock.measure { for _ in 0..<40 { _ = ExplorerDisplayNames.make(es) { _ in .markdown } } } }.min()!
        print("names once:", once, "40 rows (old):", perRow)
        #expect(perRow > once * 10)
    }
}
