import AppKit
import SwiftUI
import Testing
@testable import LumiKit
@testable import LumiUI

/// Owner feedback v0.4.1 (offscreen, nothing opens a window): date
/// chips in tasks, the issue note's calm header and comment timeline,
/// and the canvas timeline (`LUMI_RENDER_DIR` keeps the PNGs).
@MainActor
@Suite("Date chips, issue header, comment timeline, canvas timeline", .serialized)
struct DateChipRenderTests {
    static let timelineCanvas = #"""
{
	"nodes":[
		{"id":"t-kickoff","type":"text","text":"### Kickoff\nReunião de início 📅 2026-11-16 ✅ 2026-11-16","x":0,"y":180,"width":260,"height":120,"color":"5"},
		{"id":"t-proto","type":"text","text":"### Protótipo pronto\n- [x] marco concluído 📅 2026-11-27 ✅ 2026-11-27","x":300,"y":360,"width":260,"height":120,"color":"4"},
		{"id":"t-sprint2","type":"text","text":"### Fim do Sprint 2\n🛫 2026-11-30 📅 2026-12-11","x":1200,"y":180,"width":260,"height":120,"color":"5"},
		{"id":"t-hoje","type":"text","text":"### Hoje\n- [/] revisar o livro de exemplos 📅 2026-12-03 (@2026-12-03 18:00)","x":600,"y":540,"width":260,"height":140,"color":"2"},
		{"id":"t-convites","type":"text","text":"### Convites do beta\n- [!] enviar 📅 2026-12-04 (@2026-12-04 10:00)","x":900,"y":720,"width":260,"height":120,"color":"1"},
		{"id":"t-design","type":"text","text":"### Revisão de design\n📅 2026-12-04","x":900,"y":360,"width":260,"height":100,"color":"4"},
		{"id":"t-beta","type":"text","text":"### Beta fechado\nMarco 📅 2026-12-18","x":1500,"y":720,"width":260,"height":100,"color":"1"},
		{"id":"t-ferias","type":"text","text":"### Recesso\n🛫 2026-12-24 📅 2027-01-04","x":1800,"y":0,"width":260,"height":100},
		{"id":"t-semdata","type":"text","text":"### Sem data\nNós sem data vão para a última coluna.","x":2100,"y":0,"width":260,"height":100},
		{"id":"t-explica","type":"text","text":"# Linha do tempo\nCada nó com data vira uma **coluna** (por data) e cada **cor** vira uma faixa. Feito com o botão **Linha do tempo** do canvas ou `lumi op canvas.layout --args {\"algo\":\"timeline\"}`.","x":0,"y":-260,"width":420,"height":180,"color":"6"}
	],
	"edges":[
		{"id":"db00adcf6bf5cee4","fromNode":"t-kickoff","fromSide":"right","toNode":"t-proto","toSide":"left","label":"11 dias"},
		{"id":"2417f4389322d323","fromNode":"t-proto","fromSide":"right","toNode":"t-hoje","toSide":"left","color":"4"},
		{"id":"5e4c3fb8cd571ea3","fromNode":"t-convites","fromSide":"right","toNode":"t-beta","toSide":"left","color":"1","label":"antes do beta"}
	]
}
"""#

    static let issueBody = """
    Uma descrição curta da issue com um link e datas.

    ## Tarefas

    - [ ] escrever o rascunho 📅 2026-12-08
    - [ ] revisar com o time 📅 \(DateChips.today()) ⏳ 2026-12-09
    - [/] publicar a página 🛫 2026-12-03 📅 2026-12-15 (@2026-12-14 18:00)
    - [x] abrir a issue ✅ 2026-12-01 ➕ 2026-11-28

    ## Comentários

    > [!comment] @vinizap · 2026-12-10 19:43 ^c1
    > Primeiro comentário, com **negrito**.
    > # test
    > corpo depois do título.

    > [!comment] @ana · 2026-12-10 20:05 · re ^c1 ^c2
    > Respondendo ao primeiro.

