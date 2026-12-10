#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The flow Quadro and its floating panel (SPEC-QUADRO-VIVO §3, §11),
/// offscreen: a branching registry (Revisão over Reprovado, a return to
/// Fazendo), cards with tasks, overdue, returns and comments. PNGs land in
/// `LUMI_RENDER_DIR` (qv3-board-*, qv3-panel-*).
@Suite("Quadro vivo: flow board (offscreen)", .serialized)
@MainActor
struct P2FlowRenderTests {
    static let yaml = """
    projects:
      model: 2
    issues:
      prefix: LUMI
      seq: 260
      flow_policy: free
    issue_statuses:
      - id: backlog
        name: Backlog
        category: backlog
        default: true
        step: 0
      - id: todo
        name: A fazer
        category: todo
        step: 1
      - id: doing
        name: Fazendo
        category: active
        step: 2
        to: [review]
      - id: review
        name: Revisão
        category: active
        step: 3
        to: [done, rejected]
      - id: rejected
        name: Reprovado
        category: active
        step: 3
        to: [doing]
        icon: cross
        tone: danger
      - id: done
        name: Feito
        category: done
        step: 4
      - id: canceled
        name: Cancelado
        category: canceled
    """

    static func issue(_ key: String, _ title: String, _ status: String, rank: String, trail: String = "", body: String = "") -> String {
        """
        ---
        lumi: issue
        key: \(key)
        title: \(title)
        type: task
        status: \(status)
        projects: ["[[Projetos/lumi-mac]]"]
        rank: \(rank)
        \(trail)---
        \(body)
        """
    }

    static let texts: [String: String] = [
        "Projetos/lumi-mac.md": "---\nlumi: project\ntitle: lumi-mac\nstatus: active\n---\n# lumi-mac\n",
        "Issues/LUMI-251.md": issue("LUMI-251", "Quadro com fluxo ramificado", "doing", rank: "m",
                                    trail: "trail:\n  at: \"2026-12-08T14:03:12-03:00\"\n  path: todo doing review rejected doing\n  returns: 1\n  visits: doing:2 rejected:1 review:1 todo:1\n",
                                    body: """
                                    # Quadro

                                    - [x] passos com etapas empilhadas
                                    - [/] setas de volta tracejadas 📅 2026-12-12
                                    - [ ] painel com caminho 📅 2026-12-01
                                    - [ ] comentários no painel

                                    ## Comentários

                                    > [!comment]- @vinizap · 2026-12-07 21:02 ^c1
                                    > Movi para Revisão e a issue sumiu do quadro.

                                    > [!comment]- @vinizap (agente) · 2026-12-07 21:20 · re ^c1 ^c2
                                    > As aspas de `projects` eram removidas ao salvar.

                                    > [!comment] @vinizap · 2026-12-08 09:10 ^c3
                                    > Voltou depois de reabrir o app. @ana pode olhar?

                                    > [!comment] @ana (agente) · 2026-12-08 09:30 · re ^c3 ^c4
                                    > Olhei: o índice não reabria.
                                    """),
        "Issues/LUMI-252.md": issue("LUMI-252", "Progresso das tarefas no cartão", "review", rank: "m",
                                    body: "- [x] contar\n- [x] barra\n- [ ] texto\n"),
        "Issues/LUMI-253.md": issue("LUMI-253", "Regra: issue segue as tarefas", "todo", rank: "m"),
        "Issues/LUMI-254.md": issue("LUMI-254", "Atrasadas no cartão", "rejected", rank: "m",
                                    trail: "trail:\n  path: doing review rejected\n  returns: 0\n  visits: doing:1 rejected:1 review:1\n",
                                    body: "- [ ] corrigir 📅 2026-12-02\n"),
        "Issues/LUMI-255.md": issue("LUMI-255", "Comentários como callouts", "done", rank: "m", body: "- [x] parse\n- [x] serialize\n"),
        "Issues/LUMI-256.md": issue("LUMI-256", "Fluxo em quadros de notas", "backlog", rank: "m"),
        "Issues/LUMI-257.md": issue("LUMI-257", "Seletor mover para", "todo", rank: "n", body: "- [ ] 1-9\n"),
    ]

