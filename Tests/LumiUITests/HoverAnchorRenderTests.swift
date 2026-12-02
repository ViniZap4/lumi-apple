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
            let deadline = Date().addingTimeInterval(20) // roomy under a full parallel run
            while !revealed, Date() < deadline {
                try await Task.sleep(nanoseconds: 50_000_000)
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: host.bounds, to: draw) // lays the reader out even when the run is busy
                if let s = box.scroll { revealed = MarkdownReading.revealSourceLine(line, in: s) }
            }
            #expect(revealed)
            try await Task.sleep(nanoseconds: 600_000_000)
            #expect((box.scroll?.contentView.bounds.minY ?? 0) > 40, "scrolled past the top of the note")
            guard let dir = ParityRenderTests.dir else { continue }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!
                .write(to: dir.appendingPathComponent("mac2-hover-anchor-\(theme.tokens.isDark ? "dark" : "light").png"))
        }
    }
}
#endif
