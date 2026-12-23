import Foundation

// The two quiet lines of a note (SPEC-QUADRO-VIVO §10.5, §11.1;
// SPEC-PROPRIEDADES §7), ported from lumi-spec `go/notaline` and held to
// `vectors/notaline`. Pure and locale-free: which values show, in what
// order, what leaves a too-narrow line, and what the conversation line
// summarises. The views format and measure the text.

public enum NoteLine {
    // MARK: the properties line (`Compose`, `Fit`)

    /// One visible property of the note, in file order (hidden keys removed).
    public struct Prop: Sendable {
        public var key: String
        public var value: JV?
        public init(_ key: String, _ value: JV?) {
            self.key = key
            self.value = value
        }
    }

    public struct Tasks: Equatable, Sendable {
        public var total = 0, done = 0, late = 0
        public init(total: Int = 0, done: Int = 0, late: Int = 0) {
            self.total = total
            self.done = done
            self.late = late
        }
    }

    public struct Input: Sendable {
        /// YYYY-MM-DD in the book's timezone.
        public var today: String
        /// The issue's status is in a done stage.
        public var closed = false
        public var props: [Prop]
        public var tasks = Tasks()
        public init(today: String, closed: Bool = false, props: [Prop], tasks: Tasks = Tasks()) {
            self.today = today
            self.closed = closed
            self.props = props
            self.tasks = tasks
        }
    }

    public enum Kind: String, Sendable { case status, priority, assignee, tags, date, progress, late }

    /// One item of the line. `drop` is the rank at which it leaves a
    /// too-wide line (1 first; nil = never); a `prop` item joins "+N".
    public struct Item: Equatable, Sendable {
        public var kind: Kind
        /// The property key ("" for progress and late).
        public var key = ""
        /// status / priority / the date's day.
        public var value = ""
        /// assignee / tags.
        public var values: [String] = []
        /// priority: `danger` / `warning`.
        public var tone = ""
        public var overdue = false
        public var done = 0, total = 0, late = 0
        public var drop: Int?
        public var prop: Bool
    }

    public struct Line: Equatable, Sendable {
        public var items: [Item]
        public var more: Int
    }

    /// Drop ranks (§11.1): progress first, then assignee / tags, then a
    /// date that is not overdue, then an urgent priority.
    static let dropProgress = 1, dropPerson = 2, dropDate = 3, dropPriority = 4

    /// Empty: null, "" (trimmed) and []. false and 0 are values.
    public static func isEmpty(_ v: JV?) -> Bool {
        guard let v else { return true }
        switch v.kind {
        case .null: return true
        case .str: return v.s.str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .arr: return v.arr.isEmpty
        default: return false
        }
    }

    static func list(_ v: JV?) -> [String] {
        guard let v else { return [] }
        let raw = v.isStr ? [v.s.str] : v.isArr ? v.arr.filter(\.isStr).map(\.s.str) : []
        return raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
            .filter { !$0.isEmpty }
    }

    /// The date part of a date / datetime value ("" when it is not one).
    static func day(_ v: JV?) -> String {
        guard let v, v.isStr else { return "" }
        let s = Array(v.s.str.utf8.prefix(10))
        guard s.count == 10, s[4] == UInt8(ascii: "-"), s[7] == UInt8(ascii: "-") else { return "" }
        return String(decoding: s, as: UTF8.self)
    }

