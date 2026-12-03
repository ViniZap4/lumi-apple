#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders for the links contract (2026-12-02): the ambiguous
/// wikilink in the reader + its hover card (notice, pick, convert), the
/// converter preview and the move preview. PNGs only with LUMI_RENDER_DIR.
@Suite("Links renders (offscreen PNGs when LUMI_RENDER_DIR is set)", .serialized)
@MainActor
struct LinksRenderTests {
    static let note = """
    # Comece aqui

    Os guias: [[Texto e citações]], [[Blocos reutilizáveis#Regra de ouro|a regra de ouro]] e
    [Alinhamento e mídia](<Formatação/Alinhamento e mídia.md>) (link explícito).
    """

    static let notice = LinkRouting.ambiguityNotice(count: 2)

    struct NoticeReader: NSViewRepresentable {
        let text: String
        @Environment(\.theme) private var theme

        func makeNSView(context: Context) -> PanesRenderTests.RenderReader.Box {
            let box = PanesRenderTests.RenderReader.Box()
            let c = MarkdownDocumentController()
            box.controller = c
            box.addSubview(c.scrollView)
            let theme = self.theme, text = self.text
            c.linkNotice = MarkdownLinkNotice(
                url: { $0.absoluteString.contains("Texto") ? LinksRenderTests.notice : nil },
                href: { _ in nil })
            box.configure = { c, size in
                c.update(header: nil, document: MarkdownParser.parse(text),
                         style: MarkdownRenderStyle(theme: theme, scale: 0.92, tasksInteractive: true),
                         readingWidth: min(620, size.width - 40), linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0)
                c.textView.sizeToFit()
            }
            return box
        }

        func updateNSView(_ nsView: PanesRenderTests.RenderReader.Box, context: Context) { nsView.needsLayout = true }
    }

    @Test("the decoration marks only the ambiguous wikilink")
    func decoration() throws {
        let c = MarkdownDocumentController()
        c.linkNotice = MarkdownLinkNotice(url: { $0.absoluteString.contains("Texto") ? Self.notice : nil }, href: { _ in nil })
        c.update(header: nil, document: MarkdownParser.parse(Self.note), style: MarkdownRenderStyle(theme: LumiTheme.tokyoNight.tokens),
                 readingWidth: 600, linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0)
        let storage = try #require(c.textView.textStorage)
        var notices: [String] = []
        storage.enumerateAttribute(.lumiLinkNotice, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            if let v = v as? String { notices.append(v + "@" + (storage.string as NSString).substring(with: r)) }
        }
        #expect(notices == [Self.notice + "@Texto e citações"])
    }

    @Test("reader + hover card of an ambiguous wikilink, dark + light")
    func hover() throws {
        for (theme, n) in PanesRenderTests.themes {
            var card = HoverCardView(kind: .note(title: "Texto e citações", folder: "Formatação", updated: "5 min",
                                                 body: "# Texto e citações\n\nCitações, ênfase e marcação.", truncated: false, error: nil),
                                     keyboard: false, onOpen: {}, onSplit: {}, onClose: {})
            card.excerptOverride = { AnyView(PanesRenderTests.reader($0, title: "Texto e citações", scale: 0.8)) }
            card.notice = Self.notice
            card.onConvert = {}
            let view = ZStack(alignment: .topLeading) {
                NoticeReader(text: Self.note)
                card.frame(height: HoverCardView.size.height).offset(x: 160, y: 120)
            }
            try PanesRenderTests.render(view, size: CGSize(width: 900, height: 560), theme: theme, name: "mac-links-ambiguous-\(n)", settle: 1.5)
        }
    }

    @Test("converter and move previews")
    func previews() throws {
        let skipped = [
            LinkSkip(note: "Comece aqui.md", line: 3, text: "[[Texto e citações]]", reason: "ambiguous"),
            LinkSkip(note: "Guias/Índice.md", line: 12, text: "[[Rascunho antigo]]", reason: "missing"),
        ]
        for (theme, n) in PanesRenderTests.themes {
            let convert = LinksPreviewView(title: "Converter wikilinks em links markdown (livro todo)",
                                           summary: "14 links em 5 notas. 2 ficam como estão.", skipped: skipped,
                                           confirm: "Converter tudo", onConfirm: { _ in }, onCancel: {})
            try PanesRenderTests.render(convert, size: CGSize(width: 460, height: 300), theme: theme, name: "mac-links-convert-\(n)")
            let move = LinksPreviewView(title: "Mover “Blocos reutilizáveis”",
                                        summary: "Componentes/Blocos reutilizáveis.md → Arquivo/Blocos reutilizáveis.md",
                                        toggle: "Atualizar 6 links em 4 notas", confirm: "Mover", onConfirm: { _ in }, onCancel: {})
            try PanesRenderTests.render(move, size: CGSize(width: 460, height: 170), theme: theme, name: "mac-links-move-\(n)")
        }
    }
}
#endif
