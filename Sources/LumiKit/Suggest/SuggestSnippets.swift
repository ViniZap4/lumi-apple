import Foundation

/// A `/query` snippet (Suggestions v2 §A). `body` marks the caret with
/// `$0`; date / time bodies are computed at suggest time.
public struct SuggestSnippet: Sendable, Hashable {
    public enum Body: Sendable, Hashable {
        case text(String)
        case date, time, now
    }

    public var keyword: String
    public var label: String
    public var aliases: [String]
    public var body: Body
    /// Offered only when the `/` starts the line (after indentation,
    /// quote and list markers).
    public var lineStart: Bool
    /// The providers run again after accept (`[[`, `![[`).
    public var reopen: Bool = false
}

extension SuggestProviders {
    /// Built-in snippets, in display order.
    public static let snippetList: [SuggestSnippet] = [
        SuggestSnippet(keyword: "table", label: "Tabela", aliases: ["tabela", "grid"],
                       body: .text("| Coluna 1 | Coluna 2 |\n| --- | --- |\n| $0 |  |"), lineStart: true),
        SuggestSnippet(keyword: "callout", label: "Callout", aliases: ["nota", "aviso", "admonition"],
                       body: .text("> [!note] $0"), lineStart: true),
        SuggestSnippet(keyword: "code", label: "Bloco de código", aliases: ["codigo", "fence", "bloco"],
                       body: .text("```$0\n\n```"), lineStart: true),
        SuggestSnippet(keyword: "task", label: "Tarefa", aliases: ["tarefa", "todo", "checkbox"],
                       body: .text("- [ ] $0"), lineStart: true),
        SuggestSnippet(keyword: "heading1", label: "Título 1", aliases: ["h1", "titulo"], body: .text("# $0"), lineStart: true),
        SuggestSnippet(keyword: "heading2", label: "Título 2", aliases: ["h2", "titulo"], body: .text("## $0"), lineStart: true),
        SuggestSnippet(keyword: "heading3", label: "Título 3", aliases: ["h3", "titulo"], body: .text("### $0"), lineStart: true),
        SuggestSnippet(keyword: "quote", label: "Citação", aliases: ["citacao", "blockquote"], body: .text("> $0"), lineStart: true),
        SuggestSnippet(keyword: "divider", label: "Divisor", aliases: ["divisor", "hr", "linha"], body: .text("---\n$0"), lineStart: true),
        SuggestSnippet(keyword: "link", label: "Link", aliases: [], body: .text("[$0]()"), lineStart: false),
        SuggestSnippet(keyword: "wikilink", label: "Link para nota", aliases: ["nota", "wiki"], body: .text("[[$0"),
                       lineStart: false, reopen: true),
        SuggestSnippet(keyword: "image", label: "Imagem / embed", aliases: ["imagem", "embed", "midia"], body: .text("![[$0"),
                       lineStart: false, reopen: true),
        SuggestSnippet(keyword: "date", label: "Data de hoje", aliases: ["data", "hoje", "today"], body: .date, lineStart: false),
        SuggestSnippet(keyword: "time", label: "Hora", aliases: ["hora"], body: .time, lineStart: false),
        SuggestSnippet(keyword: "now", label: "Data e hora", aliases: ["agora"], body: .now, lineStart: false),
        SuggestSnippet(keyword: "math", label: "Bloco de matemática", aliases: ["matematica", "latex", "formula"],
                       body: .text("$$\n$0\n$$"), lineStart: true),
        SuggestSnippet(keyword: "mermaid", label: "Diagrama mermaid", aliases: ["diagrama"],
                       body: .text("```mermaid\n$0\n```"), lineStart: true),
        SuggestSnippet(keyword: "footnote", label: "Nota de rodapé", aliases: ["rodape"], body: .text("[^$0]"), lineStart: false),
    ]

