import Foundation
import Testing
@testable import LumiKit

/// Suggestions v2 (SPEC-PARTE2 §13): what the shared vectors
/// (`SuggestVectorTests`) do not cover — the full `suggest` order with the
/// §13 providers, the text editor's input, the word scan and table, the
/// accept planner and the option gates.
@Suite("Editor suggestions v2 — snippets, words, closers")
struct SuggestV2Tests {
    static let now: Date = {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 1, 14, 5)
        return Calendar.current.date(from: c)!
    }()

    static let options = SuggestOptions(now: now)

    static func view(open: String = "", book: [String] = []) -> SuggestIndexView {
        let note = SuggestWordScan.words(open)
        var idx = SuggestIndex()
        idx.words = WordTable(notes: [note] + book.map { SuggestWordScan.words($0) })
        return SuggestIndexView(index: idx, openWords: WordTable(notes: [note]))
    }

    /// Through `SuggestInput.make` + `suggest` (as the editor runs them); `|` = caret.
    static func run(_ marked: String, view v: SuggestIndexView = view(), options o: SuggestOptions = options) -> (SuggestResult?, NSString) {
        let r = (marked as NSString).range(of: "|")
        let text = (marked as NSString).replacingCharacters(in: r, with: "") as NSString
        guard let inp = SuggestInput.make(text: text, caret: r.location) else { return (nil, text) }
        return (SuggestProviders.suggest(inp, v, options: o), text)
    }

    /// Accept the first item matching `pick`; the text re-marked with `|`.
    static func accept(_ marked: String, view v: SuggestIndexView = view(), _ pick: (SuggestItem) -> Bool = { _ in true }) -> (String, TextEdit?)? {
        let (r, text) = run(marked, view: v)
        guard let r, let item = r.items.first(where: pick), let plan = SuggestAcceptPlan.make(item, result: r, in: text) else { return nil }
        let out = NSMutableString(string: text as String)
        if let e = plan.edit { out.replaceCharacters(in: e.range, with: e.replacement) }
        out.insert("|", at: plan.caret)
        return (out as String, plan.edit)
    }

    @Test("snippets through the editor input: one edit, caret on $0, continuation, fenced code never")
    func snippets() throws {
        let t = try #require(Self.accept("/tab|"))
        #expect(t.0 == "| Coluna 1 | Coluna 2 |\n| -------- | -------- |\n| |         |          |")
        #expect(Self.accept("  > /code|")?.0 == "  > ```|\n  >\n  > ```")
        #expect(Self.accept("- /math|")?.0 == "- $$\n  |\n  $$")
        #expect(Self.accept("ver /link|", { $0.detail == "link" })?.0 == "ver [|]()")
        #expect(Self.accept("às /time|", { $0.detail == "time" })?.0 == "às 14:05|")
        #expect(Self.run("ver /wiki|").0?.items.first { $0.detail == "wikilink" }?.reopen == true)
        #expect(Self.run("```\n/tab|\n```").0 == nil)
        #expect(Self.run("`x /tab|").0?.items.contains { $0.kind == .snippet } != true)
    }

    @Test("closers through the editor input: code-span opener, a closed span opens nothing")
    func closers() throws {
        #expect(Self.run("um `code|").0?.items.map(\.insert) == ["`"])
        #expect(Self.run("um `co|de`").0 == nil)
        let link = try #require(Self.accept("ver [texto|"))
        #expect(link.0 == "ver [texto](|)")
        #expect(link.1 == TextEdit(location: 10, length: 0, replacement: "]()"))
        #expect(Self.run("ver [texto|").0?.items.first?.reopen == true)
    }

    @Test("[label](dest: the note picker plus a soft \"Fechar )\" row last, with its own span")
    func destinationPlusCloser() throws {
        let notes = [SuggestNote(id: "n", path: "notas/alpha.md", title: "Alpha")]
        let v = SuggestIndexView(index: SuggestIndex(notes: notes), selfPath: "me.md")
        let (r0, text) = Self.run("[x](al|", view: v)
        let r = try #require(r0)
        #expect(r.items.map(\.kind) == [.note, .closer])
        #expect(!r.isSoft)
        let closer = try #require(r.items.last)
        let plan = try #require(SuggestAcceptPlan.make(closer, result: r, in: text))
        #expect(plan.edit == TextEdit(location: 6, length: 0, replacement: ")"))
        #expect(plan.caret == 7)
        // While a `[[` is open nothing from v2 shows.
        #expect(Self.run("[[nota inexistente xyz|", view: v).0 == nil)
    }

    @Test("words: one minimal ranged edit; uppercase first kept")
    func words() throws {
        let v = Self.view(open: "O projeto e o projeto.")
        #expect(Self.accept("o proj|", view: v)?.1 == TextEdit(location: 6, length: 0, replacement: "eto"))
        #expect(Self.accept("Proj|", view: v)?.0 == "Projeto|")
        #expect(Self.run("pr|", view: v).0 == nil)
    }

    @Test("word scan: frontmatter, fences, code, URLs, destinations, <…> skipped; 5…40 chars; first-seen order")
    func wordScan() {
        let w = SuggestWordScan.words("""
        ---
        titulo: Primeiro rascunho
        ---
        Texto comum [rótulo](destino/arquivo.md) <https://exemplo.com> `codigo` texto
        ```
        dentrodocodigo
        ```
        snake_case_word meio-termo- 12345 \(String(repeating: "x", count: 41))
        """)
        #expect(w == [WordCount("Texto", 1), WordCount("comum", 1), WordCount("rótulo", 1), WordCount("texto", 1),
                      WordCount("snake_case_word", 1), WordCount("meio-termo", 1)])
    }

    @Test("word table: grouped by lowercase, ties keep the first spelling, folded prefix lookup, cap")
    func wordTable() {
        let t = WordTable(notes: [[WordCount("Ação", 1), WordCount("ação", 1)], [WordCount("acaso", 3)]])
        #expect(t.stats["ação"] == WordStat(count: 2, spelling: "Ação"))
        #expect(t.withPrefix(SuggestProviders.vfold("aç")).map(\.group) == ["ação", "acaso"])
        let capped = WordTable(notes: [[WordCount("alpha", 1), WordCount("betas", 1), WordCount("alpha", 5)]], cap: 1)
        #expect(capped.count == 1 && capped.stats["alpha"]?.count == 6)
    }

    @Test("options: each family off never opens")
    func gates() {
        let v = Self.view(open: "O projeto e o projeto.")
        #expect(Self.run("/tab|", options: SuggestOptions(snippets: false)).0 == nil)
        #expect(Self.run("**neg|", options: SuggestOptions(closers: false)).0 == nil)
        #expect(Self.run("o pro|", view: v, options: SuggestOptions(words: false)).0 == nil)
        #expect(Self.run("o pro|", view: v).0 != nil)
        #expect(Self.run("**pro|", view: v, options: SuggestOptions(closers: false)).0?.items.first?.kind == .word)
    }
}
