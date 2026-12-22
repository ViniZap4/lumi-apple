import Foundation
import Testing
@testable import LumiKit

/// Editor suggestions (SPEC-PARTE2 §13): providers, the book scan and
/// the accept planner (one minimal ranged edit, UTF-16 offsets).
@Suite("Editor suggestions — providers and accept")
struct SuggestTests {
    static let day: TimeInterval = 86_400
    static let notes = [
        SuggestNote(id: "a", path: "projects/lumi.md", title: "Lumi roadmap", updatedAt: Date(timeIntervalSince1970: 3 * day)),
        SuggestNote(id: "b", path: "inbox.md", title: "Inbox", updatedAt: Date(timeIntervalSince1970: 9 * day)),
        SuggestNote(id: "c", path: "diário/日記.md", title: "日記", updatedAt: Date(timeIntervalSince1970: 1 * day)),
        SuggestNote(id: "d", path: "me.md", title: "Me", updatedAt: Date(timeIntervalSince1970: 10 * day)),
    ]
    static let texts = [
        "projects/lumi.md": """
        ---
        title: Lumi roadmap
        tags: [projeto, lumi]
        status: draft
        ---
        # Roadmap
        ## Fase 3 #lumi
        Block line ^bloco-1
        ![[img/cover.png]]
        ```
        # not a heading #nottag
        ```
        """,
        "inbox.md": "Inbox #projeto and #2026 and `#code` [x](#anchor)\n![a](../media/clip.mp4)\n",
    ]

    static func view(_ self: String? = "me.md", text: String = "", line: Int = -1, format: LinkFormat = .markdown) -> SuggestIndexView {
        let idx = SuggestIndex.build(notes: notes, texts: texts, files: ["img/cover.png", "docs/manual.pdf"])
        return SuggestIndexView.editing(idx, selfPath: self, text: text, caretLine: line, linkFormat: format)
    }

    /// Text with `|` marking the caret → (text, caret).
    static func at(_ s: String) -> (NSString, Int) {
        let r = (s as NSString).range(of: "|")
        return ((s as NSString).replacingCharacters(in: r, with: "") as NSString, r.location)
    }

    static func run(_ marked: String, view v: SuggestIndexView? = nil, explicit: Bool = false) -> (SuggestResult?, NSString) {
        let (text, caret) = at(marked)
        guard let inp = SuggestInput.make(text: text, caret: caret, explicit: explicit) else { return (nil, text) }
        let line = text.substring(to: caret).filter { $0 == "\n" }.count
        return (SuggestProviders.suggest(inp, v ?? view(text: text as String, line: line)), text)
    }

    static func accept(_ marked: String, format: LinkFormat = .markdown,
                       _ pick: (SuggestItem) -> Bool = { _ in true }) -> (String, TextEdit?, Int)? {
        let (t, caret) = at(marked)
        let line = t.substring(to: caret).filter { $0 == "\n" }.count
        let (r, text) = run(marked, view: view(text: t as String, line: line, format: format))
        guard let r, let item = r.items.first(where: pick), let plan = SuggestAcceptPlan.make(item, result: r, in: text) else { return nil }
        let out = NSMutableString(string: text as String)
        if let e = plan.edit { out.replaceCharacters(in: e.range, with: e.replacement) }
        return (out as String, plan.edit, plan.caret)
    }

    // MARK: Scan

    @Test("scan: tags (frontmatter + LFM boundary), keys, headings, blocks, media; fences skipped")
    func scan() {
        let f = SuggestScan.scan(Self.texts["projects/lumi.md"]!, path: "projects/lumi.md")
        #expect(Set(f.tags) == ["projeto", "lumi"])
        #expect(f.fmKeys == ["title", "tags", "status"])
        #expect(f.headings == ["Roadmap", "Fase 3 #lumi"])
        #expect(f.blocks == ["bloco-1"])
        #expect(f.media == ["img/cover.png"])
        let g = SuggestScan.scan(Self.texts["inbox.md"]!, path: "inbox.md")
        #expect(g.tags == ["projeto"]) // `#2026` all digits, `#code` in code, `(#anchor` in a link
        #expect(g.media == ["media/clip.mp4"])
        let idx = SuggestIndex.build(notes: Self.notes, texts: Self.texts)
        #expect(idx.tags["projeto"] == 2)
        #expect(idx.fmKeys["status"] == 1)
    }

    @Test("scan skips the caret line so a half-typed tag never suggests itself")
    func skipLine() {
        let f = SuggestScan.scan("a #done\nnow #ta", skipLine: 1)
        #expect(f.tags == ["done"])
    }

    // MARK: Links

    @Test("[[ lists notes, most recent first, never this note; accept writes the relative markdown link")
    func wikiLink() throws {
        let (r, _) = Self.run("see [[|")
        let labels = try #require(r).items.map(\.label)
        #expect(labels == ["Inbox", "Lumi roadmap", "日記"])
        let (out, edit, caret) = try #require(Self.accept("x [[road|]] y"))
        #expect(out == "x [Lumi roadmap](projects/lumi.md) y")
        #expect(edit?.location == 3) // the shared `[` stays
        #expect(caret == ("x [Lumi roadmap](projects/lumi.md)" as NSString).length)
    }

