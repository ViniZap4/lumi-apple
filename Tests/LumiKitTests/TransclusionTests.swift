import Foundation
import Testing
@testable import LumiKit

@Suite("Transclusion: fragments, anchors, block ids")
struct TransclusionTests {
    static let plan = """
    ---
    title: Plano
    ---
    # Plano

    Intro.

    ## Riscos

    Atraso de fornecedor.

    ### Mitigação

    Dois fornecedores.

    ## Prazos

    Março.
    ```
    # not a heading
    ```

    ## Título com Acentuação

    Corpo.
    """

    @Test("whole note: body without frontmatter")
    func whole() {
        let f = Transclusion.fragment(Self.plan, subpath: nil)
        #expect(f?.hasPrefix("# Plano") == true)
        #expect(f?.contains("title:") == false)
    }

    @Test("section stops at the next heading of the same or higher level")
    func section() {
        #expect(Transclusion.fragment(Self.plan, subpath: "Riscos") == "## Riscos\n\nAtraso de fornecedor.\n\n### Mitigação\n\nDois fornecedores.")
        #expect(Transclusion.fragment(Self.plan, subpath: "Mitigação") == "### Mitigação\n\nDois fornecedores.")
        // To the end of the note; a `#` inside a fence is not a heading.
        #expect(Transclusion.fragment(Self.plan, subpath: "Prazos") == "## Prazos\n\nMarço.\n```\n# not a heading\n```")
        #expect(Transclusion.fragment(Self.plan, subpath: "not a heading") == nil)
    }

    @Test("nested #A#B, case / accent / slug matching, missing")
    func matching() {
        #expect(Transclusion.fragment(Self.plan, subpath: "Riscos#Mitigação") == "### Mitigação\n\nDois fornecedores.")
        #expect(Transclusion.fragment(Self.plan, subpath: "Prazos#Mitigação") == nil)
        #expect(Transclusion.fragment(Self.plan, subpath: "riscos")?.hasPrefix("## Riscos") == true)
        #expect(Transclusion.fragment(Self.plan, subpath: "titulo com acentuacao")?.hasPrefix("## Título") == true)
        #expect(Transclusion.fragment(Self.plan, subpath: "título-com-acentuação")?.hasPrefix("## Título") == true)
        #expect(Transclusion.fragment(Self.plan, subpath: "Nada") == nil)
        #expect(Transclusion.anchorLine(in: Self.plan, subpath: "Riscos") == 7)
    }

    @Test("GitHub slug")
    func slug() {
        #expect(Transclusion.slug("Título com Acentuação!") == "título-com-acentuação")
        #expect(Transclusion.slug("A & B: c_d") == "a--b-c_d")
    }

    static let blocks = """
    Parágrafo um
    continua aqui ^p1

    - item a ^li
      - filho
    - item b

    > citação
    > segunda ^q1

    | a | b |
    |---|---|
    | 1 | 2 |
    ^tb

    ```swift
    let x = 1
    ```
    ^cd
    """

    @Test("^id blocks: paragraph, list item with children, quote, table, code (markers stay)")
    func blockRefs() {
        #expect(Transclusion.fragment(Self.blocks, subpath: "^p1") == "Parágrafo um\ncontinua aqui ^p1")
        #expect(Transclusion.fragment(Self.blocks, subpath: "^li") == "- item a ^li\n  - filho")
        #expect(Transclusion.fragment(Self.blocks, subpath: "^q1") == "> citação\n> segunda ^q1")
        #expect(Transclusion.fragment(Self.blocks, subpath: "^tb") == "| a | b |\n|---|---|\n| 1 | 2 |")
        #expect(Transclusion.fragment(Self.blocks, subpath: "^cd") == "```swift\nlet x = 1\n```")
        #expect(Transclusion.fragment(Self.blocks, subpath: "^nope") == nil)
        #expect(Transclusion.blockIDs(in: Self.blocks) == ["p1", "li", "q1", "tb", "cd"])
    }

