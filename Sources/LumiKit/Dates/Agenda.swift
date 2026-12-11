import Foundation

// The agenda / calendar model shared by the Mac views (SPEC-DATES §7.3):
// sections, quick dates, calendar grids, local-book agenda through the
// planners, book date settings and the reminder plan. Pure and tested;
// the views and the notification centre live in LumiUI / the app.

/// One agenda item with where it lives (a book on this device).
public struct AgendaEntry: Identifiable, Sendable {
    public var item: Ops.AgendaItem
    /// The books.yaml book id.
    public var bookID: String
    public var bookName: String
    /// Server books: the vault id (`nil` for local books).
    public var vaultID: UUID?
    /// A timed note's end time "HH:MM" (its frontmatter `end` on the same
    /// day; agenda.read carries `end` as a date only): the block's height
    /// on the hour grid and what dragging its bottom edge changes.
    public var endTime: String?

    public init(item: Ops.AgendaItem, bookID: String, bookName: String = "", vaultID: UUID? = nil) {
        self.item = item
        self.bookID = bookID
        self.bookName = bookName
        self.vaultID = vaultID
    }

    /// Stable within one read: book, note, kind, order.
    public var id: String { "\(bookID)|\(item.note.str)|\(item.kind.str)|\(item.order)" }
    /// The note id on the server (`note_id`), else the path.
    public var noteRef: String { item.noteID.isEmpty ? item.note.str : item.noteID.str }
    public var title: String { item.title.str.isEmpty ? L("dates.untitled") : item.title.str }
    /// The date the item is filed under (YYYY-MM-DD) or nil.
    public var day: String? { item.date.isEmpty ? nil : item.date.str }
    /// Tasks, cards and canvas text nodes can be checked off.
    public var togglable: Bool { item.kind == "task" || item.kind == "card" }
    /// The note's file stem (breadcrumb).
    public var noteStem: String {
        let base = (item.note.str as NSString).lastPathComponent
        return (base as NSString).deletingPathExtension
    }

    /// The note this task or card stands for (a promoted item: agenda.read
    /// folded the note's own item into this one, `linked_note`), as an
    /// entry hosts open like any other (by path, or `linked_note_id` on a
    /// server book). nil when the item links no note.
    public var linkedEntry: AgendaEntry? {
        guard !item.linkedNote.isEmpty else { return nil }
        var it = Ops.AgendaItem()
        it.kind = "note"
        it.note = item.linkedNote
        it.noteID = item.linkedNoteID
        it.addr = .obj(["note": .bool(true)])
        it.title = GS(((item.linkedNote.str as NSString).lastPathComponent as NSString).deletingPathExtension)
        it.date = item.date; it.due = item.due; it.remind = item.remind
        return AgendaEntry(item: it, bookID: bookID, bookName: bookName, vaultID: vaultID)
    }
}

/// The agenda's sections (pt-BR titles).
public enum AgendaSection: String, CaseIterable, Sendable, Identifiable {
    case overdue, today, tomorrow, week, later, undated

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overdue: return L("dates.section.overdue")
        case .today: return L("dates.section.today")
        case .tomorrow: return L("dates.section.tomorrow")
        case .week: return L("dates.section.week")
        case .later: return L("dates.section.later")
        case .undated: return L("dates.section.undated")
        }
    }

    /// Dropping an item on a section reschedules it to this date
    /// (nil: no target — overdue cannot be a drop target; undated clears).
    public func dropDate(today: String) -> String?? {
        switch self {
        case .overdue: return nil
        case .today: return .some(today)
        case .tomorrow: return .some(AgendaCalendar.add(today, 1))
        case .week: return .some(AgendaCalendar.add(today, 2))
        case .later: return .some(AgendaCalendar.add(today, 8))
        case .undated: return .some(nil)
        }
    }

    /// The section an item belongs to.
    public static func of(_ e: AgendaEntry, today: String) -> AgendaSection {
        guard let d = e.day else { return .undated }
        if e.item.overdue || (!e.item.done && d < today) { return .overdue }
        if d == today { return .today }
        if d == AgendaCalendar.add(today, 1) { return .tomorrow }
        if d <= AgendaCalendar.add(today, 7) { return .week }
        return .later
    }

    /// Group entries (already sorted by the agenda) into non-empty sections.
    public static func group(_ entries: [AgendaEntry], today: String) -> [(AgendaSection, [AgendaEntry])] {
        var by: [AgendaSection: [AgendaEntry]] = [:]
        for e in entries { by[of(e, today: today), default: []].append(e) }
        return allCases.compactMap { s in by[s].map { (s, $0) } }
    }
}

