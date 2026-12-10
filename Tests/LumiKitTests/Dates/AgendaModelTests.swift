import Foundation
import Testing
@testable import LumiKit

@Suite("Dates: agenda model, calendar grid, reminders")
struct AgendaModelTests {
    static let book: [String: String] = [
        "Tarefas.md": "# Semana\n\n- [ ] Pagar aluguel 📅 2026-12-01\n- [ ] Ligar 📅 2026-12-02 (@2026-12-02 14:30)\n- [ ] Revisar ⏳ 2026-12-03\n- [ ] Planejar 📅 2026-12-06\n- [ ] Viagem 📅 2026-12-20\n- [ ] Sem data\n- [x] Feito 📅 2026-12-02\n",
        "Quadro.md": "---\nkanban-plugin: board\n---\n\n## A fazer\n\n- [ ] Card @{2026-12-04} @@{09:00} 🔁 every week\n",
        "Diário/2026-12-02.md": "# hoje\n",
    ]

    func entries() throws -> [AgendaEntry] {
        let q = Ops.AgendaQuery(from: "2026-12-02", to: "2027-01-31", undated: true)
        let items = try LocalAgenda.read(texts: Self.book, paths: Array(Self.book.keys), query: q, today: "2026-12-02", daily: nil)
        return items.map { AgendaEntry(item: $0, bookID: "b1", bookName: "Livro") }
    }

    @Test("a local book's agenda groups into the pt-BR sections")
    func sections() throws {
        let g = AgendaSection.group(try entries(), today: "2026-12-02")
        let titles = g.map { $0.0.title }
        #expect(titles == ["Atrasadas", "Hoje", "Amanhã", "Próximos 7 dias", "Mais tarde", "Sem data"])
        #expect(g[0].1.map(\.title) == ["Pagar aluguel"])
        #expect(g[1].1.contains { $0.item.kind == "daily" })
        #expect(g[1].1.first { $0.title == "Ligar" }?.item.time == "14:30")
        #expect(g[3].1.contains { $0.title == "Card" && $0.item.lane == "A fazer" })
    }

    @Test("a promoted task stands for its note: one entry, linkedEntry opens the note (SPEC-DATES §3.2)")
    func promotedOnce() throws {
        let book: [String: String] = [
            "Tarefas.md": "- [ ] [Comprar](Projetos/Comprar.md) 📅 2026-12-03\n- [ ] [[Relatório]] 📅 2026-12-04\n",
            "Projetos/Comprar.md": "---\ntitle: Comprar\ndue: 2026-12-03\n---\n# Comprar\n",
            "Relatório.md": "---\ndue: 2026-12-05\n---\n# Relatório\n",
        ]
        let q = Ops.AgendaQuery(from: "2026-12-02", to: "2026-12-08")
        let items = try LocalAgenda.read(texts: book, paths: Array(book.keys), query: q, today: "2026-12-02", daily: nil)
        #expect(items.map { "\($0.kind.str) \($0.note.str)" } == ["task Tarefas.md", "task Tarefas.md", "note Relatório.md"])
        let e = AgendaEntry(item: items[0], bookID: "b1")
        #expect(e.item.linkedNote == "Projetos/Comprar.md")
        #expect(e.item.jv["linked_note"]?.s == "Projetos/Comprar.md")
        let linked = try #require(e.linkedEntry)
        #expect(linked.item.note == "Projetos/Comprar.md" && linked.noteRef == "Projetos/Comprar.md" && linked.title == "Comprar")
        // dates differ: both stay, no link
        #expect(AgendaEntry(item: items[1], bookID: "b1").linkedEntry == nil)
        // a server item carries linked_note_id: the entry opens by id
        let srv = Ops.AgendaItem.from(.obj(["kind": .str("task"), "note": .str("a.md"), "linked_note": .str("b.md"), "linked_note_id": .str("n2")]))
        #expect(AgendaEntry(item: srv, bookID: "b2").linkedEntry?.noteRef == "n2")
    }

    @Test("quick dates and the Monday-first calendar grid")
    func calendar() {
        #expect(QuickDate.tomorrow.date(today: "2026-12-31") == "2027-01-01")
        #expect(QuickDate.nextWeek.date(today: "2026-12-02") == "2026-12-07") // Wed → Mon
        #expect(QuickDate.nextWeek.date(today: "2026-12-07") == "2026-12-14") // Mon → next Mon
        #expect(AgendaCalendar.weekStart("2026-12-06") == "2026-11-30")
        let grid = AgendaCalendar.monthGrid("2026-12-15")
        #expect(grid.count == 42 && grid.first == "2026-11-30" && grid.contains("2026-12-31"))
        #expect(AgendaCalendar.monthTitle("2026-12-02") == "dezembro de 2026")
        #expect(AgendaCalendar.addMonths("2026-01-31", 1) == "2026-02-01")
    }

