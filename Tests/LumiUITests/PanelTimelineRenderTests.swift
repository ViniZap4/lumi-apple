#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-290 / LUMI-291 / LUMI-235 offscreen: columns that size to their
/// cards and scroll inside, the quiet panel (SPEC-QUADRO-VIVO §10.5,
/// §11.1) with its line, grid, conversation sheet and full screen, compact
/// embeds and a link-only note-board card. PNGs land in `LUMI_RENDER_DIR`.
@Suite("The quiet panel, full screen and fitted columns (offscreen)", .serialized)
@MainActor
struct PanelTimelineRenderTests {
    static let issueText = """
    ---
    lumi: issue
    key: LUMI-222
    title: Teste do painel da issue
    type: feature
    status: doing
    priority: p1
    assignee: vinizap
    projects: ["[[Projetos/mac]]"]
    trail:
      at: "2026-12-08T09:20:00-03:00"
      path: todo doing review doing
      returns: 1
      visits: doing:2 review:1 todo:1
    ---
    Quadro: projeto [Meus testes](<../Meus testes.md>)

    ## O que conferir

    - [ ] Navegar pelo explorador entre pastas
    - [x] As pastas de projeto ficam escondidas

    ## Issue

    ![[LUMI-137 Explorador do Mac]]

    ## Comentários

    > [!comment]- @vinizap · 2026-12-07 21:02 ^c1
    > Movi para Revisão e a issue sumiu do quadro.

    > [!comment]- @ana (agente) · 2026-12-07 21:20 · re ^c1 ^c2
    > As aspas de `projects` eram removidas ao salvar.

    > [!comment] @vinizap · 2026-12-08 10:10 ^c3
    > ## Resumo
    > Voltou depois de reabrir o app:
    > - o índice não reabria
    > - `reload()` agora roda no foco
    >
    > @ana pode olhar?

    > [!comment] @ana · 2026-12-08 10:30 · re ^c3 ^c4
    > Olhei: **resolvido** no 8817556.
    """

    static let parentText = """
    ---
    lumi: issue
    key: LUMI-137
    title: Explorador do Mac colunas Miller desalinhadas
    status: doing
    ---
    # Explorador do Mac: colunas Miller desalinhadas

    A coluna do meio fica vazia ao navegar entre pastas várias vezes; os filhos aparecem deslocados.

    - [ ] reproduzir
    """

    static func texts(extra: Int = 0) -> [String: String] {
        var t = P2PanelRenderFixture.texts
        t["Issues/LUMI-222.md"] = issueText
        t["Issues/LUMI-137 Explorador do Mac.md"] = parentText
        for i in 0..<extra {
            t["Issues/LUMI-\(400 + i).md"] = """
            ---
            lumi: issue
            key: LUMI-\(400 + i)
            title: Cartão longo número \(i) com um título que quebra em duas linhas
            type: task
            status: todo
            projects: ["[[Projetos/mac]]"]
            rank: b\(String(format: "%03d", i))
            ---
            - [ ] uma tarefa
            """
        }
        return t
    }

    static func model(extra: Int = 0) async -> P2ViewModel {
        let cfg = P2Config.parseYAML(P2PanelRenderFixture.yaml)
        let texts = texts(extra: extra)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-08")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        vm.commentAuthor = "vinizap"
        await vm.reload()
        vm.setView(.board)
        installTransclusions(texts)
        return vm
    }