/// Quick reschedule targets.
public enum QuickDate: String, CaseIterable, Sendable, Identifiable {
    case today, tomorrow, nextWeek, none

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: return L("dates.section.today")
        case .tomorrow: return L("dates.section.tomorrow")
        case .nextWeek: return L("dates.quick.next_week")
        case .none: return L("dates.section.undated")
        }
    }

    /// The date (YYYY-MM-DD) or nil to clear. L("dates.quick.next_week") is the
    /// next Monday (a week from a Monday).
    public func date(today: String) -> String? {
        switch self {
        case .today: return today
        case .tomorrow: return AgendaCalendar.add(today, 1)
        case .nextWeek:
            guard let n = Ops.dayNumber(GS(today)) else { return nil }
            let wd = Ops.weekday(ofDay: n) // 0 Sunday
            let toMonday = (8 - wd) % 7
            return Ops.dayString(n + (toMonday == 0 ? 7 : toMonday)).str
        case .none: return nil
        }
    }
}

/// Calendar arithmetic on YYYY-MM-DD strings (Monday-first weeks, pt-BR).
public enum AgendaCalendar {
    public static func add(_ day: String, _ n: Int) -> String {
        guard let d = Ops.dayNumber(GS(day)) else { return day }
        return Ops.dayString(d + n).str
    }

    /// Today in the given zone.
    public static func today(_ now: Date = Date(), zone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// Monday of the week containing day.
    public static func weekStart(_ day: String) -> String {
        guard let n = Ops.dayNumber(GS(day)) else { return day }
        let wd = Ops.weekday(ofDay: n) // 0 Sunday
        return Ops.dayString(n - (wd + 6) % 7).str
    }

    /// The 7 days of the week containing day.
    public static func week(_ day: String) -> [String] {
        let s = weekStart(day)
        return (0..<7).map { add(s, $0) }
    }

    /// The first day of day's month.
    public static func monthStart(_ day: String) -> String { String(day.prefix(8)) + "01" }

    /// Shift a month (day clamps to 01).
    public static func addMonths(_ day: String, _ n: Int) -> String {
        guard let d = Ops.dayNumber(GS(monthStart(day))) else { return day }
        return Ops.dayString(Ops.addMonthsClamped(d, n)).str
    }

    /// 6 weeks × 7 days covering day's month, Monday first.
    public static func monthGrid(_ day: String) -> [String] {
        let s = weekStart(monthStart(day))
        return (0..<42).map { add(s, $0) }
    }

    /// Month names in the UI language ("dezembro" / "December"), 1-based.
    public static func monthName(_ m: Int) -> String {
        (1...12).contains(m) ? L10n.tr("dates.month.\(m)") : ""
    }

    /// Short month names ("dez" / "Dec"), 1-based.
    public static func monthShort(_ m: Int) -> String {
        (1...12).contains(m) ? L10n.tr("dates.month_short.\(m)") : ""
    }

    /// Monday-first weekday abbreviations ("seg" … "dom" / "Mon" … "Sun").
    public static var weekdayShort: [String] {
        (1...7).map { L10n.tr("dates.weekday_short.\($0)") }
    }

    /// "dezembro de 2026" / "December 2026".
    public static func monthTitle(_ day: String) -> String {
        let p = day.split(separator: "-")
        guard p.count == 3, let m = Int(p[1]), (1...12).contains(m) else { return day }
        return L("dates.month_title", monthName(m), String(p[0]))
    }

    /// "2 dez" / "Dec 2".
    public static func dayMonth(_ day: String) -> String {
        let p = day.split(separator: "-")
        guard p.count == 3, let m = Int(p[1]), (1...12).contains(m) else { return day }
        return L("dates.day_month", Int(p[2]) ?? 0, monthShort(m))
    }

    /// The abbreviated weekday of `day` ("qua" / "Wed").
    public static func weekdayLabel(_ day: String) -> String {
        guard let n = Ops.dayNumber(GS(day)) else { return "" }
        return weekdayShort[(Ops.weekday(ofDay: n) + 6) % 7]
    }

    /// "qua, 2 dez" / "Wed, Dec 2".
    public static func shortLabel(_ day: String) -> String {
        guard Ops.dayNumber(GS(day)) != nil else { return day }
        return L("dates.short_label", weekdayLabel(day), dayMonth(day))
    }

    /// Whether an entry shows on `day`: its filed date, or a span
    /// (start/date … due/end) that covers it.
    public static func covers(_ e: AgendaEntry, _ day: String) -> Bool {
        let it = e.item
        var s = it.start.str, end = it.due.str
        if s.isEmpty { s = it.date.str }
        if !it.end.isEmpty { end = it.end.str }
        if !s.isEmpty, !end.isEmpty, s < end { return s <= day && day <= String(end.prefix(10)) }
        return e.day == day
    }
}

/// The agenda of a local book through the planners (SPEC-DATES §7.3):
/// whole files, so frontmatter is inline.
public enum LocalAgenda {
    public static func read(texts: [String: String], paths: [String], query: Ops.AgendaQuery, today: String,
                            daily: DailyConfig?) throws -> [Ops.AgendaItem] {
        var notes: [GS: NoteIn] = [:]
        for (p, t) in texts { notes[GS(p)] = NoteIn(text: GS(t)) }
        let ctx = OpCtx(frontmatter: "inline", today: GS(today))
        ctx.daily = daily
        let out = try Ops.runMulti("agenda.read", MultiIn(notes: notes, paths: paths.map { GS($0) }), query.jv, ctx)
        return (out.result?["items"]?.arr ?? []).map(Ops.AgendaItem.from)
    }

