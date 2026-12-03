import Testing
@testable import LumiKit

@Suite("Calendar layout and keys (redesign)")
struct CalendarLayoutTests {
    static func entry(_ title: String, kind: GS = "task", date: GS = "", start: GS = "", due: GS = "", end: GS = "", time: GS = "",
                      order: Int = 0) -> AgendaEntry {
        var it = Ops.AgendaItem()
        it.kind = kind
        it.title = GS(title)
        it.note = "n.md"
        it.order = order
        it.date = date.isEmpty ? (start.isEmpty ? due : start) : date
        it.start = start
        it.due = due
        it.end = end
        it.time = time
        return AgendaEntry(item: it, bookID: "b")
    }

    @Test("timing: one day, timed with default 30 min, note end datetime, spans")
    func timing() throws {
        let a = try #require(CalendarTiming.of(Self.entry("a", due: "2026-12-03")))
        #expect(a == CalendarTiming(first: "2026-12-03", last: "2026-12-03", start: nil, end: nil))
        let b = try #require(CalendarTiming.of(Self.entry("b", due: "2026-12-03", time: "14:30")))
        #expect(b.start == 870 && b.end == 900 && b.isTimed)
        let c = try #require(CalendarTiming.of(Self.entry("c", kind: "note", date: "2026-12-03", start: "2026-12-03T09:00", end: "2026-12-03T11:15")))
        #expect(c.start == 540 && c.end == 675)
        let d = try #require(CalendarTiming.of(Self.entry("d", start: "2026-12-07", due: "2026-12-09")))
        #expect(d.isSpan && !d.isTimed)
    }

    @Test("spans pack into lanes and clip at the week edges")
    func spans() {
        let week = AgendaCalendar.week("2026-12-09") // Mon 7 … Sun 13
        let es = [
            Self.entry("long", start: "2026-12-01", due: "2026-12-08", order: 1),
            Self.entry("mid", start: "2026-12-08", due: "2026-12-10", order: 2),
            Self.entry("late", start: "2026-12-11", due: "2026-12-20", order: 3),
            Self.entry("one", due: "2026-12-09", order: 4),
        ]
        let s = CalendarLayout.spans(es, week: week)
        #expect(s.count == 3)
        let late = s.first { $0.col == 4 }!
        #expect(late.length == 3 && late.continuesAfter && !late.continuesBefore)
        let long = s.first { $0.col == 0 }!
        #expect(long.length == 2 && long.continuesBefore)
        // "mid" (8–10) overlaps "long" (…–8): another lane; "late" fits lane 0.
        #expect(CalendarLayout.laneCount(s) == 2)
        #expect(late.lane == 0)
        #expect(CalendarLayout.singles(es, on: "2026-12-09").map(\.title) == ["one"])
    }

    @Test("blocks: overlapping items sit side by side; a free one spans the column")
    func blocks() {
        let es = [
            Self.entry("a", due: "2026-12-03", time: "09:00", order: 1),
            Self.entry("b", due: "2026-12-03", time: "09:15", order: 2),
            Self.entry("c", due: "2026-12-03", time: "09:45", order: 3),
            Self.entry("d", due: "2026-12-03", time: "14:00", order: 4),
        ]
        let b = CalendarLayout.blocks(es, on: "2026-12-03")
        #expect(b.map(\.column) == [0, 1, 0, 0])
        #expect(b.map(\.columns) == [2, 2, 1, 1]) // c starts as b ends
    }

    @Test("iso week numbers")
    func isoWeek() {
        #expect(CalendarLayout.isoWeek("2026-12-03") == 49)
        #expect(CalendarLayout.isoWeek("2027-01-01") == 53)
        #expect(CalendarLayout.isoWeek("2026-01-01") == 1)
    }

