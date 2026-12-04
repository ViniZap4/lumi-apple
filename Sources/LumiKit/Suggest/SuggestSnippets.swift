import Foundation

/// A `/query` snippet (Suggestions v2, `spec/vectors/suggest`). In
/// `body`, `$0` marks the caret, `{{date}}` / `{{time}}` the local clock.
public struct SuggestSnippet: Sendable, Hashable {
    public var keyword: String
    public var label: String
    public var aliases: [String]
    public var body: String
    /// Offered only when the `/` starts the line (after indentation,
    /// quote markers, a list marker and a task box).
    public var lineStart: Bool

    /// The providers run again after accept (`[[`, `![[`).
    public var reopen: Bool { keyword == "wikilink" || keyword == "image" }
}

extension SuggestProviders {
    /// Built-in snippets, in table order (verbatim from the vectors).
    public static var snippetList: [SuggestSnippet] { [
        SuggestSnippet(keyword: "table", label: L("shell.suggest.snippet.table"), aliases: ["tabela", "grid"],
                       body: "| Coluna 1 | Coluna 2 |\n| -------- | -------- |\n| $0         |          |", lineStart: true),
        SuggestSnippet(keyword: "callout", label: L("shell.suggest.snippet.callout"), aliases: ["destaque", "admonition"], body: "> [!note] $0", lineStart: true),
        SuggestSnippet(keyword: "code", label: L("shell.suggest.snippet.code"), aliases: ["codigo", "bloco", "fence"], body: "```$0\n\n```", lineStart: true),
        SuggestSnippet(keyword: "task", label: L("shell.suggest.snippet.task"), aliases: ["tarefa", "todo", "checkbox"], body: "- [ ] $0", lineStart: true),
        SuggestSnippet(keyword: "heading1", label: L("shell.suggest.snippet.heading1"), aliases: ["h1"], body: "# $0", lineStart: true),
        SuggestSnippet(keyword: "heading2", label: L("shell.suggest.snippet.heading2"), aliases: ["h2"], body: "## $0", lineStart: true),
        SuggestSnippet(keyword: "heading3", label: L("shell.suggest.snippet.heading3"), aliases: ["h3"], body: "### $0", lineStart: true),
        SuggestSnippet(keyword: "quote", label: L("shell.suggest.snippet.quote"), aliases: ["citacao", "blockquote"], body: "> $0", lineStart: true),
        SuggestSnippet(keyword: "divider", label: L("shell.suggest.snippet.divider"), aliases: ["hr", "linha", "separador"], body: "---\n$0", lineStart: true),
        SuggestSnippet(keyword: "link", label: L("shell.suggest.snippet.link"), aliases: [], body: "[$0]()", lineStart: false),
        SuggestSnippet(keyword: "wikilink", label: L("shell.suggest.snippet.wikilink"), aliases: ["nota", "wiki"], body: "[[$0", lineStart: false),
        SuggestSnippet(keyword: "image", label: L("shell.suggest.snippet.image"), aliases: ["imagem", "embed", "midia"], body: "![[$0", lineStart: false),
        SuggestSnippet(keyword: "date", label: L("shell.suggest.snippet.date"), aliases: ["data", "hoje", "today"], body: "{{date}}", lineStart: false),
        SuggestSnippet(keyword: "time", label: L("shell.suggest.snippet.time"), aliases: ["hora"], body: "{{time}}", lineStart: false),
        SuggestSnippet(keyword: "now", label: L("shell.suggest.snippet.now"), aliases: ["agora", "datetime"], body: "{{date}} {{time}}", lineStart: false),
        SuggestSnippet(keyword: "math", label: L("shell.suggest.snippet.math"), aliases: ["matematica", "latex", "formula"],
                       body: "$$\n$0\n$$", lineStart: true),
        SuggestSnippet(keyword: "mermaid", label: L("shell.suggest.snippet.mermaid"), aliases: ["diagrama"], body: "```mermaid\n$0\n```", lineStart: true),
        SuggestSnippet(keyword: "footnote", label: L("shell.suggest.snippet.footnote"), aliases: ["rodape"], body: "[^$0]", lineStart: false),
    ] }