    /// `daily.open` on a local book: the path, and the text to create
    /// (nil when the note exists).
    public static func dailyOpen(date: String, texts: [String: String], paths: [String],
                                 daily: DailyConfig?) throws -> (path: String, create: String?) {
        var notes: [GS: NoteIn] = [:]
        for (p, t) in texts { notes[GS(p)] = NoteIn(text: GS(t)) }
        let ctx = OpCtx(frontmatter: "inline", today: GS(date))
        ctx.daily = daily
        let out = try Ops.runMulti("daily.open", MultiIn(notes: notes, paths: paths.map { GS($0) }),
                                   .obj(["date": .str(date)]), ctx)
        let path = out.result?["path"]?.s.str ?? ""
        guard let st = out.steps.first, st.create else { return (path, nil) }
        return (path, try OpsEdits.applyWire("", st.edits))
    }
}

/// A book's date settings (SPEC-DATES §5): the server's
/// `GET/PATCH /api/vaults/:vault/settings`, or `<book>/.lumi/book.yaml`.
public struct BookDateSettings: Equatable, Sendable {
    public var timezone: String
    public var daily: DailyConfig
    /// `templates.folder` ("" = the default, Modelos; SPEC-TEMPLATES §3).
    public var templatesFolder: String = ""
    /// The folder rules (SPEC-TEMPLATES §3).
    public var rules: [FolderRule] = []
    /// The status registry (SPEC-PROJECTS §2.1); empty = the defaults.
    public var taskStatuses: [TaskStatus] = []
    /// Whether the book chose its own registry (server
    /// `task_statuses_custom`; a local `task_statuses` section).
    public var taskStatusesCustom = false
    /// Projects v2 (`projects`, `issues`, `issue_statuses`, `issue_types`;
    /// SPEC-PROJECTS-V2 §9). Read-only here: those sections are also kept
    /// verbatim in `otherYAML`, so a rewrite never drops them.
    public var projects2 = P2Config()
    /// Folder styles (`explorer.folders`, SPEC-CORES-TIPOS §7). Read-only
    /// here: a local book's `explorer` section is kept verbatim in
    /// `otherYAML`; writes go through `FolderStyles`.
    public var folderStyles: [KindStyle.FolderEntry] = []
    /// Top-level `.lumi/book.yaml` sections this type does not model,
    /// kept verbatim when the file is rewritten.
    public var otherYAML: [String] = []
    /// The book's typed-property schema, `properties:` (SPEC-PROPRIEDADES
    /// §2.3; read only here). From the server JSON, or nil to read the
    /// local `properties:` block kept in `otherYAML`.
    public var propertiesJSON: String?

