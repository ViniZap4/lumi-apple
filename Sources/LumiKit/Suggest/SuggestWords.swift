import Foundation

/// One word in a `WordTable`: occurrences and its most-used spelling.
public struct WordStat: Sendable, Hashable {
    public var count: Int
    public var spelling: String

    public init(count: Int, spelling: String) {
        self.count = count
        self.spelling = spelling
    }
}

/// Words keyed case- and accent-insensitively (`SuggestWordsProvider.key`),
/// with a sorted key list so a prefix lookup is a binary search, not a
/// walk over the book (Suggestions v2 §B).
public struct WordTable: Sendable, Hashable {
    public private(set) var stats: [String: WordStat] = [:]
    /// Keys sorted by their UTF-8 bytes (prefix ranges are contiguous).
    private var keys: [[UInt8]] = []

    /// Distinct words kept per book.
    public static let bookCap = 20_000

    public static let empty = WordTable()

    public init() {}

    /// From spelling → count. Beyond `cap` distinct words the most
    /// frequent are kept.
    public init(counts: [String: Int], cap: Int = WordTable.bookCap) {
        var byKey: [String: [String: Int]] = [:]
        for (w, n) in counts where n > 0 {
            byKey[SuggestWordsProvider.key(w), default: [:]][w, default: 0] += n
        }
        var stats: [String: WordStat] = [:]
        stats.reserveCapacity(byKey.count)
        for (k, spellings) in byKey {
            let total = spellings.values.reduce(0, +)
            let best = spellings.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }!.key
            stats[k] = WordStat(count: total, spelling: best)
        }
        if stats.count > cap {
            let kept = stats.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }.prefix(cap)
            stats = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        self.stats = stats
        self.keys = stats.keys.map { Array($0.utf8) }.sorted { $0.lexicographicallyPrecedes($1) }
    }

    public var count: Int { stats.count }

    /// Entries whose key starts with `prefix` (a key).
    public func withPrefix(_ prefix: String) -> [(key: String, stat: WordStat)] {
        let p = Array(prefix.utf8)
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid].lexicographicallyPrecedes(p) { lo = mid + 1 } else { hi = mid }
        }
        var out: [(String, WordStat)] = []
        var i = lo
        while i < keys.count, keys[i].starts(with: p) {
            let k = String(decoding: keys[i], as: UTF8.self)
            if let s = stats[k] { out.append((k, s)) }
            i += 1
        }
        return out
    }
}

/// Word scan of a note's prose (background only): fences, code spans,
/// URLs, link destinations, autolinks and frontmatter keys left out.
public enum SuggestWordScan {
    /// Shortest word indexed (the trigger needs 3 typed + 2 more).
    public static let minLength = SuggestWordsProvider.minPrefix + 2
    public static let maxLength = 40
    /// Distinct words kept per note.
    public static let noteCap = 4_000

    private static let wordRE = try! NSRegularExpression(pattern: #"[\p{L}\p{N}\p{M}](?:[\p{L}\p{N}\p{M}_-]*[\p{L}\p{N}\p{M}])?"#)
    /// Code spans, link destinations, autolinks / HTML, URLs.
    private static let skipRE = try! NSRegularExpression(
        pattern: #"`+[^`\n]*`+|\]\([^)\n]*\)|<[^>\n]*>|(?:[a-z][a-z0-9+.-]*://|www\.)\S+"#, options: .caseInsensitive)
    private static let fenceRE = try! NSRegularExpression(pattern: #"^\s{0,3}(`{3,}|~{3,})"#)
    private static let fmKeyRE = try! NSRegularExpression(pattern: #"^\s*-?\s*[A-Za-z_][\w-]*\s*:"#)

    public static func words(_ text: String, skipLine: Int = -1) -> [String: Int] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.hasSuffix("\r") ? String($0.dropLast()) : String($0)
        }
        return words(lines: lines, skipLine: skipLine)
    }

    static func words(lines: [String], skipLine: Int = -1) -> [String: Int] {
        var out: [String: Int] = [:]
        var fmEnd = 0
        if lines.first.map({ $0.trimmingCharacters(in: .whitespaces) == "---" }) == true {
            for i in 1..<max(1, lines.count) {
                let l = lines[i].trimmingCharacters(in: .whitespaces)
                if l == "---" || l == "..." { fmEnd = i + 1; break }
            }
        }
        var fence: String?
        for (i, raw) in lines.enumerated() {
            if i == 0, fmEnd > 0 { continue }
            if i < fmEnd {
                // Frontmatter: values only, never the keys.
                if i == fmEnd - 1 || i == skipLine { continue }
                let ns = raw as NSString
                let m = fmKeyRE.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length))
                add(m.map { ns.substring(from: NSMaxRange($0.range)) } ?? raw, to: &out)
                continue
            }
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
            if fence != nil || i == skipLine { continue }
            add(raw, to: &out)
            if out.count >= noteCap { break }
        }
        return out
    }

