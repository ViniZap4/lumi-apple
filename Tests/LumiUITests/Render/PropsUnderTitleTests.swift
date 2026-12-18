#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The quiet properties line sits **under the title** in the whole note
/// (SPEC-PROPRIEDADES §7, SPEC-QUADRO-VIVO §11.1; owner 2026-12-17): the
/// reader renders the host's view (`MarkdownAccessory`) inside its own
/// flow, right after the title, never above it.
@Suite("Reader: properties under the title", .serialized)
@MainActor
struct PropsUnderTitleTests {
    private func render(_ header: MarkdownHeader, _ text: String) -> NSAttributedString {
        let renderer = MarkdownDocumentRenderer(cache: MarkdownFragmentCache(capacity: 100))
        let storage = NSMutableAttributedString()
        let update = renderer.update(header: header, document: MarkdownParser.parse(text), style: MarkdownRenderStyle(theme: LumiTheme.defaultLight.tokens))!
        storage.replaceCharacters(in: update.range, with: update.replacement)
        return storage
    }

    /// The character offset of the accessory attachment (nil: none).
    private func accessoryAt(_ s: NSAttributedString) -> Int? {
        var at: Int?
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, r, stop in
            if let a = v as? MarkdownBlockAttachment, case .accessory = a.payload {
                at = r.location
                stop.pointee = true
            }
        }
        return at
    }

    private func offset(_ s: NSAttributedString, _ needle: String) -> Int {
        (s.string as NSString).range(of: needle).location
    }

    @Test("the body opens with the title: the line comes right after that # Title, before the text")
    func afterFirstH1() throws {
        let s = render(MarkdownHeader(title: "", accessory: "n.md#line"), "# Nota\n\nPrimeiro parágrafo.\n")
        let at = try #require(accessoryAt(s))
        #expect(at > offset(s, "Nota"))
        #expect(at < offset(s, "Primeiro"))
    }

    @Test("the header shows the title: the line sits between it and the tags, before the body")
    func afterHeaderTitle() throws {
        let s = render(MarkdownHeader(title: "Nota", tags: ["leitura"], accessory: "n.md#line"), "Primeiro parágrafo.\n")
        let at = try #require(accessoryAt(s))
        #expect(at > offset(s, "Nota"))
        #expect(at < offset(s, "#leitura"))
        #expect(at < offset(s, "Primeiro"))
    }

    @Test("no title shown and no leading H1: the line opens the page")
    func atTop() throws {
        let s = render(MarkdownHeader(title: "", accessory: "n.md#line"), "## Seção\n\nTexto.\n")
        let at = try #require(accessoryAt(s))
        #expect(at < offset(s, "Seção"))
    }

    @Test("no accessory: nothing is inserted, and a header without one is unchanged")
    func none() {
        let plain = render(MarkdownHeader(title: "Nota"), "Texto.\n")
        #expect(accessoryAt(plain) == nil)
        #expect(MarkdownHeader(title: "", accessory: nil).accessoryPlacement(first: .heading(level: 1, inline: [])) == .none)
        #expect(MarkdownHeader(title: "", accessory: "x").accessoryPlacement(first: .heading(level: 2, inline: [])) == .top)
    }

    @Test("the line and the grid are different slots: switching re-renders under the title")
    func toggleRebuilds() throws {
        let renderer = MarkdownDocumentRenderer(cache: MarkdownFragmentCache(capacity: 100))
        let doc = MarkdownParser.parse("# Nota\n\nTexto.\n\nMais.\n")
        let style = MarkdownRenderStyle(theme: LumiTheme.defaultLight.tokens)
        _ = try #require(renderer.update(header: MarkdownHeader(title: "", accessory: "n.md#line"), document: doc, style: style))
        let grid = try #require(renderer.update(header: MarkdownHeader(title: "", accessory: "n.md#grid2"), document: doc, style: style))
        #expect(!grid.isFullReload)
        #expect(grid.reusedSegments >= 1)
    }
}
#endif
