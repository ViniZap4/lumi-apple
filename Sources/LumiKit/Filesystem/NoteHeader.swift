import Foundation

/// The bytes before a note's body: a byte order mark, and the YAML between
/// two `---` lines when the file opens with one. The person's, as a whole:
/// lumi changes the lines of the one key it was asked to change, and every
/// other byte stays. Nothing writes a header again from what was read of it.
public struct NoteHeader: Sendable, Equatable {
    /// "" for a note with none.
    public private(set) var text: String
    /// Whether there is YAML, closed. What only opens is the body's text.
    public private(set) var isClosed: Bool

    public init() { (text, isClosed) = ("", false) }

    private init(_ bytes: some Collection<UInt8>, closed: Bool) { (text, isClosed) = (String(decoding: bytes, as: UTF8.self), closed) }

    public static func == (a: Self, b: Self) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }

    // MARK: The file

    /// A file's two parts. As the ops read it: the fences are lines, blanks
    /// after them allowed, and the first one closes.
    public static func split(_ file: String) -> (header: NoteHeader, body: String) {
        let b = Array(file.utf8), bom = b.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        var at = bom, first = true
        while at < b.count {
            let end = b[at...].firstIndex(of: 0x0A).map { $0 + 1 } ?? b.count
            let fence = isFence(b[at..<end])
            if first, !fence { break }
            if !first, fence { return (NoteHeader(b[..<end], closed: true), String(decoding: b[end...], as: UTF8.self)) }
            (first, at) = (false, end)
        }
        return (NoteHeader(b[..<bom], closed: false), bom == 0 ? file : String(decoding: b[bom...], as: UTF8.self))
    }

    private static func isFence(_ l: ArraySlice<UInt8>) -> Bool {
        l.starts(with: [0x2D, 0x2D, 0x2D]) && l.dropFirst(3).allSatisfy { [0x20, 0x09, 0x0D, 0x0A].contains($0) }
    }

    /// The whole file with this body.
    public func file(_ body: String) -> String {
        // A closing `---` that ends the file has no line of its own yet.
        let glued = isClosed && !body.isEmpty && text.utf8.last != 0x0A
        return text + (glued ? eol : "") + body
    }

    /// Without the mark: what is read, and planned on.
    static func unmarked(_ text: String) -> String { text.utf8.starts(with: [0xEF, 0xBB, 0xBF]) ? String(decoding: text.utf8.dropFirst(3), as: UTF8.self) : text }

    // MARK: Lines

    /// One line, and what ended it.
    private struct Line { var text: String, end: String }

    private var lines: [Line] {
        let b = Array(text.utf8)
        var out: [Line] = [], at = 0
        while at < b.count {
            let nl = b[at...].firstIndex(of: 0x0A), end = nl ?? b.count
            let cr = nl != nil && end > at && b[end - 1] == 0x0D
            out.append(Line(text: String(decoding: b[at..<(cr ? end - 1 : end)], as: UTF8.self), end: nl == nil ? "" : cr ? "\r\n" : "\n"))
            at = nl.map { $0 + 1 } ?? b.count
        }
        return out
    }

    private var eol: String { text.utf8.contains(0x0D) ? "\r\n" : "\n" }

    private mutating func write(_ l: [Line]) { text = l.reduce(into: "") { $0 += $1.text + $1.end } }

    /// A key at the start of a line, and all its lines.
    struct Entry {
        var key: String
        /// Of `lines`: the key's, and the end of its value's.
        var range: Range<Int>
        /// What follows the colon, and the lines under it.
        var value: String, more: [String]
    }

    /// Between the fences, in order; what comes before a key is no one's.
    private func entries(_ l: [Line]) -> [Entry] {
        guard isClosed else { return [] }
        var out: [Entry] = [], i = 1
        while i < l.count - 1 {
            guard let k = YAMLLine.key(l[i].text) else { i += 1; continue }
            var end = i + 1
            for j in end..<max(end, l.count - 1) {
                // Blank lines and comments are its own only with more after them.
                if YAMLLine.isSilent(l[j].text) { continue }
                guard YAMLLine.isUnder(l[j].text) else { break }
                end = j + 1
            }
            // An open bracket holds the lines up to the one that closes it,
            // wherever they start.
            if let n = YAMLLine.closes(k.value, l[(i + 1)..<max(i + 1, l.count - 1)].map(\.text)) { end = max(end, i + 1 + n) }
            out.append(Entry(key: k.key, range: i..<end, value: k.value, more: l[(i + 1)..<end].map(\.text)))
            i = end
        }
        return out
    }

    var entries: [Entry] { entries(lines) }

    /// The one that counts: of two, the last.
    func entry(_ key: String) -> Entry? { entries.last { $0.key == key } }

    /// Whether its lines are YAML as far as lumi can tell. In one that is
    /// not, any new line may land inside something else: left alone.
    public var isValid: Bool {
        guard isClosed else { return false }
        let l = lines, all = entries(l)
        var i = 1
        for e in all {
            guard l[i..<e.range.lowerBound].allSatisfy({ YAMLLine.isRemark($0.text) }), YAMLLine.isWhole(e.value, e.more) else { return false }
            i = e.range.upperBound
        }
        return l[i..<max(i, l.count - 1)].allSatisfy { YAMLLine.isRemark($0.text) }
    }

    // MARK: Changes

    /// `key: value` in place of what the key had, on its own lines alone; a
    /// comment beside it stays. A key that is not there comes after `after`,
    /// or last; `insert` false leaves it out. `value` is YAML already.
    mutating func set(_ key: String, _ value: String, insert: Bool, after: String? = nil) {
        guard isClosed else { return }
        var l = lines
        let all = entries(l)
        if let e = all.last(where: { $0.key == key }) {
            let old = l[e.range.lowerBound].text.utf8.reversed().drop { $0 == 0x20 || $0 == 0x09 }.reversed()
            let head = String(decoding: old.dropLast(e.value.utf8.count), as: UTF8.self) + (e.value.isEmpty ? " " : "")
            let tail = e.range.count == 1 ? YAMLLine.comment(e.value) : ""
            l.replaceSubrange(e.range, with: [Line(text: head + value + tail, end: l[e.range.upperBound - 1].end)])
        } else {
            guard insert else { return }
            let at = after.flatMap { k in all.last { $0.key == k }?.range.upperBound } ?? l.count - 1
            l.insert(Line(text: key + ": " + value, end: l[at - 1].end), at: at)
        }
        write(l)
    }

    /// Saved at `now`: its `updated_at` line and nothing else. A note with
    /// no header does not get one, and a broken one is not touched.
    public func stamped(_ now: Date) -> NoteHeader {
        guard isValid else { return self }
        var h = self
        h.set("updated_at", FrontmatterParser.formatDate(now), insert: true, after: "created_at")
        return h
    }

    var unstamped: NoteHeader {
        guard let e = entry("updated_at") else { return self }
        var h = self, l = lines
        l.removeSubrange(e.range)
        h.write(l)
        return h
    }

    /// Whether both have the same keys with the same values, in whatever
    /// order and however written. In doubt, no.
    func says(_ o: NoteHeader) -> Bool {
        if self == o { return true }
        let a = keyed, b = o.keyed
        return a.count == b.count && a.allSatisfy { k, x in b[k].map { Self.same(x, $0) } ?? false }
    }

    /// By key; of two, the last.
    var keyed: [String: Entry] { Dictionary(entries.map { ($0.key, $0) }) { $1 } }

    /// Whether the person wrote a comment in it: no server has those.
    var isCommented: Bool {
        guard isClosed else { return false }
        let l = lines, all = entries(l), ours = l.dropFirst().dropLast()
        // A text over many lines may have any of these in it.
        let texts = all.filter { YAMLLine.isBlock($0.value) }.map(\.range)
        return ours.indices.contains { i in !texts.contains { $0.contains(i) } && YAMLLine.hasComment(l[i].text) }
    }

    /// Whether two values are written the same way, or read the same.
    static func same(_ x: Entry, _ y: Entry) -> Bool {
        // How far in all of it is means nothing; how far in a line is, does.
        func raw(_ e: Entry) -> [String] {
            let n = e.more.filter { !YAMLLine.isSilent($0) }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
            return [e.value] + e.more.map { String($0.dropFirst(min(n, $0.prefix { $0 == " " }.count))) }
        }
        // What has more than one level is only compared line by line.
        func isSimple(_ e: Entry) -> Bool { !YAMLLine.isBlock(e.value) && !e.more.contains { $0.contains(": ") || $0.hasSuffix(":") } }
        func value(_ e: Entry) -> JV? { Ops.readFrontmatter(GS("---\n" + (["k: " + e.value] + e.more).joined(separator: "\n") + "\n---\n")) }
        if raw(x) == raw(y) { return true }
        guard isSimple(x), isSimple(y), let v = value(x), let w = value(y) else { return false }
        return v.jsonEqual(w)
    }

    // MARK: Edits planned on a file

    /// Whether two texts of one note differ in `updated_at` at most: a save
    /// in between does not make it another text.
    public static func same(_ a: String, _ b: String) -> Bool {
        if a.utf8.elementsEqual(b.utf8) { return true }
        let (x, y) = (split(a), split(b))
        return x.body.utf8.elementsEqual(y.body.utf8) && x.header.unstamped == y.header.unstamped
    }

    /// `edits`, planned on `before`, on the file as it is now; nil when it
    /// says something else by now.
    public static func applying(_ edits: [TextEdit], before: String, to now: String) -> String? {
        guard same(before, now) else { return nil }
        let next = TextEdit.apply(edits, to: before)
        guard !before.utf8.elementsEqual(now.utf8), let stamp = split(now).header.entry("updated_at") else { return next }
        var (h, body) = split(next)
        h.set("updated_at", YAMLLine.plain(stamp.value), insert: true, after: "created_at")
        return h.file(body)
    }
}

