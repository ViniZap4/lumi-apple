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

    @Test("tags are read however they are written, and a day alone is a date")
    func shapes() {
        func read(_ yaml: String) -> Frontmatter { FrontmatterParser.split("---\n" + yaml + "\n---\n").frontmatter }
        for t in ["tags:\n    - a # um\n\n    # dois\n    - 'b, c'", "tags: [a, 'b, c'] # x", "tags: [a,\n  \"b, c\"\n  ]", "tags:\n- a\n- \"b, c\"", "tags: # x\n  - a\n  - b, c"] {
            #expect(read(t).tags == ["a", "b, c"], "\(t)")
        }
        #expect(read("tags: a, b").tags == ["a", "b"] && read("tags: []").tags.isEmpty && read("tags:").tags.isEmpty)
        let day = read("created_at: 2026-02-16 # à mão").createdAt
        #expect(day.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) } == DateComponents(year: 2026, month: 2, day: 16))
        #expect(read("created_at: 2026-02-16T11:00:00.5Z").createdAt != nil && read("created_at: ontem").createdAt == nil)
        #expect(read("id: 'a' # b").id == "a" && read("title:\n  - a").title == nil && read("title: # nada").title == nil)
    }

    @Test("1294827 item 3: a title written by another tool is read as YAML reads it", arguments: [
        (#"title: "Caf\xE9: x""#, "Café: x"), (#"title: "a\u00e9 \U0001F600""#, "aé 😀"), (#"title: "\ud83d\ude00""#, "😀"), (#"title: "um\ndois""#, "um dois"),
        (#"title: "a \"b\" \\c \/d""#, #"a "b" \c /d"#), (#"title: "x" # why"#, "x"), ("title: 'it''s'", "it's"), (#"title: caf\u00e9"#, #"caf\u00e9"#),
        ("title: >-\n  um\n\n  dois", "um dois"), ("title: |\n  um", "um"), ("title: \"um\n  dois\"", "um dois"), ("title:\n  um", "um"), ("title: 123", "123"),
    ])
    func titleKept(_ yaml: String, _ title: String) {
        #expect(FrontmatterParser.split("---\n" + yaml + "\nx: 1\n---\nbody").frontmatter.title == title)
    }

    @Test("a title lumi changes is written so that it reads back, whatever is in it", arguments: ["a: \"b\" \\c", "um\ndois", "a\tb: c", "true", "\u{1B}x", "it's", "é: \\xE9"])
    func titleChanged(_ title: String) {
        let text = FileOperations.retitled("---\ntitle: \"Caf\\xE9\"\n---\n", title)
        #expect(text.split(separator: "\n").count == 3)
        #expect(FrontmatterParser.split(text).frontmatter.title == title.replacingOccurrences(of: "\n", with: " "))
    }

    @Test("1294827 item 5: a title of several lines with a blank one in it is replaced whole; the same title is left as it is")
    func retitleLines() {
        let t = "---\ntitle: >\n  um\n\n  dois\n\nid: a\n---\n"
        #expect(FileOperations.retitled(t, "Novo") == "---\ntitle: Novo\n\nid: a\n---\n")
        for same in [("---\ntitle: \"Caf\\xE9: x\"\n---\n", "Café: x"), (t, "um dois")] { #expect(FileOperations.retitled(same.0, same.1) == same.0) }
    }
}
