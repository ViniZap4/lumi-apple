import Foundation

/// One row of the suggestion popup.
public struct SuggestItem: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case note, heading, block, media, tag, callout, lang, key
        /// Suggestions v2: `/query` snippets, words already used, closers.
        case snippet, word, closer

        /// Soft items (words, closers): only Tab / Ctrl-y accept them;
        /// Enter keeps making a new line (prose safety).
        public var isSoft: Bool { self == .word || self == .closer }
    }

    public var kind: Kind
    public var label: String
    /// Dim secondary text (folder, count, keyword).
    public var detail: String?
    /// Replaces the result's `from…to` span.
    public var insert: String
    /// Caret after accept, as a UTF-16 offset into `insert` (a snippet's
    /// `$0`, the `(` of a closed link); nil → the end of `insert`.
    public var caret: Int?
    /// After accept the providers run again at the new caret (a `[[`
    /// snippet, a closed link label hands over to the destination picker).
    public var reopen: Bool
    /// This row's own span when it differs from the result's (the
    /// "Fechar )" row under the destination picker).
    public var spanFrom: Int?
    public var spanTo: Int?

    public var id: String { "\(kind.rawValue)\u{1}\(label)\u{1}\(insert)" }

    public init(kind: Kind, label: String, detail: String? = nil, insert: String, caret: Int? = nil, reopen: Bool = false) {
        self.kind = kind
        self.label = label
        self.detail = detail
        self.insert = insert
        self.caret = caret
        self.reopen = reopen
    }
}

/// A provider's answer: the UTF-16 span its items replace, and the items.
public struct SuggestResult: Sendable, Hashable {
    public var from: Int
    public var to: Int
    public var items: [SuggestItem]
    /// Popup section header (callout fold hint).
    public var section: String?

    public init(from: Int, to: Int, items: [SuggestItem], section: String? = nil) {
        self.from = from
        self.to = to
        self.items = items
        self.section = section
    }

    /// Every row is soft (words, closers): Enter passes through.
    public var isSoft: Bool { !items.isEmpty && items.allSatisfy(\.kind.isSoft) }

    /// The span `item` replaces.
    public func span(of item: SuggestItem) -> (from: Int, to: Int) {
        (item.spanFrom ?? from, item.spanTo ?? to)
    }
}

/// Which v2 provider families may open (settings "Palavras usadas",
/// "Snippets (/)", "Fechar marcações"; all on by default).
public struct SuggestOptions: Sendable, Hashable {
    public var words: Bool
    public var snippets: Bool
    public var closers: Bool
    /// Clock for the date / time snippets (tests); nil → now.
    public var now: Date?
    /// A bare `/` (line start or after whitespace) opens the whole
    /// snippet menu (batch 2026-12-02 #12; vectors
    /// `snippet.bare-slash.*`). Off only to pin the old behaviour.
    public var bareSlash: Bool
    /// "Formato dos links": overrides the view's when set.
    public var linkFormat: LinkFormat?

    public init(words: Bool = true, snippets: Bool = true, closers: Bool = true, now: Date? = nil, bareSlash: Bool = true,
                linkFormat: LinkFormat? = nil) {
        self.words = words
        self.snippets = snippets
        self.closers = closers
        self.now = now
        self.bareSlash = bareSlash
        self.linkFormat = linkFormat
    }

    public static let all = SuggestOptions()
}

/// What the providers read from the book (SPEC-PARTE2 §13).
public struct SuggestIndexView: Sendable {
    public var index: SuggestIndex
    /// Book-relative path of the note being edited (self-exclusion,
    /// relative link destinations, `[[#heading`).
    public var selfPath: String?
    /// Facts of the note being edited (its caret line left out).
    public var selfFacts: NoteFacts?
    /// Words of the open note (scanned off the typing path).
    public var openWords: WordTable
    /// What accepting a note / heading / block writes (CONTRACT links §2).
    public var linkFormat: LinkFormat

