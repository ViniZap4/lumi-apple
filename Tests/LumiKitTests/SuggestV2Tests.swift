import Foundation
import Testing
@testable import LumiKit

/// Suggestions v2 (SPEC-PARTE2 §13 extension): `/` snippets, words
/// already used, closers; soft items; one minimal ranged edit per accept.
@Suite("Editor suggestions v2 — snippets, words, closers")
struct SuggestV2Tests {
    /// 2026-12-01 14:05 local.
    static let now: Date = {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 1, 14, 5)
        return Calendar.current.date(from: c)!
    }()

    static let options = SuggestOptions(now: now)

    static func view(open: String = "", book: [String: String] = [:]) -> SuggestIndexView {
        let idx = SuggestIndex.build(notes: [], texts: book)
        return SuggestIndexView(index: idx, openWords: WordTable(counts: SuggestWordScan.words(open)))
    }

    /// `|` marks the caret.
    static func run(_ marked: String, view v: SuggestIndexView = view(), options o: SuggestOptions = options) -> (SuggestResult?, NSString) {
        let r = (marked as NSString).range(of: "|")
        let text = (marked as NSString).replacingCharacters(in: r, with: "") as NSString
        guard let inp = SuggestInput.make(text: text, caret: r.location) else { return (nil, text) }
        return (SuggestProviders.suggest(inp, v, options: o), text)
    }

    /// Accept the first item matching `pick`: (text after, the edit, caret).
    static func accept(_ marked: String, view v: SuggestIndexView = view(), _ pick: (SuggestItem) -> Bool = { _ in true })
        -> (String, TextEdit?, Int)? {
        let (r, text) = run(marked, view: v)
        guard let r, let item = r.items.first(where: pick), let plan = SuggestAcceptPlan.make(item, result: r, in: text) else { return nil }
        let out = NSMutableString(string: text as String)
        if let e = plan.edit { out.replaceCharacters(in: e.range, with: e.replacement) }
        return (out as String, plan.edit, plan.caret)
    }

    /// Text with the caret re-marked by `|`.
    static func marked(_ r: (String, TextEdit?, Int)?) -> String? {
        guard let r else { return nil }
        return (r.0 as NSString).replacingCharacters(in: NSRange(location: r.2, length: 0), with: "|")
    }

    // MARK: A. Snippets

    @Test("/tab at line start → the canonical 2×1 table, caret in the first body cell, one edit")
    func table() throws {
        let r = try #require(Self.run("/tab|").0)
        #expect(r.items.first?.kind == .snippet)
        #expect(r.items.first?.label == "Tabela")
        #expect(r.from == 0 && r.to == 4)
        let out = try #require(Self.accept("/tab|"))
        #expect(Self.marked(out) == "| Coluna 1 | Coluna 2 |\n| --- | --- |\n| | |  |")
        #expect(out.1 != nil)
    }

    @Test("continuation lines keep the indentation, quote prefix and list-item indent")
    func continuation() throws {
        #expect(Self.marked(Self.accept("  > /code|")) == "  > ```|\n  > \n  > ```")
        #expect(Self.marked(Self.accept("- /math|")) == "- $$\n  |\n  $$")
        #expect(Self.marked(Self.accept("> - [ ] /mermaid|")) == "> - [ ] ```mermaid\n>       |\n>       ```")
    }

    @Test("line-start items only at line start; inline items anywhere; never in a word, path or code")
    func placement() throws {
        let inline = try #require(Self.run("texto /ta|").0)
        #expect(!inline.items.contains { $0.detail == "table" })
        #expect(Self.run("texto /tab|").0?.items.contains { $0.detail == "table" } != true)
        #expect(Self.run("texto /li|").0?.items.first?.detail == "link")
        #expect(Self.run("a/tab|").0?.items.contains { $0.kind == .snippet } != true)
        #expect(Self.run("http://tab|").0?.items.contains { $0.kind == .snippet } != true)
        #expect(Self.run("`x /tab|").0?.items.contains { $0.kind == .snippet } != true)
        #expect(Self.run("```\n/tab|\n```").0 == nil)
        #expect(Self.run("/|").0 == nil)       // ≥ 1 letter
        #expect(Self.run("/1|").0 == nil)
        // Label and pt-BR aliases match too (accent-insensitive).
        #expect(Self.run("/titulo|").0?.items.first?.detail == "heading1")
        #expect(Self.run("/citação|").0?.items.first?.detail == "quote")
    }

    @Test("inline snippets: link caret inside the label, [[ hands over to the note picker, dates")
    func inline() throws {
        #expect(Self.marked(Self.accept("ver /link|", { $0.detail == "link" })) == "ver [|]()")
        let wiki = try #require(Self.run("ver /wiki|").0?.items.first { $0.detail == "wikilink" })
        #expect(wiki.insert == "[[" && wiki.reopen)
        #expect(Self.marked(Self.accept("ver /foot|", { $0.detail == "footnote" })) == "ver [^|]")
        #expect(Self.accept("em /date|", { $0.detail == "date" })?.0 == "em 2026-12-01")
        #expect(Self.accept("às /time|", { $0.detail == "time" })?.0 == "às 14:05")
        #expect(Self.accept("às /now|", { $0.detail == "now" })?.0 == "às 2026-12-01 14:05")
    }

    @Test("every built-in snippet is listed with its pt-BR label")
    func list() {
        let keys = SuggestProviders.snippetList.map(\.keyword)
        #expect(keys == ["table", "callout", "code", "task", "heading1", "heading2", "heading3", "quote", "divider", "link",
                         "wikilink", "image", "date", "time", "now", "math", "mermaid", "footnote"])
        let inline = SuggestProviders.snippetList.filter { !$0.lineStart }.map(\.keyword)
        #expect(inline == ["link", "wikilink", "image", "date", "time", "now", "footnote"])
    }

    // MARK: C. Closers

    @Test("closers: the innermost unclosed opener, soft, inserted at the caret")
    func closers() throws {
        func closer(_ s: String) -> String? {
            guard let r = Self.run(s).0, r.items.count == 1, r.items[0].kind == .closer else { return nil }
            return r.items[0].insert
        }
        #expect(closer("um **negrito|") == "**")
        #expect(closer("um __negrito|") == "__")
        #expect(closer("um *ital|") == "*")
        #expect(closer("um _ital|") == "_")
        #expect(closer("um ==marca|") == "==")
        #expect(closer("um ~~risco|") == "~~")
        #expect(closer("um `code|") == "`")
        #expect(closer("um ``co`de|") == "``")
        #expect(closer("um $x^2|") == "$")
        #expect(closer("**a *b|") == "*")              // innermost
        #expect(closer("**a** e *b|") == "*")          // closed pairs skipped
        #expect(closer("[texto|") == "]()")
        #expect(closer("[texto](https://x.com/a_b|") == ")")
        let r = try #require(Self.run("**neg|").0)
        #expect(r.isSoft && r.from == r.to)
        #expect(r.items[0].label == "Fechar **" && r.items[0].detail == "negrito")
    }

    @Test("closers: never without content, in snake_case, escaped, already closed, after a bullet, in $5")
    func noClosers() {
        func none(_ s: String) -> Bool { Self.run(s).0?.items.contains { $0.kind == .closer } != true }
        #expect(none("um **|"))
        #expect(none("um ** |"))
        #expect(none("snake_case_na|"))
        #expect(none("um \\*nao|"))
        #expect(none("um **neg|**"))                  // closer already after the caret
        #expect(none("* item da lis|"))
        #expect(none("custa $5 e|"))
        #expect(none("**feito** e `x` ok|"))
        #expect(none("- [ ] tarefa|"))
        #expect(none("nota[^1|"))
        #expect(none("```py|"))
        #expect(none("[[nota inexistente xyz|"))      // `[[` is the note picker's
    }

    @Test("closing a manual link label: `]()` with the caret in the destination, then the picker")
    func manualLink() throws {
        let out = try #require(Self.accept("ver [texto|"))
        #expect(Self.marked(out) == "ver [texto](|)")
        #expect(out.1 == TextEdit(location: 10, length: 0, replacement: "]()"))
        let r = try #require(Self.run("ver [texto|").0)
        #expect(r.items[0].reopen)
        #expect(Self.marked(Self.accept("[x](notas/a|")) == "[x](notas/a)|")
    }

    // MARK: B. Words

    static let open = "O projeto Lumi tem projeções. O projeto cresce; projeto!\n`projetinho` http://projetao.com"
    static let book = ["a.md": "projeção e Projeção projeção. Programa, programação.\n---\n",
                       "b.md": "---\nprojectkey: valor\n---\nprograma programa"]

    @Test("words: open-note frequency, then book, then shorter; detail is the count; max 8")
    func wordsRank() throws {
        let v = Self.view(open: Self.open, book: Self.book)
        let r = try #require(Self.run("o pro|", view: v).0)
        #expect(r.isSoft)
        #expect(r.items.allSatisfy { $0.kind == .word })
        #expect(r.items.map(\.label) == ["projeto", "projeções", "programa", "projeção", "programação"])
        #expect(r.items.first?.detail == "3×")
        #expect(!r.items.contains { $0.label.contains("projetinho") || $0.label.contains("projetao") || $0.label == "projectkey" })
        let many = (0..<20).map { "palavra\($0)x" }.joined(separator: " ")
        #expect(Self.run("pal|", view: Self.view(open: many)).0?.items.count == 8)
    }

    @Test("words: accent- and case-insensitive prefix; most-used casing; a typed capital stays")
    func wordsCase() throws {
        #expect(Self.run("bras|", view: Self.view(open: "brasa brasa")).0 == nil)   // ≥ prefix + 2
        let w = Self.view(open: "Brasileiro Brasileiro brasileiro ação ações acontecer")
        #expect(Self.run("o bra|", view: w).0?.items.first?.insert == "Brasileiro")
        #expect(Self.run("aco|", view: w).0?.items.map(\.insert) == ["ações", "acontecer"])
        #expect(Self.marked(Self.accept("Aco|", view: w)) == "Ações|")
        let ed = try #require(Self.accept("o proj|", view: Self.view(open: Self.open)))
        #expect(ed.1 == TextEdit(location: 6, length: 0, replacement: "eto"))   // one minimal ranged edit
    }

    @Test("words: ≥ 3 typed, caret at the word end, not tags/paths/URLs/code; other providers win")
    func wordsGate() {
        let v = Self.view(open: Self.open, book: Self.book)
        #expect(Self.run("pr|", view: v).0 == nil)
        #expect(Self.run("pro|jeto", view: v).0 == nil)
        #expect(Self.run("#pro|", view: v).0?.items.contains { $0.kind == .word } != true)
        #expect(Self.run("a/pro|", view: v).0 == nil)
        #expect(Self.run("http://x.com/pro|", view: v).0 == nil)
        #expect(Self.run("`pro|", view: v).0?.items.contains { $0.kind == .word } != true)
        #expect(Self.run("**pro|", view: v).0?.items.map(\.kind) == [.closer])
        #expect(Self.run("**pro|", view: v, options: SuggestOptions(closers: false)).0?.items.first?.kind == .word)
    }

    @Test("word scan: prose only (no fences, code, URLs, link targets, frontmatter keys), 5…40 chars")
    func wordScan() {
        let w = SuggestWordScan.words("""
        ---
        titulo: Primeiro rascunho
        ---
        Texto comum [rótulo](destino/arquivo.md) <https://exemplo.com> `codigo`
        ```
        dentrodocodigo
        ```
        snake_case_word meio-termo 12345 \(String(repeating: "x", count: 41))
        """)
        #expect(w["Primeiro"] == 1 && w["rascunho"] == 1 && w["titulo"] == nil)
        #expect(w["Texto"] == 1 && w["comum"] == 1 && w["rótulo"] == 1)
        #expect(w["destino"] == nil && w["arquivo"] == nil && w["exemplo"] == nil && w["codigo"] == nil)
        #expect(w["dentrodocodigo"] == nil)
        #expect(w["snake_case_word"] == 1 && w["meio-termo"] == 1 && w["12345"] == nil)
        #expect(!w.keys.contains { $0.count > 40 })
    }

    @Test("word table: prefix lookup by binary search, capped by frequency")
    func wordTable() {
        let t = WordTable(counts: ["ação": 2, "Ação": 3, "acaso": 1, "beta": 4], cap: 2)
        #expect(t.count == 2)
        #expect(t.withPrefix(SuggestWordsProvider.key("aç")).map(\.stat) == [WordStat(count: 5, spelling: "Ação")])
        #expect(t.withPrefix("z").isEmpty)
    }

    // MARK: Options

    @Test("options: each family off never opens")
    func options() {
        let v = Self.view(open: Self.open)
        #expect(Self.run("/tab|", options: SuggestOptions(snippets: false)).0 == nil)
        #expect(Self.run("**neg|", options: SuggestOptions(closers: false)).0 == nil)
        #expect(Self.run("o pro|", view: v, options: SuggestOptions(words: false)).0 == nil)
        #expect(Self.run("o pro|", view: v).0 != nil)
    }
}
