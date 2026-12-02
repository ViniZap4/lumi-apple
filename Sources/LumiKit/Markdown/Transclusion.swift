import Foundation

// Note transclusion and heading / block links (LFM 1.2 §3.16, SPEC-PARTE2
// "Links para títulos e blocos", owner request 2026-12-01):
//
//   ![[nota]]          the whole body (frontmatter never shown)
//   ![[nota#Título]]   the section: the heading and everything after it up
//                      to the next heading of the same or a higher level
//   ![[nota#A#B]]      section B inside section A (Obsidian)
//   ![[nota#^id]]      the block that ends with ` ^id`
//   ![[#Título]]       same note
//
// Everything here is pure: the renderer, the navigation and the editors
// call it with a note's text. Line numbers are 0-based indexes into the
// note's lines (frontmatter included, `\n`-separated).

/// A parsed `[[…]]` / `![[…]]` target (the text between the brackets).
public struct NoteEmbedTarget: Sendable, Hashable {
    /// Note as written (path, title or file name); empty = the same note.
    public var note: String
    /// `Título`, `A#B`, `^id`; nil = the whole note.
    public var subpath: String?
    /// Alias (`|alias`), never a size / alignment field.
    public var alias: String?
    public var display: MediaDisplay
    /// Document-order index among the note's block transclusions (set by
    /// the parser; the renderer's per-note budget keys on it).
    public var ordinal: Int = 0

    public init(note: String, subpath: String? = nil, alias: String? = nil, display: MediaDisplay = .none) {
        self.note = note
        self.subpath = subpath
        self.alias = alias
        self.display = display
    }