    public init(index: SuggestIndex, selfPath: String? = nil, selfFacts: NoteFacts? = nil, openWords: WordTable = .empty,
                linkFormat: LinkFormat = .markdown) {
        self.index = index
        self.selfPath = selfPath
        self.selfFacts = selfFacts
        self.openWords = openWords
        self.linkFormat = linkFormat
    }

    /// The index with the edited note's facts taken from its live text
    /// (caret line left out, so a half-typed `#ta` never suggests itself).
    public static func editing(_ index: SuggestIndex, selfPath: String?, text: String, caretLine: Int,
                               linkFormat: LinkFormat = .markdown) -> SuggestIndexView {
        let facts = SuggestScan.scan(text, path: selfPath ?? "", skipLine: caretLine, words: false)
        let merged = selfPath.map { index.setting(facts, for: $0) } ?? index.setting(facts, for: "\u{1}self")
        return SuggestIndexView(index: merged, selfPath: selfPath, selfFacts: facts, linkFormat: linkFormat)
    }

    /// The link a note accept writes (markdown: relative to this note).
    func noteLink(_ n: SuggestNote, fragment: String? = nil) -> String {
        LinkWriter.link(linkFormat, path: n.bookPath, title: n.displayTitle, fragment: fragment,
                        from: selfPath ?? "", paths: notes.map(\.bookPath))
    }

    var notes: [SuggestNote] { index.notes }

    func isSelf(_ n: SuggestNote) -> Bool {
        guard let selfPath else { return false }
        return SuggestIndex.key(n.bookPath) == SuggestIndex.key(selfPath)
    }

    /// Book tags by count, then name.
    var tags: [(name: String, count: Int)] {
        index.tags.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    func facts(of note: SuggestNote) -> NoteFacts? {
        if isSelf(note), let selfFacts { return selfFacts }
        return index.facts[SuggestIndex.key(note.bookPath)]
    }
}

/// The providers. Pure: `(input, index) → result`, first match wins.
public enum SuggestProviders {
    /// Most items a result carries (the popup shows 8 at a time).
    public static let maxItems = 40

    public static func suggest(_ inp: SuggestInput, _ view: SuggestIndexView, options: SuggestOptions = .all) -> SuggestResult? {
        var idx = view
        if let f = options.linkFormat { idx.linkFormat = f }
        if inp.fmAbove != nil { return frontmatter(inp, idx) }
        if inp.inCode {
            // An unclosed backtick run reads as code here (the line has an
            // odd count) but is still an opener the closer may finish; a
            // real span (closed after the caret) or a fence opens nothing.
            guard !inp.inFence, !inp.closingFence, options.closers, !inp.after.contains("`") else { return nil }
            return closers(inp, SuggestOpeners.innermost(inp.before))
        }
        if let r = wikiHeading(inp, idx) ?? wikiEmbed(inp, idx) ?? wikiLink(inp, idx) { return r }
        if var r = linkDestination(inp, idx) {
            // `[label](dest`: the note picker plus "Fechar )", soft row last.
            if options.closers, var c = closerItem(inp, SuggestOpeners.innermost(inp.before)) {
                c.spanFrom = inp.pos
                c.spanTo = inp.pos
                r.items.append(c)
            }
            return r
        }
        if let r = callouts(inp) ?? fences(inp) ?? tags(inp, idx) { return r }
        return suggestV2(inp, idx, options: options)
    }

    /// The v2 providers alone (the shared vectors): snippets, closers,
    /// words — never in code, never while a `[[` is open.
    public static func suggestV2(_ inp: SuggestInput, _ idx: SuggestIndexView, options: SuggestOptions = .all) -> SuggestResult? {
        guard !inp.inCode, !inp.closingFence, options.snippets || options.closers || options.words else { return nil }
        let opener = SuggestOpeners.innermost(inp.before)
        if opener?.kind == .wiki { return nil }
        if options.snippets, let r = snippets(inp, now: options.now ?? Date(), bareSlash: options.bareSlash) { return r }
        if options.closers, let r = closers(inp, opener) { return r }
        if options.words { return words(inp, idx) }
        return nil
    }

    // MARK: Ranking

