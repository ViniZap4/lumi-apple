import Foundation

/// The cursor context a provider sees (SPEC-PARTE2 §13): the current
/// line around the caret plus a few structural flags. Built from the
/// text in O(line) — the fence / frontmatter scan from the top only runs
/// when the line holds a trigger character.
public struct SuggestInput: Sendable, Hashable {
    /// Line text before / after the caret (UTF-16 based substrings).
    public var before: String
    public var after: String
    /// Caret, UTF-16 offset in the document.
    public var pos: Int
    /// Caret in fenced code (not its opening line) or a code span.
    public var inCode: Bool
    /// This line closes a fence (no language there).
    public var closingFence: Bool
    /// Caret inside a fenced block (`inCode` is also set); false for a
    /// code span, which a closer may still finish.
    public var inFence: Bool = false
    /// Inside the leading frontmatter: the block's lines above the caret
    /// line (after the opening `---`); nil outside.
    public var fmAbove: [String]?
    /// Ctrl-Space: empty queries also list.
    public var explicit: Bool

    public init(before: String, after: String, pos: Int, inCode: Bool = false, closingFence: Bool = false,
                fmAbove: [String]? = nil, explicit: Bool = false) {
        self.before = before
        self.after = after
        self.pos = pos
        self.inCode = inCode
        self.closingFence = closingFence
        self.fmAbove = fmAbove
        self.explicit = explicit
    }

    /// Longest line prefix examined.
    static let maxPrefix = 400

    /// The context at `caret` (UTF-16) in `text`; nil when no provider
    /// could claim it (no trigger character on the line).
    /// `openFence` answers "which fence is open above this line start"
    /// (the editor caches it between edits above the caret line); nil →
    /// scanned from the top.
    public static func make(text: NSString, caret: Int, explicit: Bool = false,
                            openFence fenceAt: ((Int) -> (UInt16, Int)?)? = nil) -> SuggestInput? {
        guard caret >= 0, caret <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        let from = max(line.location, caret - maxPrefix)
        let before = text.substring(with: NSRange(location: from, length: caret - from))
        let afterEnd = min(max(caret, contentsEnd), caret + maxPrefix)
        let after = text.substring(with: NSRange(location: caret, length: afterEnd - caret))
        var input = SuggestInput(before: before, after: after, pos: caret, explicit: explicit)

        if let fm = frontmatter(in: text), line.location >= fm.start, line.location < fm.close {
            let block = text.substring(with: NSRange(location: fm.start, length: line.location - fm.start))
            var above = block.components(separatedBy: "\n")
            if above.last == "" { above.removeLast() }
            input.fmAbove = above.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
            return input
        }
        // Cheap gate: a provider needs one of these on the line.
        let hasTrigger = explicit || before.contains("[") || before.contains("#")
            || before.contains("`") || before.contains("~") || before.contains("(")
            || before.contains("/") || before.contains("*") || before.contains("_") || before.contains("=")
            || before.contains("$") || SuggestWordsProvider.prefixLength(before, after: after) >= SuggestWordsProvider.minPrefix
        guard hasTrigger else { return nil }
        if before.utf16.filter({ $0 == 0x60 }).count % 2 == 1, !isFenceLine(before) { input.inCode = true }
        if (fenceAt?(line.location) ?? openFence(in: text, before: line.location)) != nil {
            if isFenceLine(before) { input.closingFence = true } else { input.inCode = true; input.inFence = true }
        }
        return input
    }

    static func isFenceLine(_ before: String) -> Bool {
        let t = before.drop { $0 == " " }
        guard before.count - t.count < 4, let c = t.first, c == "`" || c == "~" else { return false }
        return t.prefix { $0 == c }.count >= 3
    }

    /// Leading frontmatter: `start` = first YAML line, `close` = the
    /// closing `---` line's start, `end` = after it. Unclosed → nil.
    static func frontmatter(in text: NSString) -> (start: Int, close: Int, end: Int)? {
        guard text.hasPrefix("---\n") || text.hasPrefix("---\r\n") else { return nil }
        let start = NSMaxRange(text.lineRange(for: NSRange(location: 0, length: 0)))
        var pos = start
        var lines = 0
        while pos < text.length, lines < 500 {
            let line = text.lineRange(for: NSRange(location: pos, length: 0))
            let s = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if s == "---" || s == "..." { return (start, line.location, NSMaxRange(line)) }
            pos = NSMaxRange(line)
            lines += 1
        }
        return nil
    }

    /// The fence (char, length) still open at `offset` (a line start).
    public static func openFence(in text: NSString, before offset: Int) -> (UInt16, Int)? {
        var open: (UInt16, Int)?
        var pos = frontmatter(in: text).map { $0.end } ?? 0
        while pos < offset {
            let line = text.lineRange(for: NSRange(location: pos, length: 0))
            let end = NSMaxRange(line)
            var i = line.location, indent = 0
            while i < end, text.character(at: i) == 0x20, indent < 4 { i += 1; indent += 1 }
            if indent < 4, i < end {
                let c = text.character(at: i)
                if c == 0x60 || c == 0x7E {
                    var n = 0
                    while i + n < end, text.character(at: i + n) == c { n += 1 }
                    if n >= 3 {
                        if let o = open {
                            let rest = text.substring(with: NSRange(location: i + n, length: end - i - n))
                            if o.0 == c, n >= o.1, rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { open = nil }
                        } else {
                            open = (c, n)
                        }
                    }
                }
            }
            pos = max(end, pos + 1)
        }
        return open
    }
}
