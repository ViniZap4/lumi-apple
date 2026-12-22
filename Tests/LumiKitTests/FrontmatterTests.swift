import Testing
import Foundation
@testable import LumiKit

@Suite("Frontmatter parser")
struct FrontmatterParserTests {
    @Test("returns empty when no frontmatter block")
    func noFrontmatter() {
        let (fm, body) = FrontmatterParser.split("# Hello\n\nworld")
        #expect(fm.id == nil)
        #expect(fm.title == nil)
        #expect(body == "# Hello\n\nworld")
    }

    @Test("parses id, title, and tags list")
    func basic() {
        let source = """
        ---
        id: my-note
        title: My Note
        tags:
          - foo
          - bar
        ---
        body content
        """
        let (fm, body) = FrontmatterParser.split(source)
        #expect(fm.id == "my-note")
        #expect(fm.title == "My Note")
        #expect(fm.tags == ["foo", "bar"])
        #expect(body == "body content")
    }

    @Test("parses inline tag list")
    func inlineList() {
        let source = """
        ---
        title: T
        tags: [a, b, "c d"]
        ---
        x
        """
        let (fm, _) = FrontmatterParser.split(source)
        #expect(fm.tags == ["a", "b", "c d"])
    }

    @Test("parses ISO 8601 timestamps")
    func timestamps() {
        let source = """
        ---
        created_at: 2026-02-16T11:00:00Z
        updated_at: 2026-02-16T11:05:00Z
        ---
        """
        let (fm, _) = FrontmatterParser.split(source)
        #expect(fm.createdAt != nil)
        #expect(fm.updatedAt != nil)
        #expect(fm.updatedAt! > fm.createdAt!)
    }

    @Test("preserves unknown keys verbatim")
    func unknownKeys() {
        let source = """
        ---
        title: T
        custom: hello
        another: 42
        ---
        body
        """
        let (fm, _) = FrontmatterParser.split(source)
        #expect(fm.title == "T")
        #expect(fm.unknownLines.contains("custom: hello"))
        #expect(fm.unknownLines.contains("another: 42"))
    }

    @Test("preserves unknown list keys")
    func unknownListKeys() {
        let source = """
        ---
        title: T
        aliases:
          - one
          - two
        ---
        """
        let (fm, _) = FrontmatterParser.split(source)
        #expect(fm.unknownLines.contains("aliases:"))
        #expect(fm.unknownLines.contains("  - one"))
        #expect(fm.unknownLines.contains("  - two"))
    }

    @Test("unknown list items keep their quotes: projects of an issue survive a save (LUMI-246)")
    func unknownListQuotes() {
        let source = """
        ---
        title: "Teste LUMI-221: Kanban"
        lumi: issue
        projects:
          - "[[Meus testes]]"
        labels:
          - teste
        ---
        body
        """
        let (fm, body) = FrontmatterParser.split(source)
        let out = FrontmatterParser.serialize(fm) + body
        #expect(out.contains("  - \"[[Meus testes]]\"\n"))
        #expect(!out.contains("  - [[Meus testes]]"))
        #expect(out.contains("  - teste\n"))
        // A title starting with a YAML indicator is quoted.
        var t = Frontmatter(); t.title = "[[x]] y"
        #expect(FrontmatterParser.serialize(t).contains("title: \"[[x]] y\""))
    }

    @Test("serialize emits known + unknown in stable order")
    func serializeOrder() {
        let fm = Frontmatter(
            id: "n",
            title: "Note",
            tags: ["a", "b"],
            unknownLines: ["custom: x"]
        )
        let out = FrontmatterParser.serialize(fm)
        #expect(out.hasPrefix("---\n"))
        #expect(out.contains("id: n"))
        #expect(out.contains("title: Note"))
        #expect(out.contains("  - a"))
        #expect(out.contains("custom: x"))
        #expect(out.hasSuffix("---\n"))
    }

    @Test("roundtrip preserves shape for typical note")
    func roundtrip() {
        let source = """
        ---
        id: abc
        title: ABC
        tags:
          - x
          - y
        custom: hi
        ---
        # Body
        text
        """
        let (fm, body) = FrontmatterParser.split(source)
        let reserialized = FrontmatterParser.serialize(fm) + body
        let (fm2, body2) = FrontmatterParser.split(reserialized)
        #expect(fm2.id == fm.id)
        #expect(fm2.title == fm.title)
        #expect(fm2.tags == fm.tags)
        #expect(fm2.unknownLines == fm.unknownLines)
        #expect(body2 == body)
    }

    /// What a save writes for the title lines of `yaml`.
    private func saved(_ yaml: String) -> (title: String?, text: String) {
        let fm = FrontmatterParser.split("---\n" + yaml + "\nx: 1\n---\nbody").frontmatter
        return (fm.title, FrontmatterParser.serialize(fm))
    }

    @Test("1294827 item 3: a title written by another tool keeps its own line when a note is saved, and is read as YAML reads it", arguments: [
        (#"title: "Caf\xE9: x""#, "Café: x"), (#"title: "a\u00e9 \U0001F600""#, "aé 😀"), (#"title: "\ud83d\ude00""#, "😀"), (#"title: "um\ndois""#, "um dois"),
        (#"title: "a \"b\" \\c \/d""#, #"a "b" \c /d"#), (#"title: "x" # why"#, "x"), ("title: 'it''s'", "it's"), (#"title: caf\u00e9"#, #"caf\u00e9"#),
        ("title: >-\n  um\n\n  dois", "um dois"), ("title: |\n  um", "um"), ("title: \"um\n  dois\"", "um dois"), ("title:\n  um", "um"), ("title: 123", "123"),
    ])
    func titleKept(_ yaml: String, _ title: String) {
        let s = saved(yaml)
        #expect(s.title == title)
        #expect(s.text == "---\n" + yaml + "\nx: 1\n---\n")
    }

    @Test("a title lumi changes is written so that it reads back, whatever is in it", arguments: ["a: \"b\" \\c", "um\ndois", "a\tb: c", "true", "\u{1B}x", "it's", "é: \\xE9"])
    func titleChanged(_ title: String) {
        var fm = FrontmatterParser.split("---\ntitle: \"Caf\\xE9\"\n---\n").frontmatter
        fm.title = title
        let line = FrontmatterParser.serialize(fm)
        #expect(line.split(separator: "\n").count == 3)
        #expect(FrontmatterParser.split(line).frontmatter.title == title.replacingOccurrences(of: "\n", with: " "))
    }

    @Test("1294827 item 5: a title of several lines with a blank one in it is replaced whole; the same title is left as it is")
    func retitleLines() {
        let t = "---\ntitle: >\n  um\n\n  dois\n\nid: a\n---\n"
        #expect(FileOperations.retitled(t, "Novo") == "---\ntitle: Novo\n\nid: a\n---\n")
        for same in [("---\ntitle: \"Caf\\xE9: x\"\n---\n", "Café: x"), (t, "um dois")] { #expect(FileOperations.retitled(same.0, same.1) == same.0) }
    }
}
