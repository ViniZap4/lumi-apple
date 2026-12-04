import Foundation

/// The display form of a card's inline metadata (SPEC-OPS §5.4), read
/// with the planners' own token parser so the board and `card.setMeta`
/// never disagree on what a token is. The raw text keeps the tokens;
/// this only decides what the card shows: a title without tokens, the
/// tokens as chips, the continuation lines as a body.
public struct KanbanCardMeta: Sendable, Equatable {
    /// The first line with every token removed (spaces collapsed).
    public var title: String
    /// The continuation lines (indent removed), "" when none.
    public var body: String
    /// `YYYY-MM-DD` or nil.
    public var due: String?
    /// `H:MM` / `HH:MM` or nil.
    public var time: String?
    /// `p1` … `p3` or nil.
    public var priority: String?
    public var tags: [String]
    public var assignees: [String]
    public var estimate: Double?
    public var created: String?
    public var done: String?
    /// The persistent `^id`, never shown.
    public var id: String?
    /// `(@date[ time])` reminder and `🔁` rule (SPEC-DATES §1).
    public var remind: String?
    public var recurrence: String?
    /// The first line without its trailing run of tokens (tokens
    /// mid-sentence stay). The detail panel edits `title` through
    /// `retitle` instead, so it never shows a raw token.
    public var editableTitle: String = ""
    /// That trailing run, raw (leading space included): appended back
    /// when the title changes, so no token moves.
    public var tokenSuffix: String = ""

    /// Subtasks in the body (`- [ ]` / `- [x]` lines): (done, total).
    public var subtasks: (done: Int, total: Int) {
        var done = 0, total = 0
        for l in body.split(separator: "\n") {
            let t = l.drop { $0 == " " || $0 == "\t" }
            guard t.count >= 5, "-*+".contains(t.first!), t.dropFirst().first == " ", t.dropFirst(2).first == "[",
                  t.dropFirst(4).first == "]" else { continue }
            total += 1
            if let c = t.dropFirst(3).first, c != " " { done += 1 }
        }
        return (done, total)
    }

    public static func == (l: KanbanCardMeta, r: KanbanCardMeta) -> Bool {
        l.title == r.title && l.body == r.body && l.due == r.due && l.time == r.time && l.priority == r.priority
            && l.tags == r.tags && l.assignees == r.assignees && l.estimate == r.estimate && l.created == r.created
            && l.done == r.done && l.id == r.id && l.remind == r.remind && l.recurrence == r.recurrence && l.editableTitle == r.editableTitle && l.tokenSuffix == r.tokenSuffix
    }

    public var hasChips: Bool {
        due != nil || time != nil || priority != nil || !tags.isEmpty || !assignees.isEmpty || estimate != nil
            || remind != nil || recurrence != nil
    }

    public init(title: String, body: String = "", due: String? = nil, time: String? = nil, priority: String? = nil,
                tags: [String] = [], assignees: [String] = [], estimate: Double? = nil, created: String? = nil,
                done: String? = nil, id: String? = nil) {
        self.title = title; self.body = body; self.due = due; self.time = time; self.priority = priority
        self.tags = tags; self.assignees = assignees; self.estimate = estimate; self.created = created
        self.done = done; self.id = id
    }

    /// The tokens a card hides from its title: the metadata tokens plus
    /// every date token (SPEC-DATES §1: reminders, 🔁 rules, ⏳/🛫, priority
    /// emoji) that does not overlap one; sorted by offset. Date-only tokens
    /// carry a `date:` field prefix (display only).
    static func displayTokens(_ first: GS) -> [Ops.Token] {
        var toks = Ops.parseTokens(first)
        for d in Ops.parseDateTokens(first) where !toks.contains(where: { $0.start < d.end && d.start < $0.end }) {
            toks.append(Ops.Token(field: "date:" + d.field, value: d.value, start: d.start, end: d.end, vStart: d.vStart, vEnd: d.vEnd))
        }
        return toks.sorted { $0.start < $1.start }
    }

