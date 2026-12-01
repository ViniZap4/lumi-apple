#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// "Divisor" (owner decision 2026-12-01): `---` defaults to a calm
/// hairline; the primary → secondary gradient is opt-in.
@Suite("Divisor: hr style", .serialized)
@MainActor
struct HrStyleTests {
    private static let note = """
    ## Section one

    Some calm prose sits above the rule so the spacing is visible.

    ---

    And more prose after the divider, to check the vertical rhythm.
    """

    private func hrDecoration(_ hr: MarkdownHrStyle) throws -> MarkdownDecoration {
        let style = MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens, hrStyle: hr)
        let renderer = MarkdownDocumentRenderer(cache: MarkdownFragmentCache(capacity: 10))
        let update = try #require(renderer.update(header: MarkdownHeader(title: "", tags: []), document: MarkdownParser.parse(Self.note), style: style))
        let storage = NSMutableAttributedString()
        storage.replaceCharacters(in: update.range, with: update.replacement)
        var found: MarkdownDecoration?
        storage.enumerateAttribute(.lumiDecorations, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let rule = (value as? [MarkdownDecoration])?.first(where: { $0.kind == .rule }) { found = rule }  // keeps the last one: the body `---`
        }
        return try #require(found)
    }

    @Test("default is the plain hairline; Gradiente keeps the fade")
    func builder() throws {
        #expect(MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens).hrStyle == .line)
        #expect(LivePreviewOptions().hrStyle == .line)
        let palette = MarkdownPalette.shared(LumiTheme.tokyoNight.tokens)
        let line = try hrDecoration(.line)
        #expect(line.padding == 0)
        #expect(line.fill == palette.hrLine)
        let gradient = try hrDecoration(.gradient)
        #expect(gradient.padding > 0)
        #expect(gradient.fill == palette.hrStart && gradient.stroke == palette.hrEnd)
        // Part of the fragment-cache key: flipping it can never reuse a stale rule.
        #expect(MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens, hrStyle: .line)
                != MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens, hrStyle: .gradient))
    }

    @Test("renders reader + live, both variants (LUMI_RENDER_DIR)")
    func renders() throws {
        guard ParityRenderTests.dir != nil else { return }
        for theme in [LumiTheme.tokyoNight, .catppuccinLatte] {
            for hr in MarkdownHrStyle.allCases {
                let c = MarkdownDocumentController()
                c.scrollView.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
                c.textView.frame = c.scrollView.bounds
                c.update(header: MarkdownHeader(title: "", tags: []), document: MarkdownParser.parse(Self.note),
                         style: MarkdownRenderStyle(theme: theme.tokens, hrStyle: hr),
                         readingWidth: 700, linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0, onToggleTask: nil)
                if let tlm = c.textView.textLayoutManager, let tcm = tlm.textContentManager { tlm.ensureLayout(for: tcm.documentRange) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let bg = MarkdownPalette.concrete(theme.tokens.background)
                try ParityRenderTests.png(c.scrollView, "hr-reader-\(hr.rawValue)-\(theme.rawValue)", background: bg)

                let (view, _, scroll) = ParityRenderTests.editor(Self.note, theme: theme, size: NSSize(width: 760, height: 420))
                view.applyPresentation(.live(LivePreviewOptions(readingWidth: 680, hrStyle: hr)), theme: theme.tokens)
                LivePreviewEditorTests.settle(view)
                try ParityRenderTests.png(scroll, "hr-live-\(hr.rawValue)-\(theme.rawValue)", background: bg)
            }
        }
    }
}
#endif
