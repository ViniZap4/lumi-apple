#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of Início (HOME.md, 2026-12-03): wide and narrow,
/// dark and light, empty device. PNGs only with LUMI_RENDER_DIR.
@Suite("Início renders (offscreen PNGs when LUMI_RENDER_DIR is set)", .serialized)
@MainActor
struct InicioRenderTests {
    static let today = "2026-12-02"

    static func hoje() throws -> (items: [AgendaEntry], total: Int) {
        let a = try LocalAgenda.read(texts: DatesRenderTests.book, paths: Array(DatesRenderTests.book.keys),
                                     query: InicioToday.query(today: today), today: today, daily: nil)
            .map { AgendaEntry(item: $0, bookID: "ex", bookName: "Exemplos") }
        let b = try LocalAgenda.read(texts: ["Casa.md": "- [ ] Consertar a torneira 📅 2026-12-01\n- [ ] Mercado 📅 2026-12-02\n"],
                                     paths: ["Casa.md"], query: InicioToday.query(today: today), today: today, daily: nil)
            .map { AgendaEntry(item: $0, bookID: "casa", bookName: "Casa") }
        return InicioToday.select(a + b, today: today)
    }

    static let recents: [InicioRecentRow] = [
        .init(id: "1", title: "Plano do lançamento", book: "Exemplos", when: "há 5 min", kind: .markdown),
        .init(id: "2", title: "Quadro", book: "Exemplos", when: "há 2 h", kind: .kanban),
        .init(id: "3", title: "Mapa", book: "Exemplos", when: "ontem", kind: .canvas),
        .init(id: "4", title: "Lista de compras", book: "Casa", when: "há 3 dias", kind: .markdown),
        .init(id: "5", title: "Retrospectiva", book: "Time", when: "12 nov", kind: .markdown),
    ]

    static func groups(_ t: ThemeTokens) -> [InicioBookGroup] {
        [
            .init(id: "local", title: "Este Mac", subtitle: "pastas neste Mac", books: [
                .init(id: "ex", name: "Exemplos", isLocal: true, statusLabel: "neste Mac", statusColor: t.ramp.ink3,
                      detail: "42 notas · última: Plano do lançamento", isOpen: true),
                .init(id: "casa", name: "Casa", isLocal: true, statusLabel: "neste Mac", statusColor: t.ramp.ink3,
                      detail: "~/Documents/Casa", isOpen: false),
            ]),
            .init(id: "ana@lumi.example", title: "ana", subtitle: "lumi.example", books: [
                .init(id: "time", name: "Time", isLocal: false, statusLabel: "atualizado", statusColor: .green.opacity(0.85),
                      detail: "318 notas · última: Retrospectiva", isOpen: false),
                .init(id: "pesq", name: "Pesquisa", isLocal: false, statusLabel: "sincronizando", statusColor: t.info,
                      detail: "57 notas", isOpen: false),
            ]),
        ]
    }

    func view(_ theme: LumiTheme, nav: InicioNav?, empty: Bool = false) throws -> some View {
        let h = try Self.hoje()
        let t = theme.tokens
        return InicioView(
            greeting: "Boa tarde", date: "quarta-feira, 2 de dezembro de 2026",
            accounts: empty ? [] : [InicioAccountDot(id: "ana", label: "ana@lumi.example", color: .green.opacity(0.85))],
            today: empty ? [] : h.items, todayTotal: empty ? 0 : h.total, day: Self.today, todayLoading: false,
            recents: empty ? [] : Self.recents, groups: empty ? [] : Self.groups(t), nav: nav, callbacks: InicioCallbacks())
            .environment(\.lumiMotionPolicy, .reduced)
    }

    @Test("Início wide, narrow, light, empty")
    func inicio() throws {
        let h = try Self.hoje()
        #expect(h.items.first?.title == "Pagar fornecedor")
        #expect(h.items.contains { $0.bookName == "Casa" })
        try PanesRenderTests.render(try view(.tokyoNight, nav: InicioNav(section: .hoje, index: 1)),
                                    size: CGSize(width: 1200, height: 860), theme: .tokyoNight, name: "home-mac-wide-dark")
        try PanesRenderTests.render(try view(.defaultLight, nav: InicioNav(section: .livros, index: 2)),
                                    size: CGSize(width: 1200, height: 860), theme: .defaultLight, name: "home-mac-wide-light")
        try PanesRenderTests.render(try view(.tokyoNight, nav: InicioNav(section: .recentes, index: 0)),
                                    size: CGSize(width: 680, height: 1100), theme: .tokyoNight, name: "home-mac-narrow-dark")
        try PanesRenderTests.render(try view(.tokyoNight, nav: InicioNav(section: .acoes, index: 0), empty: true),
                                    size: CGSize(width: 1000, height: 640), theme: .tokyoNight, name: "home-mac-empty-dark")
    }
}
#endif
