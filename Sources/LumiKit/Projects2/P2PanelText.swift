import Foundation

// "The panel is the note" (SPEC-QUADRO-VIVO §11): both panel shapes (a
// note issue, a card without its own note) draw the item's text as the
// rendered body with its tasks as interactive rows *inside* it. This file
// is the pure part: task lines without their marker and date tokens (the
// tokens become chips, never emoji in text), the body split into prose
// and task segments, the comment lines the body leaves out, and the notes
// a card links (its "notas de apoio", docs/briefs/issue-model.md §3.5).

/// A date / recurrence chip of a task or card (§7): the token's field and
/// normalised value; `late` = an open task's due before today.
public struct PanelDateChip: Equatable, Sendable, Hashable {
    /// due | scheduled | start | recurrence | remind | priority
    public var field: String
    public var value: String
    public var late: Bool
    public init(field: String, value: String, late: Bool = false) {
        self.field = field
        self.value = value
        self.late = late
    }
}

/// One piece of the panel body: prose (rendered markdown) or the task at
/// this index of the panel's task list.
public enum PanelBodySegment: Equatable, Sendable {
    case prose(String)
    case task(Int)
}

public enum PanelText {
    /// Fields a chip shows; stamps (created / done / cancelled) are
    /// dropped from the text and not shown.
    static let chipFields: Set<String> = ["due", "scheduled", "start", "recurrence", "remind", "priority"]

    /// The display text of a task line's content (after `- [x] `): date,
    /// recurrence, priority and stamp tokens removed (they become chips),
    /// a trailing block id removed, spaces collapsed.
    public static func clean(_ content: String, today: String, open: Bool) -> (text: String, chips: [PanelDateChip]) {
        let g = GS(content)
        let toks = Ops.parseDateTokens(g).sorted { $0.start < $1.start }
        var bytes: [UInt8] = []
        var at = 0
        var chips: [PanelDateChip] = []
        for t in toks where t.start >= at {
            bytes += g.b[at..<t.start]
            at = t.end
            let f = t.field.str
            guard chipFields.contains(f) else { continue }
            let v = t.value.str
            if chips.contains(where: { $0.field == f }) { continue }
            chips.append(PanelDateChip(field: f, value: v, late: f == "due" && open && !today.isEmpty && v < today))
        }
        bytes += g.b[at...]
        var s = String(decoding: bytes, as: UTF8.self)
        s = Transclusion.stripBlockID(s).text
        s = s.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return (s.trimmingCharacters(in: .whitespaces), chips)
    }