    private static let snippetRE = re(#"(?:^|(?<=\s))/(\p{L}[\p{L}\p{M}\p{N}]*)$"#)
    private static let snippetBareRE = re(#"(?:^|(?<=\s))/$"#)
    /// Indentation, quote markers, indentation, list marker (+ task box).
    private static let lineStartRE = re(#"^([ \t]*)((?:>[ \t]?)*)([ \t]*)((?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)?$"#)
    private static let taskBoxRE = re(#"\[[ xX]\][ \t]+$"#)

    /// NFD, combining marks dropped, lowercase (the vectors' fold).
    public static func vfold(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars {
            switch u.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: continue
            default: out.append(u)
            }
        }
        return String(out).lowercased()
    }

    static func isLMN(_ u: Unicode.Scalar) -> Bool {
        let p = u.properties
        switch p.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return p.isAlphabetic || p.numericType != nil
        }
    }

    /// Whether the text before a `/` puts it at line start; the groups
    /// (indent, quotes, indent, list marker) when it does.
    static func lineStartGroups(_ lead: String) -> [String]? {
        guard let m = match(lineStartRE, lead) else { return nil }
        return (1...4).map { m[$0] ?? "" }
    }

    /// For the vectors' `at_line_start`: nil when `before` is no trigger.
    public static func snippetAtLineStart(_ before: String) -> Bool? {
        guard let m = match(snippetRE, before), let q = m[1] else { return nil }
        let bns = before as NSString
        return lineStartGroups(bns.substring(to: bns.length - u16(q) - 1)) != nil
    }

    static func snippetClock(_ now: Date) -> (date: String, time: String) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        let d = f.string(from: now)
        f.dateFormat = "HH:mm"
        return (d, f.string(from: now))
    }

    /// The text a snippet body inserts and its caret (UTF-16 offset into
    /// it). Lines 2… start with `continuation`, trimmed on an empty line
    /// that does not hold the caret.
    public static func expand(_ body: String, continuation: String?, now: Date) -> (insert: String, caret: Int) {
        let clock = snippetClock(now)
        let filled = body.replacingOccurrences(of: "{{date}}", with: clock.date).replacingOccurrences(of: "{{time}}", with: clock.time)
        var lines = filled.components(separatedBy: "\n")
        if let cont = continuation, lines.count > 1 {
            var trimmed = cont
            while let last = trimmed.last, last == " " || last == "\t" { trimmed.removeLast() }
            for i in 1..<lines.count {
                lines[i] = (lines[i].isEmpty ? trimmed : cont) + lines[i]
            }
        }
        let ns = lines.joined(separator: "\n") as NSString
        let mark = ns.range(of: "$0")
        guard mark.location != NSNotFound else { return (ns as String, ns.length) }
        return (ns.replacingCharacters(in: mark, with: ""), mark.location)
    }

    /// Tier of `query` against a snippet's keys: 0 prefix, 1 substring,
    /// 2 subsequence; nil when none.
    static func snippetTier(_ q: String, _ s: SuggestSnippet) -> Int? {
        let keys = [s.keyword, vfold(s.label)] + s.aliases
        if keys.contains(where: { $0.hasPrefix(q) }) { return 0 }
        if keys.contains(where: { $0.contains(q) }) { return 1 }
        func subseq(_ k: String) -> Bool {
            var it = k.unicodeScalars.makeIterator()
            outer: for u in q.unicodeScalars {
                while let c = it.next() { if c == u { continue outer } }
                return false
            }
            return true
        }
        return keys.contains(where: subseq) ? 2 : nil
    }

    /// `/query` → snippets, one ranged edit replacing `/query`.
    static func snippets(_ inp: SuggestInput, now: Date, bareSlash: Bool = false) -> SuggestResult? {
        if let next = inp.after.unicodeScalars.first, isLMN(next) { return nil }
        let q: String
        if let m = match(snippetRE, inp.before), let query = m[1] {
            q = query
        } else if inp.explicit || bareSlash, match(snippetBareRE, inp.before) != nil {
            q = ""
        } else {
            return nil
        }
        let bns = inp.before as NSString
        let groups = lineStartGroups(bns.substring(to: bns.length - u16(q) - 1))
        let fq = vfold(q)
        var ranked: [(SuggestSnippet, Int, Int)] = []
        for (i, s) in snippetList.enumerated() {
            if s.lineStart, groups == nil { continue }
            var s = s
            if s.keyword == "task", let g = groups, !g[3].isEmpty {
                // After a list marker: just the box; never after a box.
                if match(taskBoxRE, g[3]) != nil { continue }
                s.body = "[ ] $0"
            }
            if fq.isEmpty { ranked.append((s, 0, i)); continue }
            guard let tier = snippetTier(fq, s) else { continue }
            ranked.append((s, tier, i))
        }
        ranked.sort { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }
        let continuation = groups.map { $0[0] + $0[1] + $0[2] + String(repeating: " ", count: u16($0[3])) }
        let items = ranked.prefix(maxItems).map { s, _, _ -> SuggestItem in
            let e = expand(s.body, continuation: continuation, now: now)
            return SuggestItem(kind: .snippet, label: s.label, detail: s.keyword, insert: e.insert, caret: e.caret, reopen: s.reopen)
        }
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q) - 1, to: inp.pos, items: items)
    }

    /// Finish the innermost inline opener at the caret (one soft row).
    static func closers(_ inp: SuggestInput, _ opener: SuggestOpeners.Opener?) -> SuggestResult? {
        guard let item = closerItem(inp, opener) else { return nil }
        return SuggestResult(from: inp.pos, to: inp.pos, items: [item])
    }

    static func closerItem(_ inp: SuggestInput, _ opener: SuggestOpeners.Opener?) -> SuggestItem? {
        guard let o = opener, o.kind != .wiki, o.hasContent else { return nil }
        if let first = o.closer.first, inp.after.first == first { return nil }
        // The user is typing the closer by hand (`**bold*`).
        let closer = Array(o.closer)
        if closer.count > 1 {
            for n in 1..<closer.count where inp.before.hasSuffix(String(closer[0..<n])) { return nil }
        }
        let caret = o.kind == .label ? 2 : nil
        return SuggestItem(kind: .closer, label: L("shell.suggest.close", o.closer), detail: o.name, insert: o.closer,
                           caret: caret, reopen: o.kind == .label)
    }
}

