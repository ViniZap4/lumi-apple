#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// A reader keeps what you are reading where it is (owner report
/// 2026-12-03: a pane jumped to another position on its own). Blocks above
/// the viewport that change height — a table measured as it nears the
/// viewport, an outside edit reloaded into the reader — must not move the
/// text on screen.
@Suite("Reader scroll anchor (offscreen)", .serialized)
@MainActor
struct ReaderScrollAnchorTests {
    /// The block at the top of the viewport: its character offset and its
    /// distance below the viewport's top edge.
    static func topAnchor(_ c: MarkdownDocumentController) throws -> (offset: Int, dy: CGFloat, text: String) {
        let tlm = try #require(c.textView.textLayoutManager)
        let content = try #require(tlm.textContentManager)
        let origin = c.textView.textContainerOrigin
        let clipY = c.scrollView.contentView.bounds.minY
        let frag = try #require(tlm.textLayoutFragment(for: CGPoint(x: 1, y: clipY - origin.y + 1)))
        let offset = content.offset(from: content.documentRange.location, to: frag.rangeInElement.location)
        let text = (c.textView.string as NSString).substring(with: NSRange(location: offset, length: min(40, (c.textView.string as NSString).length - offset)))
        return (offset, try position(of: offset, c), text)
    }

    static func position(of offset: Int, _ c: MarkdownDocumentController) throws -> CGFloat {
        let tlm = try #require(c.textView.textLayoutManager)
        let content = try #require(tlm.textContentManager)
        let loc = try #require(content.location(content.documentRange.location, offsetBy: offset))
        tlm.ensureLayout(for: NSTextRange(location: content.documentRange.location, end: loc) ?? tlm.documentRange)
        let frag = try #require(tlm.textLayoutFragment(for: loc))
        return frag.layoutFragmentFrame.minY + c.textView.textContainerOrigin.y - c.scrollView.contentView.bounds.minY
    }

    @Test("tables above the viewport measured late do not push the text on screen")
    func tablesAbove() throws {
        for width in [1000.0, 420.0] {
            MarkdownFragmentCache.shared.removeAll()
            MarkdownAttachmentHeightCache.removeAll()
            let c = TableStackRenderTests.reader(width: width, height: 420, theme: .tokyoNight)
            // Jump straight down (a heading link, `G`, a restored split):
            // the tables in between were never measured.
            let target = c.textView.frame.height * 0.75
            c.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: target))
            c.scrollView.reflectScrolledClipView(c.scrollView.contentView)
            c.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            let before = try Self.topAnchor(c)
            TableStackRenderTests.settle(c)
            let after = try Self.position(of: before.offset, c)
            #expect(abs(after - before.dy) <= 2, "w\(Int(width)): '\(before.text)' moved from \(before.dy) to \(after)")
        }
    }

    @Test("an outside edit above the viewport reloads without moving the text on screen")
    func reloadAbove() throws {
        MarkdownFragmentCache.shared.removeAll()
        let base = (1...80).map { "Parágrafo \($0) com algum texto para ler, longo o bastante para quebrar em duas linhas numa coluna estreita." }
        let c = MarkdownDocumentController()
        c.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 400)
        c.textView.frame = NSRect(x: 0, y: 0, width: 520, height: 400)
        let style = MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens, tasksInteractive: true)
        func show(_ lines: [String]) {
            c.update(header: nil, document: MarkdownParser.parse(lines.joined(separator: "\n\n")), style: style,
                     readingWidth: 760, linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0)
            TableStackRenderTests.settle(c)
        }
        show(base)
        c.textView.textLayoutManager.map { $0.ensureLayout(for: $0.documentRange) }
        c.textView.sizeToFit()
        c.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: 1800))
        c.scrollView.reflectScrolledClipView(c.scrollView.contentView)
        TableStackRenderTests.settle(c)
        let before = try Self.topAnchor(c)
        // Three paragraphs written near the top by another app.
        var edited = base
        edited.insert(contentsOf: ["Novo A, escrito fora do app.", "Novo B.", "Novo C, também novo."], at: 2)
        show(edited)
        let after = try Self.topAnchor(c)
        #expect(after.text == before.text, "top block was '\(before.text)', now '\(after.text)'")
        #expect(abs(after.dy - before.dy) <= 2, "moved from \(before.dy) to \(after.dy)")
    }
}
#endif