    @Test("[[ link from a nested note is relative; spaces wrap the destination in <…>")
    func relative() {
        #expect(SuggestLinks.relativeNotePath(from: "a/b/x.md", to: "a/c/y z.md") == "../c/y z.md")
        #expect(SuggestLinks.markdownLink("A [b]", from: "a/b/x.md", to: "a/c/y z.md") == "[A \\[b\\]](<../c/y z.md>)")
        #expect(SuggestLinks.relativeNotePath(from: "x.md", to: "p/q.md") == "p/q.md")
    }

    @Test("wiki format: [[ accept writes the shortest unambiguous wikilink")
    func wikiFormat() throws {
        let (out, _, _) = try #require(Self.accept("x [[road|]] y", format: .wiki))
        #expect(out == "x [[lumi]] y")
        let (h, _, _) = try #require(Self.accept("[[Lumi roadmap#fa|]]", format: .wiki))
        #expect(h == "[[Lumi roadmap#Fase 3  lumi]]")
    }

    @Test("escaped \\[[ and code are not triggers")
    func escapes() {
        // No note picker; the v2 closers may still offer `]()` / `` ` ``.
        #expect(Self.run("\\[[ro|").0?.items.allSatisfy { $0.kind == .closer } ?? true)
        #expect(Self.run("`[[ro|").0?.items.map(\.insert) == ["`"])
        #expect(Self.run("```\n[[ro|\n```").0 == nil)
    }

    @Test("[[target# lists that note's headings; [[# this note's; [[t#^ block ids")
    func headings() throws {
        let (r, _) = Self.run("[[projects/lumi#|")
        #expect(try #require(r).items.map(\.label) == ["Roadmap", "Fase 3 #lumi"])
        // Markdown format (default): the whole `[[t#…` becomes the
        // explicit link, the heading as written, `]]` consumed.
        let (out, _, _) = try #require(Self.accept("[[Lumi roadmap#fa|]]"))
        #expect(out == "[Fase 3 #lumi](<projects/lumi.md#Fase 3 #lumi>)")
        let (b, _) = Self.run("[[lumi#^|")
        #expect(try #require(b).items.map(\.insert) == ["[Lumi roadmap](projects/lumi.md#^bloco-1)"])
        let (bw, _) = Self.run("[[lumi#^|", view: Self.view(format: .wiki))
        #expect(try #require(bw).items.map(\.insert) == ["bloco-1]]"])
        let text = "# Top\n## Sub\n[[#|"
        let (own, _) = Self.run(text, view: Self.view(text: text, line: 2))
        #expect(try #require(own).items.map(\.label) == ["Top", "Sub"])
    }

    @Test("![[ lists notes and media; a file is written as a markdown image (LUMI-337), a note as a transclusion")
    func embed() throws {
        let (r, _) = Self.run("![[cov|")
        #expect(r?.items.first?.kind == .media)
        #expect(try #require(Self.accept("ver ![[cov|")).0 == "ver ![cover.png](img/cover.png)")
        #expect(try #require(Self.accept("ver ![[cov|]] fim")).0 == "ver ![cover.png](img/cover.png) fim")
        // "Formato dos links: wiki" is about notes: a file has one form.
        #expect(try #require(Self.accept("![[cov|", format: .wiki)).0 == "![cover.png](img/cover.png)")
        // Picking another file inside an embed that has its own fields
        // changes the name only: the rest of what is there stays.
        #expect(try #require(Self.accept("![[cov||400]]")).0 == "![[img/cover.png|400]]")
        // eb8598e L5: inside a name that is already there, the rest of it goes.
        #expect(try #require(Self.accept("ver ![[cov|er.png]] fim")).0 == "ver ![cover.png](img/cover.png) fim")
        #expect(try #require(Self.accept("![[cov|er.png|400]]")).0 == "![[img/cover.png|400]]")
        #expect(try #require(Self.accept("![[inb|ox]] fim")).0 == "![[inbox]] fim")
        #expect(try #require(Self.accept("![[inb|ox#Título]]")).0 == "![[inbox#Título]]")
        // Nothing closes it: what follows is other text.
        #expect(try #require(Self.accept("![[cov| e [[x]]")).0 == "![cover.png](img/cover.png) e [[x]]")
        let (n, _) = Self.run("![[inb|")
        #expect(try #require(n).items.first?.insert == "inbox]]")
    }

    // MARK: Tags

    @Test("#query at a tag boundary lists the book's tags with counts")
    func tags() throws {
        let (r, _) = Self.run("text #pro|")
        let first = try #require(r?.items.first)
        #expect(first.label == "#projeto")
        #expect(first.detail == "2 notas")
        #expect(Self.run("a#pro|").0 == nil)       // mid-word
        #expect(Self.run("text #|").0 == nil)      // ≥ 1 character
        #expect(Self.run("text #12|").0 == nil)    // digits only
        #expect(Self.run("[x](#pr|").0?.items.map(\.kind) == [.closer]) // link anchor: no tags, only `)`
        #expect(Self.run("(#pro|").0 != nil)       // after `(`
    }

