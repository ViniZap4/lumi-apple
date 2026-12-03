#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The redesigned calendar (owner 2026-12-03) offscreen: month, week,
/// day, dark + light. PNGs only with LUMI_RENDER_DIR.
@Suite("Calendar pane renders", .serialized)
@MainActor
struct CalendarPaneRenderTests {
    static let today = "2026-12-03"
    static let book: [String: String] = [
        "Trabalho.md": """
        # Trabalho

        - [ ] Renovar o domínio 📅 2026-11-30
        - [ ] Entregar o relatório 📅 2026-12-03 ⏫ #trabalho
        - [ ] Ligar para o contador [due:: 2026-12-03 15:30] @ana
        - [/] Escrever o artigo do blog 📅 2026-12-03
        - [ ] Revisão de código [due:: 2026-12-03 15:00]
        - [ ] Standup [due:: 2026-12-04 09:30]
        - [ ] 1:1 com Ana [due:: 2026-12-04 09:45]
        - [ ] Almoço com o time [due:: 2026-12-04 12:00]
        - [ ] Reunião de planejamento 🛫 2026-12-07 📅 2026-12-09
        - [ ] Academia 📅 2026-12-07 🔁 every monday
        - [ ] Escolher o presente 📅 2026-12-20
        - [ ] Planejar 2027 📅 2026-12-28 🔼
        - [x] Já feita 📅 2026-12-01 ✅ 2026-12-01
        - [ ] Pagar a conta de luz 📅 2026-12-15
        - [ ] Backup semanal 📅 2026-12-04
        - [ ] Comprar café 📅 2026-12-04
        - [ ] Responder e-mails 📅 2026-12-04
        - [ ] Atualizar o README 📅 2026-12-04
        """,
        "Viagem.md": """
        ---
        start: 2026-12-14
        end: 2026-12-19
        ---
        # Viagem a Lisboa
        """,
        "Workshop.md": """
        ---
        date: 2026-12-03
        start: 2026-12-03T10:00
        end: 2026-12-03T12:00
        ---
        # Workshop de design
        """,
        "Quadro.md": """
        ---
        kanban-plugin: board
        ---

        ## A fazer

        - [ ] Roteiro do vídeo @{2026-12-04} @@{10:30}
        - [ ] Sprint 2 @{2026-12-10}

        ## Fazendo

        - [ ] Landing page @{2026-12-07}

        """,
        "Diário/2026-12-03.md": "# 3 dez\n\nDia de entregas. Relatório até as 18h.\n",
    ]

    static func entries() throws -> [AgendaEntry] {
        let q = Ops.AgendaQuery(from: "2026-08-04", to: "2027-07-30", done: true, undated: false)
        return try LocalAgenda.read(texts: book, paths: Array(book.keys), query: q, today: today, daily: nil)
            .map { AgendaEntry(item: $0, bookID: "b") }
    }

    func pane(_ view: CalendarViewKind, item: String? = nil) throws -> some View {
        var c = CalendarCursor(day: Self.today, view: view)
        c.minute = 15 * 60
        let es = try Self.entries()
        c.item = item.flatMap { t in es.first { $0.title == t }?.id }
        return CalendarPaneView(entries: es, today: Self.today, cursor: .constant(c), filter: .constant(CalendarFilter()),
                                quickAdd: .constant(nil), actions: CalendarActions(base: AgendaActions()),
                                dailyPreview: Self.book["Diário/2026-12-03.md"], weekNumbers: view == .month, onAgenda: {})
    }

    @Test("month, week, day — dark and light")
    func renders() throws {
        let es = try Self.entries()
        #expect(es.contains { $0.title.contains("Workshop") })
        for t in [LumiTheme.tokyoNight, .catppuccinLatte] {
            let mode = t.tokens.isDark ? "dark" : "light"
            try PanesRenderTests.render(try pane(.month), size: CGSize(width: 1180, height: 820), theme: t, name: "mac-calendar-month-\(mode)")
            try PanesRenderTests.render(try pane(.week, item: "Revisão de código"), size: CGSize(width: 1180, height: 820), theme: t,
                                        name: "mac-calendar-week-\(mode)")
            try PanesRenderTests.render(try pane(.day), size: CGSize(width: 1180, height: 820), theme: t, name: "mac-calendar-day-\(mode)")
        }
    }
}
#endif
