import Foundation

// dates.go: the one shared reader of every common date syntax
// (docs/SPEC-DATES.md §1), recurrence rules and the next occurrence of a
// recurring line. Held to lumi-spec `vectors/dates/cases.json`.

extension Ops {
    /// One recognised date token on a line (byte offsets).
    public struct DateToken: Sendable {
        /// due|scheduled|start|created|done|cancelled|recurrence|priority|remind|time
        public var field: GS
        /// emoji|dataview|dataview-eol|kanban|reminder
        public var form: GS
        /// Normalised: dates YYYY-MM-DD, times HH:MM, remind "date[ HH:MM]",
        /// priority p1..p3, recurrence the rule as written (trimmed).
        public var value: GS
        public var start: Int
        public var end: Int
        public var vStart: Int
        public var vEnd: Int
        /// The time part of a reminder or Dataview datetime (-1 when absent).
        public var tStart = -1
        public var tEnd = -1
    }

    /// The typed view of a line's (or a note's) date tokens. The first
    /// token of a field wins.
    public struct Dates: Equatable, Sendable {
        public var due: GS = ""
        public var scheduled: GS = ""
        public var start: GS = ""
        public var end: GS = ""
        public var date: GS = ""
        public var time: GS = ""
        public var remind: GS = ""
        public var recurrence: GS = ""
        public var created: GS = ""
        public var done: GS = ""
        public var cancelled: GS = ""
        public var priority: GS = ""

        public init() {}

        public var jv: JV {
            let o = JV.emptyObj()
            for (k, v) in [("due", due), ("scheduled", scheduled), ("start", start), ("end", end), ("date", date),
                           ("time", time), ("remind", remind), ("recurrence", recurrence), ("created", created),
                           ("done", done), ("cancelled", cancelled), ("priority", priority)] where !v.isEmpty {
                o.set(GS(k), .str(v))
            }
            return o
        }

        public static func from(_ v: JV?) -> Dates {
            var d = Dates()
            guard let v, v.isObj else { return d }
            func g(_ k: GS) -> GS { v[k]?.strOr("") ?? "" }
            d.due = g("due"); d.scheduled = g("scheduled"); d.start = g("start"); d.end = g("end")
            d.date = g("date"); d.time = g("time"); d.remind = g("remind"); d.recurrence = g("recurrence")
            d.created = g("created"); d.done = g("done"); d.cancelled = g("cancelled"); d.priority = g("priority")
            return d
        }

        /// Fill empty fields from o (multi-line cards and nodes).
        mutating func merge(_ o: Dates) {
            func f(_ a: inout GS, _ b: GS) { if a.isEmpty { a = b } }
            f(&due, o.due)
            f(&scheduled, o.scheduled)
            f(&start, o.start)
            f(&time, o.time)
            f(&remind, o.remind)
            f(&recurrence, o.recurrence)
            f(&created, o.created)
            f(&done, o.done)
            f(&cancelled, o.cancelled)
            f(&priority, o.priority)
        }

        /// No date field is set (priority and created do not date an item).
        public var isZero: Bool {
            due.isEmpty && scheduled.isEmpty && start.isEmpty && end.isEmpty && date.isEmpty && remind.isEmpty
        }

        /// The date an item files under: due, scheduled, start, date, remind.
        public var primary: GS {
            for v in [due, scheduled, start, date, remind] where !v.isEmpty { return v.upTo(10) }
            return ""
        }
    }

