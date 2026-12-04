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
                      detail: "42 notas · última: Plano do lançamento", isOpen: true, account: "este Mac · ~/Exemplos",
                      notes: "42 notas", when: "há 5 min"),
                .init(id: "casa", name: "Casa", isLocal: true, statusLabel: "neste Mac", statusColor: t.ramp.ink3,
                      detail: "~/Documents/Casa", isOpen: false, account: "este Mac · ~/Documents/Casa", when: "há 3 dias"),
            ]),
            .init(id: "ana@lumi.example", title: "ana", subtitle: "lumi.example", books: [
                .init(id: "time", name: "Time", isLocal: false, statusLabel: "atualizado", statusColor: .green.opacity(0.85),
                      detail: "318 notas · última: Retrospectiva", isOpen: false, account: "ana@lumi.example",
                      notes: "318 notas", when: "12 nov"),
                .init(id: "pesq", name: "Pesquisa", isLocal: false, statusLabel: "sincronizando", statusColor: t.info,
                      detail: "57 notas", isOpen: false, account: "ana@lumi.example", notes: "57 notas", syncing: true),
            ]),
        ]
    }

    func view(_ theme: LumiTheme, nav: InicioNav?, empty: Bool = false, filter: String = "", typing: Bool = false,
              scope: String = "Todos os livros", recents: [InicioRecentRow]? = nil, menu: InicioMenuState? = nil) throws -> some View {
        let h = try Self.hoje()
        let t = theme.tokens
        return InicioView(
            greeting: "Boa tarde", date: "quarta-feira, 2 de dezembro de 2026",
            accounts: empty ? [] : [InicioAccountDot(id: "ana", label: "ana@lumi.example", color: .green.opacity(0.85))],
            today: empty ? [] : h.items.filter { InicioFilter.matches(filter, $0.title, $0.bookName) }, todayTotal: empty ? 0 : h.total, day: Self.today, todayLoading: false,
            recents: empty ? [] : recents ?? Self.recents, groups: empty ? [] : Self.groups(t).map { g in
                InicioBookGroup(id: g.id, title: g.title, subtitle: g.subtitle, books: g.books.filter { InicioFilter.matches(filter, $0.name) })
            }, nav: nav, callbacks: InicioCallbacks(),
            filter: filter, filterTyping: typing, recentsScope: scope, menu: menu)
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

    @Test("HOME2: filter typing, Recentes pinned to a book, Livros hero, books level, quiet book backdrop")
    func home2() throws {
        let ex = Self.recents.filter { $0.book == "Exemplos" }
        try PanesRenderTests.render(try view(.tokyoNight, nav: InicioNav(section: .livros, index: 2)),
                                    size: CGSize(width: 1200, height: 980), theme: .tokyoNight, name: "home2-mac-inicio-livros-dark")
        try PanesRenderTests.render(try view(.tokyoNight, nav: InicioNav(section: .recentes, index: 0), filter: "pla", typing: true,
                                             recents: Self.recents.filter { $0.title.lowercased().contains("pla") }),
                                    size: CGSize(width: 1200, height: 860), theme: .tokyoNight, name: "home2-mac-inicio-filter-dark")
        try PanesRenderTests.render(try view(.defaultLight, nav: InicioNav(section: .recentes, index: 1), scope: "Exemplos", recents: ex),
                                    size: CGSize(width: 1200, height: 980), theme: .defaultLight, name: "home2-mac-inicio-book-light")
        for (theme, n) in [(LumiTheme.tokyoNight, "dark"), (.defaultLight, "light")] {
            let shelf = BooksShelfView(accounts: Self.shelf(theme.tokens), cursor: BooksShelf.Cursor(level: .books, account: 1, book: 0),
                                       onPick: { _ in }, onOpen: { _ in })
                .environment(\.lumiMotionPolicy, .reduced)
            try PanesRenderTests.render(shelf, size: CGSize(width: 1000, height: 620), theme: theme, name: "home2-mac-books-\(n)")
        }
        let filtered = BooksShelfView(accounts: Self.shelf(LumiTheme.tokyoNight.tokens).map { a in
            ShelfAccount(id: a.id, user: a.user, host: a.host, isLocal: a.isLocal, signedIn: a.signedIn,
                         books: a.books.filter { $0.name.lowercased().contains("p") })
        }.filter { !$0.books.isEmpty }, cursor: BooksShelf.Cursor(level: .books, account: 0, book: 0), filter: "p", filterTyping: false,
            onPick: { _ in }, onOpen: { _ in })
            .environment(\.lumiMotionPolicy, .reduced)
        try PanesRenderTests.render(filtered, size: CGSize(width: 1000, height: 620), theme: .tokyoNight, name: "home2-mac-books-filter-dark")
        try PanesRenderTests.render(BookBackdropView(name: "Exemplos").environment(\.lumiMotionPolicy, .reduced),
                                    size: CGSize(width: 1000, height: 620), theme: .tokyoNight, name: "home2-mac-backdrop-dark")
    }

    @Test("the empty book is never blank: name, sync dot · notes, ways out; loading; an empty book")
    func emptyBookBackdrop() throws {
        for (theme, tag) in [(LumiTheme.tokyoNight, "dark"), (LumiTheme.defaultLight, "light")] {
            let t = theme.tokens
            let info = BookBackdropInfo(name: "Exemplos", statusLabel: "neste Mac", statusColor: t.ramp.ink3, notes: 8)
            try PanesRenderTests.render(BookBackdropView(info, onWay: { _ in }).environment(\.lumiMotionPolicy, .reduced),
                                        size: CGSize(width: 1000, height: 620), theme: theme, name: "empty-book-mac-\(tag)")
        }
        let t = LumiTheme.tokyoNight.tokens
        let loading = BookBackdropInfo(name: "Trabalho", statusLabel: "sincronizando", statusColor: t.info, syncing: true, loading: true)
        try PanesRenderTests.render(BookBackdropView(loading).environment(\.lumiMotionPolicy, .reduced),
                                    size: CGSize(width: 1000, height: 620), theme: .tokyoNight, name: "empty-book-mac-loading-dark")
        let empty = BookBackdropInfo(name: "Rascunhos", statusLabel: "atualizado", statusColor: .green, notes: 0)
        #expect(empty.isEmptyBook && !loading.isEmptyBook)
        #expect(BookBackdropView.ways.map(\.1) == ["-", "Esc", "gb", "␣", "?"])
        try PanesRenderTests.render(BookBackdropView(empty, onWay: { _ in }).environment(\.lumiMotionPolicy, .reduced),
                                    size: CGSize(width: 1000, height: 620), theme: .tokyoNight, name: "empty-book-mac-empty-dark")
    }

    @Test("keyboard pass: the row menu and the status picker under the cursor row, the cursor bar")
    func keyboardPass() throws {
        let h = try Self.hoje()
        let at = InicioNav(section: .hoje, index: 1)
        let entry = h.items[1]
        var menu = InicioMenuState(title: entry.title, entries: InicioMenu.entries(.hoje, entry: entry, today: Self.today), anchor: at)
        _ = menu.key(.char("j"))
        #expect(menu.entries[menu.cursor].action == .split)
        try PanesRenderTests.render(try view(.tokyoNight, nav: at, menu: menu),
                                    size: CGSize(width: 1200, height: 980), theme: .tokyoNight, name: "inicio-kb-mac-menu-dark")
        let status = InicioMenuState(kind: .status, title: "Status", entries: InicioMenu.statuses(StatusSet.default, symbol: " ", modifier: ""), anchor: at)
        try PanesRenderTests.render(try view(.defaultLight, nav: at, menu: status),
                                    size: CGSize(width: 1200, height: 1200), theme: .defaultLight, name: "inicio-kb-mac-status-light")
        try PanesRenderTests.render(try view(.tokyoNight, nav: InicioNav(section: .acoes, index: 2)),
                                    size: CGSize(width: 1200, height: 860), theme: .tokyoNight, name: "inicio-kb-mac-acoes-dark")
    }

    static func shelf(_ t: ThemeTokens) -> [ShelfAccount] {
        [
            ShelfAccount(id: "local", user: "Este Mac", host: "pastas neste Mac", isLocal: true, signedIn: true, books: [
                ShelfBook(id: "ex", name: "Exemplos", isLocal: true, noteCount: 8, lastNote: "Mapa", number: 1, isOpen: true,
                          statusLabel: "neste Mac", statusColor: t.ramp.ink3, syncing: false, when: "agora"),
                ShelfBook(id: "casa", name: "Casa", isLocal: true, noteCount: 23, lastNote: nil, number: 2, isOpen: false,
                          statusLabel: "neste Mac", statusColor: t.ramp.ink3, syncing: false, when: "há 3 dias"),
            ]),
            ShelfAccount(id: "vinizap@lumi-api", user: "vinizap", host: "lumi-api.taildfba5.ts.net", isLocal: false, signedIn: true, books: [
                ShelfBook(id: "proj", name: "Projetos", isLocal: false, noteCount: 128, lastNote: "Quadro do projeto", number: 3, isOpen: false,
                          statusLabel: "atualizado", statusColor: .green.opacity(0.85), syncing: false, when: "há 2 min"),
                ShelfBook(id: "pesq", name: "Pesquisa", isLocal: false, noteCount: 57, lastNote: nil, number: 4, isOpen: false,
                          statusLabel: "sincronizando", statusColor: t.info, syncing: true, when: "há 2 h"),
                ShelfBook(id: "rec", name: "Receitas", isLocal: false, noteCount: nil, lastNote: nil, number: 5, isOpen: false,
                          statusLabel: "atualizado", statusColor: .green.opacity(0.85), syncing: false, when: ""),
            ]),
        ]
    }
}
#endif
