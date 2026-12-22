import Foundation

/// Note frontmatter, parsed from the YAML block at the top of a markdown file.
/// Mirrors the Go domain.Note frontmatter shape: id, title, created_at,
/// updated_at, tags. We parse a minimal flat YAML by hand (matches the project
/// convention of not pulling a YAML library for simple key/value blocks).
///
/// `unknownLines` carries lines from the original frontmatter that we did not
/// parse into typed fields, so a load → save roundtrip preserves user-defined
/// keys verbatim.
public struct Frontmatter: Sendable, Hashable {
    public var id: String?
    public var title: String?
    public var createdAt: Date?
    public var updatedAt: Date?
    public var tags: [String]

    /// Lines from the source frontmatter that didn't match a known key. Stored
    /// in the order they appeared, including indented list-item continuations.
    public var unknownLines: [String]

    /// The title's lines as the file has them, and what they say: a save
    /// that does not change the title does not rewrite it.
    var titleSource: (lines: [String], title: String)? {
        get { titleLines.isEmpty ? nil : (titleLines, titleRead) }
        set { (titleLines, titleRead) = newValue.map { ($0.lines, $0.title) } ?? ([], "") }
    }
    private var titleLines: [String] = []
    private var titleRead = ""

    public init(
        id: String? = nil,
        title: String? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        tags: [String] = [],
        unknownLines: [String] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tags = tags
        self.unknownLines = unknownLines
    }

    /// Whether any frontmatter content (typed fields or unknown lines) is set.
    public var isEmpty: Bool {
        id == nil && title == nil && createdAt == nil && updatedAt == nil
            && tags.isEmpty && unknownLines.isEmpty
    }
}

public enum FrontmatterParser {
    /// Split a markdown source into frontmatter and body. If no frontmatter is
    /// present (no leading `---`), returns an empty Frontmatter and the
    /// original string as body.
    public static func split(_ source: String) -> (frontmatter: Frontmatter, body: String) {
        let openers: [String] = ["---\n", "---\r\n"]
        var rest: Substring?
        for opener in openers where source.hasPrefix(opener) {
            rest = source.dropFirst(opener.count)
            break
        }
        guard let rest else {
            return (Frontmatter(), source)
        }

        let closers: [String] = ["\n---\n", "\n---\r\n", "\n---"]
        var endIndex: String.Index?
        var afterIndex: String.Index?
        for closer in closers {
            if let range = rest.range(of: closer) {
                endIndex = range.lowerBound
                afterIndex = range.upperBound
                break
            }
        }
        guard let endIndex, let afterIndex else {
            return (Frontmatter(), source)
        }

        let yamlBlock = String(rest[..<endIndex])
        let body = String(rest[afterIndex...])
        return (parse(yamlBlock), body)
    }

