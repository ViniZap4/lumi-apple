import Foundation

/// One spelling of a word in a note, with its occurrences (first-seen order).
public struct WordCount: Sendable, Hashable {
    public var spelling: String
    public var count: Int

    public init(_ spelling: String, _ count: Int) {
        self.spelling = spelling
        self.count = count
    }
}

/// A word group (case-insensitive): occurrences and its most-used
/// spelling (ties → the first seen).
public struct WordStat: Sendable, Hashable {
    public var count: Int
    public var spelling: String

    public init(count: Int, spelling: String) {
        self.count = count
        self.spelling = spelling
    }
}

/// Words grouped by lowercase, looked up by folded prefix (binary search
/// over the folded keys) — Suggestions v2 "Words".
public struct WordTable: Sendable, Hashable {
    /// Lowercase group → stat.
    public private(set) var stats: [String: WordStat] = [:]
    /// (folded UTF-8, lowercase group), sorted by the folded bytes.
    private var keys: [[UInt8]] = []
    private var groups: [String] = []

    /// Distinct groups kept per book.
    public static let bookCap = 20_000

    public static let empty = WordTable()

    public init() {}

    /// From notes' ordered word counts; once `cap` groups exist, new
    /// words are ignored.
    public init<S: Sequence>(notes: S, cap: Int = WordTable.bookCap) where S.Element == [WordCount] {
        var order: [String: [(String, Int)]] = [:]
        var totals: [String: Int] = [:]
        for note in notes {
            for w in note {
                let g = w.spelling.lowercased()
                if totals[g] == nil {
                    guard totals.count < cap else { continue }
                    totals[g] = 0
                }
                totals[g, default: 0] += w.count
                if let i = order[g]?.firstIndex(where: { $0.0 == w.spelling }) {
                    order[g]![i].1 += w.count
                } else {
                    order[g, default: []].append((w.spelling, w.count))
                }
            }
        }
        var stats: [String: WordStat] = [:]
        for (g, total) in totals {
            var best = order[g]![0]
            for s in order[g]! where s.1 > best.1 { best = s }
            stats[g] = WordStat(count: total, spelling: best.0)
        }
        self.stats = stats
        let pairs = stats.keys.map { (Array(SuggestProviders.vfold($0).utf8), $0) }
            .sorted { $0.0 != $1.0 ? $0.0.lexicographicallyPrecedes($1.0) : $0.1 < $1.1 }
        self.keys = pairs.map(\.0)
        self.groups = pairs.map(\.1)
    }

    public var count: Int { stats.count }

    /// Groups whose folded word starts with `foldedPrefix`.
    public func withPrefix(_ foldedPrefix: String) -> [(group: String, stat: WordStat)] {
        let p = Array(foldedPrefix.utf8)
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid].lexicographicallyPrecedes(p) { lo = mid + 1 } else { hi = mid }
        }
        var out: [(String, WordStat)] = []
        var i = lo
        while i < keys.count, keys[i].starts(with: p) {
            if let s = stats[groups[i]] { out.append((groups[i], s)) }
            i += 1
        }
        return out
    }
}

/// Word scan of a note (background only): frontmatter, fenced code, code
/// spans, URLs, link destinations and `<…>` left out.
public enum SuggestWordScan {
    public static let minLength = 5
    public static let maxLength = 40
    /// Distinct spellings kept per note.
    public static let noteCap = 4_000

    private static let wordRE = try! NSRegularExpression(pattern: #"[\p{L}\p{N}][\p{L}\p{M}\p{N}_-]*"#)
    private static let skipRE = try! NSRegularExpression(
        pattern: #"`+[^`\n]*?`+|[A-Za-z][A-Za-z0-9+.-]*://\S+|\]\([^)\n]*\)|<[^>\n]*>"#)
    private static let fenceRE = try! NSRegularExpression(pattern: #"^\s{0,3}(`{3,}|~{3,})"#)

    public static func words(_ text: String, skipLine: Int = -1) -> [WordCount] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.hasSuffix("\r") ? String($0.dropLast()) : String($0)
        }
        return words(lines: lines, skipLine: skipLine)
    }

    static func words(lines: [String], skipLine: Int = -1) -> [WordCount] {
        var out: [WordCount] = []
        var index: [String: Int] = [:]
        var start = 0
        if lines.first.map({ $0.trimmingCharacters(in: .whitespaces) == "---" }) == true {
            for i in 1..<max(1, lines.count) {
                let l = lines[i].trimmingCharacters(in: .whitespaces)
                if l == "---" || l == "..." { start = i + 1; break }
            }
        }
        var fence: String?
        for i in start..<max(start, lines.count) {
            let raw = lines[i]
            let ns = raw as NSString
            if let m = fenceRE.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let f = ns.substring(with: m.range(at: 1))
                if let open = fence {
                    if f.first == open.first, f.count >= open.count, raw.trimmingCharacters(in: .whitespaces) == f { fence = nil }
                } else {
                    fence = f
                }
                continue
            }
            if fence != nil || i == skipLine || raw.isEmpty { continue }
            let clean = NSMutableString(string: raw)
            for m in skipRE.matches(in: raw, range: NSRange(location: 0, length: ns.length)).reversed() {
                clean.replaceCharacters(in: m.range, with: " ")
            }
            let cs = clean as String
            for m in wordRE.matches(in: cs, range: NSRange(location: 0, length: clean.length)) {
                var w = clean.substring(with: m.range)
                while let l = w.last, l == "-" || l == "_" { w.removeLast() }
                w = w.precomposedStringWithCanonicalMapping
                let n = w.unicodeScalars.count
                guard n >= minLength, n <= maxLength, w.unicodeScalars.contains(where: { $0.properties.isAlphabetic }) else { continue }
                if let k = index[w] {
                    out[k].count += 1
                } else if out.count < noteCap {
                    index[w] = out.count
                    out.append(WordCount(w, 1))
                }
            }
        }
        return out
    }
}

