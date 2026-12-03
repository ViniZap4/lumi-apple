import Foundation
import Testing
@testable import LumiKit

// Início keyboard pass (owner 2026-12-03): InicioKeys (the keys, same as
// the web's HomeKeymap and SPEC-KEYMAP `home`), InicioCursor (stays on its
// item, first row until moved, remembered) and InicioMenu (row menu and
// status picker as one keyboard list).
@Suite("Início: keyboard pass")
struct InicioKeyboardTests {
    static func route(_ keys: [KeyStroke], shift: Bool = false) -> InicioCommand? {
        var km = ShellKeymap()
        var out: InicioCommand?
        for (i, k) in keys.enumerated() { out = InicioKeys.route(k, shift: shift, keymap: &km, now: Double(i) * 0.1) }
        return out
    }

    static func c(_ s: String) -> KeyStroke { .char(s) }

    @Test("motions and shared keys go through the explorer keymap")
    func motions() {
        #expect(Self.route([Self.c("j")]) == .shell(.move(1)))
        #expect(Self.route([Self.c("3"), Self.c("j")]) == .shell(.move(3)))
        #expect(Self.route([Self.c("g"), Self.c("g")]) == .shell(.top))
        #expect(Self.route([Self.c("G")]) == .shell(.bottom))
        #expect(Self.route([.char("d", control: true)]) == .shell(.halfPage(1)))
        #expect(Self.route([Self.c("g"), Self.c("b")]) == .shell(.books))
        #expect(Self.route([Self.c("/")]) == .shell(.filter))
        #expect(Self.route([.key(.escape)]) == .shell(.clearOrBack))
        #expect(Self.route([Self.c("g")]) == .pending)
    }

    @Test("Tab / Shift-Tab, x, b, o, r, -, q")
    func own() {
        #expect(Self.route([.key(.tab)]) == .section(1))
        #expect(Self.route([.key(.tab)], shift: true) == .section(-1))
        #expect(Self.route([Self.c("x")]) == .toggle)
        #expect(Self.route([Self.c("b")]) == .recentsBook)
        #expect(Self.route([Self.c("o")]) == .split)
        #expect(Self.route([Self.c("r")]) == .refresh)
        #expect(Self.route([Self.c("-")]) == .explore)
        #expect(Self.route([Self.c("q")]) == .back)
    }

    @Test("keyboard pass: f/F hints, m and the menu key, gS, e/i open, [ ] books")
    func pass() {
        #expect(Self.route([Self.c("f")]) == .hints)
        #expect(Self.route([Self.c("F")]) == .hints)
        #expect(Self.route([Self.c("m")]) == .menu)
        #expect(Self.route([.key(.menu)]) == .menu)
        #expect(Self.route([Self.c("g"), Self.c("S")]) == .statusPick)
        #expect(Self.route([Self.c("S")]) == nil)
        #expect(Self.route([Self.c("e")]) == .shell(.open))
        #expect(Self.route([Self.c("i")]) == .shell(.open))
        #expect(Self.route([Self.c("[")]) == .shell(.prevBook))
        #expect(Self.route([Self.c("]")]) == .shell(.nextBook))
        #expect(Self.route([KeyStroke("m", command: true)]) == nil)
    }

    @Test("gS only right after g (the chord times out)")
    func gSTimeout() {
        var km = ShellKeymap()
        _ = InicioKeys.route(Self.c("g"), shift: false, keymap: &km, now: 0)
        #expect(InicioKeys.route(Self.c("S"), shift: false, keymap: &km, now: 5) == nil)
    }

    // MARK: Cursor

    static let ids: [InicioNav.Section: [String]] = [
        .hoje: ["h1", "h2"], .recentes: ["r1", "r2", "r3"], .livros: ["b1"], .acoes: ["newNote", "agenda"],
    ]

    @Test("untouched: the first row, even when Hoje fills in after Recentes")
    func untouched() {
        let c = InicioCursor()
        #expect(c.resolve([.recentes: ["r1"], .livros: ["b1"]]) == InicioNav(section: .recentes, index: 0))
        #expect(c.resolve(Self.ids) == InicioNav(section: .hoje, index: 0))
    }

    @Test("touched: follows its item; a vanished item keeps the row; across sections by id")
    func follows() {
        let c = InicioCursor.at(InicioNav(section: .recentes, index: 1), ids: Self.ids)
        #expect(c.key == "r2")
        #expect(c.touched)
        // Hoje grew and Recentes reordered: still on r2.
        var ids = Self.ids
        ids[.hoje] = ["h0", "h1", "h2"]
        ids[.recentes] = ["r2", "r1", "r3"]
        #expect(c.resolve(ids) == InicioNav(section: .recentes, index: 0))
        // r2 left: same row, clamped.
        ids[.recentes] = ["r1"]
        #expect(c.resolve(ids) == InicioNav(section: .recentes, index: 0))
        // Recentes empty: the first section with rows.
        ids[.recentes] = []
        #expect(c.resolve(ids).section == .hoje)
    }