    /// `nota#A#B|alias|400|center` → note `nota`, subpath `A#B`, alias,
    /// display (SPEC-LFM §3.7, §3.14). The target splits at the first `#`.
    public static func parse(_ inner: String) -> NoteEmbedTarget {
        let chars = Array(inner)
        let fields = MediaEmbedFields.split(inner).map { String(chars[$0]) }
        let target = (fields.first ?? "").trimmingCharacters(in: .whitespaces)
        let run = MediaEmbedFields.run(Array(fields.dropFirst()))
        let alias = run.rest.map { MediaEmbedFields.unescapePipes($0).trimmingCharacters(in: .whitespaces) }
        var note = target
        var subpath: String?
        if let hash = target.firstIndex(of: "#") {
            note = String(target[..<hash]).trimmingCharacters(in: .whitespaces)
            let sub = String(target[target.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
            subpath = sub.isEmpty ? nil : sub
        }
        return NoteEmbedTarget(note: note, subpath: subpath, alias: alias?.isEmpty == true ? nil : alias, display: run.display)
    }

    /// The subpath names a block (`^id`).
    public var isBlock: Bool { Transclusion.blockID(subpath) != nil }

    /// Header / chip label: `nota › Título`, `nota › A › B`, `nota › ^id`.
    /// `noteTitle` overrides the note part (the resolved title).
    public func label(noteTitle: String? = nil) -> String {
        let name = noteTitle ?? Transclusion.displayName(note)
        guard let subpath else { return name }
        let parts = subpath.split(separator: "#", omittingEmptySubsequences: true).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        return ([name.isEmpty ? nil : name].compactMap { $0 } + parts).joined(separator: " › ")
    }

    /// `[[nota#Título]]` written back (the copy-link commands).
    public var wikilink: String {
        "[[" + note + (subpath.map { "#" + $0 } ?? "") + "]]"
    }
}

public enum Transclusion {
    /// Nested transclusions render up to this depth; deeper → a chip.
    public static let maxDepth = 3
    /// Transclusions resolved per rendered note; more → chips.
    public static let maxPerNote = 20

    // MARK: Names and slugs

    /// `pasta/Plano.md` → `Plano`.
    public static func displayName(_ note: String) -> String {
        var s = note.split(separator: "/").last.map(String.init) ?? note
        if s.lowercased().hasSuffix(".md") { s.removeLast(3) }
        return s
    }

    /// GitHub-style slug: lowercase, punctuation stripped except `-`, `_`
    /// and spaces, each space → `-`, Unicode letters kept.
    public static func slug(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased() {
            if ch == " " {
                out.append("-")
            } else if ch == "-" || ch == "_" || ch.isLetter || ch.isNumber {
                out.append(ch)
            } else if ch.unicodeScalars.allSatisfy({ CharacterSet.nonBaseCharacters.contains($0) }) {
                out.append(ch)
            }
        }
        return out
    }

    /// Case / accent-insensitive comparison key: NFD with the marks
    /// dropped, lowercased, whitespace collapsed.
    public static func fold(_ text: String) -> String {
        let scalars = text.decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { !CharacterSet.nonBaseCharacters.contains($0) }
        return String(String.UnicodeScalarView(scalars)).lowercased()
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// `^abc-1` → `abc-1`; nil when the subpath is not a block ref.
    public static func blockID(_ subpath: String?) -> String? {
        guard let s = subpath?.trimmingCharacters(in: .whitespaces), s.hasPrefix("^") else { return nil }
        let id = String(s.dropFirst())
        return isBlockID(id) ? id : nil
    }

    static func isBlockID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" }
    }

    // MARK: Lines

    struct Lines {
        var lines: [String]
        /// Inside fenced code (fence lines included; frontmatter too).
        var code: [Bool]
        /// The fenced code block each code line belongs to.
        var fence: [Range<Int>?]
        /// First body line (after the frontmatter).
        var bodyStart: Int

        init(_ text: String) {
            var t = text
            if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
            if t.contains("\r") { t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
            lines = t.components(separatedBy: "\n")
            bodyStart = Transclusion.frontmatterEnd(lines)
            code = Array(repeating: false, count: lines.count)
            fence = Array(repeating: nil, count: lines.count)
            for i in 0..<bodyStart { code[i] = true }
            // ``` / ~~~ with up to 3 spaces of indent, closed by the same
            // character at least as long (alone on its line).
            var i = bodyStart
            while i < lines.count {
                guard let open = Transclusion.fenceRun(lines[i]) else { i += 1; continue }
                var j = i + 1
                var closed = false
                while j < lines.count {
                    if let close = Transclusion.fenceRun(lines[j]), close.char == open.char, close.count >= open.count, close.bare {
                        closed = true
                        break
                    }
                    j += 1
                }
                let end = closed ? j + 1 : lines.count
                for k in i..<end {
                    code[k] = true
                    fence[k] = i..<end
                }
                i = end
            }
        }

        var count: Int { lines.count }
    }

    /// A fence line: its character, run length and whether nothing but
    /// spaces follows the run (a closing fence).
    static func fenceRun(_ line: String) -> (char: Character, count: Int, bare: Bool)? {
        var s = Substring(line)
        var n = 0
        while s.first == " ", n < 4 { s = s.dropFirst(); n += 1 }
        guard n <= 3, let c = s.first, c == "`" || c == "~" else { return nil }
        let run = s.prefix { $0 == c }.count
        guard run >= 3 else { return nil }
        let rest = s.dropFirst(run)
        if c == "`", rest.contains("`") { return nil }
        return (c, run, rest.allSatisfy { $0 == " " || $0 == "\t" })
    }

    /// Index of the first body line: past a `---` … `---` frontmatter
    /// (SPEC-LFM §2.2: the first line is exactly `---`, closed by the next
    /// `---`; unclosed is not frontmatter).
    static func frontmatterEnd(_ lines: [String]) -> Int {
        guard lines.first == "---" else { return 0 }
        for i in 1..<max(1, lines.count) where lines[i] == "---" { return i + 1 }
        return 0
    }

    // MARK: Headings

    public struct Heading: Sendable, Hashable {
        /// 0-based line in the note.
        public var line: Int
        public var level: Int
        /// Heading text, closing `#`s and a trailing `^id` dropped.
        public var text: String
    }

    /// ATX headings outside code and frontmatter, in order.
    public static func headings(in text: String) -> [Heading] {
        headings(Lines(text))
    }

    static func headings(_ l: Lines) -> [Heading] {
        var out: [Heading] = []
        for i in l.bodyStart..<l.count where !l.code[i] {
            if let h = atx(l.lines[i]) { out.append(Heading(line: i, level: h.level, text: h.text)) }
        }
        return out
    }

    /// The text of an ATX heading line (`## Título ^id` → `Título`).
    public static func headingText(_ line: String) -> String? {
        atx(line)?.text
    }

    static func atx(_ line: String) -> (level: Int, text: String)? {
        var s = Substring(line)
        var indent = 0
        while s.first == " ", indent < 4 { s = s.dropFirst(); indent += 1 }
        guard indent <= 3, s.first == "#" else { return nil }
        let hashes = s.prefix { $0 == "#" }.count
        guard hashes <= 6 else { return nil }
        s = s.dropFirst(hashes)
        guard s.isEmpty || s.first == " " || s.first == "\t" else { return nil }
        var text = s.trimmingCharacters(in: .whitespaces)
        if let r = text.range(of: "(^|[ \\t]+)#+$", options: .regularExpression) { text.removeSubrange(r) }
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    /// The heading the subpath part names among `candidates`: exact text,
    /// then case / accent-insensitive, then the slug (GitHub or lumi `h-`).
    static func match(_ want: String, in candidates: [Heading]) -> Heading? {
        let w = want.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return nil }
        if let h = candidates.first(where: { $0.text == w }) { return h }
        let f = fold(w)
        if let h = candidates.first(where: { fold($0.text) == f }) { return h }
        let s = fold(slug(w))
        if let h = candidates.first(where: { fold(slug($0.text)) == s }) { return h }
        // The reader's own anchors (`#h-titulo`).
        let lower = w.lowercased()
        if lower.hasPrefix("h-") { return candidates.first { MarkdownText.slug($0.text) == lower } }
        return nil
    }

    // MARK: Resolution

    /// Line range (`lower..<upper`) of what `subpath` names in `text`; the
    /// whole body for nil. nil when the heading / block is not there.
    public static func range(in text: String, subpath: String?) -> Range<Int>? {
        range(Lines(text), subpath: subpath)
    }

    static func range(_ l: Lines, subpath: String?) -> Range<Int>? {
        guard let subpath = subpath?.trimmingCharacters(in: .whitespaces), !subpath.isEmpty else {
            return l.bodyStart..<l.count
        }
        let parts = subpath.split(separator: "#", omittingEmptySubsequences: true).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if let last = parts.last, let id = blockID(last) {
            return blockRange(l, id: id)?.lines
        }
        let all = headings(l)
        var scope = l.bodyStart..<l.count
        var parentLevel = 0
        for part in parts {
            let inside = all.filter { scope.contains($0.line) && $0.level > parentLevel }
            guard let h = match(part, in: inside) else { return nil }
            let end = all.first { $0.line > h.line && $0.level <= h.level && $0.line < scope.upperBound }?.line ?? scope.upperBound
            scope = h.line..<end
            parentLevel = h.level
        }
        return scope
    }

    /// The markdown `subpath` names in a note's text (the transcluded
    /// fragment), or nil when it is missing. Frontmatter is never part of
    /// it; trailing whitespace is dropped (and, for the whole note,
    /// leading blank lines); a list item is dedented by its indent; block
    /// markers stay in the text (the renderer hides them).
    public static func fragment(_ text: String, subpath: String?) -> String? {
        let l = Lines(text)
        let parts = (subpath ?? "").split(separator: "#", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [String]
        if parts.isEmpty {
            out = Array(l.lines[l.bodyStart...])
            while let first = out.first, isBlank(first) { out.removeFirst() }
        } else if let id = blockID(parts.last) {
            guard let b = blockRange(l, id: id) else { return nil }
            out = Array(l.lines[b.lines])
            if b.dedent > 0 { out = out.map { dedent($0, by: b.dedent) } }
        } else {
            guard let r = range(l, subpath: subpath) else { return nil }
            out = Array(l.lines[r])
        }
        var joined = out.joined(separator: "\n")
        while let last = joined.last, last == " " || last == "\t" || last == "\n" { joined.removeLast() }
        return joined
    }

    static func dedent(_ line: String, by n: Int) -> String {
        var s = Substring(line)
        var removed = 0
        while removed < n, let c = s.first, c == " " || c == "\t" {
            removed += c == "\t" ? 4 : 1
            s = s.dropFirst()
        }
        return String(s)
    }

    /// The line to scroll to for `subpath` (heading / block navigation).
    public static func anchorLine(in text: String, subpath: String?) -> Int? {
        guard subpath?.isEmpty == false, let r = range(in: text, subpath: subpath) else { return nil }
        return r.lowerBound
    }

    // MARK: Blocks

    public struct Block: Sendable, Hashable {
        /// Lines of the block (the standalone `^id` line excluded).
        public var lines: Range<Int>
        /// The block's id, if it has one.
        public var id: String?
        /// The line carrying a trailing ` ^id` (nil: standalone line).
        public var markerLine: Int?
        /// A standalone `^id` line right after the block.
        public var idLine: Int?
        /// Where a new id goes: the end of this line (` ^id`) when
        /// `inline`, else a new `^id` line after `lines`.
        public var inline: Bool
        /// List item: indent removed from every line of the fragment.
        var dedent: Int = 0
    }

    private static let trailingID = try! NSRegularExpression(pattern: "[ \\t]\\^([A-Za-z0-9-]+)[ \\t]*$")
    private static let standaloneID = try! NSRegularExpression(pattern: "^[ \\t]*\\^([A-Za-z0-9-]+)[ \\t]*$")

    /// `texto ^abc` → (`texto`, `abc`). Only a final token matching
    /// `\^[A-Za-z0-9-]+` preceded by a space counts.
    public static func stripBlockID(_ line: String) -> (text: String, id: String?) {
        let ns = line as NSString
        guard line.contains("^"), let m = trailingID.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return (line, nil)
        }
        return (ns.substring(to: m.range.location), ns.substring(with: m.range(at: 1)))
    }

    static func standalone(_ line: String) -> String? {
        let ns = line as NSString
        guard line.contains("^"), let m = standaloneID.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: m.range(at: 1))
    }

    /// Every block id in the note.
    public static func blockIDs(in text: String) -> Set<String> {
        let l = Lines(text)
        var out = Set<String>()
        for i in l.bodyStart..<l.count where !l.code[i] {
            if let id = standalone(l.lines[i]) ?? stripBlockID(l.lines[i]).id { out.insert(id) }
        }
        return out
    }

    /// The id a line's block marker names (`texto ^id`, `^id`); nil for
    /// code and heading lines.
    static func markerID(_ l: Lines, _ i: Int) -> String? {
        guard !l.code[i], atx(l.lines[i]) == nil, l.lines[i].contains("^") else { return nil }
        return standalone(l.lines[i]) ?? stripBlockID(l.lines[i]).id
    }

    /// Lines of the block `^id` names (SPEC-LFM 1.2 §3.16, the rules of
    /// `spec/vectors/transclusion`): the first marker wins; a marker alone
    /// names the block above it (a fence whole, else the run of non-blank
    /// lines, stopping at a heading); a quote line names its `>` run; else
    /// the list item reached scanning up (with every more-indented line
    /// after it, dedented) or the paragraph up to the marker.
    static func blockRange(_ l: Lines, id: String) -> (lines: Range<Int>, dedent: Int, marker: Int)? {
        for i in l.bodyStart..<l.count where markerID(l, i) == id {
            let line = l.lines[i]
            if line.trimmingCharacters(in: .whitespaces) == "^" + id {
                var j = i - 1
                while j >= l.bodyStart, isBlank(l.lines[j]) { j -= 1 }
                guard j >= l.bodyStart else { return nil }
                if l.code[j], let g = l.fence[j] { return (g, 0, i) }
                guard atx(l.lines[j]) == nil else { return nil }
                var a = j
                while a - 1 >= l.bodyStart, !isBlank(l.lines[a - 1]), atx(l.lines[a - 1]) == nil, !l.code[a - 1] { a -= 1 }
                return (a..<(j + 1), 0, i)
            }
            if isQuote(line) {
                var a = i, b = i + 1
                while a - 1 >= l.bodyStart, !l.code[a - 1], isQuote(l.lines[a - 1]) { a -= 1 }
                while b < l.count, !l.code[b], isQuote(l.lines[b]) { b += 1 }
                return (a..<b, 0, i)
            }
            var a = i
            var item: Int? = isListItem(line) ? i : nil
            while item == nil, a - 1 >= l.bodyStart {
                let t = l.lines[a - 1]
                if isBlank(t) || atx(t) != nil || l.code[a - 1] || isQuote(t) { break }
                a -= 1
                if isListItem(t) { item = a }
            }
            if let it = item {
                let base = indent(l.lines[it])
                var last = it
                var k = it + 1
                while k < l.count {
                    let t = l.lines[k]
                    if isBlank(t) { k += 1; continue }
                    guard indent(t) > base else { break }
                    last = k
                    k += 1
                }
                return (it..<(last + 1), base, i)
            }
            return (a..<(i + 1), 0, i)
        }
        return nil
    }

    static func isBlank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }

    static func indent(_ s: String) -> Int {
        var n = 0
        for c in s {
            if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break }
        }
        return n
    }