    /// `/query` after whitespace or at the line start; a letter first.
    private static let snippetRE = re(#"(?:^|(?<=[ \t]))/(\p{L}[\p{L}\p{N}]*)?$"#)
    /// What may precede a line-start `/`: indentation, quote markers,
    /// one list marker (with its task box).
    private static let lineStartRE = re(#"^([ \t]*(?:>[ \t]*)*)((?:(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)?)$"#)

    static func snippetDate(_ body: SuggestSnippet.Body, _ now: Date) -> String? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        switch body {
        case .date: f.dateFormat = "yyyy-MM-dd"
        case .time: f.dateFormat = "HH:mm"
        case .now: f.dateFormat = "yyyy-MM-dd HH:mm"
        case .text: return nil
        }
        return f.string(from: now)
    }

    /// The text a snippet inserts and its caret (UTF-16 offset into it).
    /// Continuation lines start with `continuation`.
    public static func expand(_ snippet: SuggestSnippet, continuation: String, now: Date) -> (insert: String, caret: Int) {
        let raw: String
        if case let .text(t) = snippet.body { raw = t } else { raw = snippetDate(snippet.body, now) ?? "" }
        let body = continuation.isEmpty ? raw : raw.replacingOccurrences(of: "\n", with: "\n" + continuation)
        let ns = body as NSString
        let mark = ns.range(of: "$0")
        guard mark.location != NSNotFound else { return (body, ns.length) }
        return (ns.replacingCharacters(in: mark, with: ""), mark.location)
    }

    /// §A: `/query` → a snippet, one ranged edit replacing `/query`.
    static func snippets(_ inp: SuggestInput, now: Date) -> SuggestResult? {
        guard let m = match(snippetRE, inp.before) else { return nil }
        let q = m[1] ?? ""
        guard !q.isEmpty || inp.explicit else { return nil }
        let bns = inp.before as NSString
        let lead = bns.substring(to: bns.length - u16(q) - 1)
        let line = match(lineStartRE, lead)
        let atLineStart = line != nil
        // Continuation lines keep the indentation / quote prefix; a list
        // marker becomes spaces so the block stays inside the item.
        let continuation = line.map { ($0[1] ?? "") + String(repeating: " ", count: ($0[2] ?? "").count) } ?? ""
        let offered = snippetList.filter { atLineStart || !$0.lineStart }
        let items = rank(offered, fold(q)) { [fold($0.label), $0.keyword] + $0.aliases }.map { s -> SuggestItem in
            let e = expand(s, continuation: continuation, now: now)
            return SuggestItem(kind: .snippet, label: s.label, detail: s.keyword, insert: e.insert, caret: e.caret, reopen: s.reopen)
        }
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q) - 1, to: inp.pos, items: items)
    }

    /// §C: finish the innermost inline opener at the caret.
    static func closers(_ inp: SuggestInput, _ opener: SuggestOpeners.Opener?) -> SuggestResult? {
        guard let o = opener, o.kind != .wiki, o.hasContent, !SuggestInput.isFenceLine(inp.before) else { return nil }
        guard !inp.after.hasPrefix(o.closer) else { return nil }
        let item: SuggestItem
        switch o.kind {
        case .label:
            // `[texto` → `[texto]()`, caret in the destination; the
            // `[label](query` picker takes over there.
            guard !inp.after.hasPrefix("]") else { return nil }
            item = SuggestItem(kind: .closer, label: "Fechar ]()", detail: o.name, insert: "]()", caret: 2, reopen: true)
        default:
            item = SuggestItem(kind: .closer, label: "Fechar " + o.closer, detail: o.name, insert: o.closer)
        }
        return SuggestResult(from: inp.pos, to: inp.pos, items: [item])
    }
}

/// The left-to-right scan of a line for unclosed inline openers (§C):
/// escapes, code spans and already-closed pairs respected.
public enum SuggestOpeners {
    public enum Kind: Sendable, Hashable { case delimiter, code, label, dest, wiki }

    public struct Opener: Sendable, Hashable {
        public var kind: Kind
        /// The marker as typed (`**`, `` ` ``, `[`, `](`, `[[`).
        public var marker: String
        /// What closes it (`**`, `` ` ``, `]`, `)`, `]]`).
        public var closer: String
        /// pt-BR name for the popup detail.
        public var name: String
        /// A non-space character was typed after it.
        public var hasContent: Bool
    }