    public static func compose(_ input: Input) -> Line {
        var get: [String: JV] = [:]
        for p in input.props where !isEmpty(p.value) { get[p.key] = p.value }
        let issue = get["status"] != nil
        var shown: Set<String> = []
        var items: [Item] = []
        if let v = get["status"] {
            items.append(Item(kind: .status, key: "status", value: v.isStr ? v.s.str : v.description, prop: true))
            shown.insert("status")
        }
        if issue {
            shown.insert("type")   // the kind icon before the key, never an item
            if let v = get["priority"], v.isStr, v.s.str == "p0" || v.s.str == "p1" {
                items.append(Item(kind: .priority, key: "priority", value: v.s.str, tone: v.s.str == "p0" ? "danger" : "warning",
                                  drop: dropPriority, prop: true))
                shown.insert("priority")
            }
            if let us = get["assignee"].map(list), !us.isEmpty {
                items.append(Item(kind: .assignee, key: "assignee", values: us, drop: dropPerson, prop: true))
                shown.insert("assignee")
            }
        } else if let ts = get["tags"].map({ list($0).map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 } }), !ts.isEmpty {
            items.append(Item(kind: .tags, key: "tags", values: ts, drop: dropPerson, prop: true))
            shown.insert("tags")
        }
        if issue {
            for k in ["due", "target", "start"] {
                let d = day(get[k])
                guard !d.isEmpty else { continue }
                let overdue = k == "due" && !input.closed && d < input.today
                items.append(Item(kind: .date, key: k, value: d, overdue: overdue, drop: overdue ? nil : dropDate, prop: true))
                shown.insert(k)
                break
            }
        }
        if input.tasks.total > 0 {
            items.append(Item(kind: .progress, done: input.tasks.done, total: input.tasks.total, drop: dropProgress, prop: false))
        }
        if input.tasks.late > 0, !input.closed {
            items.append(Item(kind: .late, late: input.tasks.late, prop: false))
        }
        var seen: Set<String> = []
        var more = 0
        for p in input.props where !seen.contains(p.key) && !shown.contains(p.key) && p.key != "title" && !isEmpty(p.value) {
            seen.insert(p.key)
            more += 1
        }
        return Line(items: items, more: more)
    }

    /// An item's measured width and how it leaves the line.
    public struct FitItem: Equatable, Sendable {
        public var w: Double
        public var drop: Int?
        public var prop: Bool
        public init(w: Double, drop: Int?, prop: Bool) {
            self.w = w
            self.drop = drop
            self.prop = prop
        }
    }

    public struct Fitted: Equatable, Sendable {
        public var kept: [Int]
        public var more: Int
        /// Nothing more can leave and the line is still too wide (end it in `…`).
        public var clipped: Bool
    }

    /// Drops items until the line fits `budget`: the lowest rank first,
    /// the rightmost of a rank first; a dropped property joins "+N", which
    /// is separated like any item and measured by `moreWidth`.
    public static func fit(_ items: [FitItem], sep: Double, budget: Double, more: Int,
                           moreWidth: (Int) -> Double = { Double(1 + String($0).count) }) -> Fitted {
        var alive = [Bool](repeating: true, count: items.count)
        var more = more
        func width() -> Double {
            var w = 0.0, n = 0
            for (i, it) in items.enumerated() where alive[i] { w += it.w; n += 1 }
            if more > 0 { w += moreWidth(more); n += 1 }
            return w + (n > 1 ? sep * Double(n - 1) : 0)
        }
        var clipped = false
        while width() > budget {
            var best: Int?
            for (i, it) in items.enumerated() where alive[i] {
                guard let d = it.drop else { continue }
                if let b = best, let bd = items[b].drop, d > bd { continue }
                best = i   // a lower rank, or the same rank further right
            }
            guard let b = best else { clipped = true; break }
            alive[b] = false
            if items[b].prop { more += 1 }
        }
        return Fitted(kept: items.indices.filter { alive[$0] }, more: more, clipped: clipped)
    }

    // MARK: the conversation line (`Summarise`)

    public struct Comment: Equatable, Sendable {
        public var id: String
        public var author: String
        public var agent = false
        /// "YYYY-MM-DD HH:MM", floating in the book timezone.
        public var at: String
        public init(id: String, author: String, agent: Bool = false, at: String) {
            self.id = id
            self.author = author
            self.agent = agent
            self.at = at
        }
    }

    public struct Thread: Equatable, Sendable {
        public var root: String
        public var resolved: Bool
        public var comments: [Comment]
        public init(root: String, resolved: Bool, comments: [Comment]) {
            self.root = root
            self.resolved = resolved
            self.comments = comments
        }
    }

    public struct ConvInput: Sendable {
        public var me: String
        /// This device's read marker for the note; nil = never opened here.
        public var lastSeen: String?
        public var draft = false
        public var pending = 0
        /// Comments the server refused (they stay here, with the reason).
        public var refused = 0
        public var canComment = false
        public var threads: [Thread]
        public init(me: String, lastSeen: String?, draft: Bool = false, pending: Int = 0, canComment: Bool = false, threads: [Thread]) {
            self.me = me
            self.lastSeen = lastSeen
            self.draft = draft
            self.pending = pending
            self.canComment = canComment
            self.threads = threads
        }
    }

    public struct Conv: Equatable, Sendable {
        public var show = false
        public var open = 0
        public var resolved = 0
        /// The latest comment of the open threads.
        public var last: Comment?
        /// The new-activity dot.
        public var unread = false
        public var draft = false
        public var pending = 0
        public var refused = 0
        /// No line: the `comentar · C` hint may appear.
        public var hint = false
    }

    /// Only open threads make news; your own comments never do (an
    /// agent's do, even under your name); a note never opened here has
    /// no dot. Times compare as strings, at minute resolution.
    public static func summarise(_ input: ConvInput) -> Conv {
        var out = Conv(draft: input.draft, pending: input.pending, refused: input.refused)
        var news: [Comment] = []
        for t in input.threads {
            if t.resolved { out.resolved += 1 } else { out.open += 1; news += t.comments }
        }
        // stable: file order breaks ties
        let latest = news.enumerated().max { a, b in a.element.at != b.element.at ? a.element.at < b.element.at : a.offset < b.offset }
        out.last = latest?.element
        if let seen = input.lastSeen {
            out.unread = news.contains { !($0.author == input.me && !$0.agent) && $0.at > seen }
        }
        out.show = !input.threads.isEmpty || input.draft || input.pending > 0 || input.refused > 0
        out.hint = !out.show && input.canComment
        return out
    }

    /// The parsed comments of a note as `Summarise` threads.
    public static func threads(_ comments: [QVComment], _ threads: [QVCommentThread]) -> [Thread] {
        let byID = Dictionary(comments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return threads.map { t in
            let ids = (t.rootMissing ? [] : [t.root]) + t.replies
            return Thread(root: t.root, resolved: t.resolved,
                          comments: ids.compactMap { byID[$0] }.map { Comment(id: $0.id, author: $0.author, agent: $0.agent, at: $0.at) })
        }
    }
}