    /// Parse a card's text (`KanbanCard.text`: first line + continuation).
    public static func parse(_ text: String) -> KanbanCardMeta {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let first = GS(lines.first ?? "")
        let toks = displayTokens(first)
        var m = KanbanCardMeta(title: "")
        var bytes: [UInt8] = []
        var at = 0
        for t in toks {
            if t.start > at { bytes += first.b[at..<t.start] }
            at = max(at, t.end)
            let v = t.value.str
            switch t.field.str {
            case "due": if m.due == nil { m.due = v }
            case "time": m.time = v
            case "priority": m.priority = v
            case "date:priority": if m.priority == nil { m.priority = v }
            case "date:remind": m.remind = v
            case "date:recurrence": m.recurrence = v
            case "tag": m.tags.append(v)
            case "assignee": m.assignees.append(v)
            case "est": m.estimate = Double(v)
            case "created": m.created = v
            case "done": m.done = v
            case "id": m.id = v
            default: break
            }
        }
        if at < first.count { bytes += first.b[at...] }
        // The trailing token run (whitespace between tokens included).
        func isWS(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 }
        var cut = first.count
        while cut > 0 && isWS(first[cut - 1]) { cut -= 1 }
        for t in toks.reversed() where t.end == cut {
            cut = t.start
            while cut > 0 && isWS(first[cut - 1]) { cut -= 1 }
        }
        m.editableTitle = String(decoding: first.b[..<cut], as: UTF8.self)
        m.tokenSuffix = String(decoding: first.b[cut...], as: UTF8.self)
        m.title = String(decoding: bytes, as: UTF8.self)
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        let rest = lines.dropFirst()
        if !rest.isEmpty {
            // Continuation lines carry the list indent; drop the common one.
            let indents = rest.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { $0.prefix { $0 == " " || $0 == "\t" }.count }
            let cut = indents.min() ?? 0
            m.body = rest.map { String($0.dropFirst(min(cut, $0.prefix { $0 == " " || $0 == "\t" }.count))) }
                .joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
        return m
    }

    // MARK: - Title edits

    /// The card's first line with its displayed title (`title`: every
    /// token removed) replaced by `newTitle`, every token kept in place
    /// (#6: the detail panel shows "Revisar tokens" for
    /// "Revisar #design tokens @{…}", like the card).
    ///
    /// The displayed title and the new one are compared (common prefix and
    /// suffix); only the changed span of the raw line is rewritten. Tokens
    /// that sat inside that span stay, after the new words. nil when
    /// nothing changes.
    public static func retitle(_ firstLine: String, to newTitle: String) -> String? {
        let first = GS(firstLine)
        let b = first.b
        let toks = displayTokens(first)
        var inToken = [Bool](repeating: false, count: b.count)
        for t in toks { for i in t.start..<min(t.end, b.count) { inToken[i] = true } }
        func isWS(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 }
        // The displayed title, byte by byte, with each byte's raw offset
        // (a collapsed whitespace run maps to its first byte).
        var disp: [UInt8] = []
        var pos: [Int] = []
        var space: Int?
        for i in 0..<b.count where !inToken[i] {
            if isWS(b[i]) {
                if !disp.isEmpty, space == nil { space = i }
                continue
            }
            if let s = space { disp.append(0x20); pos.append(s); space = nil }
            disp.append(b[i])
            pos.append(i)
        }
        let new = Array(newTitle.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ").utf8)
        guard new != disp else { return nil }
        if disp.isEmpty {
            // Only tokens: the words go first.
            let rest = firstLine.trimmingCharacters(in: .whitespaces)
            return String(decoding: new, as: UTF8.self) + (rest.isEmpty ? "" : " " + rest)
        }
        func isCont(_ c: UInt8) -> Bool { c & 0xC0 == 0x80 }
        var p = 0
        while p < disp.count, p < new.count, disp[p] == new[p] { p += 1 }
        while p > 0, (p < disp.count && isCont(disp[p])) || (p < new.count && isCont(new[p])) { p -= 1 }
        var s = 0
        while s < disp.count - p, s < new.count - p, disp[disp.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        while s > 0, isCont(disp[disp.count - s]) { s -= 1 }
        let rawStart = p < pos.count ? pos[p] : pos[pos.count - 1] + 1
        let rawEnd = disp.count - s > p ? pos[disp.count - s - 1] + 1 : rawStart
        let mid = String(decoding: new[p..<(new.count - s)], as: UTF8.self)
        let kept = toks.filter { $0.start >= rawStart && $0.end <= rawEnd }
            .map { String(decoding: b[$0.start..<$0.end], as: UTF8.self) }
        var piece = ([mid] + kept).filter { !$0.isEmpty }.joined(separator: mid.hasSuffix(" ") ? "" : " ")
        let before = b[..<rawStart], after = b[rawEnd...]
        if !kept.isEmpty {
            // Keep a word gap around the tokens that stayed.
            if mid.isEmpty, let l = before.last, !isWS(l) { piece = " " + piece }
            if let f = after.first, !isWS(f) { piece += " " }
        }
        return String(decoding: before, as: UTF8.self) + piece + String(decoding: after, as: UTF8.self)
    }

    // MARK: - Chip formatting (pt-BR)

    /// How close a due date is, for the chip colour.
    public enum DueLevel: Sendable, Equatable {
        case overdue
        /// Today up to two days ahead.
        case soon
        case later
    }

    static var months: [String] { PMDate.monthsShort }

    static func day(_ iso: String) -> Date? {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// Days from `today` to `iso` (both `YYYY-MM-DD`), nil when malformed.
    public static func daysUntil(_ iso: String, today: String) -> Int? {
        guard let a = day(today), let b = day(iso) else { return nil }
        return Int(((b.timeIntervalSince(a)) / 86_400).rounded())
    }

    /// "hoje", "amanhã", "ontem", else "12 dez" (with the year when it
    /// is not `today`'s).
    public static func dueLabel(_ iso: String, today: String) -> String {
        guard let d = daysUntil(iso, today: today) else { return iso }
        switch d {
        case 0: return L("board.due.today")
        case 1: return L("board.due.tomorrow")
        case -1: return L("board.due.yesterday")
        default:
            let p = iso.split(separator: "-").compactMap { Int($0) }
            let label = PMDate.dayMonth(p[2], max(1, min(12, p[1])))
            return iso.prefix(4) == today.prefix(4) ? label : "\(label) \(p[0])"
        }
    }

    public static func dueLevel(_ iso: String, today: String) -> DueLevel {
        guard let d = daysUntil(iso, today: today) else { return .later }
        return d < 0 ? .overdue : d <= 2 ? .soon : .later
    }

    /// "3 pts" / "1 pt" / "2,5 pts".
    public static func estimateLabel(_ e: Double) -> String {
        let n = e == e.rounded() ? String(Int(e)) : (L10n.current == .en ? String(e) : String(e).replacingOccurrences(of: ".", with: ","))
        return n + (e == 1 ? " pt" : " pts")
    }

    /// Up to two initials of an `@user` handle ("ana.souza" → "AS").
    public static func initials(_ user: String) -> String {
        let parts = user.split(whereSeparator: { $0 == "." || $0 == "_" || $0 == "-" })
        let letters = parts.prefix(2).compactMap(\.first)
        let s = letters.count >= 2 ? String(letters) : String(user.prefix(2))
        return s.uppercased()
    }

    /// Today in the local calendar, `YYYY-MM-DD`.
    public static func today(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// WIP limits (`lumi-wip: {lane: n}`) from a text that carries its
    /// own frontmatter (local files). Server bodies have none: empty.
    public static func wipLimits(_ text: String) -> [String: Int] {
        wipLimits(meta: Ops.readFrontmatter(GS(text)))
    }

    /// WIP limits from a parsed frontmatter (a server note's meta).
    public static func wipLimits(meta: JV?) -> [String: Int] {
        var out: [String: Int] = [:]
        for (k, v) in Ops.wipMap(meta) { out[k.str] = v }
        return out
    }
}

/// The change a card detail field makes (`card.setMeta` args, SPEC-OPS
/// §5.4): nil fields are untouched, `.some(nil)` clears.
public struct KanbanMetaChange: Sendable, Equatable {
    public var due: String??
    public var time: String??
    public var priority: String??
    public var estimate: String??
    public var addTags: [String] = []
    public var removeTags: [String] = []
    public var addAssignees: [String] = []
    public var removeAssignees: [String] = []

    public init(due: String?? = nil, time: String?? = nil, priority: String?? = nil, estimate: String?? = nil,
                addTags: [String] = [], removeTags: [String] = [], addAssignees: [String] = [], removeAssignees: [String] = []) {
        self.due = due; self.time = time; self.priority = priority; self.estimate = estimate
        self.addTags = addTags; self.removeTags = removeTags; self.addAssignees = addAssignees; self.removeAssignees = removeAssignees
    }

    var args: [(GS, JV)] {
        var out: [(GS, JV)] = []
        let set = JV.emptyObj()
        var hasSet = false
        func put(_ k: GS, _ v: String??) {
            guard let v else { return }
            hasSet = true
            set.set(k, v.map { JV.str(GS($0)) } ?? .null)
        }
        put("due", due)
        put("time", time)
        put("priority", priority)
        put("est", estimate)
        if hasSet { out.append(("set", set)) }
        func ar(_ k: GS, _ add: [String], _ remove: [String]) {
            guard !add.isEmpty || !remove.isEmpty else { return }
            out.append((k, .obj(["add": .strs(add.map { GS($0) }), "remove": .strs(remove.map { GS($0) })])))
        }
        ar("tags", addTags, removeTags)
        ar("assignees", addAssignees, removeAssignees)
        return out
    }

    public var isEmpty: Bool { args.isEmpty }
}
