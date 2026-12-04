import Foundation
import Testing
@testable import LumiKit

@Suite("Book switcher: the dropdown under the book chip")
struct BookSwitcherTests {
    typealias S = BookSwitcher

    static let groups: [S.Group] = [
        S.Group(id: "local", title: S.localTitle, isLocal: true, entries: [
            S.Entry(id: "ex", name: "Exemplos", number: 1),
            S.Entry(id: "casa", name: "Casa", number: 2),
        ]),
        S.Group(id: "ana@lumi.example", title: "ana@lumi.example", entries: [
            S.Entry(id: "time", name: "Time", number: 3, isOpen: true),
            S.Entry(id: "pesq", name: "Pesquisa Ação", number: 4),
        ]),
        S.Group(id: "bia@outro.net", title: "bia@outro.net", entries: []),
    ]

    func make(open: String? = "time") -> S { S(groups: Self.groups, openBookID: open) }

    @Test("rows: books in group order, then the three footer actions; empty groups drop")
    func rows() {
        let s = make()
        #expect(s.items == [.book("ex"), .book("casa"), .book("time"), .book("pesq"),
                            .action(.newBook), .action(.linkBook), .action(.accounts)])
        #expect(s.visibleGroups.map(\.id) == ["local", "ana@lumi.example"])
        #expect(S.Action.allCases.map(\.title) == ["Novo livro", "Ligar livro de um servidor", "Contas e servidores"])
    }

    @Test("opens with the input focused and empty, the cursor on the open book")
    func initialCursor() {
        let s = make()
        #expect(s.inputFocused)
        #expect(s.filter.isEmpty)
        #expect(s.cursorItem == .book("time"))
        #expect(make(open: nil).cursorItem == .book("ex"))
        #expect(make(open: "gone").cursor == 0)
    }

    @Test("filter: book or account name, case- and accent-insensitive; the cursor goes to the first match")
    func filter() {
        var s = make()
        for c in "ACAO" { _ = s.press(.char(String(c))) }
        #expect(s.filter == "ACAO")
        #expect(s.items.first == .book("pesq"))
        #expect(s.cursorItem == .book("pesq"))
        s.setFilter("ana@")
        #expect(s.visibleGroups.map(\.id) == ["ana@lumi.example"])
        #expect(s.bookCount == 2)
        s.setFilter("aparelho")
        #expect(s.items.prefix(2) == [.book("ex"), .book("casa")])
        s.setFilter("zzz")
        #expect(s.bookCount == 0)
        #expect(s.items == S.Action.allCases.map(S.Item.action))
    }

    @Test("in the input: j/k move only while the filter is empty; then they type")
    func jkInInput() {
        var s = make()
        #expect(s.press(.char("j")) == .none)
        #expect(s.cursorItem == .book("pesq"))
        _ = s.press(.char("k"))
        _ = s.press(.char("k"))
        #expect(s.cursorItem == .book("casa"))
        #expect(s.filter.isEmpty)
        _ = s.press(.char("p"))
        _ = s.press(.char("j"))
        #expect(s.filter == "pj")
    }

    @Test("arrows, ⌃n/⌃p and ⌃d/⌃u always move, clamped at the ends")
    func arrows() {
        var s = make()
        _ = s.press(.char("e"))
        #expect(s.filter == "e")
        _ = s.press(.down)
        _ = s.press(.next)
        #expect(s.cursor == 2)
        _ = s.press(.previous)
        _ = s.press(.up)
        _ = s.press(.up)
        #expect(s.cursor == 0)
        _ = s.press(.halfDown)
        #expect(s.cursor == 5)
        _ = s.press(.halfDown)
        #expect(s.cursor == s.items.count - 1)
        _ = s.press(.halfUp)
        #expect(s.cursor == s.items.count - 1 - 5)
        #expect(s.filter == "e")
    }

    @Test("⏎ opens the cursor row from the filter; Tab leaves it, ⇧Tab and / come back")
    func enter() {
        var s = make()
        #expect(s.press(.enter) == .open("time"))
        _ = s.press(.char("c"))
        _ = s.press(.char("a"))
        #expect(s.cursorItem == .book("casa"))
        #expect(s.press(.enter) == .open("casa"))
        #expect(s.inputFocused)
        _ = s.press(.tab)
        #expect(!s.inputFocused)
        #expect(s.press(.char("l")) == .open("casa"))
        _ = s.press(.backTab)
        #expect(s.inputFocused)
        #expect(s.filter == "ca")
    }

    @Test("out of the input: list keys — counts, gg/G, n/N, o, /, Tab and typing again")
    func listKeys() {
        var s = make()
        _ = s.press(.tab)
        #expect(!s.inputFocused)
        _ = s.press(.char("g"))
        _ = s.press(.char("g"))
        #expect(s.cursor == 0)
        _ = s.press(.char("3"))
        _ = s.press(.char("j"))
        #expect(s.cursor == 3)
        _ = s.press(.char("N"))
        #expect(s.cursorItem == .book("time"))
        #expect(s.press(.char("o")) == .openBeside("time"))
        _ = s.press(.char("G"))
        #expect(s.cursorItem == .action(.accounts))
        #expect(s.press(.char("o")) == .none)
        #expect(s.press(.char("l")) == .run(.accounts))
        _ = s.press(.char("2"))
        _ = s.press(.char("G"))
        #expect(s.cursor == 1)
        #expect(s.press(.char("f")) == .hints)
        #expect(s.press(.char("a")) == .run(.newBook))
        #expect(s.press(.char("h")) == .none)
        #expect(!s.inputFocused)
        _ = s.press(.char("/"))
        #expect(s.inputFocused)
        _ = s.press(.char("f"))
        #expect(s.filter == "f")
        _ = s.press(.backspace)
        _ = s.press(.tab)
        _ = s.press(.char("x"))
        #expect(s.inputFocused)
        #expect(s.filter == "x")
    }

    @Test("q types in the filter and closes from the list; Esc clears the filter, then closes")
    func closing() {
        var s = make()
        #expect(s.press(.char("q")) == .none)
        #expect(s.filter == "q")
        _ = s.press(.backspace)
        _ = s.press(.char("c"))
        #expect(s.press(.char("q")) == .none)
        #expect(s.filter == "cq")
        _ = s.press(.tab)
        #expect(s.press(.char("q")) == .close)
        #expect(s.press(.escape) == .none)
        #expect(s.filter.isEmpty)
        #expect(s.inputFocused)
        #expect(s.cursorItem == .book("time"))
        #expect(s.press(.escape) == .close)
    }

    @Test("empty filter: g1–g9, gg and [ ] work; g + a letter types both")
    func gotoAndCycle() {
        var s = make()
        #expect(s.press(.char("g")) == .none)
        #expect(s.press(.char("2")) == .goto(2))
        #expect(s.press(.char("]")) == .cycle(1))
        #expect(s.press(.char("[")) == .cycle(-1))
        _ = s.press(.char("g"))
        _ = s.press(.char("g"))
        #expect(s.cursor == 0)
        #expect(s.filter.isEmpty)
        _ = s.press(.char("g"))
        _ = s.press(.char("u"))
        #expect(s.filter == "gu")
        _ = s.press(.char("]"))
        #expect(s.filter == "gu]")
        _ = s.press(.backspace)
        _ = s.press(.tab)
        _ = s.press(.char("g"))
        #expect(s.press(.char("9")) == .goto(9))
    }

    @Test("backspace edits the filter; out of the input it focuses it")
    func backspace() {
        var s = make()
        _ = s.press(.char("a"))
        _ = s.press(.char("b"))
        _ = s.press(.backspace)
        #expect(s.filter == "a")
        _ = s.press(.tab)
        _ = s.press(.backspace)
        #expect(s.inputFocused)
        #expect(s.filter.isEmpty)
        _ = s.press(.backspace)
        #expect(s.filter.isEmpty)
        _ = s.press(.tab)
        s.focusInput()
        #expect(s.inputFocused)
    }

    @Test("footer actions are rows the cursor reaches")
    func footer() {
        var s = make()
        s.select(.action(.linkBook))
        #expect(s.activate() == .run(.linkBook))
        #expect(s.press(.enter) == .run(.linkBook))
    }

    @Test("update keeps the cursor on its row, or clamps")
    func update() {
        var s = make()
        s.select(.book("pesq"))
        var g = Self.groups
        g[0] = S.Group(id: "local", title: S.localTitle, isLocal: true, entries: [S.Entry(id: "ex", name: "Exemplos")])
        s.update(groups: g)
        #expect(s.cursorItem == .book("pesq"))
        s.update(groups: [])
        #expect(s.items == S.Action.allCases.map(S.Item.action))
        #expect(s.cursorItem != nil)
    }
}
