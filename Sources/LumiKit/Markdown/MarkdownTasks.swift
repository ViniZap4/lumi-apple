import Foundation

/// GFM task markers (`- [ ]` / `- [x]`) in markdown source: where they
/// are and the single-character edit that toggles one. Mirrors the web
/// client's `taskMarkers` / `taskToggle` so every client counts tasks
/// the same way (document order, fenced code skipped) — the reader's
/// N-th checkbox is the N-th marker here.
public enum MarkdownTasks {
    private static let taskLine = try! NSRegularExpression(
        pattern: "^(\\s*(?:>\\s*)*(?:[-*+]|\\d{1,9}[.)])\\s+)\\[([^\\[\\]\\r\\n\\x{10000}-\\x{10FFFF}])([!?*])?\\](?=\\s|$)"
    )
    private static let fence = try! NSRegularExpression(pattern: "^\\s{0,3}(`{3,}|~{3,})")

    /// Per line: inside a fenced code block (fence lines included).
    public static func codeLines(_ lines: [String]) -> [Bool] {
        var out: [Bool] = []
        out.reserveCapacity(lines.count)
        var open: String?
        for line in lines {
            let ns = line as NSString
            let m = fence.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            let run = m.map { ns.substring(with: $0.range(at: 1)) }
            if let f = open {
                out.append(true)
                if let run, run.first == f.first, run.count >= f.count { open = nil }
            } else if let run {
                open = run
                out.append(true)
            } else {
                out.append(false)
            }
        }
        return out
    }

    /// One task marker in source: where its status character is, the
    /// marker itself and its 0-based line.
    public struct Located: Equatable, Sendable {
        /// UTF-16 offset of the status character (after `[`).
        public var offset: Int
        public var marker: TaskStatusText.Marker
        public var line: Int
    }

    /// Every task marker (any status, compound markers included; LFM 1.3
    /// §3.4), in document order.
    public static func located(in src: String) -> [Located] {
        var out: [Located] = []
        let lines = src.components(separatedBy: "\n")
        let code = codeLines(lines)
        var offset = 0
        for (i, line) in lines.enumerated() {
            let ns = line as NSString
            if !code[i], let m = taskLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                let mod = m.range(at: 3).location == NSNotFound ? "" : ns.substring(with: m.range(at: 3))
                out.append(Located(offset: offset + m.range(at: 1).length + 1,
                                   marker: .init(symbol: ns.substring(with: m.range(at: 2)), modifier: mod), line: i))
            }
            offset += ns.length + 1
        }
        return out
    }

    /// UTF-16 offsets of the character inside each task marker, in
    /// document order.
    public static func markers(in src: String) -> [Int] { located(in: src).map(\.offset) }

    /// The ranged edit (one UTF-16 unit) that advances task `index` to its
    /// `next` status in `set` (`[ ]` ⇄ `[x]` under the defaults; the
    /// modifier stays), or nil when there is no such task or the status
    /// does not move.
    public static func toggle(in src: String, index: Int, statuses set: StatusSet = .default) -> TextEdit? {
        let all = located(in: src)
        guard index >= 0, index < all.count else { return nil }
        let t = all[index]
        let next = set.of(GS(t.marker.symbol)).next.str
        guard next != t.marker.symbol, !next.isEmpty else { return nil }
        return TextEdit(location: t.offset, length: t.marker.symbol.utf16.count, replacement: next)
    }
}

/// A task as the reader drew it: its source line, word for word, and which
/// one it is among the lines that read the same. A click carries this and
/// not a number: the text may hold `- [ ]` where none is drawn (an HTML
/// comment or block, indented code), and it may have changed since.
public struct DrawnTask: Sendable, Hashable {
    public var line: String
    /// 0-based, among the `copies` equal lines of the text.
    public var nth: Int
    public var copies: Int

    public init(line: String, nth: Int = 0, copies: Int = 1) {
        self.line = line
        self.nth = nth
        self.copies = copies
    }
}

public extension MarkdownTasks {
    /// The line prefix up to the `[` of an item's marker, with every quote
    /// and list marker around it (`> - `, `- - `, `1. - `).
    private static let itemHead = try! NSRegularExpression(
        pattern: "^(?:\\s|>|(?:[-*+]|\\d{1,9}[.)])(?=\\s))*(?:[-*+]|\\d{1,9}[.)])\\s+(?=\\[[^\\[\\]\\r\\n])")

    private static func lines(_ text: String) -> [String] { (text as NSString).components(separatedBy: "\n") }