    static func model() async throws -> P2ViewModel {
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-08")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/lumi-mac.md", config: cfg)
        vm.commentAuthor = "vinizap"
        await vm.reload()
        vm.setView(.board)
        vm.toggleBacklogColumn()
        return vm
    }

    static func host(_ vm: P2ViewModel, theme: LumiTheme, size: NSSize = NSSize(width: 1280, height: 760)) -> NSHostingView<some View> {
        let root = P2ProjectView(model: vm)
            .environment(\.theme, theme.tokens)
            .environment(\.colorScheme, theme.tokens.isDark ? .dark : .light)
            .environment(\.lumiMotionPolicy, .reduced)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        h.appearance = NSAppearance(named: theme.tokens.isDark ? .darkAqua : .aqua)
        h.frame = NSRect(origin: .zero, size: size)
        // an offscreen window (never ordered front): scroll positions apply
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = h
        windows.append(win)
        return h
    }
    @MainActor static var windows: [NSWindow] = []

    /// The board's horizontal scroller (document wider than the viewport).
    static func boardScrolled(_ v: NSView) -> CGFloat {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        return all(v).compactMap { $0 as? NSScrollView }.map(\.contentView.bounds.minX).max() ?? 0
    }

    @Test("steps stack stages; arrows, chips, progress; the panel insets the board", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func board(theme: LumiTheme) async throws {
        let vm = try await Self.model()
        let tag = theme.tokens.isDark ? "dark" : "light"
        // five steps: Revisão and Reprovado stack in one
        #expect(vm.steps.count == 5)
        #expect(vm.steps.contains { $0.stages.count == 2 })
        #expect(vm.flowArrows.contains { $0.kind == "return" && $0.from == "rejected" && $0.to == "doing" })
        #expect(vm.flowArrows.contains { $0.kind == "branch" })
        let card = try #require(vm.row("Issues/LUMI-251.md"))
        #expect(card.extras.tasks?.total == 4)
        #expect(card.extras.late == 1)
        #expect(card.extras.returns == 1)
        #expect(card.extras.comments == 4)
        vm.click("Issues/LUMI-251.md")
        let h = Self.host(vm, theme: theme)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "qv3-board-\(tag)")

        // the panel: tasks, caminho, daqui vai para, comments, composer
        vm.handleKey("<Tab>")
        #expect(vm.panelOpen)
        for _ in 0..<20 { if !vm.panelInfo.tasks.isEmpty { break }; await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(vm.panelInfo.tasks.count == 4)
        #expect(vm.panelInfo.threads.count == 2)
        #expect(vm.panelTrail?.returns == 1)
        P2ProjectRenderTests.settle(h)
        P2ProjectRenderTests.settle(h)
        // LUMI-250: the board scrolled so the focused card is beside the panel
        #expect(Self.boardScrolled(h) > 100)
        try P2ProjectRenderTests.png(h, "qv3-panel-\(tag)")
        // a wider window: the same reveal, more of the board beside the panel
        vm.handleKey("<Esc>")
        if vm.panelOpen { vm.closePanel() }
        h.window?.contentView = nil
        let w = Self.host(vm, theme: theme, size: NSSize(width: 1600, height: 860))
        P2ProjectRenderTests.settle(w)
        vm.handleKey("<Tab>")
        #expect(vm.panelOpen)
        P2ProjectRenderTests.settle(w)
        // main-actor tasks (the reveal, the panel text) run on awaits
        try await Task.sleep(for: .milliseconds(400))
        P2ProjectRenderTests.settle(w)
        #expect(Self.boardScrolled(w) > 100)
        try P2ProjectRenderTests.png(w, "qv3-panel-1600-\(tag)")
    }

    @Test("h/l walk steps, j/k cross stacked stages, H follows the return")
    func keys() async throws {
        let vm = try await Self.model()
        vm.click("Issues/LUMI-252.md")   // Revisão (stacked over Reprovado)
        vm.handleKey("j")
        #expect(vm.cursorPath == "Issues/LUMI-254.md")   // into Reprovado
        vm.handleKey("k")
        #expect(vm.cursorPath == "Issues/LUMI-252.md")
        vm.handleKey("l")
        #expect(vm.cursorPath == "Issues/LUMI-255.md")   // Feito
        vm.handleKey("h")
        #expect(vm.cursorPath == "Issues/LUMI-252.md")   // per-step memory
        // L on Revisão follows its one forward transition; H on Reprovado its return
        #expect(QVFlow.resolve(vm.registry.statuses, policy: "free", status: "review", key: "L", trail: nil).to == "done")
        #expect(QVFlow.resolve(vm.registry.statuses, policy: "free", status: "rejected", key: "H", trail: nil).to == "doing")
        // m: every other stage, in-flow first, digits pick
        vm.handleKey("m")
        #expect(vm.picker?.items.first.map { vm.pickOff($0) } == false)
        vm.cancelPicker()
    }
}
#endif