    private static let listMarker = try! NSRegularExpression(pattern: "^[ \\t]*(?:[-*+]|[0-9]{1,9}[.)])(?:[ \\t]|$)")

    static func isListItem(_ s: String) -> Bool {
        listMarker.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    static func isQuote(_ s: String) -> Bool { s.drop { $0 == " " }.first == ">" }
    static func isTableLine(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") || (t.contains("|") && !t.hasPrefix(">"))
    }

    /// The block holding `line` (Space y b; `^id` resolution).
    public static func block(in text: String, at line: Int) -> Block? {
        let l = Lines(text)
        guard line >= l.bodyStart, line < l.count else { return nil }
        // An id whose block holds the line (the smallest such block).
        var best: (Range<Int>, String)?
        for i in l.bodyStart..<l.count {
            guard let id = markerID(l, i), let r = blockRange(l, id: id), r.marker == i,
                  r.lines.contains(line) || i == line else { continue }
            if best == nil || r.lines.count < best!.0.count { best = (r.lines, id) }
        }
        if let (r, id) = best {
            return Block(lines: r, id: id, markerLine: nil, idLine: nil, inline: false)
        }
        // The block an existing standalone id line belongs to.
        if !l.code[line], standalone(l.lines[line]) != nil, line > l.bodyStart, !isBlank(l.lines[line - 1]) {
            guard var b = blockAt(l, line: line - 1) else { return nil }
            b.idLine = line
            b.id = standalone(l.lines[line])
            return b
        }
        guard var b = blockAt(l, line: line) else { return nil }
        // An id it already has.
        if b.inline, let m = b.markerLine, let id = stripBlockID(l.lines[m]).id {
            b.id = id
        } else if b.lines.upperBound < l.count, !l.code[b.lines.upperBound], let id = standalone(l.lines[b.lines.upperBound]) {
            b.id = id
            b.idLine = b.lines.upperBound
        }
        return b
    }

    static func blockAt(_ l: Lines, line i: Int) -> Block? {
        guard i >= l.bodyStart, i < l.count else { return nil }
        let s = l.lines[i]
        if l.code[i] {
            // The whole fence.
            guard let g = l.fence[i] else { return nil }
            return Block(lines: g, id: nil, markerLine: nil, idLine: nil, inline: false)
        }
        if isBlank(s) { return nil }
        // A heading is not a block (link it with `Space y h`).
        if atx(s) != nil { return nil }
        if isQuote(s) {
            // The id goes at the end of the run's last `>` line.
            let r = run(l, around: i) { isQuote($0) }
            return Block(lines: r, id: nil, markerLine: r.upperBound - 1, idLine: nil, inline: true)
        }
        if isTableLine(s) {
            let r = run(l, around: i) { isTableLine($0) }
            if r.count >= 2 { return Block(lines: r, id: nil, markerLine: nil, idLine: nil, inline: false) }
        }
        if isListItem(s) || (indent(s) > 0 && listOwner(l, i) != nil) {
            let start = isListItem(s) ? i : listOwner(l, i)!
            let base = indent(l.lines[start])
            var end = start + 1
            while end < l.count {
                let t = l.lines[end]
                if isBlank(t) {
                    // A blank line continues the item only when more-indented content follows.
                    if end + 1 < l.count, !isBlank(l.lines[end + 1]), indent(l.lines[end + 1]) > base { end += 1; continue }
                    break
                }
                if indent(t) <= base, isListItem(t) || l.code[end] || !isLazy(l, end, base) { break }
                end += 1
            }
            // The id sits at the end of the item's own text (before children).
            var marker = start
            while marker + 1 < end, !isListItem(l.lines[marker + 1]), !isBlank(l.lines[marker + 1]),
                  !l.code[marker + 1], indent(l.lines[marker + 1]) <= base + 4, !isQuote(l.lines[marker + 1]) { marker += 1 }
            if marker > start, isListItem(l.lines[marker]) { marker = start }
            var b = Block(lines: start..<end, id: nil, markerLine: marker, idLine: nil, inline: true)
            b.dedent = base
            return b
        }
        // A paragraph: the run of non-blank lines that are not other blocks.
        let r = run(l, around: i) { t in !isBlank(t) && atx(t) == nil && !isQuote(t) && !isListItem(t) && standalone(t) == nil }
        var lo = r.lowerBound
        var hi = r.upperBound
        while lo < i, l.code[lo] { lo += 1 }
        while hi > i + 1, l.code[hi - 1] { hi -= 1 }
        return Block(lines: lo..<hi, id: nil, markerLine: hi - 1, idLine: nil, inline: true)
    }

    /// A non-indented continuation line of an item's paragraph.
    static func isLazy(_ l: Lines, _ i: Int, _ base: Int) -> Bool {
        guard i > 0, !isBlank(l.lines[i - 1]) else { return false }
        let t = l.lines[i]
        return !isListItem(t) && atx(t) == nil && !isQuote(t) && !isFence(t)
    }

    /// The list item line an indented line belongs to.
    static func listOwner(_ l: Lines, _ i: Int) -> Int? {
        let ind = indent(l.lines[i])
        var j = i - 1
        while j >= l.bodyStart {
            let t = l.lines[j]
            if isListItem(t), indent(t) < ind { return j }
            if !isBlank(t), indent(t) == 0, !isListItem(t) { return nil }
            j -= 1
        }
        return nil
    }

    static func run(_ l: Lines, around i: Int, _ ok: (String) -> Bool) -> Range<Int> {
        var a = i, b = i + 1
        while a > l.bodyStart, !l.code[a - 1], ok(l.lines[a - 1]) { a -= 1 }
        while b < l.count, !l.code[b], ok(l.lines[b]) { b += 1 }
        return a..<b
    }

    static func isFence(_ s: String) -> Bool {
        let t = s.drop { $0 == " " }
        return t.hasPrefix("```") || t.hasPrefix("~~~")
    }

    // MARK: Editing: copy-link commands

    /// The heading the caret is on or under (Space y h).
    public static func heading(in text: String, atOrAbove line: Int) -> Heading? {
        headings(in: text).last { $0.line <= line }
    }

    /// ` ^` + 6 lowercase base36 characters, unique in the note.
    public static func newBlockID(existing: Set<String>, random: () -> UInt64 = { UInt64.random(in: 0...UInt64.max) }) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        for _ in 0..<64 {
            var r = random()
            var id = ""
            for _ in 0..<6 {
                id.append(alphabet[Int(r % 36)])
                r /= 36
            }
            if !existing.contains(id) { return id }
        }
        var n = existing.count
        while existing.contains("blk\(n)") { n += 1 }
        return "blk\(n)"
    }

