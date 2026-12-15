import Foundation

// The panel body reads first (SPEC-QUADRO-VIVO §11 "Reading first",
// SPEC-KEYMAP §4.13, `change: PANELREAD`): the issue panel and the card
// panel show the note rendered by the reader (no caret, no raw markdown,
// no editor mounted; links follow and checkboxes cycle with one click),
// and only an explicit entry (`e` / `Enter` / `i` / `a` on the body row,
// a double-click, the pencil) mounts the live editor. `Esc` in the
// editor's idle Normal reads again (`panel.body.read`). A first `# H1`
// equal to the title is the panel's own title: Reading leaves it out
// (the editor still shows it; the file never changes).

/// What the panel body shows.
public enum PanelBodyMode: Equatable, Sendable {
    /// The note rendered (every time a panel shows a note or a card).
    case reading
    /// The note's live editor.
    case editing
}

/// How an entry opens the editor (`project.item.edit` `mode`).
public enum PanelEntryMode: String, Equatable, Sendable {
    /// vim Normal (`e`, `Enter`, the pencil, a double-click).
    case normal
    /// vim Insert before the caret character (`i`).
    case insert
    /// vim Insert after the caret character (`a`).
    case append
}

/// Where the editor puts its caret as it takes the keyboard.
public struct PanelCaretRequest: Equatable, Sendable {
    /// UTF-16 in the editor's text (the note's editable window); nil =
    /// keep the editor's caret (it was already open).
    public var offset: Int?
    /// A double-click or a remembered caret: exactly there. Otherwise the
    /// landing character (vim off: the caret goes just after it).
    public var exact: Bool
    public var mode: PanelEntryMode

    public init(offset: Int?, exact: Bool, mode: PanelEntryMode = .normal) {
        self.offset = offset
        self.exact = exact
        self.mode = mode
    }
}

/// Where a double-click landed in the rendered body: the top-level block
/// (its first source line, 0-based, and the next block's, exclusive), the
/// clicked word with how many times it occurs earlier in that block, and
/// the clicked character's place in the word.
public struct PanelClickSpot: Equatable, Sendable {
    public var line: Int
    public var endLine: Int?
    public var word: String
    public var occurrence: Int
    public var inWord: Int

    public init(line: Int, endLine: Int? = nil, word: String, occurrence: Int = 0, inWord: Int = 0) {
        self.line = line
        self.endLine = endLine
        self.word = word
        self.occurrence = occurrence
        self.inWord = inWord
    }
}

public enum PanelReading {
    /// The text Reading renders from the editor's text (`shown`): when its
    /// first block is an H1 equal to `title` (`hidden`), that heading goes,
    /// with the blank lines after it. `cut` is the UTF-16 length removed
    /// from the front: an offset in `text` is `offset + cut` in `shown`.
    public static func text(_ shown: String, title: String) -> (text: String, cut: Int) {
        guard let h = hidden(shown, title: title) else { return (shown, 0) }
        let lines = Lines(shown)
        var e = h.upperBound
        while e < lines.count, lines.isBlank(e) { e += 1 }
        let cut = e < lines.count ? lines.start(e) : lines.length
        return ((shown as NSString).substring(from: cut), cut)
    }

    /// The first block's line range when it is an H1 whose text equals the
    /// title (an ATX `# …` line, or one setext line with its `===`), else
    /// nil. Shared vectors `spec/vectors/panelread` (Go `panelread.Title`).
    public static func hidden(_ body: String, title: String) -> Range<Int>? {
        guard !fold(title).isEmpty else { return nil }
        let lines = Lines(body)
        guard let i = lines.firstNonBlank(from: 0) else { return nil }
        let l = lines.text(i)
        if let m = Re.atxH1.firstMatch(in: l, range: NSRange(location: 0, length: (l as NSString).length)) {
            let g = m.range(at: 1)
            let raw = g.location == NSNotFound ? "" : (l as NSString).substring(with: g)
            return sameTitle(raw, title) ? i..<(i + 1) : nil
        }
        if i + 1 < lines.count, Re.matches(Re.setextH1, lines.text(i + 1)), !Re.matches(Re.blockStart, l), sameTitle(l, title) {
            return i..<(i + 2)
        }
        return nil
    }

