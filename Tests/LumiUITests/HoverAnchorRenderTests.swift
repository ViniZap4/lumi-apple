#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Batch 2026-12-02 follow-up #4: a `[[nota#Título]]` hover card shows the
/// whole note scrolled to the heading, softly flashed.
@Suite("Hover card scrolled to a heading (render)", .serialized)
@MainActor
struct HoverAnchorRenderTests {
    static let note = """
    # Texto e citações

    Introdução antes de tudo, com **negrito**, *itálico* e `código`.

    - um item
    - outro item

    Mais um parágrafo para encher a parte de cima da nota, que o cartão
    não mostra de início porque o link aponta para a seção abaixo.

    ## Parágrafos

    Texto comum com várias frases. Uma segunda frase. Uma terceira.

    ## Citações

    > Uma citação que o link aponta.
    > Em duas linhas.

    Depois da citação, a nota segue.

    ## Outra seção

    Fim.
    """

    @Test("the card reveals the heading's line in the full note, dark + light")
    func render() async throws {
        let a = HoverPreview.anchored(Self.note, subpath: "Citações")
        let line = try #require(a.line)
        for theme in [LumiTheme.tokyoNight, .tokyoDay] {
            final class Box { var scroll: NSScrollView? }
            let box = Box()
            let card = HoverCardView(kind: .note(title: "Texto e citações", folder: "Formatação", updated: "5 min ago",
                                                 body: a.text, truncated: a.truncated, error: nil),
                                     keyboard: false, scale: 1, onOpen: {}, onSplit: {}, onClose: {},
                                     onScrollView: { box.scroll = $0 })
            let size = CGSize(width: HoverCardView.size.width + 40, height: HoverCardView.size.height + 40)
            let root = card.frame(width: HoverCardView.size.width, height: HoverCardView.size.height).padding(20)
                .environment(\.theme, theme.tokens).environment(\.lumiMotion, false)
                .frame(width: size.width, height: size.height).background(theme.tokens.background)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.close() }
            let draw = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            var revealed = false
            // The parse is async and lands through the main actor. In a full
            // run every UI suite shares that one thread (~110 s of render
            // and run-loop pumping), and this test measured 80 s: a bound
            // past the whole run, left as soon as the reveal holds.
            let deadline = Date().addingTimeInterval(180)
            while !revealed, Date() < deadline {
                try await Task.sleep(nanoseconds: 50_000_000)
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: host.bounds, to: draw) // lays the reader out even when the run is busy
                if let s = box.scroll { revealed = MarkdownReading.revealSourceLine(line, in: s) }
            }
            #expect(revealed)
            // The scroll is a 0.22 s animation on the main run loop: wait
            // for its effect (bounded), not a fixed time that a loaded
            // machine overruns.
            var minY: CGFloat = 0
            let settle = Date().addingTimeInterval(60)
            while revealed, minY <= 40, Date() < settle {
                try await Task.sleep(nanoseconds: 50_000_000)
                minY = box.scroll?.contentView.bounds.minY ?? 0
            }
            #expect(minY > 40, "scrolled past the top of the note")
            // Regression (flaky under load): TextKit 2 had not yet grown the
            // document view to the laid-out note, so the scroll clamped to
            // the stale frame and the card stayed at the top. Simulate the
            // short estimate and reveal again.
            if let scroll = box.scroll, let doc = scroll.documentView {
                doc.setFrameSize(NSSize(width: doc.frame.width, height: scroll.contentView.bounds.height))
                scroll.contentView.setBoundsOrigin(.zero)
                #expect(MarkdownReading.revealSourceLine(line, in: scroll))
                var again: CGFloat = 0
                let until = Date().addingTimeInterval(60)
                while again <= 40, Date() < until {
                    try await Task.sleep(nanoseconds: 50_000_000)
                    again = scroll.contentView.bounds.minY
                }
                #expect(again > 40, "reveal sizes the document view to its layout before scrolling")
            }
            guard let dir = ParityRenderTests.dir else { continue }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!
                .write(to: dir.appendingPathComponent("mac2-hover-anchor-\(theme.tokens.isDark ? "dark" : "light").png"))
        }
    }
}
#endif