    static let reDEmoji = GoRegexp(#"(📅|📆|🗓|⏳|⌛|🛫|➕|✅|❌)\x{FE0F}?[ \t]*(\d{4}-\d{2}-\d{2})"#)
    static let reDRecur = GoRegexp(#"🔁\x{FE0F}?[ \t]*([^📅📆🗓⏳⌛🛫➕✅❌🔁🔺⏫🔼🔽⏬^(\[]+)"#)
    static let reDPrio = GoRegexp(#"(🔺|⏫|🔼|🔽|⏬)\x{FE0F}?"#)
    static let reDDV = GoRegexp(#"[\[(](due|scheduled|start|remind|created|done|completion|cancelled)::[ \t]*(\d{4}-\d{2}-\d{2})(?:[ T](\d{1,2}:\d{2}))?[ \t]*[\])]"#)
    static let reDDVEol = GoRegexp(#"(due|scheduled|start|remind)::[ \t]*(\d{4}-\d{2}-\d{2})(?:[ T](\d{1,2}:\d{2}))?[ \t]*$"#)
    static let reDKDue = GoRegexp(#"@\{(\d{4}-\d{2}-\d{2})\}"#)
    static let reDKTime = GoRegexp(#"@@\{(\d{1,2}:\d{2})\}"#)
    static let reDRemind = GoRegexp(#"\(@(\d{4}-\d{2}-\d{2})(?:[ \t]+(\d{1,2}:\d{2}))?\)"#)

    static let emojiField: [GS: GS] = [
        "📅": "due", "📆": "due", "🗓": "due", "⏳": "scheduled", "⌛": "scheduled", "🛫": "start",
        "➕": "created", "✅": "done", "❌": "cancelled",
    ]
    static let prioOf: [GS: GS] = ["🔺": "p1", "⏫": "p1", "🔼": "p2", "🔽": "p3", "⏬": "p3"]

    /// A real YYYY-MM-DD calendar day.
    public static func validDate(_ s: GS) -> Bool { isoDate(s) }

    /// HH:MM for a valid H:MM / HH:MM time.
    public static func normTime(_ s: GS) -> GS? {
        let i = GoStr.indexByte(s, ch(":"))
        if i < 1 || i > 2 || s.count - i != 3 { return nil }
        guard let h = goAtoi(s.upTo(i)), let m = goAtoi(s.from(i + 1)) else { return nil }
        if h < 0 || h > 23 || m < 0 || m > 59 { return nil }
        return pad2(h) + ":" + pad2(m)
    }

    static func dateBoundary(_ line: GS, _ i: Int) -> Bool {
        i == 0 || line[i - 1] == ch(" ") || line[i - 1] == ch("\t")
    }

    /// Scan one line. Fenced code and frontmatter are the caller's concern.
    public static func parseDateTokens(_ line: GS) -> [DateToken] {
        let masked = maskCode(line)
        var taken = [Bool](repeating: false, count: line.count + 1)
        var out: [DateToken] = []
        func free(_ s: Int, _ e: Int) -> Bool {
            var k = s
            while k < e {
                if taken[k] { return false }
                k += 1
            }
            return true
        }
        func claim(_ t: DateToken) {
            var k = t.start
            while k < t.end { taken[k] = true; k += 1 }
            out.append(t)
        }
        // obsidian-reminder (@date[ time])
        for m in reDRemind.findAllIndex(masked) {
            if !dateBoundary(line, m[0]) || !free(m[0], m[1]) { continue }
            let ds = m[2], de = m[3]
            if !validDate(line.s(ds, de)) { continue }
            var t = DateToken(field: "remind", form: "reminder", value: line.s(ds, de), start: m[0], end: m[1], vStart: ds, vEnd: de)
            if m[4] >= 0 {
                guard let hm = normTime(line.s(m[4], m[5])) else { continue }
                t.tStart = m[4]
                t.tEnd = m[5]
                t.value = t.value + " " + hm
            }
            claim(t)
        }
        // Kanban @@{time} before @{date}
        for m in reDKTime.findAllIndex(masked) {
            if !dateBoundary(line, m[0]) || !free(m[0], m[1]) { continue }
            guard let hm = normTime(line.s(m[2], m[3])) else { continue }
            claim(DateToken(field: "time", form: "kanban", value: hm, start: m[0], end: m[1], vStart: m[2], vEnd: m[3]))
        }
        for m in reDKDue.findAllIndex(masked) {
            if !dateBoundary(line, m[0]) || !free(m[0], m[1]) { continue }
            if !validDate(line.s(m[2], m[3])) { continue }
            claim(DateToken(field: "due", form: "kanban", value: line.s(m[2], m[3]), start: m[0], end: m[1], vStart: m[2], vEnd: m[3]))
        }
        // Dataview [field:: value] / (field:: value)
        for m in reDDV.findAllIndex(masked) {
            if !dateBoundary(line, m[0]) || !free(m[0], m[1]) { continue }
            if (line[m[0]] == ch("[")) != (line[m[1] - 1] == ch("]")) { continue }
            let vs = m[4], ve = m[5]
            if !validDate(line.s(vs, ve)) { continue }
            var f = line.s(m[2], m[3])
            if f == "completion" { f = "done" }
            var t = DateToken(field: f, form: "dataview", value: line.s(vs, ve), start: m[0], end: m[1], vStart: vs, vEnd: ve)
            if m[6] >= 0 {
                guard let hm = normTime(line.s(m[6], m[7])) else { continue }
                t.tStart = m[6]
                t.tEnd = m[7]
                if f == "remind" { t.value = t.value + " " + hm }
            }
            claim(t)
        }
        // Tasks emoji dates
        for m in reDEmoji.findAllIndex(masked) {
            if !dateBoundary(line, m[0]) || !free(m[0], m[1]) { continue }
            let vs = m[4], ve = m[5]
            if !validDate(line.s(vs, ve)) { continue }
            if ve < line.count && line[ve] >= ch("0") && line[ve] <= ch("9") { continue }
            claim(DateToken(field: emojiField[line.s(m[2], m[3])] ?? "", form: "emoji", value: line.s(vs, ve),
                            start: m[0], end: m[1], vStart: vs, vEnd: ve))
        }
        // 🔁 recurrence: the rule runs to the next token or the line end
        for m in reDRecur.findAllIndex(masked) {
            if !dateBoundary(line, m[0]) { continue }
            let vs = m[2]
            var raw = line.s(vs, m[3])
            let k1 = GoStr.index(raw, " #")
            if k1 >= 0 { raw = raw.upTo(k1) }
            let k2 = GoStr.index(raw, " @")
            if k2 >= 0 { raw = raw.upTo(k2) }
            let trimmed = GoStr.trimRight(raw, " \t")
            if parseRecurrence(trimmed) == nil { continue }
            let ve = vs + trimmed.count
            if !free(m[0], ve) { continue }
            claim(DateToken(field: "recurrence", form: "emoji", value: trimmed, start: m[0], end: ve, vStart: vs, vEnd: ve))
        }
        // priority emoji
        for m in reDPrio.findAllIndex(masked) {
            if !dateBoundary(line, m[0]) || !free(m[0], m[1]) { continue }
            if m[1] < line.count && line[m[1]] != ch(" ") && line[m[1]] != ch("\t") { continue }
            claim(DateToken(field: "priority", form: "emoji", value: prioOf[line.s(m[2], m[3])] ?? "",
                            start: m[0], end: m[1], vStart: m[0], vEnd: m[1]))
        }
        // Dataview field at the end of the line
        if let m = reDDVEol.findIndex(masked), dateBoundary(line, m[0]), free(m[0], m[1]) {
            let vs = m[4], ve = m[5]
            if validDate(line.s(vs, ve)) {
                var t = DateToken(field: line.s(m[2], m[3]), form: "dataview-eol", value: line.s(vs, ve), start: m[0],
                                  end: GoStr.trimRight(line, " \t").count, vStart: vs, vEnd: ve)
                var ok = true
                if m[6] >= 0 {
                    let hm = normTime(line.s(m[6], m[7]))
                    ok = hm != nil
                    t.tStart = m[6]
                    t.tEnd = m[7]
                    if t.field == "remind", let hm { t.value = t.value + " " + hm }
                }
                if ok { claim(t) }
            }
        }
        // stable sort by start
        return out.enumerated().sorted { a, b in
            a.element.start != b.element.start ? a.element.start < b.element.start : a.offset < b.offset
        }.map(\.element)
    }

    /// A line's date tokens plus `#p1..#p3` priorities. A Dataview due with
    /// a time also sets `time`.
    public static func datesOf(_ line: GS) -> Dates {
        var d = Dates()
        func set(_ p: inout GS, _ v: GS) { if p.isEmpty { p = v } }
        for t in parseDateTokens(line) {
            switch t.field {
            case "due":
                set(&d.due, t.value)
                if t.tStart >= 0, let hm = normTime(line.s(t.tStart, t.tEnd)) { set(&d.time, hm) }
            case "scheduled": set(&d.scheduled, t.value)
            case "start": set(&d.start, t.value)
            case "created": set(&d.created, t.value)
            case "done": set(&d.done, t.value)
            case "cancelled": set(&d.cancelled, t.value)
            case "recurrence": set(&d.recurrence, t.value)
            case "priority": set(&d.priority, t.value)
            case "remind": set(&d.remind, t.value)
            case "time": set(&d.time, t.value)
            default: break
            }
        }
        if d.priority.isEmpty {
            for t in parseTokens(line) where t.field == "priority" {
                d.priority = t.value
                break
            }
        }
        return d
    }

    /// A note's date keys (ISO date or datetime; the zone is dropped, times
    /// are floating) and recurrence.
    public static func frontmatterDates(_ meta: JV?) -> Dates {
        var d = Dates()
        func get(_ k: GS) -> (GS, GS) {
            guard let v = meta?[k], v.isStr else { return ("", "") }
            return parseISODateTime(GoStr.trimSpace(v.s))
        }
        var t: GS
        (d.due, t) = get("due")
        d.time = t
        (d.scheduled, _) = get("scheduled")
        (d.start, t) = get("start")
        if d.time.isEmpty { d.time = t }
        (d.end, _) = get("end")
        (d.date, t) = get("date")
        if d.time.isEmpty { d.time = t }
        let (r, rt) = get("remind")
        if !r.isEmpty {
            d.remind = r
            if !rt.isEmpty { d.remind = d.remind + " " + rt }
        }
        if let v = meta?["recurrence"], v.isStr, parseRecurrence(GoStr.trimSpace(v.s)) != nil {
            d.recurrence = GoStr.trimSpace(v.s)
        }
        return d
    }

    static let reISODT = GoRegexp(#"^(\d{4}-\d{2}-\d{2})(?:[T ](\d{1,2}:\d{2})(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?$"#)

    /// Split an ISO date or datetime into date and HH:MM.
    static func parseISODateTime(_ s: GS) -> (GS, GS) {
        guard let m = reISODT.find(s), validDate(m[1]) else { return ("", "") }
        if m[2].isEmpty { return (m[1], "") }
        guard let hm = normTime(m[2]) else { return ("", "") }
        return (m[1], hm)
    }

    // MARK: - day arithmetic (proleptic Gregorian, no zones)

    /// YYYY-MM-DD of a day number.
    public static func dayString(_ n: Int) -> GS {
        let (y, m, d) = civilFromDays(n)
        var ys = GoStr.itoa(y)
        while ys.count < 4 { ys = "0" + ys }
        return ys + "-" + pad2(m) + "-" + pad2(d)
    }

    /// 0 = Sunday … 6 = Saturday.
    public static func weekday(ofDay n: Int) -> Int { ((n + 4) % 7 + 7) % 7 }

    /// Add days to a valid date ("" when invalid).
    public static func addDays(_ s: GS, _ k: Int) -> GS {
        guard let n = dayNumber(s) else { return "" }
        return dayString(n + k)
    }

    // MARK: - recurrence

    /// A parsed recurrence rule (Obsidian Tasks subset).
    public struct Rule: Equatable, Sendable {
        public var every = 1
        /// day|week|month|year ("" for weekday sets)
        public var unit: GS = ""
        /// 0 = Sunday … 6 = Saturday, sorted.
        public var weekdays: [Int] = []
        public var whenDone = false

        /// The occurrence after ref (a day number).
        public func next(_ ref: Int) -> Int {
            if !weekdays.isEmpty {
                for i in 1...7 where weekdays.contains(Ops.weekday(ofDay: ref + i)) { return ref + i }
            }
            switch unit {
            case "day": return ref + every
            case "week": return ref + 7 * every
            case "month": return Ops.addMonthsClamped(ref, every)
            case "year": return Ops.addMonthsClamped(ref, 12 * every)
            default: return ref
            }
        }

        /// The RFC 5545 RRULE value, "" for `when done`.
        public var rrule: GS {
            if whenDone { return "" }
            if !weekdays.isEmpty {
                let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
                return "FREQ=WEEKLY;BYDAY=" + GS(weekdays.map { names[$0] }.joined(separator: ","))
            }
            let freq: GS = ["day": "DAILY", "week": "WEEKLY", "month": "MONTHLY", "year": "YEARLY"][unit] ?? ""
            if every > 1 { return "FREQ=" + freq + ";INTERVAL=" + GoStr.itoa(every) }
            return "FREQ=" + freq
        }
    }

    static let weekdayNames: [GS: Int] = [
        "sunday": 0, "monday": 1, "tuesday": 2, "wednesday": 3, "thursday": 4, "friday": 5, "saturday": 6,
    ]

    /// Parse a rule; nil when it is not one.
    public static func parseRecurrence(_ s: GS) -> Rule? {
        var f = GoStr.fields(GoStr.toLower(GoStr.replaceAll(s, ",", " , ")))
        var r = Rule()
        if f.count >= 2 && f[f.count - 2] == "when" && f[f.count - 1] == "done" {
            r.whenDone = true
            f.removeLast(2)
        }
        if f.count < 2 || f[0] != "every" { return nil }
        f.removeFirst()
        if let n = goAtoi(f[0]) {
            if n < 1 || n > 999 || f.count != 2 { return nil }
            r.every = n
            let u = GoStr.trimSuffix(f[1], "s")
            if u != "day" && u != "week" && u != "month" && u != "year" { return nil }
            r.unit = u
            return r
        }
        if f.count == 1 {
            switch f[0] {
            case "day", "week", "month", "year":
                r.unit = f[0]
                return r
            case "weekday":
                r.weekdays = [1, 2, 3, 4, 5]
                return r
            default: break
            }
        }
        var seen = Set<Int>()
        for (i, w) in f.enumerated() {
            if w == "," || w == "and" {
                if i == 0 || i == f.count - 1 { return nil }
                continue
            }
            guard let d = weekdayNames[w] else { return nil }
            if !seen.contains(d) {
                seen.insert(d)
                r.weekdays.append(d)
            }
        }
        if r.weekdays.isEmpty { return nil }
        r.weekdays.sort()
        return r
    }

    /// strconv.Atoi: optional sign, ASCII digits only.
    static func goAtoi(_ s: GS) -> Int? {
        var b = s.b[...]
        var neg = false
        if let c = b.first, c == ch("+") || c == ch("-") {
            neg = c == ch("-")
            b = b.dropFirst()
        }
        if b.isEmpty || b.count > 18 { return nil }
        var n = 0
        for c in b {
            guard c >= 0x30 && c <= 0x39 else { return nil }
            n = n * 10 + Int(c - 0x30)
        }
        return neg ? -n : n
    }

    /// Add n months, clamping to the end of the month (like Tasks).
    static func addMonthsClamped(_ day: Int, _ n: Int) -> Int {
        let (y, m, d) = civilFromDays(day)
        let total = (y * 12 + (m - 1)) + n
        let ny = Int((Double(total) / 12).rounded(.down)), nm = total - ny * 12 + 1
        let leap = (ny % 4 == 0 && ny % 100 != 0) || ny % 400 == 0
        let last = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][nm - 1]
        return daysFromCivil(ny, nm, Swift.min(d, last))
    }

    /// The next occurrence of a recurring item's lines, or nil (no valid
    /// rule or no reference date). Dates shift by one delta; done and
    /// cancelled go; created becomes today; the `^id` is dropped.
    static func nextOccurrenceLines(_ lines: [GS], _ today: GS) -> [GS]? {
        var d = Dates()
        for l in lines { d.merge(datesOf(l)) }
        guard let rule = parseRecurrence(d.recurrence) else { return nil }
        var refS = d.due
        if refS.isEmpty { refS = d.scheduled }
        if refS.isEmpty { refS = d.start }
        guard let ref = dayNumber(refS) else { return nil }
        var base = ref
        if rule.whenDone {
            guard let t = dayNumber(today) else { return nil }
            base = t
        }
        let delta = rule.next(base) - ref
        return lines.map { shiftLineDates($0, delta, today) }
    }

    static func shiftLineDates(_ line: GS, _ delta: Int, _ today: GS) -> GS {
        var es: [OpEdit] = []
        for t in parseDateTokens(line) {
            switch t.field {
            case "due", "scheduled", "start", "remind":
                if let n = dayNumber(line.s(t.vStart, t.vEnd)) { es.append(OpEdit(t.vStart, t.vEnd, dayString(n + delta))) }
            case "done", "cancelled":
                let (s, e) = tokenRemoval(line, Token(field: "", value: "", start: t.start, end: t.end, vStart: 0, vEnd: 0))
                es.append(OpEdit(s, e, ""))
            case "created":
                es.append(OpEdit(t.vStart, t.vEnd, today))
            default: break
            }
        }
        if let m = reTokID.findIndex(maskCode(line)) { es.append(OpEdit(m[0], m[1], "")) }
        return OpsEdits.apply(line, mergeTouching(line, es))
    }
}
