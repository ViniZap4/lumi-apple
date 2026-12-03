#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Task statuses (SPEC-PROJECTS §2, LFM 1.3 §3.4) on every Mac surface:
/// reader, Live Preview, board, agenda. PNGs only with LUMI_RENDER_DIR.
@Suite("Task status renders (offscreen PNGs when LUMI_RENDER_DIR is set)", .serialized)
@MainActor
struct TaskStatusRenderTests {
    static let note = """
    # Marcações

    - [ ] A fazer
    - [x] Feito ✅ 2026-12-02
    - [/] Em andamento 📅 2026-12-03
    - [-] Cancelado ❌ 2026-12-01
    - [>] Adiado
    - [<] Agendado
    - [!] Importante
    - [?] Dúvida
    - [x!] Feito e importante
    - [/?] Em andamento, com dúvida
    - [ *] A fazer, em destaque
    - [*] Destaque
    - ["] Citação
    - [i] Info
    - [I] Ideia
    - [p] Prós
    - [c] Contras
    - [l] Local
    - [b] Marcador
    """

    @Test("the parser keeps statuses and modifiers (LFM 1.3)")
    func parser() throws {
        let doc = MarkdownParser.parse(Self.note)
        guard case let .unorderedList(items)? = doc.blocks.first(where: { if case .unorderedList = $0 { return true } else { return false } }) else {
            Issue.record("no list")
            return
        }
        #expect(items.count == 19)
        #expect(items[0].status == nil && items[0].checkbox == .unchecked)
        #expect(items[1].status == nil && items[1].checkbox == .checked)
        #expect(items[2].status == "/" && items[2].checkbox == .unchecked)
        #expect(items[3].status == "-" && items[3].checkbox == .checked)
        #expect(items[8].status == "x" && items[8].modifier == "!" && items[8].checkbox == .checked)
        #expect(items[10].status == " " && items[10].modifier == "*")
        guard case let .paragraph(inline) = items[2].blocks.first, case let .text(t)? = inline.first else {
            Issue.record("no paragraph")
            return
        }
        #expect(t.hasPrefix("Em andamento"))
        // Every marker is addressable in document order.
        #expect(MarkdownTasks.located(in: Self.note).count == 19)
        #expect(MarkdownTasks.located(in: Self.note)[8].marker == .init(symbol: "x", modifier: "!"))
    }

    @Test("a click advances, the picker sets, x keeps the modifier")
    func edits() throws {
        let src = "- [/] a\n- [x!] b\n> - [?] c\n"
        // Click on `[/]` → next `x` (with the ✅ stamp only when stamping).
        let e1 = try #require(MarkdownTasks.statusEdits(in: src, index: 0, change: .cycle))
        #expect(TextEdit.apply(e1, to: src).hasPrefix("- [x] a"))
        // Toggle on `[x!]` → `[ !]`.
        let e2 = try #require(MarkdownTasks.statusEdits(in: src, index: 1, change: .toggle))
        #expect(TextEdit.apply(e2, to: src).contains("- [ !] b"))
        // Picker: set `-` keeps `!`; clearing the modifier.
        let e3 = try #require(MarkdownTasks.statusEdits(in: src, index: 1, change: .set(symbol: "-", modifier: nil)))
        #expect(TextEdit.apply(e3, to: src).contains("- [-!] b"))
        let e4 = try #require(MarkdownTasks.statusEdits(in: src, index: 1, change: .set(symbol: nil, modifier: "")))
        #expect(TextEdit.apply(e4, to: src).contains("- [x] b"))
        // A quoted task (not op-addressable): the direct edit.
        let e5 = try #require(MarkdownTasks.statusEdits(in: src, index: 2, change: .cycle))
        #expect(TextEdit.apply(e5, to: src).contains("> - [x] c"))
        // Live Preview parses compound markers.
        let ns = "- [x!] b" as NSString
        let item = LivePreview.plan(0, lines: LivePreview.scan(ns), text: ns, active: false, groupRevealed: false).list
        #expect(item?.taskLength == 4 && item?.taskModifier == "!" && item?.checked == true)
    }

    @Test("reader, Live Preview, board and agenda, dark + light")
    func renders() throws {
        guard ParityRenderTests.dir != nil else { return }
        for (theme, name) in [(LumiTheme.tokyoNight, "dark"), (LumiTheme.catppuccinLatte, "light")] {
            let size = NSSize(width: 760, height: 900)
            let c = ParityRenderTests.readerView(Self.note, theme: theme, size: size, title: "Marcações", tags: ["projetos"])
            try ParityRenderTests.png(c.scrollView, "mac-status-reader-\(name)", background: MarkdownPalette.concrete(theme.tokens.background))
            let (view, _, scroll) = LivePreviewEditorTests.editor(Self.note + "\n", theme: theme, size: size)
            view.refreshLive()
            LivePreviewEditorTests.settle(view)
            try ParityRenderTests.png(scroll, "mac-status-live-\(name)", background: MarkdownPalette.concrete(theme.tokens.background))
        }
        let board = """
        ---

        kanban-plugin: board

        ---

        ## A fazer

        - [ ] Roteiro do vídeo #p1
        - [!] Contrato com a gráfica @ana
        - [?] Orçamento do evento

        ## Fazendo

        - [/] Landing page
        - [/!] Migração do servidor

        ## Feito

        - [x] Enviar proposta
        - [-] Folheto impresso
        - [x*] Kickoff com o time

        """
        let m = KanbanBoardModel(doc: MemoryLiveText(board))
        try KanbanCheckboxRenderTests.board(m, "mac-status-board")
        let book: [String: String] = ["Projetos/Semana.md": """
        - [/] Revisar contrato 📅 2026-12-03 @ana
        - [!] Pagar fornecedor 📅 2026-12-02
        - [x!] Enviar proposta ✅ 2026-12-02 📅 2026-12-02
        - [-] Folheto ❌ 2026-12-02 📅 2026-12-02
        - [ ] Ligar para a gráfica 📅 2026-12-04
        - [i] Info não entra na agenda 📅 2026-12-04
        """]
        let q = Ops.AgendaQuery(from: "2026-11-01", to: "2027-01-30", done: true, undated: true)
        let entries = try LocalAgenda.read(texts: book, paths: Array(book.keys), query: q, today: DatesRenderTests.today, daily: nil)
            .map { AgendaEntry(item: $0, bookID: "b") }
        #expect(!entries.contains { $0.title.contains("Info") })
        #expect(entries.contains { $0.item.status?.type == TaskStatus.inProgress })
        for t in [LumiTheme.tokyoNight, .defaultLight] {
            try PanesRenderTests.render(DatesSurfaceView(entries: entries, today: DatesRenderTests.today, title: "Agenda · Projetos",
                                                         tab: .constant(.agenda), mode: .constant(.month), anchor: .constant(DatesRenderTests.today),
                                                         selection: .constant(nil), actions: AgendaActions(), onToday: {}, onClose: {}),
                                        size: CGSize(width: 900, height: 560), theme: t,
                                        name: "mac-status-agenda" + (t.tokens.isDark ? "" : "-light"))
        }
    }
}
#endif
