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
        // Over the bytes, not the characters: a break is never part of a
        // longer sequence, and a large note is scanned while someone types.
        var text = text
        let skip = hasBOM ? 3 : 0
        text.withUTF8 { b in
            var start = skip, i = skip
            func line(to end: Int) { lines.append(String(decoding: b[start..<end], as: UTF8.self)) }
            while i < b.count {
                let c = b[i]
                guard c == 0x0A || c == 0x0D else { i += 1; continue }
                line(to: i)
                let crlf = c == 0x0D && i + 1 < b.count && b[i + 1] == 0x0A
                ends.append(crlf ? "\r\n" : c == 0x0A ? "\n" : "\r")
                i += crlf ? 2 : 1
                start = i
            }
            line(to: b.count)
            ends.append("")
        }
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

    /// The file with `new` lines: the unchanged ones keep their ending,
    /// everything else takes `ending`.
    public func text(with new: [String]) -> String {
        let most = min(lines.count, new.count)
        var head = 0
        while head < most, lines[head] == new[head] { head += 1 }
        var tail = 0
        while tail < most - head, lines[lines.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let own = ending
        let kept = middle(new, head: head, tail: tail)
        var out = hasBOM ? "\u{FEFF}" : ""
        for (i, l) in new.enumerated() {
            out += l
            guard i < new.count - 1 else { break }
            var end = own
            if i < head { end = ends[i] } else if i >= new.count - tail { end = ends[lines.count - (new.count - i)] }
            else if let from = kept[i] { end = ends[from] }
            out += end.isEmpty ? own : end
        }
        return out
    }

    /// Unchanged lines between the first and the last change: where each
    /// one was. Only a file with more than one kind of ending needs it.
    private func middle(_ new: [String], head: Int, tail: Int) -> [Int: Int] {
        let was = head..<(lines.count - tail), now = head..<(new.count - tail)
        guard !was.isEmpty, !now.isEmpty, Set(ends[was]).subtracting([""]).count > 1 || ends[was].contains(where: { !$0.isEmpty && $0 != ending }) else { return [:] }
        let d = Array(new[now]).difference(from: Array(lines[was]))
        var gone = Set<Int>(), come = Set<Int>()
        for c in d {
            switch c {
            case let .remove(i, _, _): gone.insert(i)
            case let .insert(i, _, _): come.insert(i)
            }
        }
        let a = was.indices.filter { !gone.contains($0 - head) }, b = now.indices.filter { !come.contains($0 - head) }
        return Dictionary(uniqueKeysWithValues: zip(b, a))
    }
}