    @Test("embed target parsing and labels")
    func target() {
        let t = NoteEmbedTarget.parse("Plano#Riscos#Mitigação|alias|400|center")
        #expect(t.note == "Plano")
        #expect(t.subpath == "Riscos#Mitigação")
        #expect(t.alias == "alias")
        #expect(t.display.align == .center)
        #expect(t.label() == "Plano › Riscos › Mitigação")
        #expect(NoteEmbedTarget.parse("#^abc").isBlock)
        #expect(NoteEmbedTarget.parse("#^abc").note == "")
        #expect(NoteEmbedTarget.parse("pasta/Plano.md").label() == "Plano")
    }

    @Test("Space y b: one minimal insertion; existing ids reused")
    func blockLink() throws {
        let text = "a\n\nPrimeiro\nsegundo\n\nfim"
        let r = try #require(Transclusion.blockLink(in: text, at: 2, random: { 0 }))
        #expect(r.id == "aaaaaa")
        let edit = try #require(r.edit)
        #expect(edit.length == 0)
        let after = TextEdit.apply([edit], to: text)
        #expect(after == "a\n\nPrimeiro\nsegundo ^aaaaaa\n\nfim")
        // Again on the same block: the id is reused, no edit.
        let again = try #require(Transclusion.blockLink(in: after, at: 3))
        #expect(again.id == "aaaaaa")
        #expect(again.edit == nil)
        // A fenced block gets a standalone id line.
        let code = "```\nx\n```\nnext"
        let c = try #require(Transclusion.blockLink(in: code, at: 1, random: { 1 }))
        #expect(TextEdit.apply([try #require(c.edit)], to: code) == "```\nx\n```\n\n^baaaaa\n\nnext")
        #expect(Transclusion.blockLink(in: "a\n\nb", at: 1) == nil)
    }

    @Test("an id Space y b inserts names the caret's block")
    func insertedIDsResolve() throws {
        let text = "# T\n\nParágrafo\nsegunda linha\n\n- a\n  - filho\n- b\n\n> citação\n> fim\n\n| a |\n|---|\n| 1 |\n\n```\ncode\n```\ndepois"
        let lines = text.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty && !line.hasPrefix("#") {
            guard let r = Transclusion.blockLink(in: text, at: i, random: { 7 }), let edit = r.edit else {
                Issue.record("line \(i): no block"); continue
            }
            let after = TextEdit.apply([edit], to: text)
            let frag = try #require(Transclusion.fragment(after, subpath: "^" + r.id), "line \(i)")
            let probe = line.trimmingCharacters(in: .whitespaces)
            #expect(frag.contains(probe), "line \(i): \(frag)")
            // Again: the same id, no edit.
            let again = Transclusion.blockLink(in: after, at: i)
            #expect(again?.id == r.id && again?.edit == nil, "line \(i)")
        }
        #expect(Transclusion.blockLink(in: text, at: 0) == nil, "a heading is not a block")
    }

    @Test("new ids avoid collisions")
    func uniqueID() {
        var n: UInt64 = 0
        let id = Transclusion.newBlockID(existing: ["aaaaaa"], random: { defer { n += 1 }; return n })
        #expect(id == "baaaaa")
    }