// MARK: the comments section in the body (§10.5)

extension NoteLine {
    /// A heading that opens the comments section (SPEC-QUADRO-VIVO §10.1):
    /// its folded text is `comentarios`, `comments` or the book's own
    /// `comments.heading`. The one rule for the panel, Reading and Live
    /// (lumi-spec `ops.CommentSectionLines`).
    public static func isCommentsHeading(_ line: String, heading: String = "") -> Bool {
        guard let h = headingOf(line) else { return false }
        let name = fold(h.text)
        return name == "comentarios" || name == "comments" || (!fold(heading).isEmpty && name == fold(heading))
    }

    /// An ATX heading as lumi-spec scans it: no indent, 1 to 6 marks, a
    /// space or tab, the text without a closing `#` run (only when a space
    /// or tab precedes it, or it is the whole text: CommonMark, so
    /// "Aprender C#" keeps its `#`).
    static func headingOf(_ line0: String) -> (level: Int, text: String)? {
        var line = Substring(line0)
        if line.hasSuffix("\r") { line = line.dropLast() }
        let n = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(n), let sp = line.dropFirst(n).first, sp == " " || sp == "\t" else { return nil }
        var t = line.dropFirst(n).drop(while: { $0 == " " || $0 == "\t" })
        while let c = t.last, c == " " || c == "\t" { t = t.dropLast() }
        var run = t
        while run.last == "#" { run = run.dropLast() }
        if run.count < t.count, run.isEmpty || run.last == " " || run.last == "\t" {
            t = run
            while let c = t.last, c == " " || c == "\t" { t = t.dropLast() }
        }
        return (n, String(t))
    }

    static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// The comments section's lines (0-based, end exclusive): the first
    /// matching heading up to the next heading of the same or a higher
    /// level. Headings in fences and in the frontmatter never count. Reading
    /// and Live do not show it; Source does.
    public static func commentSection(_ lines0: [String], heading: String = "") -> Range<Int>? {
        let lines = lines0.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        func trimmed(_ l: String) -> String {
            var t = Substring(l)
            while let c = t.last, c == " " || c == "\t" { t = t.dropLast() }
            return String(t)
        }
        // the frontmatter: `---` on line 0 up to `---` / `...`
        var body = 0
        if let first = lines.first, trimmed(first) == "---",
           let close = lines.indices.dropFirst().first(where: { ["---", "..."].contains(trimmed(lines[$0])) }) {
            body = close + 1
        }
        var fence = ""
        var start: (line: Int, level: Int)?
        for i in body..<max(body, lines.count) {
            let l = lines[i]
            let t = l.drop(while: { $0 == " " || $0 == "\t" })
            if !fence.isEmpty {
                if t.hasPrefix(fence) { fence = "" }
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence = String(t.prefix(3)); continue }
            guard let h = headingOf(l) else { continue }
            if let s = start {
                if h.level <= s.level { return s.line..<i }
            } else if isCommentsHeading(l, heading: heading) {
                start = (i, h.level)
            }
        }
        return start.map { $0.line..<lines.count }
    }

    /// `commentSection` on a whole text, lines as lumi-spec splits them
    /// (a final newline ends the last line).
    public static func commentSection(text: String, heading: String = "") -> Range<Int>? {
        // UTF-16 split: a Swift String keeps "\r\n" as one Character
        var lines = (text as NSString).components(separatedBy: "\n")
        if (text as NSString).hasSuffix("\n") { lines.removeLast() }
        return commentSection(lines, heading: heading)
    }