    > [!comment]- @bot (agente) · 2026-12-09 08:00 · editado ^c3
    > Um tópico resolvido.
    """

    @Test("date chips: Space-free scan of every form")
    func scan() {
        let chips = DateChips.scan("- [ ] x 📅 2026-12-08 ⏳ 2026-12-10 (@2026-12-10 18:00) 🔁 every week", today: "2026-12-10")
        #expect(chips.map(\.icon) == [.overdue, .scheduled, .remind, .recurrence])
        #expect(chips[0].tone == .overdue)
        #expect(chips[1].tone == .today)
        #expect(chips[2].label.hasSuffix(" 18:00"))
        // A line with a done date reads done: nothing is overdue.
        let done = DateChips.scan("Kickoff 📅 2026-11-16 ✅ 2026-11-16", today: "2026-12-10")
        #expect(done.map(\.icon) == [.due, .done])
        #expect(done.allSatisfy { $0.tone == .muted })
        #expect(DateChips.scan("sem datas aqui", today: "2026-12-10").isEmpty)
    }

    @Test("canvas timeline columns")
    func columns() throws {
        guard case let .ok(doc) = Canvas.parse(Self.timelineCanvas) else { Issue.record("parse"); return }
        let t = try #require(CanvasBoardModel.timelineColumns(doc.nodes))
        #expect(t.columns.count >= 5)
        #expect(t.columns.map(\.x) == t.columns.map(\.x).sorted())
    }

    @Test("renders", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func renders(theme: LumiTheme) async throws {
        let mode = theme.tokens.isDark ? "dark" : "light"
        let reg = P2Registry.make(statuses: P2Registry.defaultStatuses, types: []).0 ?? P2Registry()
        let fm = JV.emptyObj()
        fm.set("lumi", .str("issue")); fm.set("status", .str("review")); fm.set("type", .str("task")); fm.set("priority", .str("p2"))
        fm.set("assignee", .str("vinizap")); fm.set("due", .str("2026-12-15"))
        let fields = IssueField.fromV2(fm)
        for layout in [IssuePropsLayout.top, .rail] {
            let reader = MarkdownReader(title: "Página de lançamento", text: Self.issueBody, readingWidth: 640, showsHeader: false)
            let header = IssuePropertiesHeader(path: "Issues/LUMI-1.md", issueKey: "LUMI-1", fields: fields, registry: reg, layout: layout,
                                               onHide: {}, onLayout: { _ in }) { _, _ in }
            let view = Group {
                if layout == .rail {
                    HStack(alignment: .top, spacing: 0) { reader; header }
                } else {
                    VStack(spacing: 0) { header; reader }
                }
            }
            try await DateIconRenderTests.shoot(view.background(theme.tokens.background), theme: theme, size: NSSize(width: 1000, height: 1150), name: "mac-issue-note-\(layout.rawValue)-\(mode)")
        }
        let m = CanvasBoardModel(doc: MemoryLiveText(Self.timelineCanvas))
        let h = StructuredRenderTests.host(CanvasBoardView(model: m, title: "Linha do tempo", motion: false, embedded: true)
                                           .environment(\.lumiMotionClock, 30), theme: theme, size: NSSize(width: 1400, height: 760))
        StructuredRenderTests.settle(h, 0.5)
        try StructuredRenderTests.png(h, "mac-canvas-timeline-\(mode)")
    }

    @Test("Live: chips off the cursor line take real width (wrap, no overlay)")
    func live() throws {
        guard ParityRenderTests.dir != nil else { return }
        let text = "# Live\n\n- [ ] corpo interativo, sem modo de edição 📅 2026-12-12\n    - [ ] tarefa aninhada com prazo vencido 📅 2026-12-01 🔁 every week\n- [ ] comentários no fim 📅 2026-12-10 (@2026-12-10 18:00)\n"
        let (view, _, scroll) = LivePreviewEditorTests.editor(text, theme: .tokyoNight, size: NSSize(width: 520, height: 360))
        view.refreshLive()
        LivePreviewEditorTests.settle(view)
        try ParityRenderTests.png(scroll, "mac-live-date-chips-dark", background: MarkdownPalette.concrete(LumiTheme.tokyoNight.tokens.background))
    }
}