    /// `properties:` as an object (nil when absent or malformed).
    public var propertiesSchema: JV? {
        if let t = propertiesJSON, let j = try? JV.parse(t), j.isObj { return j }
        for block in otherYAML where block.hasPrefix("properties:") {
            let fm = Ops.readFrontmatter(GS("---\n" + block + (block.hasSuffix("\n") ? "" : "\n") + "---\n"))
            if let p = fm?["properties"], p.isObj { return p }
        }
        return nil
    }

    public static let defaultTimezone = "America/Sao_Paulo"

    public init(timezone: String = BookDateSettings.defaultTimezone, daily: DailyConfig = .default) {
        self.timezone = timezone
        self.daily = daily
    }

    /// The templates folder in effect.
    public var effectiveTemplatesFolder: String {
        let f = templatesFolder.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return f.isEmpty ? TemplatesConfig.defaultFolder.str : f
    }

    /// The registry in effect (a local registry that fails validation
    /// reads as the defaults, SPEC-PROJECTS §2.1).
    public var statusSet: StatusSet {
        if taskStatuses.isEmpty || !Ops.validateTaskStatuses(taskStatuses).isEmpty { return .default }
        return StatusSet(taskStatuses)
    }

    /// Fill a planning context with the book's settings (daily, templates,
    /// rules, statuses; SPEC-TEMPLATES §4.1, SPEC-PROJECTS §2.1).
    public func fill(_ ctx: OpCtx) {
        ctx.daily = daily
        if !templatesFolder.isEmpty { ctx.templates = TemplatesConfig(folder: GS(templatesFolder)) }
        ctx.rules = rules
        if !taskStatuses.isEmpty && Ops.validateTaskStatuses(taskStatuses).isEmpty { ctx.taskStatuses = taskStatuses }
        ctx.p2 = projects2.isModel2 ? projects2 : nil
    }

    public static func from(json v: JV?) -> BookDateSettings {
        var s = BookDateSettings()
        if let tz = v?["timezone"], tz.isStr, !tz.s.isEmpty { s.timezone = tz.s.str }
        if let d = v?["daily"], d.isObj { s.daily = DailyConfig.from(d) }
        if let t = v?["templates"], t.isObj { s.templatesFolder = t["folder"]?.strOr("").str ?? "" }
        if s.templatesFolder == TemplatesConfig.defaultFolder.str { s.templatesFolder = "" }
        s.rules = FolderRule.list(v?["rules"])
        s.taskStatusesCustom = v?["task_statuses_custom"]?.b == true
        let st = TaskStatus.list(v?["task_statuses"])
        s.taskStatuses = s.taskStatusesCustom ? st : []
        s.projects2 = P2Config.from(json: v)
        if let p = v?["properties"], p.isObj { s.propertiesJSON = p.description }
        s.folderStyles = FolderStyles.from(json: v)
        return s
    }

    public var jv: JV { .obj(["timezone": .str(GS(timezone)), "daily": daily.jv]) }

    /// The PATCH body of the templates section (`templates` + `rules`;
    /// `rules` replaces the whole list).
    public var templatesPatch: JV {
        .obj(["templates": .obj(["folder": .str(GS(effectiveTemplatesFolder))]), "rules": .arr(rules.map(\.jv))])
    }

    /// The PATCH body of the statuses section (`[]` restores the defaults).
    public var statusesPatch: JV {
        .obj(["task_statuses": .arr(taskStatusesCustom ? taskStatuses.map(\.jv) : [])])
    }

