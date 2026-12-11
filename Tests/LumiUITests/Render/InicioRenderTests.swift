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

    static let recents: [InicioRecentRow] = [
        .init(id: "1", title: "Plano do lançamento", book: "Exemplos", when: "há 5 min", kind: .markdown),
        .init(id: "2", title: "Quadro", book: "Exemplos", when: "há 2 h", kind: .kanban),
        .init(id: "3", title: "Mapa", book: "Exemplos", when: "ontem", kind: .canvas),
        .init(id: "4", title: "Lista de compras", book: "Casa", when: "há 3 dias", kind: .markdown),
        .init(id: "5", title: "Retrospectiva", book: "Time", when: "12 nov", kind: .markdown),
    ]

    static let cards: [InicioBookCard] = [
        .init(id: "ex", name: "Exemplos", isLocal: true, isOpen: true, when: "há 5 min", number: 1),
        .init(id: "time", name: "Time", isLocal: false, account: "ana@lumi.example", when: "12 nov", number: 2),
        .init(id: "pesq", name: "Pesquisa", isLocal: false, badge: "sincronizando", account: "ana@lumi.example", number: 3),
    ]

    func view(_ theme: LumiTheme, nav: InicioNav?, empty: Bool = false, filter: String = "", typing: Bool = false,
              recents: [InicioRecentRow]? = nil, menu: InicioMenuState? = nil) -> some View {
        let t = theme.tokens
        let status = InicioStatus(label: "atualizado", color: empty ? nil : t.ramp.ink3, books: empty ? 0 : Self.cards.count, tasks: empty ? 0 : 4)
        return InicioView(status: status, books: empty ? [] : Self.cards.filter { InicioFilter.matches(filter, $0.name) },
                          recents: empty ? [] : recents ?? [], nav: nav, callbacks: InicioCallbacks(),
                          filter: filter, filterTyping: typing, menu: menu)
            .environment(\.lumiMotionPolicy, .reduced)
    }

    @Test("Início (HOME3): wide, light, narrow, filter with recents, empty device")
    func inicio() throws {
        try PanesRenderTests.render(view(.tokyoNight, nav: InicioNav(section: .livros, index: 1)),
                                    size: CGSize(width: 1200, height: 860), theme: .tokyoNight, name: "home3-mac-wide-dark")
        try PanesRenderTests.render(view(.defaultLight, nav: InicioNav(section: .livros, index: 0)),
                                    size: CGSize(width: 1200, height: 860), theme: .defaultLight, name: "home3-mac-wide-light")
        try PanesRenderTests.render(view(.tokyoNight, nav: InicioNav(section: .recentes, index: 0), filter: "pla", typing: true,
                                         recents: Self.recents.filter { $0.title.lowercased().contains("pla") }),
                                    size: CGSize(width: 680, height: 800), theme: .tokyoNight, name: "home3-mac-filter-dark")
        try PanesRenderTests.render(view(.tokyoNight, nav: nil, empty: true),
                                    size: CGSize(width: 1000, height: 640), theme: .tokyoNight, name: "home3-mac-empty-dark")
    }

    @Test("LUMI-144 / LUMI-165: account groups, access level, read-only seal, the book actions line")
    func groupsAndActions() throws {
        let cards: [InicioBookCard] = [
            .init(id: "proj", name: "lumi (projeto)", isLocal: false, isOpen: true, when: "agora", number: 3, group: "vinizap@lumi-api", access: ""),
            .init(id: "ex", name: "Exemplos", isLocal: false, when: "há 2 h", number: 2, group: "vinizap@lumi-api", access: "edição"),
            .init(id: "esp", name: "Espelho do time", isLocal: false, when: "ontem", number: 4, group: "ana@outro.example", access: "espelho", sealed: true),
            .init(id: "rev", name: "Revisão", isLocal: false, when: "12 nov", number: 5, group: "ana@outro.example", access: "", sealed: true),
            .init(id: "docs", name: "docs", isLocal: true, when: "há 3 dias", number: 1, group: "Este aparelho"),
        ]
        for (theme, tag) in [(LumiTheme.tokyoNight, "dark"), (LumiTheme.defaultLight, "light")] {
            let status = InicioStatus(label: "atualizado", color: theme.tokens.ramp.ink3, books: cards.count, tasks: 2)
            let v = InicioView(status: status, books: cards, recents: [], nav: InicioNav(section: .livros, index: 0), callbacks: InicioCallbacks())
                .environment(\.lumiMotionPolicy, .reduced)
            try PanesRenderTests.render(v, size: CGSize(width: 1100, height: 760), theme: theme, name: "mb-inicio-\(tag)")
        }
    }

    @Test("HOME2: books level, quiet book backdrop")
    func home2() throws {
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
        #expect(BookBackdropView.inicioWays.map(\.1) == ["-", "gb", "␣", "/", "?"])
        try PanesRenderTests.render(BookBackdropView(empty, onWay: { _ in }).environment(\.lumiMotionPolicy, .reduced),
                                    size: CGSize(width: 1000, height: 620), theme: .tokyoNight, name: "empty-book-mac-empty-dark")
    }

    @Test("keyboard pass: the row menu under the cursor row")
    func keyboardPass() throws {
        let at = InicioNav(section: .livros, index: 1)
        var menu = InicioMenuState(title: "Time", entries: InicioMenu.entries(.livros), anchor: at)
        _ = menu.key(.char("j"))
        #expect(menu.entries[menu.cursor].action == .split)
        try PanesRenderTests.render(view(.tokyoNight, nav: at, menu: menu),
                                    size: CGSize(width: 1200, height: 860), theme: .tokyoNight, name: "inicio-kb-mac-menu-dark")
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
