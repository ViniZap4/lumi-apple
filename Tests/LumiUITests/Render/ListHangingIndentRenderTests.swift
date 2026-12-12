#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Wrapped list items, tasks and nested tasks keep their hanging indent in
/// the reader (the note view and the panel's Reading, PANELREAD polish):
/// continuation lines start where the item's text starts, never at the
/// list's column 0. The marker run inserted in front of an item carried no
/// paragraph style, and the item's `headIndent` was dropped.
@Suite("Reader: list items wrap under their text (offscreen)", .serialized)
@MainActor
struct ListHangingIndentRenderTests {
    static let note = """
    ## O que fazer

    - [x] cabeçalho compacto com progresso e uma linha comprida que quebra no fim da coluna
    - [/] corpo interativo, sem modo de edição 📅 2026-12-12
      - [ ] tarefa aninhada com prazo vencido e mais texto que quebra 📅 2026-12-01 🔁 every week
    - um item simples de lista que também é comprido demais para caber em uma linha só
    """

    @Test("continuation lines align with the item's text start", arguments: [CGFloat(420), 560])
    func hanging(width: CGFloat) throws {
        let c = MarkdownDocumentController()
        c.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        c.textView.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        c.update(header: nil, document: MarkdownParser.parse(Self.note),
                 style: MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens, tasksInteractive: true),
                 readingWidth: 4000, linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0)
        TableStackRenderTests.settle(c)
        let storage = try #require(c.textView.textStorage)
        let ns = storage.string as NSString
        let tlm = try #require(c.textView.textLayoutManager)
        tlm.ensureLayout(for: try #require(tlm.textContentManager).documentRange)
        var checked = 0
        for probe in ["cabeçalho compacto", "tarefa aninhada", "um item simples"] {
            let at = ns.range(of: probe).location
            let ps = try #require(storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)
            // the text's tab stop is where the text starts
            let textStart = try #require(ps.tabStops.last?.location)
            #expect(ps.headIndent == textStart, "\(probe): headIndent \(ps.headIndent) want \(textStart)")
            #expect(ps.firstLineHeadIndent < textStart, "\(probe)")
            // every continuation line of that paragraph is laid out there
            let loc = try #require(tlm.textContentManager?.location(tlm.documentRange.location, offsetBy: at))
            let frag = try #require(tlm.textLayoutFragment(for: loc))
            let lines = frag.textLineFragments
            #expect(lines.count >= 2, "\(probe) wraps at \(width)")
            for l in lines.dropFirst() where l.characterRange.length > 0 {
                let x = frag.layoutFragmentFrame.minX + l.typographicBounds.minX
                #expect(abs(x - textStart) < 0.5, "\(probe): line at \(x) want \(textStart)")
                checked += 1
            }
        }
        #expect(checked >= 3)
    }
}
#endif