    /// `.lumi/book.yaml`: `timezone`, `daily`, `templates`, `rules` and
    /// `task_statuses` (a YAML subset; other top-level sections are kept).
    public static func parseYAML(_ text: String) -> BookDateSettings {
        var s = BookDateSettings()
        let doc = BookYAML.parse(text)
        if let tz = doc.scalar("timezone"), !tz.isEmpty { s.timezone = tz }
        let d = doc.map("daily")
        if let f = d["folder"] { s.daily.folder = GS(f) }
        if let f = d["format"] { s.daily.format = GS(f.isEmpty ? "YYYY-MM-DD" : f) }
        if let t = d["template"] { s.daily.template = GS(t) }
        s.templatesFolder = doc.map("templates")["folder"] ?? ""
        s.rules = doc.list("rules").map {
            FolderRule(folder: GS($0["folder"] ?? ""), template: GS($0["template"] ?? ""), name: GS($0["name"] ?? ""),
                       kind: GS($0["kind"] ?? ""), promoteTarget: $0["promote_target"] == "true")
        }
        s.taskStatuses = doc.list("task_statuses").map {
            TaskStatus(symbol: GS($0["symbol"] ?? ""), name: GS($0["name"] ?? ""), type: GS($0["type"] ?? ""),
                       next: GS($0["next"] ?? ""), icon: GS($0["icon"] ?? ""), tone: GS($0["tone"] ?? ""))
        }
        s.taskStatusesCustom = !s.taskStatuses.isEmpty
        s.otherYAML = doc.unknown(known: ["timezone", "daily", "templates", "rules", "task_statuses"])
        s.projects2 = P2Config.parseYAML(text)
        s.folderStyles = FolderStyles.parseYAML(text)
        return s
    }

    public var yaml: String {
        let q = BookYAML.quote
        var out = "timezone: \(q(timezone))\ndaily:\n  folder: \(q(daily.folder.str))\n  format: \(q(daily.format.str))\n"
        if !daily.template.isEmpty { out += "  template: \(q(daily.template.str))\n" }
        if !templatesFolder.isEmpty { out += "templates:\n  folder: \(q(templatesFolder))\n" }
        if !rules.isEmpty {
            out += "rules:\n"
            for r in rules {
                out += "  - folder: \(q(r.folder.str))\n"
                if !r.template.isEmpty { out += "    template: \(q(r.template.str))\n" }
                if !r.name.isEmpty { out += "    name: \(q(r.name.str))\n" }
                if !r.kind.isEmpty { out += "    kind: \(q(r.kind.str))\n" }
                if r.promoteTarget { out += "    promote_target: true\n" }
            }
        }
        if taskStatusesCustom && !taskStatuses.isEmpty {
            out += "task_statuses:\n"
            for t in taskStatuses {
                out += "  - symbol: \(q(t.symbol.str))\n    name: \(q(t.name.str))\n    type: \(q(t.type.str))\n    next: \(q(t.next.str))\n"
                if !t.icon.isEmpty { out += "    icon: \(q(t.icon.str))\n" }
                if !t.tone.isEmpty { out += "    tone: \(q(t.tone.str))\n" }
            }
        }
        for block in otherYAML { out += block.hasSuffix("\n") ? block : block + "\n" }
        return out
    }

    /// Load a local book's settings (defaults when the file is absent).
    public static func load(root: URL) -> BookDateSettings {
        let url = root.appendingPathComponent(".lumi/book.yaml")
        guard let t = try? String(contentsOf: url, encoding: .utf8) else { return BookDateSettings() }
        return parseYAML(t)
    }

    public func save(root: URL) throws {
        let dir = root.appendingPathComponent(".lumi", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(yaml.utf8).write(to: dir.appendingPathComponent("book.yaml"), options: .atomic)
    }

    /// A format must round-trip a date (YYYY + M/MM + D/DD).
    public static func validFormat(_ f: String) -> Bool {
        let d = "2026-12-02"
        let cfg = DailyConfig(folder: "", format: GS(f))
        return Ops.dailyDate(Ops.dailyPath(GS(d), cfg), cfg) == GS(d)
    }
}

/// One local notification the app schedules for a reminder.
public struct PlannedReminder: Equatable, Sendable {
    /// Stable per item and fire time (re-planning keeps it).
    public var id: String
    public var fireDate: Date
    public var title: String
    public var body: String
    /// What the notification actions need to address the item.
    public var userInfo: [String: String]
}

/// The reminder plan (SPEC-DATES §4 of the contract): undone items with a
/// reminder in the next 14 days, nearest first, at most 64; a reminder
/// without a time fires at 09:00 local.
public enum ReminderPlanner {
    public static let horizonDays = 14
    public static let maxPending = 64

