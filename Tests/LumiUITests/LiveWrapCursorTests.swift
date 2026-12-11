#if canImport(AppKit)
import AppKit
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-260: on a soft-wrapped, indented list/task line in Live, the vim
/// cursor overlay must sit where the glyph is drawn on the wrapped part.
@Suite("Live: cursor on wrapped indented lines", .serialized)
@MainActor
struct LiveWrapCursorTests {
    /// Where TextKit actually draws the character at `loc` (the layout
    /// fragment's line, not the segment API the overlay uses).
    static func glyphX(_ view: VimAppKitTextView, _ loc: Int) -> (x: CGFloat, y: CGFloat, h: CGFloat, row: Int)? {
        guard let tlm = view.textLayoutManager, let tcm = tlm.textContentManager,
              let pos = tcm.location(tcm.documentRange.location, offsetBy: loc),
              let frag = tlm.textLayoutFragment(for: pos),
              let para = frag.textElement?.elementRange?.location else { return nil }
        let inPara = tcm.offset(from: para, to: pos)
        for (row, line) in frag.textLineFragments.enumerated() {
            let r = line.characterRange
            guard inPara >= r.location, inPara < NSMaxRange(r) else { continue }
            let p = line.locationForCharacter(at: inPara)
            return (frag.layoutFragmentFrame.minX + line.typographicBounds.minX + p.x + view.textContainerOrigin.x,
                    frag.layoutFragmentFrame.minY + line.typographicBounds.minY + view.textContainerOrigin.y,
                    line.typographicBounds.height, row)
        }
        return nil
    }

    @Test("cursor overlay matches the drawn glyph on every wrapped row", arguments: [
        "  - [/] só uma observação o estilo da web está diferente do mac, prefiro o do mac, depois ver isso com calma no fim /",
        "- item que quebra porque o texto é comprido demais para caber numa linha só de jeito nenhum mesmo",
        "    - [ ] sub tarefa indentada que também quebra em várias linhas quando a janela é estreita assim",
    ])
    func wrapped(_ line: String) throws {
        let text = "# t\n\n" + line + "\n\nfim\n"
        let (view, c, _) = LivePreviewEditorTests.editor(text, theme: .tokyoNight, size: NSSize(width: 360, height: 400))
        let start = (text as NSString).range(of: line).location
        let ns = line as NSString
        var worst: CGFloat = 0
        var compared = 0, wrappedRows = 0
        // Onto the line once (Live reveals its markers), settled.
        c.revealUTF16Offset(start)
        LivePreviewEditorTests.settle(view)
        for i in stride(from: 0, to: ns.length, by: 3) {
            c.revealUTF16Offset(start + i)
            // Same line: the Live styling is settled; only the overlay moves.
            if let tlm = view.textLayoutManager { tlm.ensureLayout(for: tlm.documentRange) }
            view.updateCursor()
            let cell = view.cursorView.frame
            guard let g = Self.glyphX(view, start + i) else { continue }
            #expect(cell.midY >= g.y - 1 && cell.midY <= g.y + g.h + 1, "cursor on the wrong row at \(i)")
            compared += 1
            if g.row > 0 { wrappedRows += 1 }
            worst = max(worst, abs(cell.minX - g.x))
            if abs(cell.minX - g.x) > 2 {
                print("LUMI-260 off at", i, ns.substring(with: NSRange(location: i, length: 1)), "cell", cell.minX, "glyph", g.x)
            }
        }
        #expect(compared > 10 && wrappedRows > 3, "compared \(compared), wrapped \(wrappedRows)")
        // Insert mode: the bar sits in the gap before the character (an
        // empty range), and at the end of the wrapped line.
        c.revealUTF16Offset(start + ns.length - 1)
        c.send(.character("A"))
        if let tlm = view.textLayoutManager { tlm.ensureLayout(for: tlm.documentRange) }
        view.updateCursor()
        var gapWorst: CGFloat = 0
        for i in stride(from: 0, to: ns.length, by: 2) {
            guard let cell = view.cellRect(for: NSRange(location: start + i, length: 0)),
                  let g = Self.glyphX(view, start + i) else { continue }
            if abs(cell.minX - g.x) > 2 {
                print("LUMI-260 gap off at", i, "cell", cell.minX, "glyph", g.x, "row", g.row)
            }
            gapWorst = max(gapWorst, abs(cell.minX - g.x))
        }
        #expect(gapWorst <= 2, "insert caret drifts \(gapWorst) pt from the glyph")
        // The end of the line: right after the last glyph, on its row.
        let endCell = try #require(view.cellRect(for: NSRange(location: start + ns.length, length: 0)))
        let last = try #require(Self.glyphX(view, start + ns.length - 1))
        print("LUMI-260 end", endCell, "last glyph", last, "overlay", view.cursorView.frame)
        #expect(endCell.minX > last.x && abs(endCell.minY - last.y) < last.h, "end caret not after the last glyph")
        #expect(abs(view.cursorView.frame.minX - endCell.minX) <= 2)
        #expect(worst <= 2, "cursor drifts \(worst) pt from the glyph")
    }
}
#endif