    /// The landing character of a keyboard entry with no remembered caret
    /// (UTF-16 in `body`): the last character of the first paragraph after
    /// a hidden title (headings, lists, quotes, tables, rules, fences, `$$`
    /// math, HTML blocks and `![[embed]]` lines are skipped); with no
    /// paragraph, the last character of the first non-blank line after it;
    /// nothing after the title, the body's last non-space character; an
    /// empty body, 0. Go `panelread.Landing`.
    public static func landing(_ body: String, title: String) -> Int {
        let lines = Lines(body)
        let h = hidden(body, title: title)
        var first: Int?
        var k = h?.upperBound ?? 0
        while k < lines.count {
            defer { k += 1 }
            let l = lines.text(k)
            if lines.isBlank(k) { continue }
            if first == nil { first = k }
            if let m = Re.fence.firstMatch(in: l, range: NSRange(location: 0, length: (l as NSString).length)) {
                let mark = String((l as NSString).substring(with: m.range(at: 1)).prefix(3))
                k += 1
                while k < lines.count, !lines.text(k).drop(while: { $0 == " " }).hasPrefix(mark) { k += 1 }
                continue
            }
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("$$") {
                if !(t.utf16.count > 4 && t.hasSuffix("$$")) {
                    k += 1
                    while k < lines.count, !lines.text(k).contains("$$") { k += 1 }
                }
                continue
            }
            if l.drop(while: { $0 == " " }).hasPrefix("<") {
                while k + 1 < lines.count, !lines.isBlank(k + 1) { k += 1 }
                continue
            }
            if Re.matches(Re.blockStart, l) { continue }
            var e = k
            while e + 1 < lines.count, !lines.isBlank(e + 1), !Re.matches(Re.blockStart, lines.text(e + 1)),
                  !Re.matches(Re.setextAny, lines.text(e + 1)) { e += 1 }
            if e + 1 < lines.count, Re.matches(Re.setextAny, lines.text(e + 1)) {
                // a setext heading, not a paragraph
                k = e + 1
                continue
            }
            return lines.lastChar(e)
        }
        if let first { return lines.lastChar(first) }
        if h != nil {
            let ns = body as NSString
            var e = ns.length
            while e > 0, let u = UnicodeScalar(ns.character(at: e - 1)), CharacterSet.whitespacesAndNewlines.contains(u) { e -= 1 }
            guard e > 0 else { return 0 }
            if e >= 2, (0xDC00...0xDFFF).contains(ns.character(at: e - 1)) { return e - 2 }
            return e - 1
        }
        return 0
    }

    /// The UTF-16 offset in `text` (the text Reading parsed) of a
    /// double-clicked spot: the clicked character inside the
    /// `occurrence`-th match of its word in the block's lines, else the
    /// start of the block's first source line.
    public static func offset(of spot: PanelClickSpot, in text: String) -> Int {
        let lines = Lines(text)
        let lo = spot.line < lines.count ? lines.start(spot.line) : lines.length
        let hi: Int = {
            guard let e = spot.endLine, e < lines.count else { return lines.length }
            return max(lo, lines.start(e))
        }()
        let ns = text as NSString
        let word = spot.word.trimmingCharacters(in: .whitespacesAndNewlines)
        if !word.isEmpty, hi > lo {
            // text Reading never shows (a link's destination, an aliased
            // wikilink's target, a comment) holds no clicked word: matches
            // there are not counted, so the n-th one is the rendered n-th
            let block = NSRange(location: lo, length: hi - lo)
            let unseen = Re.hiddenSource.matches(in: text, range: block).map(\.range)
            var found: [Int] = []
            var from = lo
            while from < hi {
                let r = ns.range(of: word, options: [], range: NSRange(location: from, length: hi - from))
                guard r.location != NSNotFound else { break }
                if !unseen.contains(where: { NSLocationInRange(r.location, $0) }) { found.append(r.location) }
                from = r.location + max(1, r.length)
            }
            if !found.isEmpty {
                let at = found[min(max(0, spot.occurrence), found.count - 1)]
                return at + min(max(0, spot.inWord), max(0, (word as NSString).length - 1))
            }
        }
        return min(lo, ns.length)
    }

    // MARK: lines and blocks