    public static func fireDate(_ remind: String, zone: TimeZone = .current) -> Date? {
        let parts = remind.split(separator: " ")
        guard let day = parts.first, let (y, m, d) = Ops.parseISODate(GS(String(day))) else { return nil }
        var hh = 9, mm = 0
        if parts.count > 1 {
            let t = parts[1].split(separator: ":")
            guard t.count == 2, let h = Int(t[0]), let mi = Int(t[1]) else { return nil }
            hh = h
            mm = mi
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm))
    }

    public static func plan(_ entries: [AgendaEntry], now: Date = Date(), zone: TimeZone = .current) -> [PlannedReminder] {
        let end = now.addingTimeInterval(Double(horizonDays) * 86_400)
        var out: [PlannedReminder] = []
        var seen = Set<String>()
        for e in entries where !e.item.done && !e.item.remind.isEmpty {
            guard let at = fireDate(e.item.remind.str, zone: zone), at > now, at <= end else { continue }
            let id = "lumi.remind.\(e.bookID).\(Ops.hash(GS(e.noteRef + "|" + e.item.kind.str + "|" + e.item.title.str + "|" + e.item.remind.str)).str)"
            guard seen.insert(id).inserted else { continue }
            var info = ["book": e.bookID, "note": e.noteRef, "path": e.item.note.str, "kind": e.item.kind.str,
                        "addr": e.item.addr?.description ?? "{}", "remind": e.item.remind.str]
            if let v = e.vaultID { info["vault"] = v.uuidString.lowercased() }
            let where_ = e.item.board.isEmpty ? e.noteStem : "\(e.item.board.str) › \(e.item.lane.str)"
            out.append(PlannedReminder(id: id, fireDate: at, title: e.title, body: e.bookName.isEmpty ? where_ : "\(e.bookName) · \(where_)",
                                       userInfo: info))
        }
        out.sort { $0.fireDate != $1.fireDate ? $0.fireDate < $1.fireDate : $0.id < $1.id }
        return Array(out.prefix(maxPending))
    }

    /// The `remind` value after a snooze of `minutes` from `now`.
    public static func snoozed(minutes: Int, now: Date = Date(), zone: TimeZone = .current) -> String {
        stamp(now.addingTimeInterval(Double(minutes) * 60), zone: zone)
    }

    /// "Amanhã": tomorrow at the reminder's time (09:00 without one).
    public static func tomorrow(_ remind: String, now: Date = Date(), zone: TimeZone = .current) -> String {
        let t = remind.split(separator: " ").dropFirst().first.map(String.init) ?? "09:00"
        return AgendaCalendar.add(AgendaCalendar.today(now, zone: zone), 1) + " " + t
    }

    static func stamp(_ d: Date, zone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return String(format: "%04d-%02d-%02d %02d:%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
    }
}

/// The op that changes an agenda item's date (SPEC-DATES §3.1): its
/// target and args, ready for the live path or the executor.
public enum AgendaOps {
    /// `date.set` target of an item (`addr` is already the right shape:
    /// task `{h, n, id?}`, card `{lane, h, i, id?}`, `{node}`, `{note}`).
    public static func target(_ it: Ops.AgendaItem) -> JV { it.addr ?? .obj(["note": .bool(true)]) }

    /// Reschedule: cards and tasks move their due (else the field they
    /// are filed under), notes their frontmatter date.
    public static func rescheduleField(_ it: Ops.AgendaItem) -> String {
        if !it.due.isEmpty { return "due" }
        if !it.scheduled.isEmpty { return "scheduled" }
        if !it.start.isEmpty && it.kind != "note" { return "start" }
        if it.kind == "note" && it.due.isEmpty && !it.date.isEmpty && it.start.isEmpty { return "date" }
        if !it.remind.isEmpty && it.due.isEmpty { return "remind" }
        return "due"
    }