    private static func same(_ a: String, _ b: String) -> Bool {
        // `\r\n` in the file, `\n` in what the parser read.
        func bare(_ s: String) -> Substring.UTF16View { (s.hasSuffix("\r") ? s.dropLast() : s[...]).utf16 }
        return bare(a).elementsEqual(bare(b))
    }

    /// The tasks drawn from `source` whose items start at `at` (0-based
    /// lines, in the drawn order).
    static func drawn(at: [Int], in source: String) -> [DrawnTask] {
        guard !at.isEmpty else { return [] }
        let all = lines(source)
        let wanted = Set(at.filter(all.indices.contains).map { all[$0] })
        var places: [String: [Int]] = [:]
        for (i, l) in all.enumerated() where wanted.contains(l) { places[l, default: []].append(i) }
        return at.map { i in
            guard all.indices.contains(i), let p = places[all[i]], let n = p.firstIndex(of: i) else { return DrawnTask(line: "", copies: 0) }
            return DrawnTask(line: all[i], nth: n, copies: p.count)
        }
    }

    /// The UTF-16 offset of the status character of `task` in `text` as it
    /// is now; nil when the line is not there any more, or there are more or
    /// fewer lines like it than when it was drawn. Nothing is guessed.
    static func offset(of task: DrawnTask, in text: String) -> Int? {
        var at = 0
        var starts: [Int] = []
        for l in lines(text) {
            if same(l, task.line) { starts.append(at) }
            at += (l as NSString).length + 1
        }
        guard starts.count == task.copies, starts.indices.contains(task.nth),
              let m = itemHead.firstMatch(in: task.line, range: NSRange(location: 0, length: (task.line as NSString).length)) else { return nil }
        return starts[task.nth] + m.range.length + 1
    }

    /// The task whose line holds the UTF-16 `offset` of `text`.
    static func drawn(offset: Int, in text: String) -> DrawnTask? {
        var end = 0
        for (i, l) in lines(text).enumerated() {
            end += (l as NSString).length + 1
            if offset < end { return drawn(at: [i], in: text).first }
        }
        return nil
    }
}

/// Small text helpers shared by the reader and the editor chrome.
public enum MarkdownText {
    /// Words: runs of letters / digits in any script, so `**bold**`, `#`
    /// and list markers don't count (web `countWords`).
    public static func wordCount(_ text: String) -> Int {
        var n = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let props = scalar.properties
            let isWordStart = props.isAlphabetic || props.numericType != nil
            if inWord {
                if isWordStart || scalar == "'" || scalar == "\u{2019}" || scalar == "_" || scalar == "-" { continue }
                inWord = false
            } else if isWordStart {
                inWord = true
                n += 1
            }
        }
        return n
    }

    /// Reading time in whole minutes (≈230 wpm), at least 1 for any text.
    public static func readingMinutes(words: Int, wpm: Int = 230) -> Int {
        words <= 0 ? 0 : max(1, Int((Double(words) / Double(wpm)).rounded()))
    }

    /// Whether the body opens with a level-1 heading equal to `title`
    /// (ignoring case, spacing, emphasis marks and closing `#`s) — the
    /// reader then skips its own title so it isn't printed twice.
    public static func startsWithTitle(_ src: String, title: String) -> Bool {
        let want = normTitle(title)
        guard !want.isEmpty else { return false }
        let body = src.hasPrefix("\u{FEFF}") ? String(src.dropFirst()) : src
        guard let first = body.split(separator: "\n", omittingEmptySubsequences: false)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return false }
        var line = Substring(first)
        var lead = 0
        while line.first == " ", lead < 3 { line = line.dropFirst(); lead += 1 }
        guard line.first == "#" else { return false }
        line = line.dropFirst()
        guard let sp = line.first, sp == " " || sp == "\t" else { return false }
        var text = line.trimmingCharacters(in: .whitespaces)
        // Closing `#`s (`# Title ##`).
        if let r = text.range(of: "[ \\t]+#+$", options: .regularExpression) { text.removeSubrange(r) }
        return normTitle(text) == want
    }

    private static func normTitle(_ s: String) -> String {
        s.filter { !"*_`~".contains($0) }
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .lowercased()
    }

    /// Heading slug (`h-` prefixed, like the web's anchors).
    public static func slug(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var out = ""
        var pendingDash = false
        for ch in folded {
            if ch.isLetter || ch.isNumber {
                if pendingDash, !out.isEmpty { out.append("-") }
                pendingDash = false
                out.append(ch)
            } else if ch.isWhitespace || ch == "-" {
                pendingDash = true
            }
            if out.count >= 64 { break }
        }
        return "h-" + (out.isEmpty ? "section" : out)
    }
}