    // MARK: Menus

    static func task(kind: String = "task", date: String = "2026-12-03", overdue: Bool = false, linked: String = "") -> AgendaEntry {
        var it = Ops.AgendaItem()
        it.kind = GS(kind)
        it.note = "a.md"
        it.title = "T"
        it.date = GS(date)
        it.overdue = overdue
        it.addr = kind == "task" || kind == "card" ? .obj(["h": .str("x"), "n": .num(0)]) : nil
        it.linkedNote = GS(linked)
        return AgendaEntry(item: it, bookID: "b1", bookName: "B")
    }

    @Test("the Hoje menu: same entries and letters as the web; j/k/q never letters")
    func hojeMenu() {
        let m = InicioMenu.entries(.hoje, entry: Self.task(), today: "2026-12-03")
        #expect(m.map(\.action) == [.open, .split, .toggle, .status, .reschedule(.tomorrow), .reschedule(.nextWeek), .promote])
        let keys = m.map(\.key)
        #expect(Set(keys).count == keys.count)
        #expect(!keys.contains { ["j", "k", "q"].contains($0) })
        let late = InicioMenu.entries(.hoje, entry: Self.task(date: "2026-12-01", linked: "n.md"), today: "2026-12-03")
        #expect(late.contains { $0.action == .reschedule(.today) })
        #expect(late.contains { $0.action == .linked })
        let ro = InicioMenu.entries(.hoje, entry: Self.task(), readOnly: true, today: "2026-12-03")
        #expect(ro.filter(\.disabled).map(\.action) == [.toggle, .status, .reschedule(.tomorrow), .reschedule(.nextWeek), .promote])
        #expect(InicioMenu.entries(.recentes).map(\.action) == [.open, .split, .recentsBook])
        #expect(InicioMenu.entries(.livros).map(\.action) == [.open, .recentsBook])
        #expect(InicioMenu.entries(.acoes).isEmpty)
    }

    @Test("menu keys: j/k/Tab move over enabled rows, ⏎ runs, letters run, Esc/q close")
    func menuKeys() {
        let entries = InicioMenu.entries(.hoje, entry: Self.task(), today: "2026-12-03")
        var m = InicioMenuState(title: "T", entries: entries, anchor: InicioNav())
        #expect(m.cursor == 0)
        #expect(m.key(.char("j")) == .none)
        #expect(m.cursor == 1)
        #expect(m.key(.char("k")) == .none)
        #expect(m.key(.char("k")) == .none) // wraps to the last
        #expect(m.cursor == entries.count - 1)
        #expect(m.key(.key(.tab)) == .none)
        #expect(m.cursor == 0)
        #expect(m.key(.key(.enter)) == .run(.open))
        #expect(m.key(.char("a")) == .run(.reschedule(.tomorrow)))
        #expect(m.key(.char("z")) == .none)
        #expect(m.key(.key(.escape)) == .close)
        #expect(m.key(.char("q")) == .close)
        // Disabled rows are skipped and their letters do nothing.
        var ro = InicioMenuState(title: "T", entries: InicioMenu.entries(.hoje, entry: Self.task(), readOnly: true, today: "2026-12-03"), anchor: InicioNav())
        #expect(ro.key(.char("x")) == .none)
        #expect(ro.key(.char("j")) == .none)
        #expect(ro.entries[ro.cursor].action == .split)
        #expect(ro.key(.char("j")) == .none)
        #expect(ro.entries[ro.cursor].action == .open)
    }

    @Test("status picker: the book's statuses by symbol, modifiers toggle, 0 clears")
    func statusPicker() {
        let set = StatusSet(TaskStatus.defaults)
        let e = InicioMenu.statuses(set, symbol: "/", modifier: "!")
        #expect(e.first { $0.checked && { if case .setStatus = $0.action { return true }; return false }($0) }?.action == .setStatus("/"))
        // The current modifier toggles off; the others set.
        #expect(e.first { $0.key == "!" }?.action == .setModifier(""))
        #expect(e.first { $0.key == "?" }?.action == .setModifier("?"))
        #expect(e.last?.key == "0")
        var m = InicioMenuState(kind: .status, title: "Status", entries: e, anchor: InicioNav())
        #expect(m.key(.char("x")) == .run(.setStatus("x")))
        #expect(m.key(.char(" ")) == .run(.setStatus(" ")))
    }
}