    @Test("keys: h/l days, j/k weeks (month) or hours, H/L pages, counts, m/w/d, Tab items, > moves, Enter")
    func keys() {
        var c = CalendarCursor(day: "2026-12-03")
        let today = "2026-12-03"
        #expect(c.handle("l", today: today, items: []) == CalendarCommand.none)
        #expect(c.day == "2026-12-04")
        _ = c.handle("j", today: today, items: [])
        #expect(c.day == "2026-12-11")
        _ = c.handle("3", today: today, items: [])
        _ = c.handle("h", today: today, items: [])
        #expect(c.day == "2026-12-08")
        _ = c.handle("L", today: today, items: [])
        #expect(c.day == "2027-01-01")
        _ = c.handle("t", today: today, items: [])
        #expect(c.day == today)
        _ = c.handle("w", today: today, items: [])
        _ = c.handle("j", today: today, items: [])
        #expect(c.minute == 600 && c.day == today)
        _ = c.handle("H", today: today, items: [])
        #expect(c.day == "2026-11-26")
        _ = c.handle("t", today: today, items: [])
        #expect(c.handle("Tab", today: today, items: ["x", "y"]) == CalendarCommand.none)
        #expect(c.item == "x")
        _ = c.handle("Tab", today: today, items: ["x", "y"], shift: true)
        #expect(c.item == "y")
        #expect(c.handle("x", today: today, items: ["x", "y"]) == .toggle(entryID: "y"))
        #expect(c.handle("2", today: today, items: []) == CalendarCommand.none)
        #expect(c.handle(">", today: today, items: []) == .moveDays(entryID: "y", days: 2))
        #expect(c.day == "2026-12-05")
        #expect(c.handle("+", today: today, items: []) == .moveMinutes(entryID: "y", minutes: 15))
        #expect(c.handle("Enter", today: today, items: []) == .open(entryID: "y", split: false))
        #expect(c.handle("Escape", today: today, items: []) == CalendarCommand.none)
        #expect(c.item == nil)
        #expect(c.handle("Enter", today: today, items: []) == CalendarCommand.none)
        #expect(c.view == .day)
        #expect(c.handle("Enter", today: today, items: []) == .openDaily(day: "2026-12-05", split: false))
        #expect(c.handle("a", today: today, items: []) == .quickAdd(day: "2026-12-05", minute: 600))
        #expect(c.handle("o", today: today, items: []) == .openDaily(day: "2026-12-05", split: true))
        #expect(c.handle("Escape", today: today, items: []) == .close)
        #expect(c.handle(":", today: today, items: []) == CalendarCommand.none)
        #expect(c.handle("-", today: today, items: []) == CalendarCommand.none) // no item focused
        #expect(c.handle(" ", today: today, items: []) == nil)
    }

    @Test("filter by kind, tag, person, text")
    func filter() {
        var f = CalendarFilter()
        var e = Self.entry("Reunião", due: "2026-12-03")
        e.item.tags = ["trabalho"]
        e.item.assignees = ["ana"]
        #expect(f.matches(e))
        f.kinds = ["card"]
        #expect(!f.matches(e))
        f.kinds = []
        f.tag = "trabalho"; f.person = "ana"; f.text = "reun"
        #expect(f.matches(e))
        f.person = "bia"
        #expect(!f.matches(e))
    }

    @Test("retime: day + time in one planned text (the second op re-reads the line)")
    func retime() throws {
        let text = "# T\n\n- [ ] Revisão [due:: 2026-12-03 15:00]\n- [ ] Café 📅 2026-12-03\n"
        let q = Ops.AgendaQuery(from: "2026-01-01", to: "2027-01-01", done: true, undated: true)
        let items = try LocalAgenda.read(texts: ["t.md": text], paths: ["t.md"], query: q, today: "2026-12-03", daily: nil)
        let rev = try #require(items.first { $0.title.str.hasPrefix("Revisão") })
        let a = try AgendaOps.retime(text: text, path: "t.md", item: rev, day: "2026-12-04", time: "16:30", today: "2026-12-03")
        #expect(a.contains("- [ ] Revisão [due:: 2026-12-04 16:30]"))
        let cafe = try #require(items.first { $0.title.str.hasPrefix("Café") })
        let b = try AgendaOps.retime(text: text, path: "t.md", item: cafe, day: "2026-12-05", time: "09:15", today: "2026-12-03")
        let line = try #require(b.split(separator: "\n").first { $0.contains("Café") })
        #expect(line.contains("2026-12-05") && line.contains("09:15"))
    }
}
