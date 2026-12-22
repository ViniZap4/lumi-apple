import Testing
import SwiftUI
import LumiKit
@testable import LumiUI

/// Port of the web's `contrast.test.ts`: body text and prose tokens stay
/// legible in every theme, plus the editor's visual selection is
/// actually visible (the web shipped an invisible one once).
@Suite("Theme contrast (web parity)")
@MainActor
struct ContrastTests {
    @Test("body text ≥ 4.5:1, links ≥ 3:1", arguments: LumiTheme.allCases)
    func body(theme: LumiTheme) {
        let p = MarkdownPalette(theme.tokens)
        #expect(MarkdownPalette.contrast(p.text, p.background) >= 4.5)
        #expect(MarkdownPalette.contrast(p.primary, p.background) >= 3)
    }

    @Test("quotes, inline code and code blocks stay legible", arguments: LumiTheme.allCases)
    func prose(theme: LumiTheme) {
        let p = MarkdownPalette(theme.tokens)
        let body = MarkdownPalette.contrast(p.text, p.background)
        let dim = MarkdownPalette.contrast(p.dim, p.background)
        // The web's rule, and small text everywhere it is drawn: the page,
        // a quote's own tint, a code block.
        #expect(dim >= min(6, body * 0.6))
        let page = MarkdownPalette.rgbv(p.background)
        func drawn(_ ink: MarkdownPlatformColor, on fill: MarkdownPlatformColor) -> Double {
            let c = MarkdownPalette.concrete(Color(fill)), a = Double(c.alphaComponent)
            return OKLab.contrast(MarkdownPalette.rgbv(ink), OKLab.over(MarkdownPalette.rgbv(c.withAlphaComponent(1)), alpha: a, on: page))
        }
        for (name, fill) in [("page", p.background), ("quote", p.quoteFill), ("code", p.codeBackground)] {
            #expect(drawn(p.dim, on: fill) >= 4.49, "\(theme.rawValue): quiet text on \(name)")
        }
        #expect(drawn(p.inlineCodeText, on: p.inlineBackground) >= 4.49, "\(theme.rawValue): inline code")
        let code = MarkdownPalette.contrast(p.text, p.codeBackground)
        #expect(code >= min(7, body * 0.88))
    }

    @Test("unsent texts: the status, the book and the reasons are readable, on the page and on the selected row", arguments: LumiTheme.allCases)
    func unsentRows(theme: LumiTheme) {
        let t = theme.tokens, r = t.ramp
        for (name, ink) in [("quiet", r.ink2), ("warning", t.toneText("warning")), ("danger", t.toneText("danger")), ("accent", t.toneText("accent"))] {
            #expect(OKLab.contrast(RGB.of(ink), RGB.of(t.background)) >= 4.49, "\(theme.rawValue): \(name) on the page")
            #expect(OKLab.contrast(RGB.of(t.onSelectedRow(ink)), RGB.of(r.surface2)) >= 4.49, "\(theme.rawValue): \(name) on the selected row")
        }
    }

    @Test("visual selection is visible and keeps text readable", arguments: LumiTheme.allCases)
    func selection(theme: LumiTheme) {
        let t = theme.tokens
        let p = MarkdownPalette(t)
        let alpha: CGFloat = t.isDark ? 0.32 : 0.26
        let band = MarkdownPalette.mix(p.primary, p.background, alpha)
        // The band must stand out from the page…
        #expect(MarkdownPalette.contrast(band, p.background) >= 1.25, "\(theme.rawValue): selection too faint")
        // …without drowning the text on it.
        #expect(MarkdownPalette.contrast(p.text, band) >= 3, "\(theme.rawValue): text unreadable on selection")
    }
}
