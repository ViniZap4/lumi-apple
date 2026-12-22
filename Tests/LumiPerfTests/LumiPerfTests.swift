import Foundation
import XCTest
@testable import LumiKit
@testable import LumiUI

/// XCTest performance tests (docs/PERF-BUDGETS.md, Mac column). They run
/// under `swift test` (5 iterations each, reported, never failing) and
/// in Xcode, where `.xcbaseline` baselines turn them into a gate. The
/// corpus is the shared deterministic one (PerfCorpus), so numbers line
/// up with the web and Go benchmarks.
///
/// Kept light: every test stays well under a second per iteration on an
/// M1 so the whole `swift test` run stays fast.
final class LumiPerfTests: XCTestCase {
    private var metrics: [XCTMetric] { [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()] }

    private var opts: XCTMeasureOptions {
        let o = XCTMeasureOptions()
        o.iterationCount = 5
        return o
    }

    /// Vim insert-mode typing in the middle of a 200 KB note: 20 keys
    /// through `VimEngine.handle` (the String-backed buffer the rope
    /// work, WP 1.9, replaces). Budget: keystroke p95 <= 8.3 ms at 20 KB,
    /// p99 <= 16 ms at 200 KB for the whole keystroke path.
    func testVimInsertTyping200KB() {
        let text = PerfCorpus.prose(200 * PerfCorpus.kb)
        let mid = text.distance(from: text.startIndex, to: text.index(text.startIndex, offsetBy: text.count / 2))
        var start = VimEngine.handle(.character("i"), state: VimState(), buffer: TextBuffer(text: text, cursor: mid))
        start.buffer.edits = []
        measure(metrics: metrics, options: opts) {
            var r = start
            for _ in 0..<20 { r = VimEngine.handle(.character("x"), state: r.state, buffer: r.buffer) }
            XCTAssertEqual(r.buffer.text.utf8.count, text.utf8.count + 20)
        }
    }

    /// What opening a suggestion list scans in the note being edited: at
    /// 200 KB it shares the keystroke's 16 ms (p99), at 20 KB its 8.3 ms.
    func testSuggestScan20KB() { suggestScan(20) }
    func testSuggestScan200KB() { suggestScan(200) }

    private func suggestScan(_ kb: Int) {
        let text = PerfCorpus.prose(kb * PerfCorpus.kb)
        measure(metrics: metrics, options: opts) {
            XCTAssertFalse(SuggestScan.scan(text, words: false).headings.isEmpty)
        }
    }

    /// The lines alone, as every file lumi edits in place is read.
    func testTextLines200KB() {
        let text = PerfCorpus.prose(200 * PerfCorpus.kb)
        measure(metrics: metrics, options: opts) { XCTAssertGreaterThan(TextLines.split(text).count, 100) }
    }

    /// Live Preview: scan a 200 KB note and plan one screen of lines
    /// around the cursor (what each keystroke pays today: the scan is
    /// O(note), the plan per visible line).
    func testLivePreviewScanAndPlan200KB() {
        let ns = PerfCorpus.prose(200 * PerfCorpus.kb) as NSString
        measure(metrics: metrics, options: opts) {
            let lines = LivePreview.scan(ns)
            let cursor = lines.count / 2
            let revealed = LivePreview.revealedGroups([cursor], in: lines)
            var spans = 0
            for i in max(0, cursor - 30)..<min(lines.count, cursor + 30) {
                let p = LivePreview.plan(i, lines: lines, text: ns, active: i == cursor,
                                         groupRevealed: lines[i].group.map(revealed.contains) ?? false)
                spans += p.spans.count
            }
            XCTAssertGreaterThan(spans, 0)
        }
    }

    /// Reader parse of a 200 KB note (swift-markdown + lumi extensions).
    func testMarkdownParse200KB() {
        let text = PerfCorpus.prose(200 * PerfCorpus.kb)
        measure(metrics: metrics, options: opts) {
            XCTAssertFalse(MarkdownParser.parse(text).blocks.isEmpty)
        }
    }

    /// Reader attributed-string build for a 20 KB note, every block
    /// uncached (first open / theme change).
    @MainActor
    func testAttributedBuild20KB() {
        let doc = MarkdownParser.parse(PerfCorpus.prose(20 * PerfCorpus.kb))
        let style = MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens)
        measure(metrics: metrics, options: opts) {
            let builder = MarkdownAttributedBuilder(style: style)
            let out = NSMutableAttributedString()
            for block in doc.blocks { out.append(builder.fragment(for: block)) }
            XCTAssertGreaterThan(out.length, 0)
        }
    }

    /// Explorer model for a 10k-note book: tree build plus opening the
    /// widest folder (budget: explorer first frame <= 16 ms at 10k).
    func testExplorerTree10k() {
        let notes = (0..<10_000).map { i in
            ExplorerNote(id: String(format: "nota-%05d", i),
                         path: String(format: "pasta-%02d/nota-%05d.md", i % 20, i),
                         title: String(format: "Nota %05d", i))
        }
        measure(metrics: metrics, options: opts) {
            var nav = MillerNav(tree: NoteTree.build(notes))
            _ = nav.right()
            nav.move(250)
            XCTAssertFalse(nav.entries.isEmpty)
        }
    }

    /// The signpost helpers are callable from the main actor and cost
    /// nothing when no tool records.
    @MainActor
    func testSignpostsAreCheapWhenNotRecording() {
        measure(metrics: [XCTClockMetric()], options: opts) {
            for _ in 0..<10_000 {
                LumiSignposts.untilNextFrame("keystroke.layout", size: 1)
                _ = LumiSignposts.interval("note.open") { 1 }
            }
        }
    }
}

/// The corpus must match the web and Go generators byte for byte.
final class PerfCorpusTests: XCTestCase {
    func testProseMatchesWebCorpus() {
        let s = PerfCorpus.prose(20 * PerfCorpus.kb)
        XCTAssertEqual(PerfCorpus.fnv1a(s), "47f87eb1", "PerfCorpus drifted from web-client/src/bench/corpus.ts")
    }
}