    /// The content of a task line after its list marker and box.
    public static func taskContent(_ line: String) -> String {
        guard let close = line.range(of: "]") else { return line }
        return String(line[close.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    /// Leading indentation in columns (a tab counts 4).
    public static func indent(_ line: String) -> Int {
        var n = 0
        for c in line {
            if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break }
        }
        return n
    }

    /// Nesting depth per task: the rank of its indentation among the
    /// note's task indentations (2- and 4-space lists read the same).
    public static func depths(_ indents: [Int]) -> [Int] {
        let levels = Array(Set(indents)).sorted()
        return indents.map { min(4, levels.firstIndex(of: $0) ?? 0) }
    }

    /// The body split into prose and task segments, in document order.
    /// `taskLines` maps a 1-based line to its task index; `drop` holds
    /// 1-based lines left out (comment callouts and their heading). Prose
    /// keeps its markdown; a run of lines under a task is dedented so it
    /// does not read as code.
    public static func segments(_ text: String, taskLines: [Int: Int], drop: Set<Int> = []) -> [PanelBodySegment] {
        var out: [PanelBodySegment] = []
        var prose: [String] = []
        func flush() {
            defer { prose = [] }
            while let f = prose.first, f.trimmingCharacters(in: .whitespaces).isEmpty { prose.removeFirst() }
            while let l = prose.last, l.trimmingCharacters(in: .whitespaces).isEmpty { prose.removeLast() }
            guard !prose.isEmpty else { return }
            let lead = prose.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(indent).min() ?? 0
            let body = lead > 0 ? prose.map { dedent($0, lead) } : prose
            out.append(.prose(body.joined(separator: "\n")))
        }
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            let n = i + 1
            if drop.contains(n) { continue }
            if let t = taskLines[n] {
                flush()
                out.append(.task(t))
            } else {
                prose.append(line)
            }
        }
        flush()
        return out
    }

    static func dedent(_ line: String, _ cols: Int) -> String {
        var left = cols
        var idx = line.startIndex
        while left > 0, idx < line.endIndex {
            let c = line[idx]
            if c == " " { left -= 1 } else if c == "\t" { left -= 4 } else { break }
            idx = line.index(after: idx)
        }
        return String(line[idx...])
    }

    /// 1-based lines of the comment callouts and of the comments heading
    /// (they are drawn at the end of the panel, never in the body).
    public static func commentLines(_ text: String, _ comments: [QVComment], heading: String = "") -> Set<Int> {
        guard !comments.isEmpty else { return [] }
        var drop = Set<Int>()
        for c in comments { for l in c.line...max(c.line, c.endLine) { drop.insert(l) } }
        for (i, l) in text.components(separatedBy: "\n").enumerated() where NoteLine.isCommentsHeading(l, heading: heading) {
            drop.insert(i + 1)
        }
        return drop
    }

    nonisolated(unsafe) static let wikiRe = try! NSRegularExpression(pattern: #"(?<!!)\[\[([^\]\|#^]+)(?:[#^][^\]\|]*)?(?:\|[^\]]*)?\]\]"#)
    nonisolated(unsafe) static let mdRe = try! NSRegularExpression(pattern: #"(?<!!)\[[^\]]*\]\(([^)\s]+?\.md)(?:#[^)]*)?\)"#)

    /// The notes a text links (wikilinks and `.md` links; embeds and
    /// external URLs excluded), in order, without duplicates. A card's
    /// "notas de apoio".
    public static func links(_ text: String) -> [String] {
        var out: [String] = []
        let ns = text as NSString
        var hits: [(Int, String)] = []
        for m in wikiRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            hits.append((m.range.location, ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)))
        }
        for m in mdRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: m.range(at: 1))
            guard !raw.contains("://") else { continue }
            hits.append((m.range.location, raw.removingPercentEncoding ?? raw))
        }
        for (_, t) in hits.sorted(by: { $0.0 < $1.0 }) where !t.isEmpty && !out.contains(t) { out.append(t) }
        return out
    }

    /// Resolve a link target against the book's note paths: exact path,
    /// path + `.md`, then a unique stem match (Obsidian's shortest form).
    public static func resolve(_ target: String, paths: [String]) -> String? {
        let t = target.hasPrefix("./") ? String(target.dropFirst(2)) : target
        if paths.contains(t) { return t }
        if paths.contains(t + ".md") { return t + ".md" }
        let stem = (t.hasSuffix(".md") ? String(t.dropLast(3)) : t).lowercased()
        let hits = paths.filter { p in
            let s = (p as NSString).lastPathComponent
            return (s.hasSuffix(".md") ? String(s.dropLast(3)) : s).lowercased() == stem
        }
        return hits.count == 1 ? hits[0] : nil
    }

    /// The wikilink a card writes for a note path (`[[Pasta/Nota]]`).
    public static func wikilink(_ path: String) -> String {
        "[[" + (path.hasSuffix(".md") ? String(path.dropLast(3)) : path) + "]]"
    }

    /// Tasks of a text for a panel (both shapes): display text, chips,
    /// depth, category and the overdue state.
    public static func tasks(_ text: String, today: String, statuses: StatusSet = .default, skip: Set<Int> = []) -> [P2PanelTask] {
        let lines = text.components(separatedBy: "\n")
        let located = MarkdownTasks.located(in: text).filter { !skip.contains($0.line + 1) }
        let depth = depths(located.map { lines.indices.contains($0.line) ? indent(lines[$0.line]) : 0 })
        var out: [P2PanelTask] = []
        for (i, m) in located.enumerated() {
            let line = lines.indices.contains(m.line) ? lines[m.line] : ""
            let st = statuses.of(GS(m.marker.symbol))
            let cat: String
            switch st.type {
            case TaskStatus.done: cat = "done"
            case TaskStatus.inProgress: cat = "doing"
            case TaskStatus.cancelled: cat = "canceled"
            case TaskStatus.nonTask: cat = "none"
            default: cat = "todo"
            }
            let open = cat == "todo" || cat == "doing"
            let c = clean(taskContent(line), today: today, open: open)
            let due = c.chips.first { $0.field == "due" }
            var t = P2PanelTask(id: i, line: m.line + 1, symbol: m.marker.symbol + m.marker.modifier, text: c.text,
                                due: due?.value ?? "", late: due?.late ?? false, category: cat, offset: m.offset)
            t.depth = depth[i]
            t.chips = c.chips
            t.marker = m.marker.symbol
            t.modifier = m.marker.modifier
            out.append(t)
        }
        return out
    }
}