    @Test("accepting a tag inserts only the missing characters")
    func minimalTag() throws {
        let (out, edit, caret) = try #require(Self.accept("ok #pro| end"))
        #expect(out == "ok #projeto end")
        #expect(edit == TextEdit(location: 7, length: 0, replacement: "jeto"))
        #expect(caret == 11)
    }

    // MARK: Callouts, fences, frontmatter

    @Test("> [! lists the 11 kinds (pt-BR label + keyword), matches labels and aliases")
    func callouts() throws {
        let (r, _) = Self.run("> [!|")
        #expect(try #require(r).items.count == 11)
        #expect(r?.items.first.map { "\($0.label) · \($0.detail ?? "")" } == "Nota · note")
        #expect(r?.section != nil)
        #expect(Self.run("> [!dica|").0?.items.first?.insert == "tip]")
        #expect(Self.run("> > [!tldr|").0?.items.first?.insert == "abstract]")
        // An existing `]` is reused.
        let (out, _, _) = try #require(Self.accept("> [!wa|] Title"))
        #expect(out == "> [!warning] Title")
    }

    @Test("``` lists languages on an opening fence only")
    func fences() throws {
        #expect(Self.run("```sw|").0?.items.first?.insert == "swift")
        #expect(Self.run("```mer|").0?.items.first?.insert == "mermaid")
        #expect(Self.run("```|").0 == nil)
        #expect(Self.run("```|", explicit: true).0 != nil)
        #expect(Self.run("```py\ncode\n```p|").0 == nil)
    }

    @Test("frontmatter: keys at column 0 (book counts, present keys left out), tags under tags:")
    func frontmatter() throws {
        let (r, _) = Self.run("---\ntitle: x\nst|\n---\nbody")
        let items = try #require(r).items
        #expect(items.map(\.insert) == ["status: "])
        let (k, _) = Self.run("---\ntitle: x\nta|\n---\n")
        #expect(k?.items.first?.insert == "tags: ")
        let (out, _, _) = try #require(Self.accept("---\nta|: [a]\n---\n"))
        #expect(out == "---\ntags: [a]\n---\n")
        #expect(Self.run("---\ntags:\n  - pro|\n---\n").0?.items.first?.insert == "projeto")
        #expect(Self.run("---\ntags: [lumi, pro|\n---\n").0?.items.first?.insert == "projeto")
        #expect(Self.run("---\naliases:\n  - pro|\n---\n").0 == nil)
        #expect(Self.run("---\nopen #pro|").0 != nil) // unclosed block is not frontmatter
    }

    // MARK: Accept planner

    @Test("minimal change: UTF-16 offsets after CJK and emoji, surrogate pairs never split")
    func utf16() {
        // Caret after CJK + emoji: offsets are UTF-16 units.
        let e = SuggestAcceptPlan.minimalChange(old: "日記😀ab", from: 10, insert: "日記😀abc")
        #expect(e == TextEdit(location: 10 + 6, length: 0, replacement: "c")) // 日 記 = 1+1, 😀 = 2, ab = 2
        // Two emoji sharing a lead surrogate: back off to the pair start.
        let f = SuggestAcceptPlan.minimalChange(old: "😀", from: 0, insert: "😁")
        #expect(f == TextEdit(location: 0, length: 2, replacement: "😁"))
        #expect(SuggestAcceptPlan.minimalChange(old: "x", from: 0, insert: "x") == nil)
    }

    @Test("CJK queries: [[ fuzzy on titles, tag names in any script")
    func cjk() throws {
        let (out, _, caret) = try #require(Self.accept("😀 [[日|"))
        #expect(out == "😀 [日記](di%C3%A1rio/日記.md)" || out == "😀 [日記](diário/日記.md)")
        #expect(caret == (out as NSString).length)
        let idx = SuggestIndex.build(notes: [], texts: ["x.md": "#東京 #東京/駅"])
        let text = "go #東|"
        let (r, _) = Self.run(text, view: SuggestIndexView(index: idx))
        #expect(try #require(r).items.map(\.insert) == ["東京", "東京/駅"])
    }

    // MARK: Store

    @Test("index store: note list now, facts in the background, dropped on book change")
    @MainActor
    func store() async {
        var book = "b1"
        let store = SuggestIndexStore {
            SuggestSource(bookID: book, notes: Self.notes, texts: Self.texts,
                          fetch: { note in note.id == "c" ? "## Remoto #longe" : nil })
        }
        store.prepare()
        #expect(store.index.notes.count == 4)
        await store.settle()
        #expect(store.index.tags["projeto"] == 2)
        #expect(store.index.tags["longe"] == 1)
        book = "b2"
        store.prepare()
        #expect(store.index.tags.isEmpty)
    }
}
