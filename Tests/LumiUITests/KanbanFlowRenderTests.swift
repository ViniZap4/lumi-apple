#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// A note board with `lumi-flow` (SPEC-QUADRO-VIVO §2.2, §6, §12):
/// stacked lanes, the return arrow, card progress, the keys. PNGs:
/// `qv3-noteboard-*` in `LUMI_RENDER_DIR`.
@Suite("Quadro vivo: note board flow (offscreen)", .serialized)
@MainActor
struct KanbanFlowRenderTests {
    static let text = """
    ---
    kanban-plugin: board
    lumi-flow:
      steps: [ [A fazer], [Fazendo], [Revisão, Reprovado], [Concluído] ]
      to: {Revisão: [Concluído, Reprovado], Reprovado: [Fazendo]}
      policy: confirm
    ---

    ## A fazer

    - [ ] Escrever o guia
    - [ ] Revisar ícones

    ## Fazendo

    - [ ] Quadro com fluxo
    \t- [x] passos empilhados
    \t- [/] setas de volta
    \t- [ ] painel 📅 2026-12-01

    ## Revisão

    - [ ] Progresso no cartão
    \t- [x] contagem
    \t- [ ] barra

    ## Reprovado

    - [ ] Atrasadas

    ## Concluído

    - [x] Comentários


    """

    @Test("lanes stack into steps; x advances the next task; L follows; m tags in/out of flow", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func board(theme: LumiTheme) async throws {
        let lt = MemoryLiveText(Self.text)
        let m = KanbanBoardModel(doc: lt)
        m.todayProvider = { "2026-12-10" }
        #expect(m.flow != nil)
        #expect(m.flowSteps.count == 4)
        #expect(m.flowSteps.contains { $0.count == 2 })
        #expect(m.flowArrows.contains { $0.kind == "return" })
        m.setCursor(KanbanCursor(lane: 1, card: 0))
        let vm = try #require(m.focusedCard)
        let p = try #require(m.cardProgress(vm))
        #expect(p.counts.total == 3)
        #expect(p.late == 1)
        let size = NSSize(width: 1280, height: 720)
        let h = StructuredRenderTests.host(KanbanBoardView(model: m, title: "Quadro", status: "", motion: false, onSource: {}).environment(\.lumiMotionPolicy, .reduced), theme: theme, size: size)
        StructuredRenderTests.settle(h)
        StructuredRenderTests.settle(h)
        let tag = theme.tokens.isDark ? "dark" : "light"
        try StructuredRenderTests.png(h, "qv3-noteboard-\(tag)")
        // `x`: the card's `next` task (QVProgress.next) advances one step
        #expect(m.handleViewKey(StructuredKey("x")))
        #expect(lt.read().contains("\t- [/] painel"))
        // `m`: Revisão is the only in-flow target from Fazendo
        #expect(m.handleViewKey(StructuredKey("m")))
        #expect(m.pickerRows.first?.title == "Revisão")
        #expect(m.pickerRows.first?.inFlow == true)
        #expect(m.pickerRows.dropFirst().allSatisfy { !$0.inFlow })
        StructuredRenderTests.settle(h)
        try StructuredRenderTests.png(h, "qv3-noteboard-picker-\(tag)")
        #expect(m.handleViewKey(StructuredKey("Escape")))
        #expect(m.pickerKey == nil)
        // `L` follows the flow: Fazendo → Revisão
        #expect(m.handleViewKey(StructuredKey("L", shift: true)))
        #expect(Kanban.parse(lt.read()).lanes[2].cards.contains { $0.text.hasPrefix("Quadro com fluxo") })
    }
}
#endif

#if canImport(AppKit)
/// `[!comment]` callouts in the reader and Live (LFM 1.4): bubble icon,
/// "@author · when" title with the `^id` hidden, folded = resolved.
@Suite("Comment callouts (LUMI_RENDER_DIR)", .serialized)
@MainActor
struct CommentCalloutRenderTests {
    static let note = """
    # Issue

    Corpo da issue.

    ## Comentários

    > [!comment]- @vinizap · 2026-12-07 21:02 ^c1
    > Movi para Revisão e a issue sumiu do quadro.

    > [!comment] @vinizap · 2026-12-08 10:00 ^c2
    > Voltou depois de reabrir o app. @ana pode olhar?

    > [!comment] @ana (agente) · 2026-12-08 10:05 · re ^c2 ^c3
    > Olhei: o índice não reabria.
    """

    @Test("reader + live, dark")
    func renders() throws {
        let doc = MarkdownParser.parse(Self.note)
        let callouts = doc.blocks.compactMap { b -> MarkdownCallout? in if case let .callout(c) = b { return c }; return nil }
        #expect(callouts.count == 3)
        #expect(callouts.allSatisfy { $0.kind == "comment" })
        #expect(callouts.first?.id == "c1")
        guard ParityRenderTests.dir != nil else { return }
        let theme = LumiTheme.tokyoNight
        let c = ParityRenderTests.readerView(Self.note, theme: theme, size: NSSize(width: 820, height: 700), title: "", tags: [])
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 700))
        c.scrollView.frame = page.bounds
        page.addSubview(c.scrollView)
        c.overlays.layout()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        c.overlays.layout()
        try ParityRenderTests.png(page, "qv3-comments-reader", background: MarkdownPalette.concrete(theme.tokens.background))
        let (view, _, scroll) = LivePreviewEditorTests.editor(Self.note, theme: theme, size: NSSize(width: 820, height: 700))
        LivePreviewEditorTests.settle(view)
        try ParityRenderTests.png(scroll, "qv3-comments-live", background: MarkdownPalette.concrete(theme.tokens.background))
    }
}
#endif