/// The panel body's in-place editor (LUMI-245): what is editable and the
/// one minimal replacement a save sends.
public enum P2BodyEdit {
    /// The editable part of a note body: everything before the comments
    /// section (comment callouts are written by `comment.*` only).
    public static func editable(_ body: String, comments: [QVComment], heading: String = "") -> String {
        let lines = body.components(separatedBy: "\n")
        var cut = lines.count
        if let first = comments.map(\.line).min() { cut = min(cut, first - 1) }
        // the comments heading just above the first comment
        var i = min(cut, lines.count) - 1
        while i >= 0, lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i -= 1 }
        if i >= 0, cut < lines.count, isCommentsHeading(lines[i], heading: heading) { cut = i }
        if comments.isEmpty, let h = lines.lastIndex(where: { isCommentsHeading($0, heading: heading) }) { cut = h }
        var text = lines.prefix(max(0, cut)).joined(separator: "\n")
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    static func isCommentsHeading(_ line: String, heading: String = "") -> Bool {
        NoteLine.isCommentsHeading(line, heading: heading)
    }

    /// One `note.edit` replacement turning `old` (the editable text, found
    /// in `full`) into `new`: the changed span widened only until it is
    /// non-empty and occurs once in `full`. nil = nothing changed.
    public static func replacement(old: String, new: String, full: String) -> (old: String, new: String)? {
        guard old != new else { return nil }
        let a = Array(old.utf16), b = Array(new.utf16)
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var s = 0
        while s < a.count - p, s < b.count - p, a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
        var lo = p, hi = a.count - s           // old span [lo, hi)
        var nlo = p, nhi = b.count - s         // new span
        // keep whole UTF-16 pairs: never split a surrogate
        func isLow(_ u: UInt16) -> Bool { (0xDC00...0xDFFF).contains(u) }
        func str(_ u: ArraySlice<UInt16>) -> String { String(decoding: Array(u), as: UTF16.self) }
        while true {
            while lo > 0, lo < a.count, isLow(a[lo]) { lo -= 1; nlo -= 1 }
            while hi < a.count, isLow(a[hi]) { hi += 1; nhi += 1 }
            let o = str(a[lo..<hi])
            if !o.isEmpty, occurrences(o, in: full) == 1 { return (o, str(b[nlo..<nhi])) }
            if lo == 0, hi == a.count {
                return o.isEmpty ? nil : (o, str(b[nlo..<nhi]))
            }
            // widen one character each side (prefer the line's context)
            if lo > 0 { lo -= 1; nlo -= 1 }
            if hi < a.count { hi += 1; nhi += 1 }
        }
    }

    static func occurrences(_ needle: String, in hay: String) -> Int {
        var n = 0
        var r = hay.startIndex..<hay.endIndex
        while let f = hay.range(of: needle, range: r) {
            n += 1
            if n > 1 { return n }
            r = hay.index(after: f.lowerBound)..<hay.endIndex
        }
        return n
    }
}