    static func parse(_ yaml: String) -> Frontmatter {
        var fm = Frontmatter()
        var pendingListKey: String?
        var pendingList: [String] = []
        var pendingUnknownKey: String?
        var pendingUnknownItems: [String] = []

        func flushList() {
            if let key = pendingListKey {
                if key == "tags" { fm.tags = pendingList }
                pendingListKey = nil
                pendingList = []
            }
            if let key = pendingUnknownKey {
                fm.unknownLines.append("\(key):")
                fm.unknownLines.append(contentsOf: pendingUnknownItems)
                pendingUnknownKey = nil
                pendingUnknownItems = []
            }
        }

        let lines = yaml.components(separatedBy: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        var next = 0
        while next < lines.count {
            let line = lines[next]
            next += 1
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }

            if line.hasPrefix("- ") || line.hasPrefix("  - ") {
                let trimmed = line.drop(while: { $0 == " " }).dropFirst(2)
                let value = unquote(String(trimmed).trimmingCharacters(in: .whitespaces))
                if pendingListKey != nil {
                    pendingList.append(value)
                } else if pendingUnknownKey != nil {
                    // Keys lumi does not model round-trip byte-for-byte: an
                    // unquoted `- [[x]]` is a nested YAML list, so dropping
                    // the quotes of `- "[[x]]"` broke `projects` (LUMI-246).
                    pendingUnknownItems.append(line)
                } else {
                    fm.unknownLines.append(line)
                }
                continue
            }
            flushList()

            guard let colon = line.firstIndex(of: ":") else {
                fm.unknownLines.append(line)
                continue
            }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)

            if key == "title" {
                let end = valueEnd(lines, after: next - 1, until: lines.count)
                let more = lines[next..<end].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if !value.isEmpty || more.first.map({ !$0.hasPrefix("- ") }) == true {
                    let title = titleText(value, more)
                    (fm.title, fm.titleSource) = (title, (Array(lines[(next - 1)..<end]), title))
                    next = end
                    continue
                }
            }

            if value.isEmpty {
                if key == "tags" {
                    pendingListKey = key
                } else {
                    pendingUnknownKey = key
                }
                continue
            }

            switch key {
            case "id": fm.id = unquote(value)
            case "created_at": fm.createdAt = parseDate(value)
            case "updated_at": fm.updatedAt = parseDate(value)
            case "tags": fm.tags = parseInlineList(value)
            default:
                fm.unknownLines.append(line)
            }
        }
        flushList()
        return fm
    }

    /// Render a frontmatter block including the `---` fences. If the
    /// frontmatter is fully empty, returns an empty string so the file body
    /// stands alone.
    public static func serialize(_ fm: Frontmatter) -> String {
        if fm.isEmpty { return "" }
        var out = "---\n"
        if let id = fm.id { out += "id: \(escapeIfNeeded(id))\n" }
        if let title = fm.title {
            if let s = fm.titleSource, s.title == title {
                out += s.lines.joined(separator: "\n") + "\n"
            } else {
                out += "title: \(Ops.isTypedYAML(GS(title)) ? quoted(title) : escapeIfNeeded(title))\n"
            }
        }
        if let createdAt = fm.createdAt { out += "created_at: \(formatDate(createdAt))\n" }
        if let updatedAt = fm.updatedAt { out += "updated_at: \(formatDate(updatedAt))\n" }
        if !fm.tags.isEmpty {
            out += "tags:\n"
            for tag in fm.tags {
                out += "  - \(escapeIfNeeded(tag))\n"
            }
        }
        for line in fm.unknownLines {
            out += line + "\n"
        }
        out += "---\n"
        return out
    }

    /// Local-timezone ISO 8601 string. Matches the format used by the Go TUI
    /// and server (e.g. `2026-02-16T11:00:00-03:00`). Per-call instantiation
    /// keeps us Sendable-clean under Swift 6.
    public static func formatDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone.current
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// Where the value of the key at line `i` ends: its indented lines go
    /// with it, and the blank ones between them.
    static func valueEnd(_ lines: [String], after i: Int, until end: Int) -> Int {
        var last = i
        for j in (i + 1)..<max(end, i + 1) {
            if lines[j].allSatisfy(\.isWhitespace) { continue }
            guard lines[j].first == " " || lines[j].first == "\t" else { break }
            last = j
        }
        return last + 1
    }

    /// A title is one line, however the file writes it.
    private static func titleText(_ value: String, _ more: [String]) -> String {
        let block = value.range(of: #"^[|>][-+0-9]*([ \t]+#.*)?$"#, options: .regularExpression) != nil
        let text = block ? more.joined(separator: " ") : unquote(([value] + more).filter { !$0.isEmpty }.joined(separator: " "))
        return text.components(separatedBy: .newlines).joined(separator: " ")
    }

    /// The text of a quoted scalar, a comment after it left out; anything
    /// else as it is.
    private static func unquote(_ s: String) -> String {
        guard let q = s.first, q == "\"" || q == "'" else { return s }
        var out = "", rest = s.dropFirst()
        while let c = rest.popFirst() {
            if c == q {
                if q == "'", rest.first == q {
                    out.append(q)
                    rest.removeFirst()
                    continue
                }
                let after = rest.drop { $0 == " " || $0 == "\t" }
                return after.isEmpty || after.first == "#" && after.startIndex > rest.startIndex ? out : s
            }
            if c == "\\", q == "\"" { out += escape(&rest) } else { out.append(c) }
        }
        return s
    }

    private static let escapes: [Character: String] = [
        "0": "\0", "a": "\u{7}", "b": "\u{8}", "t": "\t", "\t": "\t", "n": "\n", "v": "\u{B}", "f": "\u{C}", "r": "\r", "e": "\u{1B}",
        " ": " ", "\"": "\"", "/": "/", "\\": "\\", "N": "\u{85}", "_": "\u{A0}", "L": "\u{2028}", "P": "\u{2029}",
    ]

    /// What the YAML escape at the start of `s`, after its `\`, stands for.
    /// One YAML does not have stays as it is written.
    private static func escape(_ s: inout Substring) -> String {
        func hex(_ t: Substring) -> UInt32? {
            guard let n = ["x": 2, "u": 4, "U": 8][t.first ?? " "] else { return nil }
            let d = t.dropFirst().prefix(n)
            return d.count == n && d.allSatisfy(\.isHexDigit) ? UInt32(d, radix: 16) : nil
        }
        guard let c = s.first else { return "\\" }
        if let v = hex(s) {
            let size = c == "x" ? 3 : c == "u" ? 5 : 9
            if let u = Unicode.Scalar(v) {
                s = s.dropFirst(size)
                return String(u)
            }
            // JSON writers give one character as two halves.
            let low = s.dropFirst(size)
            if (0xD800..<0xDC00).contains(v), low.hasPrefix("\\u"), let w = hex(low.dropFirst()), (0xDC00..<0xE000).contains(w),
               let u = Unicode.Scalar(0x10000 + (v - 0xD800) << 10 + (w - 0xDC00)) {
                s = low.dropFirst(6)
                return String(u)
            }
        }
        s.removeFirst()
        return escapes[c] ?? "\\" + String(c)
    }

    /// Characters a scalar holds only as an escape.
    private static func isControl(_ u: Unicode.Scalar) -> Bool { u.value < 0x20 || (0x7F...0x9F).contains(u.value) || u.value == 0x2028 || u.value == 0x2029 }

    /// A double-quoted scalar on one line; `unquote` gives `s` back.
    static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\", "\"": out += "\\" + String(u)
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default: out += isControl(u) ? String(format: "\\u%04x", u.value) : String(u)
            }
        }
        return out + "\""
    }

    private static func escapeIfNeeded(_ s: String) -> String {
        let indicators: Set<Character> = ["[", "{", "*", "&", "!", "|", ">", "'", "\"", "%", "@", "`", "-", "?", ","]
        if s.contains(":") || s.contains("#") || s.hasPrefix(" ") || s.hasSuffix(" ")
            || s.first.map(indicators.contains) == true || s.unicodeScalars.contains(where: isControl) {
            return quoted(s)
        }
        return s
    }

    private static func parseInlineList(_ value: String) -> [String] {
        var v = value
        if v.hasPrefix("[") && v.hasSuffix("]") {
            v = String(v.dropFirst().dropLast())
        }
        return v.split(separator: ",")
            .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }

    private static func parseDate(_ value: String) -> Date? {
        let v = unquote(value)
        let withFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let d = try? Date(v, strategy: withFractional) { return d }
        let plain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        return try? Date(v, strategy: plain)
    }
}
