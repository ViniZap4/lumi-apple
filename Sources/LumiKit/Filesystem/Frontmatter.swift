import Foundation

/// What lumi reads of a note's header: id, title, created_at, updated_at and
/// tags (the Go domain.Note's). For showing the note only: the header itself
/// is `NoteHeader`, and nothing is written from here.
public struct Frontmatter: Sendable, Hashable {
    public var id: String?
    public var title: String?
    public var createdAt: Date?
    public var updatedAt: Date?
    public var tags: [String]

    public init(id: String? = nil, title: String? = nil, createdAt: Date? = nil, updatedAt: Date? = nil, tags: [String] = []) {
        (self.id, self.title, self.createdAt, self.updatedAt, self.tags) = (id, title, createdAt, updatedAt, tags)
    }
}

public enum FrontmatterParser {
    /// What a file's header says, and its body.
    public static func split(_ source: String) -> (frontmatter: Frontmatter, body: String) {
        let (header, body) = NoteHeader.split(source)
        return (parse(header), body)
    }

    /// Only keys at the start of a line are the note's; under another key
    /// they are that one's.
    static func parse(_ header: NoteHeader) -> Frontmatter {
        var fm = Frontmatter()
        for e in header.entries {
            func text() -> String? {
                let t = YAMLLine.text(e.value, e.more)
                return t.isEmpty && YAMLLine.plain(e.value).isEmpty ? nil : t
            }
            switch e.key {
            // `- x` under it is a list, no title.
            case "title": fm.title = e.more.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") } && YAMLLine.plain(e.value).isEmpty ? nil : text()
            case "id": fm.id = text()
            case "created_at": fm.createdAt = text().flatMap(parseDate)
            case "updated_at": fm.updatedAt = text().flatMap(parseDate)
            case "tags": fm.tags = YAMLLine.list(e.value, e.more)
            default: break
            }
        }
        return fm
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

    /// The text of a quoted scalar, a comment after it left out; anything
    /// else as it is.
    static func unquote(_ s: String) -> String {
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

    /// A day alone is its first hour here.
    private static func parseDate(_ v: String) -> Date? {
        for fraction in [true, false] {
            if let d = try? Date(v, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: fraction)) { return d }
        }
        return v.utf8.count == 10 ? try? Date(v, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) : nil
    }
}