/// The little YAML lumi reads: a header's own lines and simple values. Enough
/// to show a note and to know which lines are whose.
enum YAMLLine {
    private static func isBlank(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 }

    /// YAML's blanks: any other space is text.
    static func trim(_ s: some StringProtocol) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }

    /// Blank, or a comment wherever it starts.
    static func isRemark(_ s: String) -> Bool { isSilent(s) || trim(s).hasPrefix("#") }

    /// How many of the lines after `value` it takes to close its bracket;
    /// nil: it has none open, or they never do.
    static func closes(_ value: String, _ after: [String]) -> Int? {
        guard value.hasPrefix("[") || value.hasPrefix("{"), closing(Array(value), 0) == nil else { return nil }
        var text = value
        for (n, l) in after.enumerated() where !isSilent(l) {
            // A key of its own: the bracket was never meant to go this far.
            if !isUnder(l), key(l) != nil { return nil }
            text += " " + trim(l)
            if closing(Array(text), 0) != nil { return n + 1 }
        }
        return nil
    }

    /// Blank, or a comment at the start of the line.
    static func isSilent(_ s: String) -> Bool { s.utf8.first == 0x23 || s.utf8.allSatisfy { isBlank($0) || $0 == 0x0D } }

    /// Indented, or an item: the key's above.
    static func isUnder(_ s: String) -> Bool {
        guard let c = s.utf8.first else { return false }
        return isBlank(c) || c == 0x2D && s.utf8.dropFirst().first.map(isBlank) ?? true
    }

    /// `key: value` at the start of the line; quotes around the key are not
    /// part of it.
    static func key(_ s: String) -> (key: String, value: String)? {
        let b = Array(s.utf8)
        guard let c = b.first, !isBlank(c), !"#[]{},&*!|>%@`".utf8.contains(c), !isUnder(s) else { return nil }
        func str(_ r: ArraySlice<UInt8>) -> String { trim(String(decoding: r, as: UTF8.self)) }
        var i = 0
        if c == 0x22 || c == 0x27 {
            let all = Array(s)
            guard let q = closing(all, 0) else { return nil }
            let rest = Array(String(all[(q + 1)...]).utf8.drop(while: isBlank))
            guard rest.first == 0x3A, rest.count == 1 || isBlank(rest[1]) else { return nil }
            return (FrontmatterParser.unquote(String(all[...q])), str(rest[1...]))
        }
        guard c != 0x3F || !(b.count == 1 || isBlank(b[1])) else { return nil }
        while i < b.count, !(b[i] == 0x3A && (i + 1 == b.count || isBlank(b[i + 1]))) {
            // A comment before any colon: no key.
            if b[i] == 0x23, i > 0, isBlank(b[i - 1]) { return nil }
            i += 1
        }
        guard i < b.count, i > 0 else { return nil }
        return (str(b[..<i]), str(b[(i + 1)...]))
    }

    /// A line that is a comment, or has one after its value.
    static func hasComment(_ s: String) -> Bool {
        let t = trim(s)
        if t.hasPrefix("#") { return true }
        if t.hasPrefix("- ") { return hasComment(String(t.dropFirst(2))) }
        let v = key(t)?.value ?? t
        return plain(v) != v
    }

    /// The comment beside a value, with the blanks before it.
    static func comment(_ v: String) -> String { v.hasPrefix("#") ? " " + v : String(v.dropFirst(plain(v).count)) }

    /// A value without the comment beside it.
    static func plain(_ v: String) -> String {
        if v.hasPrefix("#") { return "" }
        let c = Array(v)
        var i = 0
        if let q = c.first, q == "\"" || q == "'" {
            guard let end = closing(c, 0) else { return v }
            i = end + 1
        } else if c.first == "[" || c.first == "{" {
            guard let end = closing(c, 0) else { return v }
            i = end + 1
        }
        while i < c.count {
            if c[i] == "#", i > 0, c[i - 1] == " " || c[i - 1] == "\t" { break }
            i += 1
        }
        while i > 0, c[i - 1] == " " || c[i - 1] == "\t" { i -= 1 }
        return String(c[..<i])
    }

    /// Where the quote or the bracket at `i` ends; nil when it does not.
    private static func closing(_ c: [Character], _ i: Int) -> Int? {
        var j = i + 1
        if c[i] == "\"" || c[i] == "'" {
            while j < c.count {
                if c[i] == "\"", c[j] == "\\" { j += 2; continue }
                if c[j] == c[i] {
                    if c[i] == "'", j + 1 < c.count, c[j + 1] == "'" { j += 2; continue }
                    return j
                }
                j += 1
            }
            return nil
        }
        let shut: Character = c[i] == "[" ? "]" : "}"
        while j < c.count {
            if c[j] == shut { return j }
            if "[{".contains(c[j]) || "\"'".contains(c[j]) && "[{,: ".contains(c[j - 1]) {
                guard let e = closing(c, j) else { return nil }
                j = e
            } else if "]}".contains(c[j]) { return nil }
            j += 1
        }
        return nil
    }

    static func isBlock(_ v: String) -> Bool { v.range(of: #"^[|>][-+0-9]*([ \t]+#.*)?$"#, options: .regularExpression) != nil }

    /// Whether a value ends where its lines do, and holds nothing that is
    /// not part of it.
    static func isWhole(_ value: String, _ more: [String]) -> Bool {
        if isBlock(value) { return !more.contains { $0.utf8.first == 0x2D } }
        let v = plain(value), under = more.filter { !isSilent($0) }
        guard let c = v.first else { return true }
        if "\"'[{".contains(c) {
            let all = Array(([value] + under.map { trim($0) }).joined(separator: " "))
            guard let end = closing(all, 0) else { return false }
            let rest = all[(end + 1)...].drop { $0 == " " || $0 == "\t" }
            return rest.isEmpty || rest.first == "#"
        }
        // `&a` and `!t` name the map or list under them.
        if c == "&" || c == "!" { return true }
        return !under.contains { l in l.utf8.first == 0x2D || key(trim(l)) != nil }
    }

    // MARK: Values

    /// The text of a scalar over one or more lines, on one.
    static func text(_ value: String, _ more: [String]) -> String {
        let under = more.filter { !isSilent($0) }.map { trim($0) }
        if isBlock(value) { return oneLine(under.joined(separator: " ")) }
        // A quoted text may hold ` #`, a plain one ends there.
        let quoted = value.hasPrefix("\"") || value.hasPrefix("'") || plain(value).isEmpty && (under.first?.hasPrefix("\"") == true || under.first?.hasPrefix("'") == true)
        let parts = [quoted ? value : plain(value)] + (quoted ? under : under.map(plain))
        return oneLine(FrontmatterParser.unquote(plain(parts.filter { !$0.isEmpty && !$0.hasPrefix("#") }.joined(separator: " "))))
    }

    private static func oneLine(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ") }

    /// A list, however it is written; `a, b` is one too.
    static func list(_ value: String, _ more: [String]) -> [String] {
        let v = plain(value), under = more.filter { !isSilent($0) }.map { trim($0) }
        if v.isEmpty {
            return under.filter { $0.hasPrefix("-") }.map { FrontmatterParser.unquote(plain(trim($0.dropFirst()))) }
        }
        let c = Array(([value] + under).joined(separator: " "))
        let inner = c[0] == "[" ? closing(c, 0).map { Array(c[1..<$0]) } ?? Array(c.dropFirst()) : Array(v)
        var items: [String] = [], start = 0, i = 0
        while i < inner.count {
            if "\"'[{".contains(inner[i]), inner[start..<i].allSatisfy({ $0 == " " }), let e = closing(inner, i) { i = e }
            else if inner[i] == "," { items.append(String(inner[start..<i])); start = i + 1 }
            i += 1
        }
        items.append(String(inner[start...]))
        return items.map { FrontmatterParser.unquote(trim($0)) }.filter { !$0.isEmpty }
    }
}
