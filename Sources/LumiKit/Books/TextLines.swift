import Foundation

/// A text file as lines, for edits that must not touch what they did not
/// change. Swift's `split(separator: "\n")` never splits "\r\n" (it is one
/// `Character`), so a file with Windows line endings would read as a single
/// line. This splits `\n`, `\r\n` and `\r`, drops a leading BOM from the
/// lines, and writes both back.
public struct TextLines: Sendable, Equatable {
    /// The lines, without endings. A final newline gives a last empty line.
    public private(set) var lines: [String] = []
    /// What ended each line ("" for the last one).
    private var ends: [String] = []
    public let hasBOM: Bool

    public init(_ text: String) {
        hasBOM = text.unicodeScalars.first == "\u{FEFF}"
        var cur = ""
        for c in hasBOM ? String(text.unicodeScalars.dropFirst()) : text {
            if Self.isBreak(c) {
                lines.append(cur)
                ends.append(String(c))
                cur = ""
            } else {
                cur.append(c)
            }
        }
        lines.append(cur)
        ends.append("")
    }

    static func isBreak(_ c: Character) -> Bool { c == "\n" || c == "\r\n" || c == "\r" }

    /// The lines of `text`, endings and BOM dropped.
    public static func split(_ text: String) -> [String] { TextLines(text).lines }

    /// The ending new lines take: the file's most used one, `\n` when it
    /// has none.
    public var ending: String {
        var best = "\n", most = 0
        for e in ["\n", "\r\n", "\r"] {
            let n = ends.count { $0 == e }
            if n > most { (best, most) = (e, n) }
        }
        return best
    }

    /// The file with `new` lines: the unchanged head and tail keep their
    /// bytes, everything else takes `ending`.
    public func text(with new: [String]) -> String {
        let most = min(lines.count, new.count)
        var head = 0
        while head < most, lines[head] == new[head] { head += 1 }
        var tail = 0
        while tail < most - head, lines[lines.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let own = ending
        var out = hasBOM ? "\u{FEFF}" : ""
        for (i, l) in new.enumerated() {
            out += l
            guard i < new.count - 1 else { break }
            var end = own
            if i < head { end = ends[i] } else if i >= new.count - tail { end = ends[lines.count - (new.count - i)] }
            out += end.isEmpty ? own : end
        }
        return out
    }
}
