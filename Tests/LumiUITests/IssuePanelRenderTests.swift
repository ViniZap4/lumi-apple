#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-271 / LUMI-272: both panel shapes offscreen. PNGs land in
/// `LUMI_RENDER_DIR` (fb-issue-panel-*, fb-card-panel-*).
@Suite("Issue and card panels (offscreen)", .serialized)
@MainActor
struct IssuePanelRenderTests {
    @Test("the issue panel is the note: header, chips, body with tasks, flow, comments", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func issuePanel(theme: LumiTheme) async throws {
        let cfg = P2Config.parseYAML(P2PanelRenderFixture.yaml)
        let mem = MemoryProjectBackend(texts: P2PanelRenderFixture.texts, today: "2026-12-08")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        vm.commentAuthor = "vinizap"
        await vm.reload()
        vm.setView(.board)
        vm.click("Issues/LUMI-271.md")
        let tag = theme.tokens.isDark ? "dark" : "light"
        let h = P2FlowRenderTests.host(vm, theme: theme, size: NSSize(width: 1280, height: 980))
        P2ProjectRenderTests.settle(h)
        vm.handleKey("<Tab>")
        for _ in 0..<100 where vm.panelInfo.tasks.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(vm.panelInfo.tasks.count == 4)
        vm.handleKey("J")
        vm.handleKey("j")
        try await Task.sleep(for: .milliseconds(200))
        P2ProjectRenderTests.settle(h)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "fb-issue-panel-\(tag)")
    }

    @Test("the card panel: same width, one task list, chips, notas de apoio, promote preview", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func cardPanel(theme: LumiTheme) async throws {
        let m = KanbanBoardModel(doc: MemoryLiveText(CardPanelFixture.board))
        m.todayProvider = { "2026-12-08" }
        m.notes = CardPanelFixture.notes
        let vm = try #require(m.lanes.first?.cards.first)
        m.openDetail(vm)
        let tag = theme.tokens.isDark ? "dark" : "light"
        let w = KanbanCardDetail.width(board: 1280)
        #expect(w >= 360 && w <= 560)
        try PanesRenderTests.render(KanbanCardDetail(model: m, vm: vm, today: "2026-12-08").padding(10),
                                    size: CGSize(width: w + 20, height: 980), theme: theme, name: "fb-card-panel-\(tag)")
        m.runPanelAction(vm, "promote")
        try PanesRenderTests.render(KanbanCardDetail(model: m, vm: m.detailCard ?? vm, today: "2026-12-08").padding(10),
                                    size: CGSize(width: w + 20, height: 980), theme: theme, name: "fb-card-panel-promote-\(tag)")
        // the whole board with the panel docked, on the issue panel's width
        m.detailAsk = nil
        try PanesRenderTests.render(KanbanBoardView(model: m, title: "Quadro", motion: false), size: CGSize(width: 1280, height: 760),
                                    theme: theme, name: "fb-card-board-\(tag)")
    }
}

enum CardPanelFixture {
    static let board = """
    ---
    kanban-plugin: board
    ---

    ## A fazer

    - [ ] Revisar o painel do cartão @{2026-12-12} #mac
    	O cartão não tem **nota própria**: o texto dele é a descrição.
    	- [x] largura igual à do painel da issue
    	- [/] uma lista de tarefas só 📅 2026-12-10
    	- [ ] sem emoji no texto 📅 2026-12-01 🔁 every week
    	Veja [[Specs/Quadro vivo]] e [[Briefs/issue-model]].

    ## Feito

    - [x] Outro cartão


    %% kanban:settings
    ```
    {"kanban-plugin":"board"}
    ```
    %%
    """

    static let notes: [CanvasNoteRef] = [
        CanvasNoteRef(path: "Specs/Quadro vivo.md", title: "Quadro vivo"),
        CanvasNoteRef(path: "Briefs/issue-model.md", title: "Modelo de issues"),
        CanvasNoteRef(path: "Notas/Reunião.md", title: "Reunião"),
    ]
}

enum P2PanelRenderFixture {
    static let yaml = """
    projects:
      model: 2
    issues:
      prefix: LUMI
      seq: 300
    issue_statuses:
      - id: todo
        name: A fazer
        category: todo
        default: true
        step: 0
      - id: doing
        name: Fazendo
        category: active
        step: 1
        to: [review]
      - id: review
        name: Revisão
        category: active
        step: 2
        to: [done]
      - id: done
        name: Feito
        category: done
        step: 3
    """

    static let texts: [String: String] = [
        "Projetos/mac.md": "---\nlumi: project\ntitle: lumi-mac\nstatus: active\n---\n",
        "Issues/LUMI-270.md": "---\nlumi: issue\nkey: LUMI-270\ntitle: Cartões com progresso\ntype: feature\nstatus: todo\nprojects: [\"[[Projetos/mac]]\"]\n---\n- [ ] um\n",
        "Issues/LUMI-271.md": """
        ---
        lumi: issue
        key: LUMI-271
        title: O painel da issue é a própria nota
        type: feature
        status: doing
        priority: p1
        assignee: vinizap
        labels: [painel, mac]
        projects: ["[[Projetos/mac]]"]
        trail:
          path: todo doing review doing
          returns: 1
        ---
        O dono testou no app: as tarefas apareciam **duas vezes** e o corpo ficava espremido no fim.

        ## O que fazer

        - [x] cabeçalho compacto com progresso
        - [/] corpo interativo, sem modo de edição 📅 2026-12-12
          - [ ] tarefa aninhada com prazo vencido 📅 2026-12-01 🔁 every week
        - [ ] comentários no fim, estilo GitHub

        Veja também [[Quadro vivo]].

        ## Comentários

        > [!comment]- @vinizap · 2026-12-07 21:02 ^c1
        > Movi para Revisão e a issue sumiu do quadro.

        > [!comment]- @vinizap (agente) · 2026-12-07 21:20 · re ^c1 ^c2
        > As aspas de `projects` eram removidas ao salvar.

        > [!comment] @vinizap · 2026-12-08 09:10 ^c3
        > Voltou depois de reabrir o app. @ana pode olhar?

        > [!comment] @ana (agente) · 2026-12-08 09:30 · re ^c3 ^c4
        > Olhei: o índice não reabria.
        """,
    ]
}
#endif
