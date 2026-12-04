#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Several wrapping tables stacked under headings, like the Exemplos
/// book's "Comece aqui" (owner report 2026-12-03): the heading after a
/// table and the next table were drawn over the first table's last rows.
/// The hosted table views are measured a screen before they scroll in,
/// and the slot TextKit reserves must follow that measurement wherever the
/// table sits — in the viewport or not — at every width and after a
/// resize, with no help from the test (no manual invalidation).
@Suite("Stacked wrapping tables (offscreen)", .serialized)
@MainActor
struct TableStackRenderTests {
    static let note = """
    # Comece aqui

    Bem-vindo ao livro **Exemplos**: cada nota mostra um pedaço do que o lumi faz, com a explicação de como usar e as teclas na web, no Mac e no terminal.

    ## Mapa do livro

    ### Escrever

    | Nota | O que mostra |
    |:--|:--|
    | [Texto e citações](<Formatação/Texto e citações.md>) | títulos, ênfase, `==marca==`, tags, `<kbd>`, links externos com ícone, citações, **todos os callouts**, toggles (aninhados), listas, tarefas, tabelas, código, matemática, notas de rodapé |
    | [Alinhamento e mídia](<Formatação/Alinhamento e mídia.md>) | tamanho e alinhamento de embeds, imagens de `attachments/`, vídeo do YouTube, **PDF** e **áudio**, `:imgsize` / `:imgalign` |
    | [Marcações de tarefa](<Formatação/Marcações de tarefa.md>) | todos os status (`[/]` `[-]` `[>]` `[!]` `[?]` `[*]`…), compostos (`[x!]` `[/?]` `[ !]`), o status personalizado `[r]`, clique, `gS` e Configurações → Tarefas |

    ### Organizar o tempo

    | Nota | O que mostra |
    |:--|:--|
    | [Agenda e datas](<Formatação/Agenda e datas.md>) | datas do Tasks, Dataview, Kanban e Reminder; atrasadas, hoje, amanhã, próximos dias; repetição; lembretes; agenda, calendário e assinatura ICS |
    | [Workshop de markdown](<Formatação/Workshop de markdown.md>) | uma nota que é um evento (datas no frontmatter) |
    | [Diário de hoje](<Diário/2026-12-03.md>) · [de ontem](<Diário/2026-12-02.md>) | notas do dia criadas pelo modelo [Diário](<Modelos/Diário.md>) (`Space d h`, `lumi daily`) |
    | [Kickoff do Lumi App](<Reuniões/2026-12-03 Kickoff do Lumi App.md>) | uma nota criada pela **regra da pasta** `Reuniões` (modelo + nome com data) e uma tarefa que **virou nota** |

    ### Quadros, canvas e projetos

    | Nota | O que mostra |
    |:--|:--|
    | [Como usar quadros](<Quadros/Como usar quadros.md>) | guia do Kanban e suas teclas |
    | [Quadro do projeto](<Quadros/Quadro do projeto.md>) | Kanban completo: WIP, coluna Complete, arquivo, chips, subtarefas, transclusão em cartão, status; caixas escondidas |
    | [Lista de compras](<Quadros/Lista de compras.md>) | quadro com **Mostrar caixa de concluir** ligado |
    | [Como usar canvas](<Mapas/Como usar canvas.md>) | guia do canvas e suas teclas |
    | [Mapa](<Projetos/Mapa.canvas>) | canvas: texto, arquivos, seção, imagens, links, grupos, setas coloridas com rótulo |
    | [Linha do tempo](<Mapas/Linha do tempo.canvas>) | canvas arrumado pelo layout *Linha do tempo* |
    | [Lumi App](<Projetos/Lumi App/project.md>) | projeto completo: backlog, sprint fechado e ativo, marcos, épicos, issues `LUMI-n` |
    | [Como usar projetos](<Projetos/Lumi App/Como usar projetos.md>) | as visões `Space P …`, planejamento, fechar sprint, cerimônias |
    | [Issues em tabela](<Projetos/Lumi App/notas/Issues (tabela).md>) | a visão de tabela (`lumi-view: table`) sobre a pasta de issues |

    ### O app

    | Nota | O que mostra |
    |:--|:--|
    | [Navegação e atalhos](<Navegação e atalhos.md>) | Início, explorador, livros, Reading/Live/Source, divisões, prévia de link, modo dica, paleta, modelos e regras, colaboração, offline, IA e MCP |

    ## Pastas

    | Pasta | Para quê |
    |:--|:--|
    | `Formatação/` | escrita e datas |
    | `Links/` | links, wikilinks, conversão e movimentação |
    | `Diário/` | notas do dia (Configurações do livro → Calendário) |
    | `Modelos/` | os modelos do livro (`Space n t`, `Space i t`) |

    Fim da nota.
    """