    @Test("reminders: 14-day window, nearest first, at most 64, 09:00 default")
    func reminders() throws {
        var zone = TimeZone(identifier: "America/Sao_Paulo")!
        zone = TimeZone(identifier: "America/Sao_Paulo") ?? zone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 8))!
        var es = try entries()
        var far = es[0]
        far.item.remind = "2026-12-30"
        far.item.done = false
        var dayOnly = es[0]
        dayOnly.item.remind = "2026-12-03"
        dayOnly.item.title = "Dia"
        es += [far, dayOnly]
        let plan = ReminderPlanner.plan(es, now: now, zone: zone)
        #expect(plan.map(\.title) == ["Ligar", "Dia"])
        #expect(cal.component(.hour, from: plan[1].fireDate) == 9)
        var many: [AgendaEntry] = []
        for i in 0..<100 {
            var e = es[0]
            e.item.title = GS("t\(i)")
            e.item.remind = GS("2026-12-0\(3 + i % 5) 1\(i % 10):00")
            many.append(e)
        }
        #expect(ReminderPlanner.plan(many, now: now, zone: zone).count == 64)
        #expect(ReminderPlanner.tomorrow("2026-12-02 14:30", now: now, zone: zone) == "2026-12-03 14:30")
    }

    @Test("reschedule ops are date.set on the field the item files under")
    func ops() throws {
        let es = try entries()
        let card = try #require(es.first { $0.item.kind == "card" })
        let op = AgendaOps.reschedule(card.item, to: "2026-12-05")
        let text = GS(Self.book["Quadro.md"]!)
        let out = try Ops.run(op.name, text, op.args, OpCtx(kind: "board", frontmatter: "inline"))
        #expect(try OpsEdits.applyWire(text, out.edits).str.contains("@{2026-12-05}"))
        let task = try #require(es.first { $0.title == "Revisar" })
        #expect(AgendaOps.rescheduleField(task.item) == "scheduled")
    }

    @Test("book.yaml round-trips and formats must carry a full date")
    func settings() {
        let s = BookDateSettings(timezone: "Europe/Lisbon", daily: DailyConfig(folder: "Notas/Dia", format: "YYYY/MM/DD", template: "Modelos/D.md"))
        #expect(BookDateSettings.parseYAML(s.yaml) == s)
        #expect(BookDateSettings.parseYAML("") == BookDateSettings())
        #expect(BookDateSettings.validFormat("DD-MM-YYYY"))
        #expect(!BookDateSettings.validFormat("YYYY-MM"))
    }
}

@Suite("Dates: canvas timeline from the live model")
@MainActor
struct CanvasTimelineModelTests {
    @Test("Linha do tempo moves dated nodes into date columns in one op")
    func timeline() {
        let text = #"{"nodes":[{"id":"a","type":"text","text":"B 📅 2026-12-05","x":0,"y":0,"width":200,"height":100},{"id":"b","type":"text","text":"A 📅 2026-12-01","x":500,"y":500,"width":200,"height":100}],"edges":[]}"#
        let doc = MemoryLiveText(text)
        let m = CanvasBoardModel(doc: doc)
        #expect(m.layoutTimeline())
        let xs = Dictionary(uniqueKeysWithValues: m.nodes.map { ($0.id, $0.x) })
        #expect((xs["b"] ?? 0) < (xs["a"] ?? 0))
        #expect(CanvasBoardModel.nodeDates("x 📅 2026-12-05 (@2026-12-04 09:00)").remind == "2026-12-04 09:00")
    }
}

@Suite("Dates: board Reading keys (SPEC-KEYMAP 2026-12-02)")
@MainActor
struct BoardReadingKeysTests {
    static let board = "---\nkanban-plugin: board\n---\n\n## A\n\n- [ ] um\n- [ ] dois\n\n## B\n\n- [ ] três\n"

    @Test("gt toggles, Shift+arrows and H/L/J move, K stays with the shell (hover card)")
    func keys() {
        var k = KanbanKeys()
        let cur = KanbanCursor(lane: 0, card: 0)
        #expect(k.feed(StructuredKey("g"), cur, [2, 1]) == nil)
        #expect(k.feed(StructuredKey("t"), cur, [2, 1]) == .toggle)
        #expect(k.feed(StructuredKey("ArrowRight", shift: true), cur, [2, 1]) == .moveCard(toLane: 1, toIndex: 0))
        #expect(k.feed(StructuredKey("ArrowDown", shift: true), cur, [2, 1]) == .moveCard(toLane: 0, toIndex: 1))
        let m = KanbanBoardModel(doc: MemoryLiveText(Self.board))
        m.readOnly = true
        m.setCursor(KanbanCursor(lane: 0, card: 1))
        // SPEC-KEYMAP E17 (LUMI-259): `K` moves a focused writable card up;
        // with no card focused it stays with the shell (hover card).
        #expect(m.handleKey(StructuredKey("K", shift: true)))
        #expect(m.lanes[0].cards.map(\.meta.title) == ["dois", "um"])
        #expect(m.handleKey(StructuredKey("L", shift: true)))
        #expect(m.lanes[1].cards.count == 2)
        let empty = KanbanBoardModel(doc: MemoryLiveText("---\nkanban-plugin: board\n---\n\n## A\n"))
        empty.readOnly = true
        #expect(!empty.handleKey(StructuredKey("K", shift: true)))
    }

    @Test("card titles hide reminders and rules; the meta carries them")
    func meta() {
        let m = KanbanCardMeta.parse("Retro @{2026-12-11} 🔁 every 2 weeks (@2026-12-11 08:45)")
        #expect(m.title == "Retro" && m.remind == "2026-12-11 08:45" && m.recurrence == "every 2 weeks")
        #expect(KanbanCardMeta.retitle("Retro @{2026-12-11} 🔁 every 2 weeks (@2026-12-11 08:45)", to: "Retrospectiva")
            == "Retrospectiva @{2026-12-11} 🔁 every 2 weeks (@2026-12-11 08:45)")
    }
}
