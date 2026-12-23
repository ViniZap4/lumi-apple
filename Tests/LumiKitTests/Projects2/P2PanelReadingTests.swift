import Foundation
import Testing
@testable import LumiKit

/// The panel body reads first (SPEC-QUADRO-VIVO §11 "Reading first",
/// SPEC-KEYMAP §4.13, `change: PANELREAD`): the issue panel and the card
/// panel open rendered; `e` / `Enter` / `i` / `a` on the body row or a
/// double-click enter the editor; `Esc` reads again; clicks on links and
/// checkboxes never enter. A first `# H1` equal to the title is not
/// rendered.
@MainActor
@Suite("Panel body: Reading first (PANELREAD)")
struct P2PanelReadingTests {
    static let issue = """
    ---
    lumi: issue
    key: LUMI-300
    title: O painel lê primeiro
    type: task
    status: doing
    projects: ["[[Projetos/mac]]"]
    ---

    # O  painel LÊ primeiro

    Primeiro parágrafo
    em duas linhas.

    - [ ] uma tarefa
    - [x] feita

    Veja [o quadro](Quadro.md) aqui.

    ## Comentários

    > [!comment] @vinizap · 2026-12-07 21:02 ^c1
    > Primeiro.
    """

    static func open(canWrite: Bool = true) async throws -> (P2ViewModel, MemoryProjectBackend) {
        let cfg = P2Config.parseYAML(P2PanelKeysTests.yaml)
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
            "Issues/LUMI-300.md": issue,
            "Issues/LUMI-301.md": "---\nlumi: issue\nkey: LUMI-301\ntitle: Outra\nstatus: todo\nprojects: [\"[[Projetos/mac]]\"]\n---\nCorpo.\n",
        ], today: "2026-12-08")
        mem.p2 = cfg
        mem.canWrite = canWrite
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        vm.panelLiveBody = true
        await vm.reload()
        vm.setView(.list)
        vm.click("Issues/LUMI-300.md")
        vm.openPanel()
        for _ in 0..<100 where vm.panelText.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        return (vm, mem)
    }

    @Test("the panel opens in Reading; e / Enter / i / a on the body row enter the editor in their vim mode")
    func entries() async throws {
        let (vm, _) = try await Self.open()
        #expect(vm.panelBodyMode == .reading && !vm.panelEditing)
        vm.handleKey("J")
        #expect(vm.panelCurrentRow == .body)
        // x means nothing on the body row
        #expect(vm.resolve("x") == nil)
        for (key, mode) in [("e", PanelEntryMode.normal), ("<CR>", .normal), ("i", .insert), ("a", .append)] {
            let token = vm.panelEditorFocus
            #expect(vm.handleKey(key), "\(key)")
            #expect(vm.panelBodyMode == .editing && vm.panelEditing && vm.panelEditorFocus == token + 1, "\(key)")
            #expect(vm.panelCaretRequest?.mode == mode, "\(key)")
            // Esc in the editor's idle Normal (its hook): Reading, the body row, the panel keeps the keys
            vm.leaveBodyEditor()
            #expect(vm.panelBodyMode == .reading && !vm.panelEditing && vm.panelFocused && vm.panelCurrentRow == .body, "\(key)")
        }
    }

    @Test("the first entry lands on the first paragraph's last character; then the remembered caret; a new note forgets it")
    func caret() async throws {
        let (vm, _) = try await Self.open()
        vm.handleKey("J")
        vm.handleKey("e")
        let shown = vm.panelShownText as NSString
        let want = shown.range(of: "linhas.").location + 6
        #expect(vm.panelCaretRequest == PanelCaretRequest(offset: want, exact: false, mode: .normal))
        // the editor reports its caret as it lets go
        vm.bodyEditorFocused()
        vm.bodyEditorCaret(42)
        vm.leaveBodyEditor()
        vm.handleKey("i")
        #expect(vm.panelCaretRequest == PanelCaretRequest(offset: 42, exact: true, mode: .insert))
        vm.leaveBodyEditor()
        // another note: Reading, nothing remembered
        vm.closePanel()
        vm.click("Issues/LUMI-300.md")
        vm.openPanel()
        #expect(vm.panelBodyMode == .reading)
        vm.handleKey("J")
        vm.handleKey("e")
        #expect(vm.panelCaretRequest?.exact == false)
    }

    @Test("a double-click enters in Normal at the clicked spot")
    func doubleClick() async throws {
        let (vm, _) = try await Self.open()
        let reading = vm.panelReading
        // the block "Veja [o quadro](Quadro.md) aqui." in what Reading parsed
        let lines = reading.text.components(separatedBy: "\n")
        let line = try #require(lines.firstIndex { $0.hasPrefix("Veja") })
        vm.panelReadingDoubleClicked(PanelClickSpot(line: line, endLine: line + 1, word: "aqui", occurrence: 0, inWord: 1))
        #expect(vm.panelBodyMode == .editing && vm.panelEditing)
        let at = (vm.panelShownText as NSString).range(of: "aqui").location + 1
        #expect(vm.panelCaretRequest == PanelCaretRequest(offset: at, exact: true, mode: .normal))
    }

    @Test("a link click follows without entering; a checkbox click runs the task op and stays in Reading")
    func clicks() async throws {
        let (vm, mem) = try await Self.open()
        var followed: [String] = []
        vm.onLink = { url, from in followed.append(url.lastPathComponent + "@" + from); return true }
        #expect(vm.panelReadingLink(URL(string: "Quadro.md")!))
        #expect(followed == ["Quadro.md@Issues/LUMI-300.md"])
        #expect(vm.panelBodyMode == .reading && !vm.panelEditing)
        // the first checkbox Reading shows is the note's first task
        vm.panelReadingTask(try #require(MarkdownParser.parse(vm.panelReading.text).tasks.first))
        for _ in 0..<100 where (mem.texts["Issues/LUMI-300.md"] ?? "").contains("- [ ] uma tarefa") {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!(mem.texts["Issues/LUMI-300.md"] ?? "").contains("- [ ] uma tarefa"))
        #expect((mem.texts["Issues/LUMI-300.md"] ?? "").contains("uma tarefa"))
        #expect(vm.panelBodyMode == .reading && !vm.panelEditing)
    }

    @Test("Esc with the editor shown but not focused reads again before it closes the panel")
    func escUnfocused() async throws {
        let (vm, _) = try await Self.open()
        vm.handleKey("J")
        vm.handleKey("e")
        vm.bodyEditorFocused()
        vm.bodyEditorBlurred()
        #expect(vm.panelBodyMode == .editing && !vm.panelEditing)
        #expect(vm.handleKey("<Esc>"))
        #expect(vm.panelBodyMode == .reading && vm.panelOpen)
        vm.handleKey("<Esc>")
        #expect(!vm.panelOpen)
    }

    @Test("read-only: the entry keys and the double-click refuse with the notice and stay in Reading")
    func readOnly() async throws {
        let (vm, _) = try await Self.open(canWrite: false)
        var notices: [String] = []
        vm.onFlash = { text, warn, _ in if warn { notices.append(text) } }
        vm.handleKey("J")
        #expect(vm.panelCurrentRow == .body)
        vm.handleKey("e")
        vm.panelReadingDoubleClicked(PanelClickSpot(line: 0, word: ""))
        #expect(vm.panelBodyMode == .reading && !vm.panelEditing)
        #expect(notices.count == 2)
    }

    @Test("the title H1 is not rendered: ATX or setext, case, whitespace and markup ignored; any other heading stays")
    func titleRule() {
        let t = "O painel lê primeiro"
        #expect(PanelReading.text("# O painel lê primeiro\n\nCorpo.", title: t) == ("Corpo.", 24))
        #expect(PanelReading.text("\n#   o  PAINEL **lê** primeiro  #\nCorpo.", title: t).text == "Corpo.")
        #expect(PanelReading.text("O painel lê primeiro\n====\n\nCorpo.", title: t).text == "Corpo.")
        // an H2, another title, a heading after prose: rendered
        #expect(PanelReading.text("## O painel lê primeiro\nCorpo.", title: t).cut == 0)
        #expect(PanelReading.text("# Outro título\nCorpo.", title: t).cut == 0)
        #expect(PanelReading.text("Antes.\n\n# O painel lê primeiro", title: t).cut == 0)
        #expect(PanelReading.text("# Título", title: "").cut == 0)
        // only the title: nothing left to read
        #expect(PanelReading.text("# O painel lê primeiro", title: t).text == "")
        // the editor keeps it: the cut maps Reading offsets back
        let shown = "# O painel lê primeiro\n\nCorpo."
        let r = PanelReading.text(shown, title: t)
        #expect((shown as NSString).substring(from: r.cut) == r.text)
        // C# keeps its # (a closing run needs a space before it)
        #expect(PanelReading.text("# Aprender C#\n\nx", title: "Aprender C#").text == "x")
        #expect(NoteLine.headingOf("# Aprender C#")?.text == "Aprender C#")
        #expect(NoteLine.headingOf("# Aprender C# ##")?.text == "Aprender C#")
        #expect(NoteLine.headingOf("## ##")?.text == "")
    }

    @Test("the landing character: the first paragraph's last character, never a heading's #")
    func landing() {
        let t = "Título"
        let a = "# Título\n\n## Seção\n\n- [ ] tarefa\n\nUm parágrafo\ncontinua.\n\nOutro."
        #expect(PanelReading.landing(a, title: t) == (a as NSString).range(of: "continua.").location + 8)
        // no paragraph: the first non-blank line after the title
        let b = "# Título\n\n## Seção"
        #expect(PanelReading.landing(b, title: t) == (b as NSString).length - 1)
        // nothing after the title: its last character; empty: 0
        #expect(PanelReading.landing("# Título", title: t) == 7)
        #expect(PanelReading.landing("", title: t) == 0)
        // a setext heading is not a paragraph
        let c = "Cabeçalho\n---\n\nTexto."
        #expect(PanelReading.landing(c, title: t) == (c as NSString).length - 1)
    }

    @Test("the card panel: Reading first, e / i / a enter, Escape reads again before it closes")
    func cardPanel() throws {
        let board = """
        ---
        kanban-plugin: board
        ---

        ## A fazer

        - [ ] Revisar o painel
        \tPrimeira linha da descrição.
        \t- [ ] uma tarefa

        """
        let m = KanbanBoardModel(doc: MemoryLiveText(board))
        let vm = try #require(m.lanes.first?.cards.first)
        m.openDetail(vm)
        #expect(m.detailBodyMode == .reading)
        _ = m.handleKey(StructuredKey("J"))
        #expect(m.detailCurrentRow == .body)
        _ = m.handleKey(StructuredKey("i"))
        #expect(m.detailBodyMode == .editing && m.detailEditing && m.detailCaretRequest?.mode == .insert)
        #expect(m.detailCaretRequest?.exact == false)
        // the editor's own Esc: Reading, the body row
        m.cardBodyCaret(5)
        m.leaveCardBody()
        #expect(m.detailBodyMode == .reading && m.detailCurrentRow == .body)
        _ = m.handleKey(StructuredKey("a"))
        #expect(m.detailCaretRequest == PanelCaretRequest(offset: 5, exact: true, mode: .append))
        // Escape from the board's keys: Reading first, then the panel closes
        _ = m.handleKey(StructuredKey("Escape"))
        #expect(m.detailBodyMode == .reading && m.detailKey != nil)
        _ = m.handleKey(StructuredKey("Escape"))
        #expect(m.detailKey == nil)
    }

    @Test("one Esc in the card's description editor writes exactly one card.edit")
    func cardOneEscOneEdit() throws {
        let board = """
        ---
        kanban-plugin: board
        ---

        ## A fazer

        - [ ] Revisar o painel
        \tPrimeira linha.

        """
        let lt = MemoryLiveText(board)
        let m = KanbanBoardModel(doc: lt)
        var writes = 0
        let sub = lt.subscribe { if !$0 { writes += 1 } }
        defer { sub.cancel() }
        let vm = try #require(m.lanes.first?.cards.first)
        m.openDetail(vm)
        _ = m.handleKey(StructuredKey("J"))
        _ = m.handleKey(StructuredKey("e"))
        m.cardBodyFocused()
        // the editor's Esc (leave), then the unmount's blur, both with the
        // view's stale card
        m.cardBodyLeave(vm, "Primeira linha, editada.")
        m.cardBodyBlurred(vm, "Primeira linha, editada.")
        #expect(writes == 1)
        #expect(m.detailBodyMode == .reading)
        #expect(m.detailCard?.meta.body == "Primeira linha, editada.")
        // a click elsewhere while editing commits once too
        _ = m.handleKey(StructuredKey("e"))
        m.cardBodyFocused()
        let cur = try #require(m.detailCard)
        m.cardBodyBlurred(cur, "Outra.")
        m.cardBodyBlurred(cur, "Outra.")
        #expect(writes == 2)
    }

    @Test("a double-click maps to the rendered n-th word: link destinations and wikilink targets do not count")
    func offsetSkipsHiddenSource() {
        let src = "Veja [plano](plano.md) e [[plano|o plano]] e o plano."
        let ns = src as NSString
        // rendered: "Veja plano e o plano e o plano." — the third "plano"
        let at = PanelReading.offset(of: PanelClickSpot(line: 0, word: "plano", occurrence: 2, inWord: 1), in: src)
        #expect(at == ns.range(of: "plano.", options: .backwards).location + 1)
        let second = PanelReading.offset(of: PanelClickSpot(line: 0, word: "plano", occurrence: 1), in: src)
        #expect(second == ns.range(of: "o plano]]").location + 2)
    }
}
