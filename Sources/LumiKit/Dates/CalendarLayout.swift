import Foundation

// The calendar redesign (owner 2026-12-03, batch-pm2 CALENDAR.md): pure
// layout and keyboard models the views draw — multi-day spans packed into
// lanes per week row, timed blocks side by side when they overlap, the
// cursor (day / hour / item) and what each key asks the host to do. No
// SwiftUI here, so it is unit-tested.

/// How an agenda entry sits in time.
public struct CalendarTiming: Equatable, Sendable {
    /// First and last day it covers (equal for a one-day item).
    public var first: String
    public var last: String
    /// Minutes from midnight, when timed.
    public var start: Int?
    /// End minute (an `end` datetime, else start + 30).
    public var end: Int?

    public var isSpan: Bool { first < last }
    public var isTimed: Bool { start != nil && !isSpan }

    /// "HH:MM" → minutes.
    public static func minutes(_ hm: String) -> Int? {
        let p = hm.split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    /// minutes → "HH:MM".
    public static func hm(_ minutes: Int) -> String {
        let m = max(0, min(24 * 60 - 1, minutes))
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    /// A datetime "YYYY-MM-DD HH:MM" / "YYYY-MM-DDTHH:MM" → (day, minutes?).
    static func split(_ s: String) -> (String, Int?) {
        let day = String(s.prefix(10))
        guard s.count > 11 else { return (day, nil) }
        return (day, minutes(String(s.dropFirst(11).prefix(5))))
    }

    public static func of(_ e: AgendaEntry) -> CalendarTiming? {
        let it = e.item
        var s = it.start.str, end = it.due.str
        if s.isEmpty { s = it.date.str }
        if !it.end.isEmpty { end = it.end.str }
        let (sd, st) = split(s)
        let (ed, et) = split(end)
        if !sd.isEmpty, !ed.isEmpty, sd < ed {
            return CalendarTiming(first: sd, last: ed, start: nil, end: nil)
        }
        guard let day = e.day ?? (sd.isEmpty ? nil : sd) else { return nil }
        let start = minutes(it.time.str) ?? st
        var stop: Int?
        if let start {
            let known = e.endTime.flatMap(minutes) ?? (ed == day ? et : nil)
            stop = known.flatMap { $0 > start ? $0 : nil } ?? start + 30
        }
        return CalendarTiming(first: day, last: day, start: start, end: stop.map { min($0, 24 * 60) })
    }
}

/// A multi-day bar in one week row: columns (0–6), its lane, and whether
/// it continues past the row's edges (clipped ends are square).
public struct CalendarSpan: Equatable, Sendable, Identifiable {
    public var entryID: String
    public var col: Int
    public var length: Int
    public var lane: Int
    public var continuesBefore: Bool
    public var continuesAfter: Bool
    public var id: String { entryID + "#\(col)" }
}

/// A timed block in a day column: minutes, and its column among the
/// overlapping blocks (side by side).
public struct CalendarBlock: Equatable, Sendable, Identifiable {
    public var entryID: String
    public var start: Int
    public var end: Int
    public var column: Int
    public var columns: Int
    public var id: String { entryID }
}

public enum CalendarLayout {
    /// The multi-day items of a week row, packed into the fewest lanes
    /// (longest first, then earliest).
    public static func spans(_ entries: [AgendaEntry], week: [String]) -> [CalendarSpan] {
        guard let w0 = week.first, let w6 = week.last else { return [] }
        var items: [(AgendaEntry, CalendarTiming)] = entries.compactMap { e in
            guard let t = CalendarTiming.of(e), t.isSpan, t.first <= w6, t.last >= w0 else { return nil }
            return (e, t)
        }
        items.sort { a, b in
            let la = dayDiff(a.1.first, a.1.last), lb = dayDiff(b.1.first, b.1.last)
            return la != lb ? la > lb : (a.1.first, a.0.title) < (b.1.first, b.0.title)
        }
        var lanes: [[ClosedRange<Int>]] = []
        var out: [CalendarSpan] = []
        for (e, t) in items {
            let c0 = max(0, dayDiff(w0, t.first)), c1 = min(6, dayDiff(w0, t.last))
            guard c0 <= c1 else { continue }
            let r = c0...c1
            var lane = 0
            while lane < lanes.count, lanes[lane].contains(where: { $0.overlaps(r) }) { lane += 1 }
            if lane == lanes.count { lanes.append([]) }
            lanes[lane].append(r)
            out.append(CalendarSpan(entryID: e.id, col: c0, length: c1 - c0 + 1, lane: lane,
                                    continuesBefore: t.first < w0, continuesAfter: t.last > w6))
        }
        return out.sorted { ($0.lane, $0.col) < ($1.lane, $1.col) }
    }

    /// Lanes the spans of a row use.
    public static func laneCount(_ spans: [CalendarSpan]) -> Int { (spans.map(\.lane).max() ?? -1) + 1 }

    /// The one-day items of a day: all-day first, then by time.
    public static func singles(_ entries: [AgendaEntry], on day: String) -> [AgendaEntry] {
        entries.compactMap { e -> (AgendaEntry, CalendarTiming)? in
            guard e.item.kind != "daily", let t = CalendarTiming.of(e), !t.isSpan, t.first == day else { return nil }
            return (e, t)
        }
        .sorted { a, b in (a.1.start ?? -1, a.0.item.order) < (b.1.start ?? -1, b.0.item.order) }
        .map(\.0)
    }

    /// Timed blocks of a day with overlap columns (a cluster of
    /// overlapping blocks shares its column count).
    public static func blocks(_ entries: [AgendaEntry], on day: String) -> [CalendarBlock] {
        let timed: [(String, Int, Int)] = entries.compactMap { e in
            guard e.item.kind != "daily", let t = CalendarTiming.of(e), t.isTimed, t.first == day,
                  let s = t.start, let en = t.end else { return nil }
            return (e.id, s, max(en, s + 15))
        }
        .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
        var out: [CalendarBlock] = []
        var cluster: [CalendarBlock] = []
        var clusterEnd = -1
        func flush() {
            let n = (cluster.map(\.column).max() ?? -1) + 1
            out += cluster.map { var b = $0; b.columns = n; return b }
            cluster = []
        }
        for (id, s, e) in timed {
            if s >= clusterEnd { flush(); clusterEnd = -1 }
            var col = 0
            while cluster.contains(where: { $0.column == col && $0.end > s }) { col += 1 }
            cluster.append(CalendarBlock(entryID: id, start: s, end: e, column: col, columns: 1))
            clusterEnd = max(clusterEnd, e)
        }
        flush()
        return out
    }

    /// Whole days from a to b (b − a).
    public static func dayDiff(_ a: String, _ b: String) -> Int {
        guard let x = Ops.dayNumber(GS(a)), let y = Ops.dayNumber(GS(b)) else { return 0 }
        return y - x
    }

    /// ISO week number of a day (the optional week column).
    public static func isoWeek(_ day: String) -> Int {
        guard let n = Ops.dayNumber(GS(day)) else { return 0 }
        let wd = (Ops.weekday(ofDay: n) + 6) % 7 // 0 Monday
        let thursday = n - wd + 3
        let y = Ops.dayString(thursday).str.prefix(4)
        guard let jan1 = Ops.dayNumber(GS(y + "-01-01")) else { return 0 }
        return (thursday - jan1) / 7 + 1
    }
}

/// Calendar filters (tipo, tag, pessoa, livro).
public struct CalendarFilter: Equatable, Sendable {
    public var kinds: Set<String> = []
    public var tag: String?
    public var person: String?
    /// "Todos os livros": only this book (its books.yaml id).
    public var book: String?
    public var text = ""

    public init() {}

    public var isEmpty: Bool { kinds.isEmpty && tag == nil && person == nil && book == nil && text.isEmpty }

    public func matches(_ e: AgendaEntry) -> Bool {
        if let book, e.bookID != book { return false }
        if !kinds.isEmpty, !kinds.contains(e.item.kind.str) { return false }
        if let tag, !e.item.tags.contains(where: { $0.str == tag }) { return false }
        if let person, !e.item.assignees.contains(where: { $0.str == person }) { return false }
        if !text.isEmpty, !e.title.localizedCaseInsensitiveContains(text), !e.bookName.localizedCaseInsensitiveContains(text) { return false }
        return true
    }

    /// The books present in a list (the "Livro" chip), by first sight.
    public static func books(_ entries: [AgendaEntry]) -> [(id: String, name: String)] {
        var seen = Set<String>()
        var out: [(String, String)] = []
        for e in entries where !seen.contains(e.bookID) {
            seen.insert(e.bookID)
            out.append((e.bookID, e.bookName.isEmpty ? L("dates.this_book") : e.bookName))
        }
        return out
    }

    /// The facets present in a list (chip menus).
    public static func facets(_ entries: [AgendaEntry]) -> (kinds: [String], tags: [String], people: [String]) {
        var k = Set<String>(), t = Set<String>(), p = Set<String>()
        for e in entries where e.item.kind != "daily" {
            k.insert(e.item.kind.str)
            e.item.tags.forEach { t.insert($0.str) }
            e.item.assignees.forEach { p.insert($0.str) }
        }
        return (k.sorted(), t.sorted(), p.sorted())
    }

    public static func kindLabel(_ k: String) -> String {
        switch k {
        case "task": return L("dates.kind.task")
        case "card": return L("dates.kind.card")
        case "note": return L("dates.kind.note")
        case "canvas": return L("dates.kind.canvas")
        default: return k
        }
    }
}

public enum CalendarViewKind: String, Sendable, CaseIterable {
    case month, week, day
    public var title: String {
        switch self {
        case .month: return L("dates.view.month")
        case .week: return L("dates.view.week")
        case .day: return L("dates.view.day")
        }
    }
    public var key: String {
        switch self {
        case .month: return "m"
        case .week: return "w"
        case .day: return "d"
        }
    }
}

/// What a calendar key asks the host to do.
public enum CalendarCommand: Equatable, Sendable {
    case none
    case open(entryID: String, split: Bool)
    case openDaily(day: String, split: Bool)
    case quickAdd(day: String, minute: Int?)
    case toggle(entryID: String)
    /// Move an item's day by n (`>` / `<`).
    case moveDays(entryID: String, days: Int)
    /// Move an item's time by n minutes (`+` / `-`).
    case moveMinutes(entryID: String, minutes: Int)
    case focusFilter
    case close
    /// `b`: todos os livros on / off.
    case toggleBooks
}

/// The keyboard model of the calendar pane: a cursor day (and hour in the
/// week / day views), an optional focused item, a vim count.
public struct CalendarCursor: Equatable, Sendable {
    public var view: CalendarViewKind = .month
    public var day: String
    /// The cursor's hour row (week / day), minutes from midnight.
    public var minute = 9 * 60
    /// The focused item on the cursor day (Tab / ⇧Tab).
    public var item: String?
    public var count = 0
    /// +1 / -1: the last move's direction (the shared-axis animation).
    public var direction = 1
    /// `z`: the week / day hour grid shows all 24 h (default 07–22).
    public var fullDay = false

    public init(day: String, view: CalendarViewKind = .month) {
        self.day = day
        self.view = view
    }

    /// The anchor the views show (the cursor's month / week / day).
    public var anchor: String { day }

    /// Handle one key. `items` are the cursor day's items in display
    /// order. Unhandled keys return nil (the shell gets them).
    public mutating func handle(_ key: String, today: String, items: [String], shift: Bool = false) -> CalendarCommand? {
        if let d = Int(key), key.count == 1, (count > 0 || key != "0") {
            count = min(999, count * 10 + d)
            return CalendarCommand.none
        }
        let n = max(1, count)
        count = 0
        switch key {
        case "h", "Left": moveDay(-n)
        case "l", "Right": moveDay(n)
        case "j", "Down":
            if view == .month { moveDay(7 * n) } else { minute = min(23 * 60, minute + 60 * n); item = nil }
        case "k", "Up":
            if view == .month { moveDay(-7 * n) } else { minute = max(0, minute - 60 * n); item = nil }
        case "H": page(-n)
        case "L": page(n)
        case "t":
            direction = day <= today ? 1 : -1
            day = today
            item = nil
        case "m": view = .month
        case "w": view = .week
        case "d": view = .day
        case "Tab":
            guard !items.isEmpty else { return CalendarCommand.none }
            let i = item.flatMap { items.firstIndex(of: $0) }
            item = items[shift ? ((i ?? 0) - 1 + items.count) % items.count : ((i ?? -1) + 1) % items.count]
        case "Escape":
            if item != nil { item = nil } else { return .close }
        case "q": return .close
        case "Enter", "o":
            let split = key == "o"
            if let item { return .open(entryID: item, split: split) }
            if view != .day && !split {
                view = .day
                return CalendarCommand.none
            }
            return .openDaily(day: day, split: split)
        case "a": return .quickAdd(day: day, minute: view == .month ? nil : minute)
        case "x":
            guard let item else { return CalendarCommand.none }
            return .toggle(entryID: item)
        case ">", "<":
            guard let item else { return CalendarCommand.none }
            let d = key == ">" ? n : -n
            moveDay(d, keepItem: true)
            return .moveDays(entryID: item, days: d)
        case "+", "=", "-", "_":
            guard let item else { return CalendarCommand.none }
            return .moveMinutes(entryID: item, minutes: (key == "+" || key == "=" ? 15 : -15) * n)
        case "/": return .focusFilter
        case "z": fullDay.toggle()
        case "b": return .toggleBooks
        // The calendar has no ex line (the keymap: `:` is unbound here).
        case ":": return CalendarCommand.none
        default: return nil
        }
        return CalendarCommand.none
    }

    mutating func moveDay(_ n: Int, keepItem: Bool = false) {
        direction = n >= 0 ? 1 : -1
        day = AgendaCalendar.add(day, n)
        if !keepItem { item = nil }
    }

    /// H / L: a month, a week or a day.
    mutating func page(_ n: Int) {
        direction = n >= 0 ? 1 : -1
        switch view {
        case .month: day = AgendaCalendar.addMonths(day, n)
        case .week: day = AgendaCalendar.add(day, 7 * n)
        case .day: day = AgendaCalendar.add(day, n)
        }
        item = nil
    }

    /// The days the current view shows.
    public var days: [String] {
        switch view {
        case .month: return AgendaCalendar.monthGrid(day)
        case .week: return AgendaCalendar.week(day)
        case .day: return [day]
        }
    }
}
