import CoreGraphics
import Foundation
import Testing
import LumiKit
@testable import LumiUI

/// Tables read as crisp as the text around them (owner 2026-12-18): every
/// cell starts on a whole point, and a separator never opens a line.
@Suite("Tables: whole-point cells, glued separators")
struct TableCrispTests {
    @Test("column widths land on whole points and keep the total")
    func snapped() {
        let w = TableLayout.snapped([101.3, 87.45, 210.9, 33.35])
        #expect(w.allSatisfy { $0 == $0.rounded() })
        var acc: CGFloat = 0
        for x in w { acc += x; #expect(acc == acc.rounded()) }
        #expect(abs(w.reduce(0, +) - 433.0) <= 1)
    }

    @Test("a table's measured widths and its cell insets are integral (no fractional origin)")
    func measured() {
        let md = "| Pasta | O que tem |\n| --- | --- |\n| `Formatação/` | negrito, itálico e `código` |\n| `Quadros/` · `Mapas/` | [um link](a.md) |\n"
        guard case let .table(t)? = MarkdownParser.parse(md).blocks.first else { Issue.record("no table"); return }
        for em: CGFloat in [15, 16.5, 17.3] {
            let widths = TableLayout.columnWidths(for: t, available: 613.7, em: em)
            #expect(widths.allSatisfy { $0 == $0.rounded() }, "em \(em): \(widths)")
            let pad = TableLayout.cellPadding(0.92 * em)
            #expect(pad.h == pad.h.rounded() && pad.v == pad.v.rounded())
        }
    }

    @Test("the space before · – — | becomes a no-break space; others stay")
    func glue() {
        let a = TableCellText.gluingSeparators(AttributedString("Quadros/ · Mapas/ e mais — fim"))
        let s = String(a.characters)
        #expect(s == "Quadros/\u{00A0}· Mapas/ e mais\u{00A0}— fim")
    }
}
