#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-145: a relative link inside a table cell (its text a code span)
/// is located and followed by the cell itself.
@Suite("Table cell links (offscreen)", .serialized)
@MainActor
struct TableLinkClickTests {
    static func cell(_ md: String, base: URL?) throws -> [InlineNode] {
        for b in MarkdownParser.parse(md, baseURL: base).blocks {
            if case let .table(t) = b { return t.rows[0][0] }
        }
        throw CancellationError()
    }

    static let base = URL(fileURLWithPath: "/tmp/book/Notas/", isDirectory: true)

    /// Draws the cell and returns where its link runs landed.
    static func runs(_ node: [InlineNode]) -> (box: LinkRunBox, taps: [URL?]) {
        let box = LinkRunBox()
        var taps: [URL?] = []
        let v = TableCellText(cell: node, theme: LumiTheme.tokyoNight.tokens, box: box) { taps.append($0) }
            .font(.system(size: 14))
            .padding(8)
            .frame(width: 300, height: 60, alignment: .topLeading)
        let host = NSHostingView(rootView: v)
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 60)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: rep) }
        return (box, taps)
    }

    @Test("a code-span link to a relative path in a cell is located (and can be followed)")
    func codeSpan() throws {
        let node = try Self.cell("| A | B |\n|--|--|\n| [`LUMI-1`](<../Issues/2026/12/LUMI-1 x.md>) | x |\n", base: Self.base)
        let (box, _) = Self.runs(node)
        let run = try #require(box.runs.first, "no link run recorded")
        #expect(run.url.lastPathComponent == "LUMI-1 x.md")
        #expect(run.url.path.hasSuffix("/tmp/book/Issues/2026/12/LUMI-1 x.md") || run.url.path.contains("Issues/2026/12"))
        #expect(run.rect.width > 10 && run.rect.height > 5)
        let hit = box.link(at: CGPoint(x: run.rect.midX, y: run.rect.midY))
        #expect(hit?.url == run.url)
        #expect(box.link(at: CGPoint(x: 290, y: 55)) == nil)
    }

    @Test("a cell without links keeps plain text (no tap target)")
    func plain() throws {
        let node = try Self.cell("| A | B |\n|--|--|\n| texto simples | x |\n", base: Self.base)
        #expect(!InlineRenderer.containsLink(node))
        let (box, _) = Self.runs(node)
        #expect(box.runs.isEmpty)
    }

    @Test("a relative link without a book base still carries its path")
    func noBase() throws {
        let node = try Self.cell("| A | B |\n|--|--|\n| [`k`](../a/b.md) | x |\n", base: nil)
        let (box, _) = Self.runs(node)
        #expect(box.runs.first?.url.lastPathComponent == "b.md")
    }
}
#endif