    static func rank<T>(_ items: [T], _ query: String, limit: Int = maxItems, keys: (T) -> [String]) -> [T] {
        if query.isEmpty { return Array(items.prefix(limit)) }
        var scored: [(T, Double, Int)] = []
        for (i, t) in items.enumerated() {
            var best: Double?
            for k in keys(t) {
                if let s = SuggestFuzzy.score(query, k), best == nil || s > best! { best = s }
            }
            if let best { scored.append((t, best, i)) }
        }
        // Stable on the incoming order (counts / recency) for equal scores.
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
        return scored.prefix(limit).map(\.0)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func match(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }

    static func u16(_ s: String) -> Int { s.utf16.count }

    static func folder(_ path: String) -> String {
        let d = (path as NSString).deletingLastPathComponent
        return d.isEmpty ? "/" : d + "/"
    }

    private static func byRecent(_ notes: [SuggestNote]) -> [SuggestNote] {
        notes.enumerated().sorted { a, b in
            switch (a.element.updatedAt, b.element.updatedAt) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    // MARK: `[[query` → `[Title](relative.md)` (the link helper)

    private static let wikiRE = re(#"(?<!\\)\[\[([^\]\n]{0,120})$"#)

    static func wikiLink(_ inp: SuggestInput, _ idx: SuggestIndexView) -> SuggestResult? {
        guard let m = match(wikiRE, inp.before), let q = m[1] else { return nil }
        guard !q.contains("#"), !q.contains("|") else { return nil }
        // `![[` is the embed provider's.
        if inp.before.dropLast(q.count + 2).hasSuffix("!") { return nil }
        let from = inp.pos - u16(q) - 2
        let to = inp.after.hasPrefix("]]") ? inp.pos + 2 : inp.pos
        let items = linkCandidates(idx, query: q).map {
            SuggestItem(kind: .note, label: $0.displayTitle, detail: folder($0.bookPath), insert: idx.noteLink($0))
        }
        return items.isEmpty ? nil : SuggestResult(from: from, to: to, items: items)
    }

    /// Notes ranked for the link pickers: title weighs 1.5× the path;
    /// an empty query lists the most recently updated first.
    static func linkCandidates(_ idx: SuggestIndexView, query: String) -> [SuggestNote] {
        let notes = byRecent(idx.notes.filter { !idx.isSelf($0) })
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return Array(notes.prefix(maxItems)) }
        var scored: [(SuggestNote, Double)] = []
        for n in notes {
            let st = SuggestFuzzy.score(q, n.displayTitle).map { $0 * 1.5 }
            let sp = SuggestFuzzy.score(q, n.bookPath)
            guard let s = [st, sp].compactMap({ $0 }).max() else { continue }
            scored.append((n, s))
        }
        scored.sort { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.displayTitle != b.0.displayTitle { return a.0.displayTitle < b.0.displayTitle }
            return a.0.bookPath < b.0.bookPath
        }
        return scored.prefix(maxItems).map(\.0)
    }

    // MARK: `[label](query` → destination

    private static let destRE = re(#"\[([^\]\n]{0,200})\]\(([^)\s]{0,200})$"#)
    private static let schemeRE = re(#"^[a-z][a-z0-9+.-]*:"#)

    static func linkDestination(_ inp: SuggestInput, _ idx: SuggestIndexView) -> SuggestResult? {
        guard let m = match(destRE, inp.before), let label = m[1], let q = m[2] else { return nil }
        if match(schemeRE, q.lowercased()) != nil || q.hasPrefix("#") || q.hasPrefix("//") { return nil }
        let to = inp.after.hasPrefix(")") ? inp.pos + 1 : inp.pos
        let fromPath = idx.selfPath ?? ""
        let cands = linkCandidates(idx, query: q)
        guard !cands.isEmpty else { return nil }
        if label.isEmpty {
            let from = inp.pos - u16(q) - 3
            return SuggestResult(from: from, to: to, items: cands.map {
                SuggestItem(kind: .note, label: $0.displayTitle, detail: folder($0.bookPath),
                            insert: LinkWriter.markdown(label: $0.displayTitle, path: $0.bookPath, from: fromPath))
            })
        }
        return SuggestResult(from: inp.pos - u16(q), to: to, items: cands.map {
            SuggestItem(kind: .note, label: $0.displayTitle, detail: folder($0.bookPath),
                        insert: SuggestLinks.destination(from: fromPath, to: $0.bookPath) + ")")
        })
    }

    // MARK: `[[target#query` / `[[target#^query`

    private static let headingRE = re(#"\[\[([^\]\[|#\n]*)#(\^?)([^\]\[|#\n]*)$"#)

    private static func closeWiki(_ after: String) -> String {
        after.hasPrefix("]]") || after.hasPrefix("|") ? "" : "]]"
    }

    static func wikiHeading(_ inp: SuggestInput, _ idx: SuggestIndexView) -> SuggestResult? {
        guard let m = match(headingRE, inp.before), let target = m[1], let q = m[3] else { return nil }
        let block = m[2] == "^"
        let note: SuggestNote?
        if target.trimmingCharacters(in: .whitespaces).isEmpty {
            note = idx.selfPath.map { p in idx.notes.first { idx.isSelf($0) } ?? SuggestNote(id: p, path: p) }
        } else {
            note = idx.index.resolve(target)
        }
        guard let note, let facts = idx.facts(of: note) else { return nil }
        let close = closeWiki(inp.after)
        var seen = Set<String>()
        let list = (block ? facts.blocks : facts.headings).filter { seen.insert($0).inserted }
        // Markdown format: the whole `[[target#…` becomes the explicit
        // link (CONTRACT links §2); wiki keeps completing the subpath.
        let whole = idx.linkFormat == .markdown
        let wholeFrom = inp.pos - u16(m[0] ?? "")
        let wholeTo = inp.after.hasPrefix("]]") ? inp.pos + 2 : inp.pos
        let ownNote = target.trimmingCharacters(in: .whitespaces).isEmpty
        func explicit(_ frag: String) -> String {
            if ownNote {
                let label = frag.hasPrefix("^") ? NoteTree.stem(note.bookPath) : frag
                return "[\(LinkWriter.escapeLabel(label))](\(LinkWriter.destination("", fragment: frag)))"
            }
            return idx.noteLink(note, fragment: frag)
        }
        let items = rank(list, q) { [$0] }.map { h -> SuggestItem in
            var item: SuggestItem
            if block {
                item = SuggestItem(kind: .block, label: "^" + h, insert: whole ? explicit("^" + h) : h + close)
            } else {
                let clean = String(h.map { "[]|#^".contains($0) ? " " : $0 }).trimmingCharacters(in: .whitespaces)
                item = SuggestItem(kind: .heading, label: h, insert: whole ? explicit(h) : clean + close)
            }
            if whole {
                item.spanFrom = wholeFrom
                item.spanTo = wholeTo
            }
            return item
        }
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q), to: inp.pos, items: items)
    }

    // MARK: `![[query`

    private static let embedRE = re(#"!\[\[([^\]\[|#\n]{0,120})$"#)
    /// The rest of the name after the caret, when the embed is closed.
    private static let embedRestRE = re(#"^([^\]\[|#\n]*)(\]\]|[|#](?=[^\]\[\n]*\]\]))"#)

    /// How `![[…]]` names a note: its file name when unique, else the
    /// path (both without `.md`).
    static func wikiName(_ note: SuggestNote, among notes: [SuggestNote]) -> String {
        let path = note.linkTarget
        let base = (path as NSString).lastPathComponent.lowercased()
        let dup = notes.filter { ($0.linkTarget as NSString).lastPathComponent.lowercased() == base }.count
        return dup > 1 ? path : (path as NSString).lastPathComponent
    }

    static func wikiEmbed(_ inp: SuggestInput, _ idx: SuggestIndexView) -> SuggestResult? {
        guard let m = match(embedRE, inp.before), let q = m[1] else { return nil }
        // Inside an embed that is already there, the rest of its name goes
        // too, and what follows it (a heading, a size) stays.
        let rest = match(embedRestRE, inp.after), nameTo = inp.pos + u16(rest?[1] ?? "")
        let close = rest == nil ? "]]" : ""
        // A file is written as a markdown image over the whole `![[…`
        // (LUMI-337); with fields only its name changes.
        let whole = rest.map { $0[2] == "]]" } ?? true
        let wholeFrom = inp.pos - u16(m[0] ?? ""), wholeTo = rest == nil ? inp.pos : nameTo + 2
        func named(_ item: SuggestItem) -> SuggestItem {
            var item = item
            if nameTo > inp.pos { (item.spanFrom, item.spanTo) = (inp.pos - u16(q), nameTo) }
            return item
        }
        struct Cand { var item: SuggestItem; var keys: [String] }
        var cands: [Cand] = []
        for n in byRecent(idx.notes) where !idx.isSelf(n) && !n.bookPath.lowercased().hasSuffix(".canvas") {
            // Transclusions always name the full path (CONTRACT links §2).
            cands.append(Cand(item: named(SuggestItem(kind: .note, label: n.displayTitle, detail: folder(n.bookPath),
                                                      insert: n.linkTarget + close)),
                              keys: [n.displayTitle, n.bookPath]))
        }
        for p in idx.index.media {
            let base = (p as NSString).lastPathComponent
            var item = SuggestItem(kind: .media, label: base, detail: SuggestIndex.fileKind(p),
                                   insert: whole ? LinkWriter.attachment(p, from: idx.selfPath) : p + close)
            if whole { (item.spanFrom, item.spanTo) = (wholeFrom, wholeTo) } else { item = named(item) }
            cands.append(Cand(item: item, keys: [base, p]))
        }
        let items = rank(cands, q) { $0.keys }.map(\.item)
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q), to: inp.pos, items: items)
    }

    // MARK: Tags (LFM §3.8)

    private static let tagRE = re(#"(^|[\s(])#([\p{L}\p{N}_][\p{L}\p{N}_/-]*)$"#)

    static func tagItems(_ q: String, _ idx: SuggestIndexView) -> [SuggestItem] {
        rank(idx.tags, q) { [$0.name] }.map {
            SuggestItem(kind: .tag, label: "#" + $0.name, detail: L("shell.suggest.notes", $0.count), insert: $0.name)
        }
    }

    static func tags(_ inp: SuggestInput, _ idx: SuggestIndexView) -> SuggestResult? {
        guard let m = match(tagRE, inp.before), let lead = m[1], let q = m[2] else { return nil }
        // `[x](#anchor` is a link destination, not a tag.
        if lead == "(", inp.before.dropLast(q.count + 1).hasSuffix("](") { return nil }
        if q.allSatisfy(\.isNumber), !inp.explicit { return nil }
        let items = tagItems(q, idx)
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q), to: inp.pos, items: items)
    }

    // MARK: Callouts

    /// The 11 kinds (LFM §3.6): canonical keyword, pt-BR label, aliases.
    public static var callouts: [(kind: String, label: String, aliases: [String])] { [
        ("note", L("shell.suggest.callout.note"), []), ("abstract", L("shell.suggest.callout.abstract"), ["summary", "tldr"]), ("info", L("shell.suggest.callout.info"), []),
        ("todo", L("shell.suggest.callout.todo"), []), ("tip", L("shell.suggest.callout.tip"), ["hint", "important"]), ("success", L("shell.suggest.callout.success"), ["check", "done"]),
        ("question", L("shell.suggest.callout.question"), ["help", "faq"]), ("warning", L("shell.suggest.callout.warning"), ["caution", "attention"]),
        ("danger", L("shell.suggest.callout.danger"), ["fail", "failure", "missing", "error", "bug"]), ("example", L("shell.suggest.callout.example"), []),
        ("quote", L("shell.suggest.callout.quote"), ["cite"]),
    ] }

    private static let calloutRE = re(#"^\s*(?:>\s*)+\[!([A-Za-z][\w-]*)?$"#)

    static func callouts(_ inp: SuggestInput) -> SuggestResult? {
        guard let m = match(calloutRE, inp.before) else { return nil }
        let raw = m[1] ?? ""
        let q = fold(raw)
        let to = inp.after.hasPrefix("]") ? inp.pos + 1 : inp.pos
        let items = rank(callouts, q) { [$0.kind, fold($0.label)] + $0.aliases }.map {
            SuggestItem(kind: .callout, label: $0.label, detail: $0.kind, insert: $0.kind + "]")
        }
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(raw), to: to, items: items,
                                                   section: L("shell.suggest.callout_section"))
    }

    // MARK: Code fences

    public struct Lang: Sendable, Hashable {
        public var token: String
        public var name: String
        public var ids: [String]
    }

    /// `mermaid` and `math` first, then what `CodeHighlighter` colours.
    public static var languages: [Lang] { [
        Lang(token: "mermaid", name: L("shell.suggest.lang.mermaid"), ids: ["mermaid", "diagrama"]),
        Lang(token: "math", name: L("shell.suggest.lang.math"), ids: ["math", "latex", "tex", "formula"]),
        Lang(token: "bash", name: "Bash", ids: ["bash", "sh", "zsh", "shell", "console", "fish"]),
        Lang(token: "c", name: "C", ids: ["c", "h"]),
        Lang(token: "cpp", name: "C++", ids: ["cpp", "c++", "cc", "hpp"]),
        Lang(token: "csharp", name: "C#", ids: ["csharp", "cs"]),
        Lang(token: "css", name: "CSS", ids: ["css", "scss", "less"]),
        Lang(token: "dart", name: "Dart", ids: ["dart"]),
        Lang(token: "diff", name: "Diff", ids: ["diff", "patch"]),
        Lang(token: "go", name: "Go", ids: ["go", "golang"]),
        Lang(token: "html", name: "HTML", ids: ["html", "vue"]),
        Lang(token: "ini", name: "INI", ids: ["ini", "conf"]),
        Lang(token: "java", name: "Java", ids: ["java"]),
        Lang(token: "javascript", name: "JavaScript", ids: ["javascript", "js", "jsx", "mjs", "cjs"]),
        Lang(token: "json", name: "JSON", ids: ["json", "jsonc", "json5"]),
        Lang(token: "kotlin", name: "Kotlin", ids: ["kotlin", "kt"]),
        Lang(token: "markdown", name: "Markdown", ids: ["markdown", "md"]),
        Lang(token: "objc", name: "Objective-C", ids: ["objc", "m"]),
        Lang(token: "python", name: "Python", ids: ["python", "py"]),
        Lang(token: "ruby", name: "Ruby", ids: ["ruby", "rb"]),
        Lang(token: "rust", name: "Rust", ids: ["rust", "rs"]),
        Lang(token: "scala", name: "Scala", ids: ["scala"]),
        Lang(token: "sql", name: "SQL", ids: ["sql", "psql", "postgres", "mysql", "sqlite"]),
        Lang(token: "svelte", name: "Svelte", ids: ["svelte"]),
        Lang(token: "swift", name: "Swift", ids: ["swift"]),
        Lang(token: "toml", name: "TOML", ids: ["toml"]),
        Lang(token: "typescript", name: "TypeScript", ids: ["typescript", "ts", "tsx"]),
        Lang(token: "xml", name: "XML", ids: ["xml", "svg", "plist"]),
        Lang(token: "yaml", name: "YAML", ids: ["yaml", "yml"]),
    ] }

    private static let fenceRE = re(#"^\s{0,3}(?:`{3,}|~{3,})([\w+#.-]*)$"#)

    static func fences(_ inp: SuggestInput) -> SuggestResult? {
        guard !inp.closingFence, let m = match(fenceRE, inp.before), let q = m[1] else { return nil }
        guard !q.isEmpty || inp.explicit else { return nil }
        let items = rank(languages, q.lowercased()) { [$0.token] + $0.ids }.map {
            SuggestItem(kind: .lang, label: $0.token, detail: $0.name, insert: $0.token)
        }
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q), to: inp.pos, items: items)
    }

    // MARK: Frontmatter

    static let defaultKeys = ["title", "tags", "aliases"]
    private static let fmKeyRE = re(#"^([A-Za-z_][\w-]*)$"#)
    private static let fmListItemRE = re(#"^\s*-\s+([^\s,\]]*)$"#)
    private static let fmInlineTagsRE = try! NSRegularExpression(pattern: #"^tags?\s*:\s*\[(?:[^\]\n]*,\s*)?([^,\]\s]*)$"#, options: .caseInsensitive)
    private static let fmKeyLineRE = re(#"^([A-Za-z_][\w-]*)\s*:\s*$"#)
    private static let fmPresentRE = re(#"^([A-Za-z_][\w-]*)\s*:"#)

    /// The key a list item under the caret belongs to.
    static func listKey(_ above: [String]) -> String? {
        for l in above.reversed() {
            if l.trimmingCharacters(in: .whitespaces).isEmpty || l.first == " " || l.first == "\t"
                || l.trimmingCharacters(in: .whitespaces).hasPrefix("- ") { continue }
            return match(fmKeyLineRE, l)?[1]?.lowercased()
        }
        return nil
    }

    static func frontmatter(_ inp: SuggestInput, _ idx: SuggestIndexView) -> SuggestResult? {
        guard let above = inp.fmAbove else { return nil }
        let inline = match(fmInlineTagsRE, inp.before)
        let item = inline == nil ? match(fmListItemRE, inp.before) : nil
        if let hit = inline ?? item {
            var q = hit[1] ?? ""
            if q.hasPrefix("#") { q.removeFirst() }
            if item != nil {
                let k = listKey(above)
                guard k == "tags" || k == "tag" else { return nil }
            }
            guard !q.isEmpty || inp.explicit else { return nil }
            let items = tagItems(q, idx).map { var t = $0; t.label = t.insert; return t }
            return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q), to: inp.pos, items: items)
        }
        let k = match(fmKeyRE, inp.before)
        guard k != nil || (inp.explicit && inp.before.isEmpty) else { return nil }
        let q = k?[1] ?? ""
        let present = Set(above.compactMap { match(fmPresentRE, $0)?[1] })
        var counts = Dictionary(uniqueKeysWithValues: defaultKeys.map { ($0, 0) })
        for (key, n) in idx.index.fmKeys { counts[key] = n }
        let keys = counts.filter { !present.contains($0.key) && $0.key != q }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        let colon = inp.after.drop { $0 == " " || $0 == "\t" }.hasPrefix(":") ? "" : ": "
        let items = rank(keys, q) { [$0.key] }.map {
            SuggestItem(kind: .key, label: $0.key, detail: $0.value == 0 ? nil : L("shell.suggest.notes", $0.value),
                        insert: $0.key + colon)
        }
        return items.isEmpty ? nil : SuggestResult(from: inp.pos - u16(q), to: inp.pos, items: items)
    }
}

/// Accepting = ONE minimal ranged edit: the replaced text's common
/// prefix and suffix with the insert are trimmed (never splitting a
/// UTF-16 surrogate pair), so `#pro` → `#project` inserts only `ject`.
public struct SuggestAcceptPlan: Sendable, Equatable {
    /// Nil when nothing changes.
    public var edit: TextEdit?
    /// Caret after the edit: the end of the insert (UTF-16).
    public var caret: Int

    public static func make(_ item: SuggestItem, result: SuggestResult, in text: NSString) -> SuggestAcceptPlan? {
        let (from, to) = result.span(of: item)
        guard from >= 0, from <= to, to <= text.length else { return nil }
        let old = text.substring(with: NSRange(location: from, length: to - from))
        let caret = min(max(0, item.caret ?? item.insert.utf16.count), item.insert.utf16.count)
        return SuggestAcceptPlan(edit: minimalChange(old: old, from: from, insert: item.insert),
                                 caret: from + caret)
    }

    public static func minimalChange(old: String, from: Int, insert: String) -> TextEdit? {
        if old == insert { return nil }
        let o = Array(old.utf16), n = Array(insert.utf16)
        let maxLen = min(o.count, n.count)
        var p = 0
        while p < maxLen, o[p] == n[p] { p += 1 }
        if p > 0, UTF16.isLeadSurrogate(o[p - 1]) { p -= 1 }
        var s = 0
        while s < maxLen - p, o[o.count - 1 - s] == n[n.count - 1 - s] { s += 1 }
        if s > 0, UTF16.isTrailSurrogate(o[o.count - s]) { s -= 1 }
        let added = String(utf16CodeUnits: Array(n[p..<(n.count - s)]), count: n.count - s - p)
        return TextEdit(location: from + p, length: o.count - s - p, replacement: added)
    }
}

/// The web's fuzzy score (`links.ts fuzzyScore`), for identical ranking:
/// subsequence, consecutive runs, word starts, early first hit, shorter
/// targets and whole substrings rank higher. Nil when not a subsequence.
public enum SuggestFuzzy {
    public static func score(_ query: String, _ text: String) -> Double? {
        let q = Array(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        if q.isEmpty { return 0 }
        let t = Array(text.lowercased())
        var score = 0.0
        var ti = 0
        var run = 0
        var first = -1
        for (qi, c) in q.enumerated() {
            if c == " " { continue }
            guard let found = t[min(ti, t.count)...].firstIndex(of: c) else { return nil }
            if first < 0 { first = found }
            let prev: Character = found > 0 ? t[found - 1] : " "
            let wordStart = prev.isWhitespace || "/_-.(".contains(prev)
            run = found == ti && qi > 0 ? run + 1 : 0
            score += Double(1 + run * 3 + (wordStart ? 4 : 0))
            ti = found + 1
        }
        score -= Double(min(first, 20)) * 0.25
        score -= Double(t.count) * 0.01
        if String(t).contains(String(q)) { score += 6 }
        return score
    }
}

/// Note-to-note markdown links, as the web writes them (`links.ts`).
public enum SuggestLinks {
    /// Path of `to` relative to the folder holding `from`.
    public static func relativeNotePath(from: String, to: String) -> String {
        let fromDir = normalize(from).split(separator: "/").dropLast().map(String.init)
        let toParts = normalize(to).split(separator: "/").map(String.init)
        var i = 0
        while i < fromDir.count, i < toParts.count - 1, fromDir[i] == toParts[i] { i += 1 }
        return (Array(repeating: "..", count: fromDir.count - i) + toParts[i...]).joined(separator: "/")
    }

    /// Spaces and the characters that end or break a destination are
    /// percent-encoded; unicode stays readable.
    public static func encodePath(_ p: String) -> String {
        var out = ""
        for ch in p {
            switch ch {
            case " ": out += "%20"
            case "(": out += "%28"
            case ")": out += "%29"
            case "<": out += "%3C"
            case ">": out += "%3E"
            case "#": out += "%23"
            case "?": out += "%3F"
            case "%": out += "%25"
            default: out.append(ch)
            }
        }
        return out
    }

    /// `[`, `]` and `\` escaped; newlines become spaces.
    public static func escapeLabel(_ s: String) -> String {
        var out = ""
        for ch in s {
            if ch == "\\" || ch == "[" || ch == "]" { out.append("\\") }
            out.append(ch == "\n" ? " " : ch)
        }
        return out
    }

    public static func markdownLink(_ label: String, from: String, to: String) -> String {
        LinkWriter.markdown(label: label, path: to, from: from)
    }

    /// The `[label](` destination (`<…>` around spaces and parens).
    public static func destination(from: String, to: String) -> String {
        LinkWriter.destination(relativeNotePath(from: from, to: to))
    }

    static func normalize(_ p: String) -> String {
        var parts: [String] = []
        for seg in p.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            if seg == "." || seg.isEmpty { continue }
            if seg == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(String(seg))
        }
        return parts.joined(separator: "/")
    }
}