    /// Space y b on `line`: the block's id and, when it has none, the
    /// ONE minimal ranged edit (UTF-16, an insertion) that adds it. nil
    /// when the line holds no block.
    public static func blockLink(in text: String, at line: Int,
                                 random: () -> UInt64 = { UInt64.random(in: 0...UInt64.max) }) -> (id: String, edit: TextEdit?)? {
        guard let b = block(in: text, at: line) else { return nil }
        if let id = b.id { return (id, nil) }
        let id = newBlockID(existing: blockIDs(in: text), random: random)
        let lines = text.components(separatedBy: "\n")
        func lineEnd(_ i: Int) -> Int {
            var off = 0
            for j in 0..<i { off += lines[j].utf16.count + 1 }
            var len = lines[i].utf16.count
            if lines[i].hasSuffix("\r") { len -= 1 }
            return off + len
        }
        if b.inline, let m = b.markerLine {
            var at = lineEnd(m)
            // Before trailing spaces, so the id stays the last token.
            let trailing = lines[m].reversed().prefix { $0 == " " || $0 == "\t" || $0 == "\r" }.filter { $0 != "\r" }.count
            at -= trailing
            return (id, TextEdit(location: at, length: 0, replacement: " ^" + id))
        }
        let last = b.lines.upperBound - 1
        let at = lineEnd(last)
        // A table / fenced code block: on a new line after a blank line
        // (as Obsidian writes it), kept apart from what follows.
        let nextNonBlank = b.lines.upperBound < lines.count && !isBlank(lines[b.lines.upperBound])
        return (id, TextEdit(location: at, length: 0, replacement: "\n\n^" + id + (nextNonBlank ? "\n" : "")))
    }