    @Test("resolve: missing, cycles, depth, same-note sections")
    func resolve() {
        let book = ["A": "# A\n![[B]]\n## Outro\nx", "B": "# B\n![[A]]"]
        let lookup: (String) -> (key: String, text: String)? = { n in book[n].map { (n, $0) } }
        let a = Transclusion.chainKey("A", subpath: nil)
        #expect(Transclusion.resolve(.parse("B"), host: "A", chain: [a], depth: 1, lookup: lookup) == .fragment("# B\n![[A]]"))
        #expect(Transclusion.resolve(.parse("A"), host: "B", chain: [a, "B"], depth: 2, lookup: lookup) == .cycle)
        #expect(Transclusion.resolve(.parse("#Outro"), host: "A", chain: [a], depth: 1, lookup: lookup) == .fragment("## Outro\nx"))
        #expect(Transclusion.resolve(.parse("#Outro"), host: "A", chain: [a, "A#outro"], depth: 2, lookup: lookup) == .cycle)
        #expect(Transclusion.resolve(.parse("C"), host: "A", chain: [a], depth: 1, lookup: lookup) == .missing)
        #expect(Transclusion.resolve(.parse("B#Nada"), host: "A", chain: [a], depth: 1, lookup: lookup) == .missing)
        #expect(Transclusion.resolve(.parse("B"), host: "X", chain: [], depth: 4, lookup: lookup) == .cycle)
    }

    @Test("heading at or above a line")
    func headingAbove() {
        #expect(Transclusion.heading(in: Self.plan, atOrAbove: 10)?.text == "Riscos")
        #expect(Transclusion.heading(in: Self.plan, atOrAbove: 0) == nil)
    }

    // MARK: Parser

    @Test("![[nota#x]] lifts to a note embed carrying the subpath")
    func parserEmbed() throws {
        let doc = MarkdownParser.parse("![[Plano#Riscos e prazos|400]]", baseURL: URL(fileURLWithPath: "/book/notes/"))
        guard case let .media(ref)? = doc.blocks.first else { Issue.record("not media"); return }
        #expect(ref.kind == .markdown)
        #expect(ref.embed?.note == "Plano")
        #expect(ref.embed?.subpath == "Riscos e prazos")
        #expect(ref.display.width == .px(400))
        guard case let .media(same)? = MarkdownParser.parse("![[#^abc]]").blocks.first else { Issue.record("same"); return }
        #expect(same.embed?.note == "")
        #expect(same.embed?.subpath == "^abc")
        guard case let .media(nested)? = MarkdownParser.parse("![[pasta/Plano#A#B]]").blocks.first else { Issue.record("nested"); return }
        #expect(nested.embed?.note == "pasta/Plano")
        #expect(nested.embed?.subpath == "A#B")
    }

    @Test("inline embeds and the 21st transclusion stay link chips")
    func parserChips() {
        guard case let .paragraph(inline)? = MarkdownParser.parse("veja ![[Plano#Riscos]] aqui").blocks.first else {
            Issue.record("paragraph"); return
        }
        #expect(inline.contains { if case .link = $0 { return true }; return false })
        let many = (0..<21).map { "![[N\($0)]]" }.joined(separator: "\n\n")
        let blocks = MarkdownParser.parse(many).blocks
        #expect(blocks.filter { if case .media = $0 { return true }; return false }.count == 20)
        if case .paragraph = blocks.last {} else { Issue.record("21st not a chip") }
    }

    @Test("wikilinks keep their heading as the fragment")
    func parserLinks() {
        guard case let .paragraph(inline)? = MarkdownParser.parse("[[Plano#Riscos e prazos]] e [[#^abc]]").blocks.first else {
            Issue.record("paragraph"); return
        }
        let dests = inline.compactMap { n -> String? in if case let .link(d, _) = n { return d }; return nil }
        #expect(dests == ["Plano.md#Riscos%20e%20prazos", "#%5Eabc"])
    }

    @Test("block ids are hidden in rendering")
    func parserHidesIDs() {
        let doc = MarkdownParser.parse("Texto ^abc\n\nOutro\n^def\n\n| a |\n|---|\n| 1 |\n^tb")
        #expect(doc.blocks.count == 3)
        if case let .paragraph(a)? = doc.blocks.first { #expect(MarkdownParser.plainText(a) == "Texto") }
        if case let .paragraph(b) = doc.blocks[1] { #expect(MarkdownParser.plainText(b) == "Outro") }
        if case let .table(t) = doc.blocks[2] { #expect(t.rows.count == 1) } else { Issue.record("table") }
    }
}