    /// The text Reading renders without its comments section, and the map
    /// back to the note: the reader's task and table indices count the
    /// shown text, its writes must land on the note's own lines.
    public struct Reading: Sendable {
        public let text: String
        /// The cut, UTF-16, in the note (nil: nothing hidden).
        public let cut: NSRange?
        /// The whole note.
        let note: String
        /// The note's index of each shown table.
        let tables: [Int]

        public var hides: Bool { cut != nil }

        /// A task drawn from the shown text as one of the note; nil when it
        /// is not there any more.
        public func task(_ t: DrawnTask) -> DrawnTask? {
            guard let cut else { return t }
            guard let o = MarkdownTasks.offset(of: t, in: text) else { return nil }
            return MarkdownTasks.drawn(offset: o >= cut.location ? o + cut.length : o, in: note)
        }

        /// A table request on the shown text as one on the note.
        public func table(_ r: TableRequest) -> TableRequest {
            guard let cut else { return r }
            var out = r
            switch r.anchor {
            case let .ordinal(n): out.anchor = .ordinal(tables.indices.contains(n) ? tables[n] : n)
            case let .offset(o): out.anchor = .offset(o >= cut.location ? o + cut.length : o)
            }
            return out
        }
    }

    public static func reading(_ text: String, heading: String = "") -> Reading {
        let lines = (text as NSString).components(separatedBy: "\n")
        guard let r = commentSection(lines, heading: heading) else { return Reading(text: text, cut: nil, note: text, tables: []) }
        var starts: [Int] = []
        var o = 0
        for l in lines { starts.append(o); o += (l as NSString).length + 1 }
        let total = (text as NSString).length
        // the tail also drops the line break before it
        let a = r.upperBound == lines.count && r.lowerBound > 0 ? starts[r.lowerBound] - 1 : starts[r.lowerBound]
        let b = r.upperBound == lines.count ? total : starts[r.upperBound]
        let cut = NSRange(location: a, length: b - a)
        let shown = (text as NSString).replacingCharacters(in: cut, with: "")
        let keep: (Int) -> Bool = { !NSLocationInRange($0, cut) }
        let tables = TableOps.tables(in: text).enumerated().filter { keep($0.element.range.location) }.map(\.offset)
        return Reading(text: shown, cut: cut, note: text, tables: tables)
    }
}

// MARK: text (the catalogs; the views only measure and draw)

extension NoteLine {
    /// An item as the line reads it: `Revisão`, `p1`, `@ana +1`,
    /// `#leitura #ensaio`, `vence dom`, `1/3`, `1 atrasada`.
    public static func text(_ it: Item, status: (String) -> String, today: String) -> String {
        switch it.kind {
        case .status:
            let s = status(it.value)
            return s.count > 24 ? String(s.prefix(23)) + "…" : s
        case .priority: return it.value
        case .assignee: return "@" + (it.values.first ?? "") + (it.values.count > 1 ? " +\(it.values.count - 1)" : "")
        case .tags: return it.values.map { "#" + $0 }.joined(separator: " ")
        case .date:
            let key = it.key == "due" ? (it.overdue ? "note.line.overdue" : "note.line.due") : it.key == "target" ? "note.line.target" : "note.line.start"
            return L(key, KanbanCardMeta.dueLabel(it.value, today: today))
        case .progress: return "\(it.done)/\(it.total)"
        case .late: return L("note.line.late", it.late)
        }
    }

    /// The conversation line's parts, left to right, in the order they
    /// leave a narrow line last: open (or only resolved), the latest
    /// activity, resolved, pending, draft. `relative` turns a comment
    /// time into "há 2 h".
    public static func parts(_ c: Conv, relative: (String) -> String) -> [(text: String, drop: Int?)] {
        var out: [(String, Int?)] = []
        if c.open > 0 { out.append((L("note.conv.open", c.open), nil)) }
        if let l = c.last {
            out.append(("@" + l.author + (l.agent ? " (" + L("projects2.comment.agent") + ")" : "") + " " + relative(l.at), 2))
        }
        if c.resolved > 0 { out.append((L("note.conv.resolved", c.resolved), c.open > 0 ? 1 : nil)) }
        if c.pending > 0 { out.append((L("note.conv.pending", c.pending), nil)) }
        if c.refused > 0 { out.append((L("note.conv.refused", c.refused), nil)) }
        if c.draft { out.append((L("note.conv.draft"), nil)) }
        return out
    }
}