    static func installTransclusions(_ texts: [String: String]) {
        TransclusionCenter.shared.source = TransclusionSource(
            resolve: { name, _ in
                let hit = texts.keys.first { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "") == name || $0 == name }
                return hit.map { TransclusionSource.Note(key: $0, title: ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: ""), version: "1") }
            },
            load: { note in texts[note.key].map(ProjectText.stripFrontmatter) },
            open: { _, _ in })
    }

    static func waitPanel(_ vm: P2ViewModel) async throws {
        for _ in 0..<200 where vm.panelInfo.comments.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test("the quiet issue panel: line, grid, conversation line and sheet, full screen", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func panel(theme: LumiTheme) async throws {
        // pt-BR copy, whatever other suites bind meanwhile (L10n is task-local)
        try await L10n.$override.withValue(.ptBR) { @MainActor in
            let vm = await Self.model()
            let tag = theme.tokens.isDark ? "dark" : "light"
            vm.click("Issues/LUMI-222.md")
            let h = P2FlowRenderTests.host(vm, theme: theme, size: NSSize(width: 1280, height: 900))
            P2ProjectRenderTests.settle(h)
            vm.handleKey("<Tab>")
            try await Self.waitPanel(vm)
            #expect(vm.panelInfo.comments.count == 4)
            // the quiet note (SPEC-QUADRO-VIVO §10.5, §11.1): the line, the flow line, the conversation line
            #expect(vm.panelRows.first == .props && vm.panelRows.contains(.flow) && vm.panelRows.last == .conversation)
            #expect(vm.conversation.conv.open == 1 && vm.conversation.conv.resolved == 1)
            @MainActor func shot(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(250))
                P2ProjectRenderTests.settle(h)
                P2ProjectRenderTests.settle(h)
                try P2ProjectRenderTests.png(h, name + "-\(tag)")
            }
            try await shot("quiet-panel")
            // the grid in place of the line (Space v p)
            vm.handleKey("<Space>"); vm.handleKey("v"); vm.handleKey("p")
            #expect(vm.panelPropsOpen)
            try await shot("quiet-panel-grid")
            vm.handleKey("<Space>"); vm.handleKey("v"); vm.handleKey("p")
            // the sheet: the list, then a thread
            vm.handleKey("G")
            vm.handleKey("<CR>")
            #expect(vm.conversation.isOpen)
            try await shot("quiet-panel-sheet")
            vm.handleKey("<CR>")
            #expect(vm.conversation.level == .thread("c1") || vm.conversation.level == .thread("c3"))
            try await shot("quiet-panel-thread")
            // the composer, replying
            vm.handleKey("r")
            #expect(vm.conversation.composing)
            vm.conversation.draft = "Conferi: **ok** agora."
            try await shot("quiet-panel-composer")
            vm.conversation.leaveComposer()
            vm.handleKey("<Esc>")
            #expect(!vm.conversation.isOpen)
            // full screen: Ctrl-w z; Esc leaves it before closing
            vm.handleKey("<C-w>")
            vm.handleKey("z")
            #expect(vm.panelZoomed)
            vm.handleKey("g")
            vm.handleKey("g")
            try await shot("quiet-full")
            vm.handleKey("<Space>"); vm.handleKey("v"); vm.handleKey("c")
            try await shot("quiet-full-sheet")
            vm.handleKey("<Esc>")   // the sheet
            vm.handleKey("<Esc>")   // full screen
            #expect(!vm.panelZoomed)
            #expect(vm.panelOpen)
            // the body edited in place
            vm.handleKey("i")
            #expect(vm.mode == .bodyEdit)
            #expect(vm.bodyDraft?.contains("## Comentários") == false)
            vm.handleKey("<Esc>")
            #expect(vm.bodyDraft == nil)
            h.window?.contentView = nil
        }
    }

    @Test("a long Quadro column sizes to the screen and scrolls inside", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func longColumn(theme: LumiTheme) async throws {
        let vm = await Self.model(extra: 24)
        let tag = theme.tokens.isDark ? "dark" : "light"
        let h = P2FlowRenderTests.host(vm, theme: theme, size: NSSize(width: 1280, height: 760))
        P2ProjectRenderTests.settle(h)
        let todo = try #require(vm.columns.first { $0.id == "todo" })
        vm.click(todo.rows[0].path)
        for _ in 0..<18 { vm.handleKey("j"); P2ProjectRenderTests.settle(h) }
        try await Task.sleep(for: .milliseconds(300))
        P2ProjectRenderTests.settle(h)
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let scrollers = all(h).compactMap { $0 as? NSScrollView }
        // a column scroller bounded by the window, scrolled down to the card
        let col = scrollers.first { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 50 && $0.frame.height < 760 }
        #expect(col != nil, "the long column must be its own bounded scroller")
        #expect((col?.contentView.bounds.minY ?? 0) > 0, "the column scrolled to the focused card")
        // short columns stay as tall as their cards
        let short = scrollers.filter { $0.frame.height < 300 && $0.frame.height > 20 }
        #expect(!short.isEmpty, "short columns hug their cards")
        try P2ProjectRenderTests.png(h, "m2-quadro-long-\(tag)")
        // with the panel open: the same column, still scrolling inside
        vm.handleKey("<Tab>")
        try await Task.sleep(for: .milliseconds(400))
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "m2-quadro-long-panel-\(tag)")
        h.window?.contentView = nil
    }

    static let board = """
    ---
    kanban-plugin: board
    ---

    ## A fazer

    - [ ] ![[LUMI-137 Explorador do Mac]]
    \((0..<16).map { "- [ ] Cartão \($0) da coluna longa" }.joined(separator: "\n"))

    ## Fazendo

    - [ ] Um cartão só

    ## Feito

    - [x] Outro cartão


    %% kanban:settings
    ```
    {"kanban-plugin":"board"}
    ```
    %%
    """

    @Test("note Kanban: lanes fit and scroll; a link-only card opens its note in the panel", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func kanban(theme: LumiTheme) async throws {
        Self.installTransclusions(Self.texts())
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.board))
        m.todayProvider = { "2026-12-08" }
        m.notes = [CanvasNoteRef(path: "Issues/LUMI-137 Explorador do Mac.md", title: "Explorador do Mac colunas Miller desalinhadas")]
        let vm = try #require(m.lanes.first?.cards.first)
        #expect(m.linkedNote(vm) == "LUMI-137 Explorador do Mac")
        m.cardClicked(vm)
        #expect(m.detailCard?.id == vm.id)
        let tag = theme.tokens.isDark ? "dark" : "light"
        let size = NSSize(width: 1280, height: 720)
        let root = KanbanBoardView(model: m, title: "Quadro de testes", motion: false)
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = h
        P2FlowRenderTests.windows.append(win)
        P2ProjectRenderTests.settle(h)
        try await Task.sleep(for: .milliseconds(300))
        P2ProjectRenderTests.settle(h)
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let lane = all(h).compactMap { $0 as? NSScrollView }.first { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 50 && $0.frame.height < 720 }
        #expect(lane != nil, "the long lane is its own bounded scroller")
        try P2ProjectRenderTests.png(h, "m2-kanban-panel-\(tag)")
        win.contentView = nil
    }

    @Test("compact embed in the panel body", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func embed(theme: LumiTheme) async throws {
        Self.installTransclusions(Self.texts())
        let tag = theme.tokens.isDark ? "dark" : "light"
        let body = IPBody(segments: [.prose("## Issue\n\n![[LUMI-137 Explorador do Mac]]\n\nVeja também [[Quadro vivo]].")], tasks: [], today: "2026-12-08",
                          emptyText: "", cycle: { _ in }, pick: { _, _ in }, focus: { _ in })
            .padding(16)
            .frame(width: 440)
            .background(theme.tokens.background)
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
        let h = NSHostingView(rootView: body)
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        h.frame = NSRect(x: 0, y: 0, width: 440, height: 220)
        P2ProjectRenderTests.settle(h)
        try await Task.sleep(for: .milliseconds(300))
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "m2-embed-\(tag)")
    }
}
#endif
