#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Projects v2b on the Mac, offscreen (PNGs only with LUMI_RENDER_DIR):
/// a project board whose chips come from the issue notes, its issue
/// panel, the dd confirm, and the calendar's "todos os livros", 24 h,
/// note end times and the narrow month.
@Suite("Projects v2b renders", .serialized)
@MainActor
struct V2bRenderTests {
    static let today = "2026-12-03"
    static let P = "Projetos/Lumi App"

    func boardModel() async throws -> (KanbanBoardModel, [String: PMIssue]) {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        let list = PMIssue.list(from: try await b.runMulti("issue.list", args: .obj(["project": .str(GS(Self.P))])))
        let issues = Dictionary(list.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let m = KanbanBoardModel(doc: MemoryLiveText(b.texts["\(Self.P)/sprints/S2.md"]!))
        m.project = KanbanProjectHooks(move: { _, _, _ in true }, openIssue: { _ in true }, boardPath: "\(Self.P)/sprints/S2.md",
                                       issues: { issues }, openIssueSplit: { _ in true }, promote: { _ in })
        return (m, issues)
    }

    func panel(_ m: KanbanBoardModel, _ vm: KanbanBoardModel.CardVM, fm: JV, body: String) -> KanbanIssuePanelBuilder {
        KanbanIssuePanelBuilder { model, card in
            AnyView(IssuePanelView(issueKey: card.issue.flatMap(ProjectBoardIssues.key), lane: model.lanes[card.card.lane].lane.title,
                                   title: card.issue?.title ?? "", path: card.issue?.path ?? "", fields: IssueField.from(fm),
                                   body: MarkdownParser.parse(body), cursor: 1, editTick: 0, readOnly: false,
                                   onCommit: { _, _ in }, onOpen: {}, onSplit: {}, onClose: {}))
        }
    }

    @Test("project board: chips from the issue notes; the issue panel", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func board(theme: LumiTheme) async throws {
        let (m, _) = try await boardModel()
        let mode = theme.tokens.isDark ? "dark" : "light"
        let size = NSSize(width: 1280, height: 760)
        let h0 = StructuredRenderTests.host(KanbanBoardView(model: m, title: "S2", motion: false, embedded: true).lumiMotion(.reduced).environment(\.lumiMotionClock, 30), theme: theme, size: size)
        StructuredRenderTests.settle(h0, 0.6)
        try StructuredRenderTests.png(h0, "mac-v2b-project-board-\(mode)")
        let vm = try #require(m.lanes.flatMap(\.cards).first { $0.issue?.key == "APP-3" })
        m.cardClicked(vm)
        #expect(m.issuePanelCard?.id == vm.id)
        let fm = JV.obj(["lumi": .str("issue"), "title": .str("Perfil"), "status": .str("Fazendo"), "est": .int(5), "assignee": .str("bruno"),
                         "due": .str("2026-12-07"), "priority": .str("p2"), "epic": .str("[Autenticação](../epicos/Autenticação.md)")])
        let h = StructuredRenderTests.host(KanbanBoardView(model: m, title: "S2", motion: false, embedded: true).lumiMotion(.reduced).environment(\.lumiMotionClock, 30)
            .environment(\.kanbanIssuePanel, panel(m, vm, fm: fm, body: "# Perfil\n\nTela de perfil com foto, nome e bio.\n\n## Critérios\n\n- [ ] Editar a bio\n- [x] Mostrar o avatar\n")),
            theme: theme, size: size)
        StructuredRenderTests.settle(h, 0.6)
        try StructuredRenderTests.png(h, "mac-v2b-issue-panel-\(mode)")
    }

    @Test("dd: the inline y / n in the legend line", arguments: [LumiTheme.tokyoNight])
    func ddConfirm(theme: LumiTheme) async throws {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        let m = ProjectSheetModel(backend: b)
        m.embedded = true
        await m.start(want: nil, view: .sprint)
        m.cursor = 0
        m.handleKey("d"); m.handleKey("d")
        #expect(m.confirm != nil)
        let h = StructuredRenderTests.host(ProjectSheetView(model: m).lumiMotion(.reduced), theme: theme, size: NSSize(width: 1280, height: 760))
        StructuredRenderTests.settle(h, 0.6)
        try StructuredRenderTests.png(h, "mac-v2b-project-dd-confirm-dark")
    }

    // MARK: Calendar

    static func calendarEntries() throws -> [AgendaEntry] {
        var es = try CalendarPaneRenderTests.entries().map { e -> AgendaEntry in
            var e = e
            e.bookID = "home"
            e.bookName = "Trabalho"
            if e.title.contains("Workshop") { e.endTime = "12:30" }
            return e
        }
        let casa: [String: String] = [
            "Casa.md": """
            # Casa

            - [ ] Mercado da semana 📅 2026-12-03
            - [ ] Consulta no dentista [due:: 2026-12-03 17:30]
            - [ ] Pagar o condomínio 📅 2026-12-10
            - [ ] Aniversário da Lia 📅 2026-12-12
            - [ ] Jantar com a família [due:: 2026-12-04 20:00]
            """,
        ]
        let q = Ops.AgendaQuery(from: "2026-08-04", to: "2027-07-30", done: true, undated: false)
        es += try LocalAgenda.read(texts: casa, paths: Array(casa.keys), query: q, today: Self.today, daily: nil)
            .map { AgendaEntry(item: $0, bookID: "casa", bookName: "Casa") }
        return es
    }

    func calendar(_ view: CalendarViewKind, allBooks: Bool, fullDay: Bool = false, item: String? = nil) throws -> some View {
        let es = try Self.calendarEntries()
        var c = CalendarCursor(day: Self.today, view: view)
        c.minute = 15 * 60
        c.fullDay = fullDay
        c.item = item.flatMap { t in es.first { $0.title.contains(t) }?.id }
        return CalendarPaneView(entries: es, today: Self.today, cursor: .constant(c), filter: .constant(CalendarFilter()),
                                quickAdd: .constant(nil), actions: CalendarActions(base: AgendaActions(), resize: { _, _ in }),
                                dailyPreview: CalendarPaneRenderTests.book["Diário/2026-12-03.md"], onAgenda: {},
                                allBooks: allBooks, homeBook: "home", onToggleBooks: {})
    }

    @Test("calendar: todos os livros, 24 h, a note's end time, the narrow month")
    func calendars() throws {
        for t in [LumiTheme.tokyoNight, .catppuccinLatte] {
            let mode = t.tokens.isDark ? "dark" : "light"
            try PanesRenderTests.render(try calendar(.month, allBooks: true), size: CGSize(width: 1180, height: 820), theme: t,
                                        name: "mac-calendar-all-books-\(mode)")
            try PanesRenderTests.render(try calendar(.week, allBooks: true, fullDay: true, item: "Workshop"), size: CGSize(width: 1180, height: 820),
                                        theme: t, name: "mac-calendar-week-24h-\(mode)")
            try PanesRenderTests.render(try calendar(.day, allBooks: false, item: "Workshop"), size: CGSize(width: 1180, height: 820), theme: t,
                                        name: "mac-calendar-day-end-\(mode)")
            try PanesRenderTests.render(try calendar(.month, allBooks: true), size: CGSize(width: 390, height: 820), theme: t,
                                        name: "mac-calendar-month-narrow-\(mode)")
        }
    }
}
#endif
