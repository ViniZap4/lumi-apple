import Foundation
import Testing
@testable import LumiKit

@Suite("Início: launch preference, recents, greeting, Hoje, keyboard")
struct InicioTests {
    static let utc = TimeZone(identifier: "America/Sao_Paulo")!

    static func date(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        f.timeZone = utc
        return f.date(from: s)!
    }

    @Test("on_launch parses like the TUI: home by default, last when asked")
    func launch() {
        #expect(LaunchTarget.parse(nil) == .home)
        #expect(LaunchTarget.parse("") == .home)
        #expect(LaunchTarget.parse("last") == .last)
        #expect(LaunchTarget.parse(" Home ") == .home)
        #expect(LaunchTarget.parse("nonsense") == .home)
        #expect(LaunchTarget.home.label == "Início")
        #expect(LaunchTarget.last.label == "Última nota aberta")
    }

    @Test("recents: newest first, deduped, capped, persisted, cleared per account")
    func recents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inicio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("inicio-recents.json")
        let store = InicioRecentsStore(url: url)
        let t0 = Self.date("2026-12-02T09:00:00-03:00")
        for i in 0..<(InicioRecentsStore.limit + 2) {
            store.noteOpened(InicioRecent(bookID: i % 2 == 0 ? "local" : "srv", path: "n\(i).md", title: "N\(i)",
                                          kind: .markdown, openedAt: t0.addingTimeInterval(Double(i) * 120),
                                          account: i % 2 == 0 ? nil : "ana@lumi.example"))
        }
        #expect(store.all.count == InicioRecentsStore.limit)
        #expect(store.all.first?.title == "N\(InicioRecentsStore.limit + 1)")
        // Reopening moves to the front without duplicating.
        store.noteOpened(InicioRecent(bookID: "local", path: "n4.md", title: "N4", kind: .canvas, openedAt: t0.addingTimeInterval(9000)))
        #expect(store.all.first?.path == "n4.md")
        #expect(store.all.first?.kind == .canvas)
        #expect(store.all.filter { $0.path == "n4.md" }.count == 1)
        // A fresh store reads the same file.
        let again = InicioRecentsStore(url: url)
        #expect(again.all.map(\.id) == store.all.map(\.id))
        // Sign-out of the account wipes its books' recents only.
        again.clear(account: "ana@lumi.example")
        #expect(again.all.allSatisfy { $0.account == nil })
        #expect(!again.all.isEmpty)
        again.forget(path: "n4.md", book: "local")
        #expect(!again.all.contains { $0.path == "n4.md" })
        again.removeBook("local")
        #expect(again.all.isEmpty)
    }

    @Test("greeting by hour and the pt-BR long date")
    func clock() {
        #expect(InicioClock.greeting(hour: 4) == "Boa noite")
        #expect(InicioClock.greeting(hour: 5) == "Bom dia")
        #expect(InicioClock.greeting(hour: 11) == "Bom dia")
        #expect(InicioClock.greeting(hour: 12) == "Boa tarde")
        #expect(InicioClock.greeting(hour: 17) == "Boa tarde")
        #expect(InicioClock.greeting(hour: 18) == "Boa noite")
        let now = Self.date("2026-12-02T14:00:00-03:00")
        #expect(InicioClock.longDate(now, zone: Self.utc) == "quarta-feira, 2 de dezembro de 2026")
        #expect(InicioClock.greeting(now, zone: Self.utc) == "Boa tarde")
        #expect(InicioClock.relative(now.addingTimeInterval(-20), now: now, zone: Self.utc) == "agora")
        #expect(InicioClock.relative(now.addingTimeInterval(-300), now: now, zone: Self.utc) == "há 5 min")
        #expect(InicioClock.relative(now.addingTimeInterval(-7200), now: now, zone: Self.utc) == "há 2 h")
        #expect(InicioClock.relative(now.addingTimeInterval(-86400), now: now, zone: Self.utc) == "ontem")
        #expect(InicioClock.relative(now.addingTimeInterval(-3 * 86400), now: now, zone: Self.utc) == "há 3 dias")
        #expect(InicioClock.relative(Self.date("2026-11-12T10:00:00-03:00"), now: now, zone: Self.utc) == "12 nov")
        #expect(InicioClock.relative(Self.date("2025-11-12T10:00:00-03:00"), now: now, zone: Self.utc) == "12 nov 2025")
    }

    static let bookA: [String: String] = [
        "Tarefas.md": """
        - [ ] Pagar aluguel 📅 2026-11-28
        - [ ] Ligar para a gráfica 📅 2026-12-02 (@2026-12-02 14:30)
        - [ ] Revisar contrato 📅 2026-12-02
        - [ ] Amanhã 📅 2026-12-03
        - [x] Feito 📅 2026-12-02
        - [ ] Sem data
        """,
        "Diário/2026-12-02.md": "# hoje\n",
    ]
    static let bookB: [String: String] = [
        "Quadro.md": "---\nkanban-plugin: board\n---\n\n## A fazer\n\n- [ ] Roteiro @{2026-12-02} @@{09:00}\n- [ ] Velho @{2026-11-30}\n",
    ]

    static func read(_ book: [String: String], id: String) throws -> [AgendaEntry] {
        try LocalAgenda.read(texts: book, paths: Array(book.keys), query: InicioToday.query(today: "2026-12-02"),
                             today: "2026-12-02", daily: nil)
            .map { AgendaEntry(item: $0, bookID: id, bookName: id) }
    }

    @Test("Hoje: today + overdue across books, undone, overdue first then by time, capped")
    func today() throws {
        let all = try Self.read(Self.bookA, id: "A") + Self.read(Self.bookB, id: "B")
        let (items, total) = InicioToday.select(all, today: "2026-12-02")
        #expect(items.map(\.title) == ["Pagar aluguel", "Velho", "Roteiro", "Ligar para a gráfica", "Revisar contrato"])
        #expect(total == 5)
        #expect(Set(items.map(\.bookID)) == ["A", "B"])
        let capped = InicioToday.select(all, today: "2026-12-02", limit: 2)
        #expect(capped.items.count == 2)
        #expect(capped.total == 5)
    }

    @Test("Hoje's default book: the active one, else the first in switcher order")
    func defaultBook() {
        let a = Book(id: "a", name: "A", kind: .local, path: "/tmp/a", sort: 1, addedAt: Date())
        let b = Book(id: "b", name: "B", kind: .local, path: "/tmp/b", sort: 0, addedAt: Date())
        #expect(InicioToday.defaultBook([a, b], active: "a")?.id == "a")
        #expect(InicioToday.defaultBook([a, b], active: nil)?.id == BookSwitcherOrder.flattened([a, b]).first?.id)
        #expect(InicioToday.defaultBook([], active: "a") == nil)
    }

    @Test("the agenda cache paints from cache and bounds the reads in flight")
    func cache() async throws {
        actor Probe {
            var inFlight = 0
            var peak = 0
            var calls: [String] = []
            func begin(_ id: String) { inFlight += 1; peak = max(peak, inFlight); calls.append(id) }
            func end() { inFlight -= 1 }
        }
        let probe = Probe()
        let cache = InicioAgendaCache(ttl: 60, maxConcurrent: 2)
        let entries = try Self.read(Self.bookA, id: "A")
        let fetches = (0..<6).map { i in
            InicioAgendaCache.Fetch(bookID: "b\(i)") {
                await probe.begin("b\(i)")
                try? await Task.sleep(for: .milliseconds(20))
                await probe.end()
                if i == 3 { throw URLError(.notConnectedToInternet) }
                return entries.map { var e = $0; e.bookID = "b\(i)"; return e }
            }
        }
        let t0 = Date()
        #expect(await cache.cached(books: fetches.map(\.bookID), day: "2026-12-02").isEmpty)
        let first = await cache.refresh(fetches, day: "2026-12-02", now: t0)
        #expect(await probe.peak <= 2)
        #expect(await probe.calls.count == 6)
        #expect(Set(first.map(\.bookID)) == ["b0", "b1", "b2", "b4", "b5"])
        // Fresh: nothing refetched except the failed book.
        _ = await cache.refresh(fetches, day: "2026-12-02", now: t0.addingTimeInterval(10))
        #expect(await probe.calls.count == 7)
        // Another day: the cache does not leak yesterday's entries.
        #expect(await cache.cached(books: ["b0"], day: "2026-12-03").isEmpty)
        // A book that left drops out.
        let fewer = await cache.refresh(Array(fetches.prefix(1)), day: "2026-12-02", now: t0.addingTimeInterval(20))
        #expect(Set(fewer.map(\.bookID)) == ["b0"])
    }

    @Test("keyboard: j/k (counts) cross sections, gg/G the ends, Tab cycles non-empty sections, n/N wrap")
    func nav() {
        var counts: [InicioNav.Section: Int] = [.hoje: 0, .recentes: 3, .livros: 2, .acoes: InicioAction.allCases.count]
        var n = InicioNav.start(counts)
        #expect(n.section == .recentes)
        n.move(1, counts); n.move(2, counts)
        #expect(n == InicioNav(section: .livros, index: 0))
        n.move(-9, counts)
        #expect(n == InicioNav(section: .recentes, index: 0))
        n.bottom(counts)
        #expect(n == InicioNav(section: .acoes, index: InicioAction.allCases.count - 1))
        n.move(5, counts)
        #expect(n.section == .acoes)
        n.top(counts)
        #expect(n == InicioNav(section: .recentes, index: 0))
        n.cycleItem(-1, counts)
        #expect(n.section == .acoes) // N wraps to the last item
        n.cycleItem(1, counts)
        #expect(n == InicioNav(section: .recentes, index: 0))
        n.cycle(1, counts)
        #expect(n.section == .livros)
        n.cycle(1, counts)
        #expect(n.section == .acoes)
        n.cycle(1, counts)
        #expect(n.section == .recentes) // Hoje is empty: skipped
        n.cycle(-1, counts)
        #expect(n.section == .acoes)
        counts[.hoje] = 4
        n.cycle(1, counts)
        #expect(n.section == .hoje)
        n.index = 3
        counts[.hoje] = 2
        n.clamp(counts)
        #expect(n.index == 1)
        counts[.hoje] = 0
        n.clamp(counts)
        #expect(n.section == .recentes && n.index == 0)
        #expect(InicioAction.allCases.map(\.title) == ["Nova nota", "Agenda", "Calendário", "Hoje", "Paleta", "Buscar"])
    }

    @Test("filter: accent-insensitive; f cycles the Recentes book; per-book recents; last opened per book")
    func filter() {
        #expect(InicioFilter.matches("acao", "Plano de Ação"))
        #expect(InicioFilter.matches("PLANO", "plano"))
        #expect(!InicioFilter.matches("mapa", "Plano", "Exemplos"))
        #expect(InicioFilter.matches("", "x"))
        #expect(InicioFilter.cycleBook(nil, order: ["a", "b"]) == "a")
        #expect(InicioFilter.cycleBook("a", order: ["a", "b"]) == "b")
        #expect(InicioFilter.cycleBook("b", order: ["a", "b"]) == nil)
        #expect(InicioFilter.cycleBook("gone", order: ["a"]) == "a")
        #expect(InicioFilter.cycleBook(nil, order: []) == nil)
        let t0 = Self.date("2026-12-02T09:00:00-03:00")
        let all = (0..<30).map { i in
            InicioRecent(bookID: i % 3 == 0 ? "a" : "b", path: "n\(i).md", title: "Nota \(i)", kind: .markdown,
                         openedAt: t0.addingTimeInterval(Double(-i) * 60))
        }
        #expect(InicioFilter.recents(all, book: nil).count == 12)
        let a = InicioFilter.recents(all, book: "a")
        #expect(a.count == 10 && a.allSatisfy { $0.bookID == "a" })
        #expect(InicioFilter.recents(all, book: nil, query: "nota 2").map(\.title).first == "Nota 2")
        #expect(InicioFilter.recents(all, book: nil, query: "exem", bookName: { $0 == "a" ? "Exemplos" : "Casa" })
            .allSatisfy { $0.bookID == "a" })
        let last = InicioFilter.lastOpened(all)
        #expect(last["a"] == t0 && last["b"] == t0.addingTimeInterval(-60))
    }

    @Test("Ao abrir um livro: root by default, last folder with the note selected, last note")
    func bookOpen() {
        #expect(BookOpenTarget.parse(nil) == .root)
        #expect(BookOpenTarget.parse("last_folder") == .lastFolder)
        #expect(BookOpenTarget.parse("last_note") == .lastNote)
        #expect(BookOpenTarget.parse("bogus") == .root)
        #expect(BookOpenTarget.lastNote.restoresLayout && !BookOpenTarget.root.restoresLayout)
        let yes: (String) -> Bool = { _ in true }
        let no: (String) -> Bool = { _ in false }
        let last = "Projetos/2026/plano.md"
        #expect(BookOpenPlan.resolve(.root, lastNote: last, exists: yes) == .explore(dir: "", select: nil))
        #expect(BookOpenPlan.resolve(.lastFolder, lastNote: last, exists: yes) == .explore(dir: "Projetos/2026", select: last))
        #expect(BookOpenPlan.resolve(.lastNote, lastNote: last, exists: yes) == .note(last))
        // No last note, or it is gone: root navigation.
        #expect(BookOpenPlan.resolve(.lastNote, lastNote: nil, exists: yes) == .explore(dir: "", select: nil))
        #expect(BookOpenPlan.resolve(.lastFolder, lastNote: last, exists: no) == .explore(dir: "", select: nil))
        #expect(BookOpenPlan.resolve(.lastFolder, lastNote: "raiz.md", exists: yes) == .explore(dir: "", select: "raiz.md"))
    }

    static func run(_ notation: String) -> VimEffect? {
        var st = VimState()
        st.addDefaultLeaderMaps()
        var b = TextBuffer(text: "abc", cursor: 0)
        var last: VimEffect?
        for k in VimInput.parse(notation: notation)! {
            let r = VimEngine.handle(k, state: st, buffer: b, at: 0)
            st = r.state; b = r.buffer
            if let e = r.effect { last = e }
        }
        return last
    }

    @Test("Space g h, :inicio and the palette sequence go to Início, with no book needed")
    func keys() {
        #expect(LeaderCommand.forPaletteQuery("gh") == .goHome)
        #expect(LeaderCommand.goHome.readOnly)
        #expect(!LeaderCommand.goHome.needsBook)
        #expect(LeaderCommand.agenda.needsBook)
        #expect(LeaderCommand.goHome.hint == "␣gh")
        #expect(Self.run("<Space>gh") == .host("lumi gh"))
        #expect(Self.run(":inicio<CR>") == .host("inicio"))
        #expect(Self.run(":início<CR>") == .host("inicio"))
    }
}