    static func name(_ marker: String) -> String {
        switch marker {
        case "**", "__": return "negrito"
        case "*", "_": return "itálico"
        case "==": return "marcado"
        case "~~": return "riscado"
        case "$": return "matemática"
        default: return "código"
        }
    }

    /// The innermost opener still open at the end of `line`, or nil.
    public static func innermost(_ line: String) -> Opener? {
        let c = Array(line)
        var stack: [(kind: Kind, marker: String, closer: String, start: Int)] = []
        var i = 0
        func isWord(_ ch: Character?) -> Bool { ch.map { $0.isLetter || $0.isNumber } ?? false }
        scan: while i < c.count {
            let ch = c[i]
            let next: Character? = i + 1 < c.count ? c[i + 1] : nil
            if let top = stack.last, top.kind == .dest {
                if ch == ")" { stack.removeLast() }
                i += 1
                continue
            }
            if let top = stack.last, top.kind == .wiki {
                if ch == "]", next == "]" { stack.removeLast(); i += 2 } else { i += 1 }
                continue
            }
            switch ch {
            case "\\":
                i += 2
            case "`":
                var n = 0
                while i + n < c.count, c[i + n] == "`" { n += 1 }
                // The matching run of exactly n backticks closes the span.
                var j = i + n
                var closedAt: Int?
                while j < c.count {
                    if c[j] == "`" {
                        var m = 0
                        while j + m < c.count, c[j + m] == "`" { m += 1 }
                        if m == n { closedAt = j + m; break }
                        j += m
                    } else {
                        j += 1
                    }
                }
                if let end = closedAt { i = end; continue }
                let marker = String(repeating: "`", count: n)
                stack.append((.code, marker, marker, i + n))
                break scan
            case "[":
                if next == "[" {
                    stack.append((.wiki, "[[", "]]", i + 2))
                    i += 2
                } else {
                    // `[^id` is a footnote, `[ ]` / `[x]` a task box.
                    if next != "^" { stack.append((.label, "[", "]", i + 1)) }
                    i += 1
                }
            case "]":
                if let k = stack.lastIndex(where: { $0.kind == .label }) {
                    stack.removeSubrange(k...)
                    if next == "(" {
                        stack.append((.dest, "](", ")", i + 2))
                        i += 2
                        continue
                    }
                }
                i += 1
            case "*", "_", "=", "~", "$":
                var run = 0
                while i + run < c.count, c[i + run] == ch { run += 1 }
                let take: Int
                switch ch {
                case "*", "_": take = run >= 2 ? 2 : 1
                case "=", "~":
                    guard run >= 2 else { i += run; continue scan }
                    take = 2
                default:
                    // `$$` is display math, not an inline opener.
                    guard run == 1 else { i += run; continue scan }
                    take = 1
                }
                let token = String(repeating: ch, count: take)
                if let k = stack.lastIndex(where: { $0.kind == .delimiter && $0.marker == token }) {
                    stack.removeSubrange(k...)
                    i += take
                    continue
                }
                let after: Character? = i + take < c.count ? c[i + take] : nil
                let prev: Character? = i > 0 ? c[i - 1] : nil
                var canOpen = after.map { !$0.isWhitespace } ?? true
                if ch == "_", isWord(prev) { canOpen = false }       // snake_case
                if ch == "$", after?.isNumber == true { canOpen = false } // $5
                if canOpen { stack.append((.delimiter, token, token, i + take)) }
                i += take
            default:
                i += 1
            }
        }
        guard let top = stack.last else { return nil }
        let content = top.start < c.count ? c[top.start...].contains { !$0.isWhitespace } : false
        let name: String
        switch top.kind {
        case .label, .dest, .wiki: name = "link"
        case .code: name = "código"
        case .delimiter: name = Self.name(top.marker)
        }
        return Opener(kind: top.kind, marker: top.marker, closer: top.closer, name: name, hasContent: content)
    }
}