    public static func reschedule(_ it: Ops.AgendaItem, to day: String?) -> OpRequest {
        let field = rescheduleField(it)
        var value: JV = .null
        if let day {
            if field == "remind" {
                let t = it.remind.str.split(separator: " ").dropFirst().first.map { " " + $0 } ?? ""
                value = .str(GS(day + t))
            } else {
                value = .str(GS(day))
            }
        }
        return OpRequest("date.set", .obj(["target": target(it), "field": .str(GS(field)), "value": value]))
    }

    public static func setField(_ it: Ops.AgendaItem, _ field: String, _ value: String?) -> OpRequest {
        OpRequest("date.set", .obj(["target": target(it), "field": .str(GS(field)), "value": value.map { .str(GS($0)) } ?? .null]))
    }

    /// Check / uncheck: task.toggle, card.toggle, or a canvas node's ✅.
    public static func toggle(_ it: Ops.AgendaItem, checked: Bool, today: String) -> OpRequest? {
        switch it.kind {
        case "task": return OpRequest("task.toggle", .obj(["task": target(it), "checked": .bool(checked)]))
        case "card": return OpRequest("card.toggle", .obj(["card": target(it), "checked": .bool(checked)]))
        default: return nil
        }
    }
}

public extension AgendaOps {
    /// The ops that move an item to a day and (optionally) a time "HH:MM":
    /// a note writes one datetime; a task / card its due day, then its
    /// time. Several ops on one line: the second needs the line's fresh
    /// address, so `retime(text:…)` plans them in sequence.
    static func retimeOps(_ it: Ops.AgendaItem, day: String, time: String?) -> [OpRequest] {
        if it.kind == "note" {
            let f = rescheduleField(it)
            return [setField(it, f, time.map { day + "T" + $0 } ?? day)]
        }
        var ops: [OpRequest] = []
        if it.date.str != day { ops.append(reschedule(it, to: day)) }
        if let time { ops.append(setField(it, "time", time)) }
        return ops
    }

    /// Plan a retime on a whole note's text (inline frontmatter): the text
    /// after, one gesture (the host applies it as one minimal edit, one
    /// undo). Throws the planner's error.
    static func retime(text: String, path: String, item: Ops.AgendaItem, day: String, time: String?, today: String) throws -> String {
        var cur = text
        var it = item
        let ops = retimeOps(item, day: day, time: time)
        for (i, op) in ops.enumerated() {
            if i > 0 {
                // The item again, from the edited text (same order in the note).
                let q = Ops.AgendaQuery(from: GS(AgendaCalendar.add(day, -180)), to: GS(AgendaCalendar.add(day, 180)),
                                        done: true, overdue: true, undated: true)
                let fresh = try LocalAgenda.read(texts: [path: cur], paths: [path], query: q, today: today, daily: nil)
                guard let f = fresh.first(where: { $0.kind == it.kind && $0.line == it.line }) ?? fresh.first(where: { $0.title == it.title })
                else { break }
                it = f
                let again = retimeOps(it, day: day, time: time).last!
                cur = try apply(again, cur, path: path, today: today)
                continue
            }
            cur = try apply(op, cur, path: path, today: today)
        }
        return cur
    }

    private static func apply(_ op: OpRequest, _ text: String, path: String, today: String) throws -> String {
        let ctx = OpCtx(kind: Ops.kindOfPath(GS(path), GS(text)), frontmatter: "inline", meta: Ops.readFrontmatter(GS(text)), today: GS(today))
        let out = try Ops.run(op.name, GS(text), op.args, ctx)
        var after = try OpsEdits.applyWire(text, out.edits)
        if let m = out.meta, !m.isEmpty {
            let c = OpCtx(kind: "markdown", frontmatter: "inline", meta: Ops.readFrontmatter(GS(after)), today: GS(today))
            let mo = try Ops.run("note.meta.set", GS(after), m.jv, c)
            after = try OpsEdits.applyWire(after, mo.edits)
        }
        return after
    }
}

/// App-wide hooks of the dates layer (the host installs them once).
@MainActor
public enum DatesHooks {
    /// A reminder was set from a view (the card detail): the app asks for
    /// notification permission the first time (never at launch).
    public static var onReminderSet: (() -> Void)?
}