    /// The title comparison form: whitespace runs collapsed, trimmed,
    /// lower-cased (not locale-aware). Go `panelread.Fold`.
    static func fold(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    /// A heading's plain text: a closing `#` run (after a space or tab, or
    /// the whole content) removed, links and wikilinks reduced to their
    /// visible text, `*`, backticks, `~~` and `==` dropped (`_` stays).
    static func headingText(_ raw: String) -> String {
        var s = Re.replace(Re.closing, raw, "")
        s = Re.replace(Re.wikilink, s) { g in g[2].isEmpty ? g[1] : g[2] }
        s = Re.replace(Re.mdlink, s, "$1")
        return Re.replace(Re.markup, s, "")
    }

    static func sameTitle(_ heading: String, _ title: String) -> Bool {
        let t = fold(title)
        return !t.isEmpty && fold(headingText(heading)) == t
    }

    /// The reference's patterns (Go `panelread`).
    enum Re {
        static func make(_ p: String) -> NSRegularExpression {
            // swiftlint:disable:next force_try
            try! NSRegularExpression(pattern: p)
        }
        static let atxH1 = make(#"^ {0,3}#(?:[ \t]+(.*?))?[ \t]*$"#)
        static let closing = make(#"(?:^|[ \t]+)#+[ \t]*$"#)
        static let setextH1 = make(#"^ {0,3}=+[ \t]*$"#)
        static let setextAny = make(#"^ {0,3}(?:=+|-+)[ \t]*$"#)
        static let wikilink = make(#"!?\[\[([^\]|]*)(?:\|([^\]]*))?\]\]"#)
        static let mdlink = make(#"!?\[([^\]]*)\]\([^)]*\)"#)
        static let markup = make(#"\*|`|~~|=="#)
        static let blockStart = make(#"^ {0,3}(?:#{1,6}(?:[ \t]|$)|[-*+][ \t]|\d{1,9}[.)][ \t]|>|```|~~~|\||<|\$\$|!\[\[|(?:-[ \t]*){3,}$|(?:\*[ \t]*){3,}$|(?:_[ \t]*){3,}$)"#)
        /// Source Reading does not render as text.
        static let hiddenSource = make(#"\]\([^)]*\)|\[\[[^\]|]*\||<!--[\s\S]*?-->"#)
        static let fence = make(#"^ {0,3}(```+|~~~+)"#)

        static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
            re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
        }
        static func replace(_ re: NSRegularExpression, _ s: String, _ template: String) -> String {
            re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        static func replace(_ re: NSRegularExpression, _ s: String, _ f: ([String]) -> String) -> String {
            let ns = s as NSString
            var out = ""
            var at = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
                let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
                out += f(groups)
                at = NSMaxRange(m.range)
            }
            return out + ns.substring(from: at)
        }
    }

    /// Lines of a text with their UTF-16 starts.
    struct Lines {
        let ns: NSString
        let starts: [Int]
        init(_ s: String) {
            ns = s as NSString
            var st = [0]
            for i in 0..<ns.length where ns.character(at: i) == 10 { st.append(i + 1) }
            starts = st
        }
        var count: Int { starts.count }
        var length: Int { ns.length }
        func start(_ i: Int) -> Int { starts[i] }
        /// End of line `i`, before its `\n`.
        func end(_ i: Int) -> Int { i + 1 < starts.count ? starts[i + 1] - 1 : ns.length }
        func text(_ i: Int) -> String {
            var s = ns.substring(with: NSRange(location: start(i), length: end(i) - start(i)))
            if s.hasSuffix("\r") { s.removeLast() }
            return s
        }
        func isBlank(_ i: Int) -> Bool { text(i).trimmingCharacters(in: .whitespaces).isEmpty }
        func indent(_ i: Int) -> Int { text(i).prefix(while: { $0 == " " }).count }
        func firstNonBlank(from: Int) -> Int? {
            var i = from
            while i < count { if !isBlank(i) { return i }; i += 1 }
            return nil
        }
        /// The last non-blank character of line `i` (UTF-16).
        func lastChar(_ i: Int) -> Int {
            var e = end(i)
            while e > start(i), let u = UnicodeScalar(ns.character(at: e - 1)), u == " " || u == "\t" || u == "\r" { e -= 1 }
            guard e > start(i) else { return start(i) }
            // a surrogate pair is one character
            if e - 2 >= start(i), (0xDC00...0xDFFF).contains(ns.character(at: e - 1)) { return e - 2 }
            return e - 1
        }
    }
}

/// What a window key in the panel's live editor did (§3.2, N2).
public enum PanelEditorMove: Equatable, Sendable {
    /// Consumed; the editor keeps the keyboard (a refusal, no pane there).
    case stay
    /// The keyboard left the editor (to the board or a neighbour pane).
    case leave
}
