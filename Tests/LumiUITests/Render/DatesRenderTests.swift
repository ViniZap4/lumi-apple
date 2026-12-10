#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of the dates batch (2026-12-02): agenda, calendar
/// month / week, the card detail with recurrence and reminder. PNGs only
/// with LUMI_RENDER_DIR; nothing opens a window.
@Suite("Dates renders (offscreen PNGs when LUMI_RENDER_DIR is set)", .serialized)
@MainActor
struct DatesRenderTests {
    static let today = "2026-12-02"
    static let book: [String: String] = [
        "Projetos/Lançamento.md": """
        # Lançamento

        - [ ] Pagar fornecedor 📅 2026-11-30 #financeiro
        - [ ] Ligar para a gráfica 📅 2026-12-02 (@2026-12-02 14:30) 🔼
        - [ ] Revisar contrato ⏳ 2026-12-03 @ana
        - [ ] Regar as plantas 🔁 every week 📅 2026-12-05
        - [ ] Apresentação [due:: 2026-12-09 10:00]
        - [ ] Viagem a Lisboa 🛫 2026-12-14 📅 2026-12-18
        - [ ] Organizar a estante
        - [x] Enviar proposta ✅ 2026-12-01 📅 2026-12-01
        """,
        "Quadro.md": """
        ---
        kanban-plugin: board
        ---

        ## A fazer

        - [ ] Roteiro do vídeo @{2026-12-04} @@{09:00} #p1
        - [ ] Retrospectiva @{2026-12-11} 🔁 every 2 weeks (@2026-12-11 08:45)

        ## Fazendo

        - [ ] Landing page @{2026-12-07}

        """,
        "Diário/2026-12-01.md": "# 1 dez\n",
        "Diário/2026-12-02.md": "# 2 dez\n",
        "Mapa.canvas": #"{"nodes":[{"id":"n1","type":"text","text":"Workshop 📅 2026-12-10","x":0,"y":0,"width":200,"height":80,"color":"5"}],"edges":[]}"#,
    ]

    static func entries() throws -> [AgendaEntry] {
        let q = Ops.AgendaQuery(from: "2026-08-04", to: "2027-07-30", done: true, undated: true)
        return try LocalAgenda.read(texts: book, paths: Array(book.keys), query: q, today: today, daily: nil)
            .map { AgendaEntry(item: $0, bookID: "b") }
    }

    func surface(_ tab: DatesSurfaceView.Tab, _ mode: CalendarMode, list: Bool) throws -> some View {
        let all = try Self.entries()
        let shown = list ? all.filter { !$0.item.done && $0.item.kind != "daily" || $0.item.kind == "daily" && $0.day == Self.today } : all
        return DatesSurfaceView(entries: shown, today: Self.today, title: "Agenda · Exemplos", tab: .constant(tab), mode: .constant(mode),
                                anchor: .constant(Self.today), selection: .constant(shown.first { $0.title == "Ligar para a gráfica" }?.id),
                                actions: AgendaActions(), onToday: {}, onClose: {})
    }

    @Test("agenda sections")
    func agenda() throws {
        let g = AgendaSection.group(try Self.entries().filter { !$0.item.done }, today: Self.today)
        #expect(g.map(\.0) == [.overdue, .today, .tomorrow, .week, .later, .undated])
        for t in [LumiTheme.tokyoNight, .defaultLight] {
            try PanesRenderTests.render(try surface(.agenda, .month, list: true), size: CGSize(width: 900, height: 760), theme: t,
                                        name: "mac-agenda" + (t.tokens.isDark ? "" : "-light"))
        }
    }

    @Test("calendar month and week")
    func calendar() throws {
        try PanesRenderTests.render(try surface(.calendar, .month, list: false), size: CGSize(width: 980, height: 700), theme: .tokyoNight,
                                    name: "mac-calendar-month")
        try PanesRenderTests.render(try surface(.calendar, .week, list: false), size: CGSize(width: 980, height: 520), theme: .tokyoNight,
                                    name: "mac-calendar-week")
    }

    @Test("card detail with recurrence and reminder")
    func cardDetail() throws {
        let text = Self.book["Quadro.md"]!
        let m = KanbanBoardModel(doc: MemoryLiveText(text))
        let vm = try #require(m.lanes.first?.cards.dropFirst().first)
        #expect(m.dates(vm).recurrence == "every 2 weeks")
        #expect(m.dates(vm).remind == "2026-12-11 08:45")
        m.openDetail(vm)
        try PanesRenderTests.render(KanbanCardDetail(model: m, vm: vm, today: Self.today), size: CGSize(width: 360, height: 760),
                                    theme: .tokyoNight, name: "mac-card-detail")
        m.closeDetail()
        // The fixed "today" first: setting the filter rebuilds the lanes,
        // and a real clock made the "soon" set drift with the date.
        m.todayProvider = { Self.today }
        m.dueFilter = .soon
        #expect(m.lanes.flatMap(\.cards).map(\.meta.title) == ["Roteiro do vídeo"])
        m.dueFilter = .all
        m.showCalendar = true
        try PanesRenderTests.render(KanbanBoardView(model: m, title: "Quadro", motion: false), size: CGSize(width: 980, height: 700),
                                    theme: .tokyoNight, name: "mac-board-calendar")
    }
}
#endif