    /// The reader the app mounts: a scroll view with a short viewport, so
    /// most tables start below it. No full-document `ensureLayout` (that
    /// would lay every block out once, which the app never does up front).
    static func reader(width: CGFloat, height: CGFloat, theme: LumiTheme) -> MarkdownDocumentController {
        let c = MarkdownDocumentController()
        c.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        c.textView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        c.update(header: nil, document: MarkdownParser.parse(note),
                 style: MarkdownRenderStyle(theme: theme.tokens, tasksInteractive: true),
                 readingWidth: 760, linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0)
        settle(c)
        return c
    }

    /// Let the app's own deferred passes run (overlay layout, coalesced
    /// invalidation, viewport relayout).
    static func settle(_ c: MarkdownDocumentController) {
        for _ in 0..<6 {
            c.textView.layoutSubtreeIfNeeded()
            c.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            // The app's next main-queue turns (this test holds the main
            // queue, so they never come on their own).
            c.overlays.flushPending()
        }
    }

    static func scroll(_ c: MarkdownDocumentController, to y: CGFloat) {
        let clip = c.scrollView.contentView
        clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        c.scrollView.reflectScrolledClipView(clip)
        settle(c)
    }

    /// Every mounted table view is exactly as tall as the slot TextKit
    /// laid out for it, and the block after it starts below the view.
    static func checkMounted(_ c: MarkdownDocumentController, _ label: String) throws -> Int {
        let tlm = try #require(c.textView.textLayoutManager)
        let origin = c.textView.textContainerOrigin
        var slots: [ObjectIdentifier: CGRect] = [:]
        // Read the layout as it stands (no invalidation): what is on screen.
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: []) { fragment in
            guard let p = fragment.textElement as? NSTextParagraph else { return true }
            let text = p.attributedString
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { v, _, _ in
                if let a = v as? MarkdownBlockAttachment, case .table = a.payload {
                    slots[ObjectIdentifier(a)] = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
                }
            }
            return true
        }
        var n = 0
        for (a, frame) in c.overlays.mountedViews {
            guard case .table = a.payload, let slot = slots[ObjectIdentifier(a)] else { continue }
            n += 1
            let natural = TableWrapRenderTests.natural(try table(a), width: frame.width, theme: .tokyoNight)
            #expect(abs(frame.height - natural) <= 2, "\(label): view \(frame.height) natural \(natural)")
            // The slot's fragment holds the attachment plus its paragraph
            // spacing: it must at least contain the hosted view.
            #expect(slot.maxY + 1 >= frame.maxY, "\(label): view ends at \(frame.maxY), slot at \(slot.maxY) (next block overlaps)")
        }
        return n
    }

    static func table(_ a: MarkdownBlockAttachment) throws -> MarkdownTable {
        if case let .table(t) = a.payload { return t }
        throw CancellationError()
    }

    @Test("tables below the first screen get slots as tall as their views, scrolling down, at several widths")
    func scrollDown() throws {
        for width in [1000.0, 760.0, 520.0, 380.0] {
            MarkdownFragmentCache.shared.removeAll()
            MarkdownAttachmentHeightCache.removeAll()
            let c = Self.reader(width: width, height: 420, theme: .tokyoNight)
            var y: CGFloat = 0
            var seen = 0
            while y < c.textView.frame.height {
                seen += try Self.checkMounted(c, "w\(Int(width)) y\(Int(y))")
                y += 200
                Self.scroll(c, to: y)
            }
            #expect(seen > 0)
        }
    }

    @Test("after a width change (split opens, pane resizes) slots follow the new wrap")
    func resize() throws {
        MarkdownFragmentCache.shared.removeAll()
        MarkdownAttachmentHeightCache.removeAll()
        let c = Self.reader(width: 1000, height: 420, theme: .tokyoNight)
        Self.scroll(c, to: 500)
        for width in [460.0, 760.0, 360.0] {
            c.scrollView.frame.size.width = width
            c.textView.setFrameSize(NSSize(width: width, height: c.textView.frame.height))
            Self.settle(c)
            var y: CGFloat = 0
            while y < c.textView.frame.height {
                Self.scroll(c, to: y)
                _ = try Self.checkMounted(c, "resized w\(Int(width)) y\(Int(y))")
                y += 200
            }
        }
        try ParityRenderTests.png(c.scrollView, "table-stack-resized", background: MarkdownPalette.concrete(LumiTheme.tokyoNight.tokens.background))
    }
}
#endif