/// The left-to-right scan of a line for unclosed inline openers (the
/// vectors' README, "Closers"): escapes, code spans, math, `<…>`, URLs
/// and closed pairs respected.
public enum SuggestOpeners {
    public enum Kind: Sendable, Hashable { case delimiter, code, math, label, dest, footnote, wiki }

    public struct Opener: Sendable, Hashable {
        public var kind: Kind
        /// What closes it (`**`, `` ` ``, `]()`, `)`, `]`, `]]`).
        public var closer: String
        /// pt-BR name for the popup detail.
        public var name: String
        /// A non-space character was typed after its marker.
        public var hasContent: Bool
    }

    private static let fenceRE = try! NSRegularExpression(pattern: #"^\s{0,3}(`{3,}|~{3,})"#)
    private static let taskSpotRE = try! NSRegularExpression(pattern: #"^\s*(>\s?)*\s*([-*+]|\d{1,9}[.)])\s+$"#)

    static func name(_ kind: Kind, _ marker: String) -> String {
        switch kind {
        case .code: return L("shell.suggest.opener.code")
        case .math: return L("shell.suggest.opener.math")
        case .label, .dest, .wiki: return L("shell.suggest.opener.link")
        case .footnote: return L("shell.suggest.opener.footnote")
        case .delimiter:
            switch marker {
            case "**", "__": return L("shell.suggest.opener.bold")
            case "*", "_": return L("shell.suggest.opener.italic")
            case "==": return L("shell.suggest.opener.mark")
            default: return L("shell.suggest.opener.strike")
            }
        }
    }

    /// The innermost opener still open at the end of `line`, or nil.
    public static func innermost(_ line: String) -> Opener? {
        let ns = line as NSString
        if fenceRE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil { return nil }
        let c = Array(line)
        var stack: [(kind: Kind, marker: String, end: Int)] = []
        func isLD(_ ch: Character?) -> Bool { ch.map { $0.isLetter || $0.isNumber } ?? false }
        func isAsciiDigit(_ ch: Character?) -> Bool { ch.map { $0.isASCII && $0.isNumber } ?? false }
        func popTo(_ k: Int) { stack.removeSubrange(k...) }
        func urlEnd(at i: Int) -> Int? {
            guard c[i].isASCII, c[i].isLetter, !isLD(i > 0 ? c[i - 1] : nil) else { return nil }
            var j = i + 1
            while j < c.count, c[j].isASCII, c[j].isLetter || c[j].isNumber || "+.-".contains(c[j]) { j += 1 }
            guard j + 2 < c.count + 0, c[j] == ":", j + 2 < c.count, c[j + 1] == "/", c[j + 2] == "/" else { return nil }
            var k = j + 3
            while k < c.count, !c[k].isWhitespace { k += 1 }
            return k
        }
        var i = 0
        scan: while i < c.count {
            let ch = c[i]
            let next: Character? = i + 1 < c.count ? c[i + 1] : nil
            if ch == "\\" { i += 2; continue }
            if let top = stack.last, top.kind == .dest {
                if ch == ")" { stack.removeLast() }
                i += 1
                continue
            }
            switch ch {
            case "`":
                var r = 0
                while i + r < c.count, c[i + r] == "`" { r += 1 }
                var j = i + r
                while j < c.count {
                    if c[j] == "`" {
                        var m = 0
                        while j + m < c.count, c[j + m] == "`" { m += 1 }
                        if m == r { i = j + m; continue scan }
                        j += m
                    } else {
                        j += 1
                    }
                }
                stack.append((.code, String(repeating: "`", count: r), i + r))
                break scan
            case "$":
                var r = 0
                while i + r < c.count, c[i + r] == "$" { r += 1 }
                if r >= 2 { i += r; continue }
                guard let n = next, !n.isWhitespace, !isAsciiDigit(n) else { i += 1; continue }
                var j = i + 1
                while j < c.count {
                    if c[j] == "\\" { j += 2; continue }
                    if c[j] == "$", !c[j - 1].isWhitespace, !isAsciiDigit(j + 1 < c.count ? c[j + 1] : nil) {
                        i = j + 1
                        continue scan
                    }
                    j += 1
                }
                stack.append((.math, "$", i + 1))
                break scan
            case "<":
                if let close = c[(i + 1)...].firstIndex(of: ">") { i = close + 1 } else { i += 1 }
            case "[":
                if next == "[" {
                    stack.append((.wiki, "[[", i + 2))
                    i += 2
                } else if next == "^" {
                    stack.append((.footnote, "[^", i + 2))
                    i += 2
                } else {
                    let lead = String(c[0..<i])
                    let spot = taskSpotRE.firstMatch(in: lead, range: NSRange(location: 0, length: (lead as NSString).length)) != nil
                    if spot, c.count - (i + 1) <= 1 { i += 1; continue }
                    stack.append((.label, "[", i + 1))
                    i += 1
                }
            case "]":
                if next == "]", let k = stack.lastIndex(where: { $0.kind == .wiki }) {
                    popTo(k)
                    i += 2
                    continue
                }
                if let k = stack.lastIndex(where: { $0.kind == .label || $0.kind == .footnote }) {
                    let wasLabel = stack[k].kind == .label
                    popTo(k)
                    if wasLabel, next == "(" {
                        stack.append((.dest, "](", i + 2))
                        i += 2
                        continue
                    }
                }
                i += 1
            case "*", "_", "=", "~":
                var r = 0
                while i + r < c.count, c[i + r] == ch { r += 1 }
                let tokens: [String]
                switch ch {
                case "=", "~": tokens = r == 2 ? [String(repeating: ch, count: 2)] : []
                default:
                    switch r {
                    case 1, 2: tokens = [String(repeating: ch, count: r)]
                    case 3: tokens = [String(repeating: ch, count: 2), String(ch)]
                    default: tokens = []
                    }
                }
                defer { i += r }
                guard !tokens.isEmpty else { continue }
                let prev: Character? = i > 0 ? c[i - 1] : nil
                let after: Character? = i + r < c.count ? c[i + r] : nil
                var canClose = prev.map { !$0.isWhitespace } ?? false
                var canOpen = after.map { !$0.isWhitespace } ?? false
                if ch == "_" {
                    if isLD(after) { canClose = false }
                    if isLD(prev) { canOpen = false }
                }
                var closed = false
                if canClose {
                    for t in tokens.reversed() {
                        if let k = stack.lastIndex(where: { $0.kind == .delimiter && $0.marker == t }) {
                            popTo(k)
                            closed = true
                        }
                    }
                }
                if !closed, canOpen {
                    for t in tokens { stack.append((.delimiter, t, i + r)) }
                }
            default:
                if let end = urlEnd(at: i) { i = end } else { i += 1 }
            }
        }
        guard let top = stack.last else { return nil }
        let content = top.end < c.count ? c[top.end...].contains { !$0.isWhitespace } : false
        let closer: String
        switch top.kind {
        case .delimiter, .code: closer = top.marker
        case .math: closer = "$"
        case .label: closer = "]()"
        case .dest: closer = ")"
        case .footnote: closer = "]"
        case .wiki: closer = "]]"
        }
        return Opener(kind: top.kind, closer: closer, name: name(top.kind, top.marker), hasContent: content)
    }
}