    private static func add(_ line: String, to out: inout [String: Int]) {
        guard !line.isEmpty else { return }
        let ns = NSMutableString(string: line)
        for m in skipRE.matches(in: line, range: NSRange(location: 0, length: ns.length)).reversed() {
            ns.replaceCharacters(in: m.range, with: " ")
        }
        let clean = ns as String
        let cns = ns as NSString
        for m in wordRE.matches(in: clean, range: NSRange(location: 0, length: cns.length)) {
            guard m.range.length >= minLength else { continue }
            let w = cns.substring(with: m.range)
            let n = w.count
            guard n >= minLength, n <= maxLength, w.unicodeScalars.contains(where: { $0.properties.isAlphabetic }) else { continue }
            if out[w] == nil, out.count >= noteCap { continue }
            out[w, default: 0] += 1
        }
    }
}

/// §B: the word under the caret completed from words already used.
public enum SuggestWordsProvider {
    /// Characters typed before words open.
    public static let minPrefix = 3
    public static let maxItems = 8

    /// Case- and accent-insensitive comparison key (NFC).
    public static func key(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    static func isWordScalar(_ u: Unicode.Scalar) -> Bool {
        let p = u.properties
        return p.isAlphabetic || p.numericType != nil || p.generalCategory == .nonspacingMark
            || p.generalCategory == .spacingMark || p.generalCategory == .enclosingMark
    }

    /// The word ending at the caret (letters / digits, `-` `_` inside);
    /// nil when the caret is inside a word or none is there.
    public static func prefix(_ before: String, after: String) -> String? {
        if let next = after.unicodeScalars.first, isWordScalar(next) || next == "_" { return nil }
        let scalars = Array(before.unicodeScalars)
        var i = scalars.count
        while i > 0, isWordScalar(scalars[i - 1]) || scalars[i - 1] == "-" || scalars[i - 1] == "_" { i -= 1 }
        // `-` / `_` only inside a word.
        while i < scalars.count, scalars[i] == "-" || scalars[i] == "_" { i += 1 }
        guard i < scalars.count, isWordScalar(scalars[scalars.count - 1]) else { return nil }
        var s = String.UnicodeScalarView()
        s.append(contentsOf: scalars[i...])
        return String(s)
    }

    /// Characters of the word ending at the caret (the input gate).
    static func prefixLength(_ before: String, after: String) -> Int {
        prefix(before, after: after)?.count ?? 0
    }

    static func capitalizedFirst(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.uppercased() + s.dropFirst()
    }
}

extension SuggestProviders {
    /// Words (§B): ≥ 3 characters typed, caret at the word's end, no other
    /// provider took it. Open-note frequency, then book, then shorter.
    static func words(_ inp: SuggestInput, _ idx: SuggestIndexView, opener: SuggestOpeners.Opener?) -> SuggestResult? {
        if let o = opener, o.kind == .wiki || o.kind == .dest || o.kind == .code { return nil }
        guard let typed = SuggestWordsProvider.prefix(inp.before, after: inp.after),
              typed.count >= SuggestWordsProvider.minPrefix else { return nil }
        let bns = inp.before as NSString
        let start = bns.substring(to: bns.length - u16(typed))
        // Tags, paths, escapes, footnotes and block ids are not prose words.
        if let c = start.last, "#/\\^@".contains(c) { return nil }
        // The non-space run holding the word: never a URL.
        let token = start.reversed().prefix { !$0.isWhitespace }
        let run = String(token.reversed())
        if run.contains("://") || run.lowercased().hasPrefix("www.") { return nil }

        let p = SuggestWordsProvider.key(typed)
        let minLen = typed.count + 2
        struct Cand { var key: String; var open: Int; var book: Int; var spelling: String; var spellingCount: Int; var length: Int }
        var cands: [String: Cand] = [:]
        for (k, s) in idx.openWords.withPrefix(p) where s.spelling.count >= minLen {
            cands[k] = Cand(key: k, open: s.count, book: 0, spelling: s.spelling, spellingCount: s.count, length: s.spelling.count)
        }
        for (k, s) in idx.index.words.withPrefix(p) where s.spelling.count >= minLen {
            if var c = cands[k] {
                c.book = s.count
                if s.count > c.spellingCount { c.spelling = s.spelling; c.spellingCount = s.count }
                cands[k] = c
            } else {
                cands[k] = Cand(key: k, open: 0, book: s.count, spelling: s.spelling, spellingCount: s.count, length: s.spelling.count)
            }
        }
        cands[p] = nil
        guard !cands.isEmpty else { return nil }
        let ranked = cands.values.sorted { a, b in
            if a.open != b.open { return a.open > b.open }
            if a.book != b.book { return a.book > b.book }
            if a.length != b.length { return a.length < b.length }
            return a.key < b.key
        }.prefix(SuggestWordsProvider.maxItems)
        let upper = typed.first?.isUppercase == true
        let items = ranked.map { c -> SuggestItem in
            let word = upper ? SuggestWordsProvider.capitalizedFirst(c.spelling) : c.spelling
            return SuggestItem(kind: .word, label: word, detail: "\(max(c.open, c.book))×", insert: word)
        }
        return SuggestResult(from: inp.pos - u16(typed), to: inp.pos, items: items)
    }
}