/// The word ending at the caret, completed from words already used.
public enum SuggestWordsProvider {
    public static let minPrefix = 3
    public static let maxItems = 8

    static func isRunScalar(_ u: Unicode.Scalar) -> Bool {
        u == "_" || u == "-" || SuggestProviders.isLMN(u)
    }

    /// The prefix at the caret (the run of letters / marks / digits /
    /// `-` `_` ending there, leading `-` `_` removed) and the character
    /// before the run; nil when the caret is inside a word.
    static func prefix(_ before: String, after: String) -> (prefix: String, preceding: Unicode.Scalar?, runStart: Int)? {
        if let next = after.unicodeScalars.first, isRunScalar(next) { return nil }
        let scalars = Array(before.unicodeScalars)
        var i = scalars.count
        while i > 0, isRunScalar(scalars[i - 1]) { i -= 1 }
        guard i < scalars.count else { return nil }
        let preceding = i > 0 ? scalars[i - 1] : nil
        let runStart = i
        while i < scalars.count, scalars[i] == "-" || scalars[i] == "_" { i += 1 }
        var s = String.UnicodeScalarView()
        s.append(contentsOf: scalars[i...])
        return (String(s), preceding, runStart)
    }

    /// Cheap gate for `SuggestInput.make`.
    static func prefixLength(_ before: String, after: String) -> Int {
        prefix(before, after: after)?.prefix.precomposedStringWithCanonicalMapping.unicodeScalars.count ?? 0
    }
}

extension SuggestProviders {
    /// Words: ≥ 3 characters typed at the caret, not after `# / \ @ : .`,
    /// not in a URL token. Open-note count, then book count, then
    /// shorter, then folded order; max 8; detail = book count.
    static func words(_ inp: SuggestInput, _ idx: SuggestIndexView) -> SuggestResult? {
        guard let p = SuggestWordsProvider.prefix(inp.before, after: inp.after) else { return nil }
        let typed = p.prefix
        let typedLen = typed.precomposedStringWithCanonicalMapping.unicodeScalars.count
        guard typedLen >= SuggestWordsProvider.minPrefix else { return nil }
        if let c = p.preceding, "#/\\@:.".unicodeScalars.contains(c) { return nil }
        // The whitespace-delimited token holding it: never a URL.
        let scalars = Array(inp.before.unicodeScalars)
        var t = p.runStart
        while t > 0, !scalars[t - 1].properties.isWhitespace { t -= 1 }
        var token = String.UnicodeScalarView()
        token.append(contentsOf: scalars[t...])
        if String(token).contains("://") { return nil }

        let fp = vfold(typed)
        struct Cand { var group: String; var open: Int; var book: Int; var spelling: String; var length: Int; var folded: String }
        var cands: [String: Cand] = [:]
        for (g, s) in idx.openWords.withPrefix(fp) {
            let len = s.spelling.unicodeScalars.count
            guard len >= typedLen + 2 else { continue }
            cands[g] = Cand(group: g, open: s.count, book: s.count, spelling: s.spelling, length: len, folded: vfold(g))
        }
        for (g, s) in idx.index.words.withPrefix(fp) {
            let len = s.spelling.unicodeScalars.count
            guard len >= typedLen + 2 else { continue }
            if var c = cands[g] {
                // The book count includes the open note; its spelling wins.
                c.book = max(c.open, s.count)
                c.spelling = s.spelling
                cands[g] = c
            } else {
                cands[g] = Cand(group: g, open: 0, book: s.count, spelling: s.spelling, length: len, folded: vfold(g))
            }
        }
        guard !cands.isEmpty else { return nil }
        let ranked = cands.values.sorted { a, b in
            if a.open != b.open { return a.open > b.open }
            if a.book != b.book { return a.book > b.book }
            if a.length != b.length { return a.length < b.length }
            return Array(a.folded.unicodeScalars.map(\.value)).lexicographicallyPrecedes(b.folded.unicodeScalars.map(\.value))
        }.prefix(SuggestWordsProvider.maxItems)
        let upper = typed.first?.isUppercase == true
        let items = ranked.map { c -> SuggestItem in
            let insert = upper ? (c.spelling.first.map { $0.uppercased() + c.spelling.dropFirst() } ?? c.spelling) : c.spelling
            return SuggestItem(kind: .word, label: c.spelling, detail: "\(c.book)×", insert: insert)
        }
        return SuggestResult(from: inp.pos - u16(typed), to: inp.pos, items: items)
    }
}