    /// 0-based line of a UTF-16 offset.
    public static func line(ofUTF16 offset: Int, in text: String) -> Int {
        let ns = text as NSString
        let end = min(max(0, offset), ns.length)
        var n = 0
        var i = 0
        while i < end {
            if ns.character(at: i) == 10 { n += 1 }
            i += 1
        }
        return n
    }

    /// UTF-16 offset of the start of `line`.
    public static func utf16Offset(ofLine line: Int, in text: String) -> Int {
        guard line > 0 else { return 0 }
        var off = 0
        var n = 0
        for u in text.utf16 {
            off += 1
            if u == 10 {
                n += 1
                if n == line { return off }
            }
        }
        return text.utf16.count
    }

    // MARK: Expansion (shared vectors, publish-style rendering)

    /// The outcome of resolving one transclusion.
    public enum Resolution: Sendable, Hashable {
        case fragment(String)
        /// The note, heading or block is not there.
        case missing
        /// A cycle (or deeper than `maxDepth`): render a `⟲` chip.
        case cycle
    }

    /// Cycle-detection key of a rendered fragment: the note's key plus
    /// the folded subpath (`key` alone = the whole note).
    public static func chainKey(_ key: String, subpath: String?) -> String {
        guard let s = subpath?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return key }
        return key + "#" + fold(s)
    }

    /// Resolve `embed` written in note `host` (its key). `chain` = the
    /// `chainKey`s being rendered around it, outermost first (the note
    /// being read is `chainKey(host, nil)`); `depth` = how deep this
    /// transclusion sits (1 = written in the note being read).
    /// `lookup` resolves a note name to its key and text (nil = missing).
    ///
    /// A cycle is the same fragment again, or a whole note inside itself;
    /// a section of the note being read is fine (`![[#Outro]]`).
    public static func resolve(_ embed: NoteEmbedTarget, host: String, chain: [String], depth: Int,
                               lookup: (String) -> (key: String, text: String)?) -> Resolution {
        guard let note = lookup(embed.note.isEmpty ? host : embed.note) else { return .missing }
        if depth > maxDepth { return .cycle }
        if chain.contains(chainKey(note.key, subpath: embed.subpath)) { return .cycle }
        guard let frag = fragment(note.text, subpath: embed.subpath) else { return .missing }
        return .fragment(frag)
    }

    // MARK: The reference walk (spec/vectors/transclusion/expand)

    /// One decision of the walk over a book.
    public struct WalkStep: Sendable, Hashable, CustomStringConvertible {
        public enum Status: String, Sendable, Hashable { case ok, missing, cycle, depth, limit }
        public var depth: Int
        /// The embed line, trimmed.
        public var embed: String
        public var status: Status
        /// Book path of the resolved note, if any.
        public var note: String?

        public init(depth: Int, embed: String, status: Status, note: String?) {
            self.depth = depth
            self.embed = embed
            self.status = status
            self.note = note
        }

        public var description: String { "\(depth) \(embed) \(status.rawValue) \(note ?? "-")" }
    }

    /// Block note embeds of a body: lines (outside fenced code) that are
    /// only `![[…]]` and name a note, not a media file.
    public static func blockEmbeds(in text: String) -> [(line: String, target: NoteEmbedTarget)] {
        let l = Lines(text)
        var out: [(String, NoteEmbedTarget)] = []
        for i in l.bodyStart..<l.count where !l.code[i] {
            let t = l.lines[i].trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("![["), t.hasSuffix("]]"), t.count > 5 else { continue }
            let inner = String(t.dropFirst(3).dropLast(2))
            guard !inner.contains("]]"), !inner.contains("[[") else { continue }
            let target = NoteEmbedTarget.parse(inner)
            let ext = (target.note as NSString).pathExtension.lowercased()
            if MediaKind.embedMediaExtensions.contains(ext) { continue }
            if target.note.isEmpty, target.subpath == nil { continue }
            out.append((t, target))
        }
        return out
    }

    /// The pre-order walk of the block note embeds reachable from `host`
    /// (its embeds are depth 1): depth > 3 → `depth`; the same (note,
    /// subpath) on the chain → `cycle`; 20 already resolved → `limit`;
    /// else `missing` or `ok` (and the walk enters the fragment). The
    /// renderer makes the same decisions; this is the reference model the
    /// shared vectors pin.
    public static func walk(host: String, notes: [ExplorerNote], text: (String) -> String?) -> [WalkStep] {
        var steps: [WalkStep] = []
        var resolved = 0
        func key(_ n: ExplorerNote) -> String { n.path.isEmpty ? n.id : n.path }
        func visit(_ current: String, body: String, chain: [String], depth: Int) {
            for (line, target) in blockEmbeds(in: body) {
                let note = target.note.isEmpty
                    ? notes.first { key($0) == current }
                    : LinkRouting.findNoteByWiki(notes, target.note, from: current)
                let path = note.map(key)
                if depth > maxDepth {
                    steps.append(WalkStep(depth: depth, embed: line, status: .depth, note: path))
                    continue
                }
                if let path, chain.contains(chainKey(path, subpath: target.subpath)) {
                    steps.append(WalkStep(depth: depth, embed: line, status: .cycle, note: path))
                    continue
                }
                if resolved >= maxPerNote {
                    steps.append(WalkStep(depth: depth, embed: line, status: .limit, note: path))
                    continue
                }
                resolved += 1
                guard let path, let src = text(path), let frag = fragment(src, subpath: target.subpath) else {
                    steps.append(WalkStep(depth: depth, embed: line, status: .missing, note: path))
                    continue
                }
                steps.append(WalkStep(depth: depth, embed: line, status: .ok, note: path))
                visit(path, body: frag, chain: chain + [chainKey(path, subpath: target.subpath)], depth: depth + 1)
            }
        }
        if let body = text(host) { visit(host, body: body, chain: [chainKey(host, subpath: nil)], depth: 1) }
        return steps
    }
}
