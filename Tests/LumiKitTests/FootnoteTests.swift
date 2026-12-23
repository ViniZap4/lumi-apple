import Foundation
import Testing
@testable import LumiKit

/// Footnote definitions leave the text with their lines (SPEC-LFM).
@Suite("Footnotes: definitions and numbers")
struct FootnoteTests {
    static func refs(_ blocks: [MarkdownBlock]) -> [String] {
        func of(_ nodes: [InlineNode]) -> [String] {
            nodes.compactMap { if case let .footnoteRef(id, n) = $0 { "\(id)=\(n)" } else { nil } }
        }
        return blocks.flatMap { b -> [String] in
            switch b {
            case let .paragraph(nodes): return of(nodes)
            case let .blockQuote(inner): return refs(inner)
            case let .unorderedList(items): return items.flatMap { refs($0.blocks) }
            default: return []
            }
        }
    }

    static func notes(_ doc: MarkdownDocument) -> [MarkdownFootnote] {
        if case let .footnotes(items)? = doc.blocks.last { items } else { [] }
    }

    static func text(_ block: MarkdownBlock?) -> String? {
        switch block {
        case let .paragraph(nodes)?: MarkdownParser.plainText(nodes)
        case let .blockQuote(inner)?: text(inner.first)
        case let .unorderedList(items)?: text(items.first?.blocks.first)
        default: nil
        }
    }

    @Test("a definition between two lines: they stay one paragraph")
    func paragraph() {
        let doc = MarkdownParser.parse("x[^1]\n[^1]: n\ny")
        #expect(doc.blocks.count == 2)
        guard case let .paragraph(nodes)? = doc.blocks.first else { Issue.record("no paragraph"); return }
        #expect(MarkdownParser.plainText(nodes).hasSuffix("y"))
        #expect(Self.notes(doc).map(\.inline) == [[.text("n")]])
    }

    @Test("a definition between two items: they stay one list")
    func list() {
        let doc = MarkdownParser.parse("- a[^1]\n[^1]: n\n- b")
        guard case let .unorderedList(items)? = doc.blocks.first else { Issue.record("no list"); return }
        #expect(items.count == 2 && doc.blocks.count == 2)
    }

    @Test("numbers: the text first, then the definitions in use")
    func numbers() {
        let doc = MarkdownParser.parse("x[^1] y[^3]\n\n[^1]: see [^2]\n[^2]: two\n[^3]: three\n[^4]: unused, [^5]\n[^5]: five")
        #expect(Self.refs(doc.blocks) == ["1=1", "3=2"])
        let notes = Self.notes(doc)
        #expect(notes.map(\.id) == ["1", "3", "2"] && notes.map(\.number) == [1, 2, 3])
        #expect(notes.first?.inline.contains(.footnoteRef(id: "2", number: 3)) == true)
    }

    @Test("definitions that mention each other end")
    func circle() {
        #expect(Self.notes(MarkdownParser.parse("x[^a]\n\n[^a]: see [^b]\n[^b]: see [^a]")).map(\.id) == ["a", "b"])
    }

    @Test("a reference in a code span or escaped is not one", arguments: ["`[^b]` a[^a]", "\\[^b] a[^a]"])
    func written(_ line: String) {
        let doc = MarkdownParser.parse(line + "\n\n[^a]: A\n[^b]: B")
        #expect(Self.refs(doc.blocks) == ["a=1"])
        #expect(Self.notes(doc).map(\.id) == ["a"])
    }

    @Test("away from the first column, or without the space, it is text", arguments: ["  [^1]: x", "> [^1]: x", "- [^1]: x"])
    func elsewhere(_ line: String) {
        let doc = MarkdownParser.parse(line)
        #expect(Self.text(doc.blocks.first) == "[^1]: x" && doc.blocks.count == 1)
    }

    @Test("no space after the colon: text; in code, as written")
    func noSpace() {
        #expect(Self.text(MarkdownParser.parse("[^1]:x").blocks.first) == "[^1]:x")
        guard case let .codeBlock(_, code)? = MarkdownParser.parse("text\n\n    [^1]: x").blocks.last else { Issue.record("no code"); return }
        #expect(code.trimmingCharacters(in: .newlines) == "[^1]: x")
    }

    @Test("in a quote, of a note defined elsewhere: a reference, then the text")
    func quoted() {
        let doc = MarkdownParser.parse("> [^1]: x\n\n[^1]: n")
        #expect(Self.refs(doc.blocks) == ["1=1"])
        #expect(Self.text(doc.blocks.first)?.hasSuffix(": x") == true)
    }

    @Test("source lines and tasks count the lines that left")
    func lines() {
        let src = "a[^1]\n\n[^1]: n\n\n- [ ] b\n\n[^2]: m\nend[^2]"
        let doc = MarkdownParser.parse(src)
        #expect(Array(doc.sourceLines.prefix(3)) == [0, 4, 7])
        #expect(doc.tasks == [DrawnTask(line: "- [ ] b")])
        #expect(doc.lineCount == 8)
    }
}
