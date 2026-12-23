import Foundation
import Testing
@testable import LumiKit

/// A click on a drawn checkbox changes that task's line and no other: the
/// text can hold `- [ ]` that the reader does not draw, and can change
/// between the drawing and the click.
@Suite("Task clicks: the drawn task and its line")
struct TaskClickTests {
    /// Each drawn task clicked on its own: the lines that changed, by text.
    static func clicked(_ src: String) -> [String] {
        MarkdownParser.parse(src).tasks.map { t in
            guard let at = MarkdownTasks.offset(of: t, in: src),
                  let edits = MarkdownTasks.statusEdits(in: src, markerOffset: at, change: .cycle) else { return "refused" }
            let old = src.components(separatedBy: "\n"), new = TextEdit.apply(edits, to: src).components(separatedBy: "\n")
            guard old.count == new.count else { return "other lines" }
            return zip(old, new).filter { $0 != $1 }.map(\.1).joined(separator: "|")
        }
    }

    static let cases: [(name: String, src: String, want: [String])] = [
        ("an HTML comment", "- [ ] a\n\n<!--\n- [ ] hidden\n-->\n\n- [ ] b\n", ["- [/] a", "- [/] b"]),
        ("a comment inside a list", "- [ ] a\n<!-- - [ ] x\n- [ ] hidden -->\n\ntext\n\n- [ ] b\n", ["- [/] a", "- [/] b"]),
        ("an HTML block", "<div>\n- [ ] hidden\n</div>\n\n- [ ] b\n", ["- [/] b"]),
        ("indented code", "text\n\n    - [ ] code\n\n- [ ] b\n", ["- [/] b"]),
        ("fenced code", "```\n- [ ] code\n```\n\n~~~\n- [ ] code\n~~~\n\n- [ ] b\n", ["- [/] b"]),
        ("a quote", "> - [ ] quoted\n\n- [ ] b\n", ["> - [/] quoted", "- [/] b"]),
        ("a nested list", "- [ ] a\n  - [ ] inside\n    1. [ ] deeper\n- plain\n- [x] b\n", ["- [/] a", "  - [/] inside", "    1. [/] deeper", "- [ ] b"]),
        ("a list in a marker's own line", "- - [ ] two\n- [ ] b\n", ["- - [/] two", "- [/] b"]),
        ("callouts, folded too", "> [!note]- Title\n> - [ ] in it\n\n> [!tip] Other\n> text\n> - [ ] too\n\n- [ ] b\n",
         ["> - [/] in it", "> - [/] too", "- [/] b"]),
        ("a transcluded note, whose tasks are its own", "![[Other note]]\n\n- [ ] b\n", ["- [/] b"]),
        ("maths over several lines", "$$\na\nb\n$$\n\n- [ ] b\n", ["- [/] b"]),
        ("twins, one of them hidden", "<!--\n- [ ] b\n-->\n\n- [ ] b\n\ntext\n\n- [ ] b\n", ["- [/] b", "- [/] b"]),
    ]

    @Test("the drawn task is the one that changes", arguments: cases)
    func drawn(_ c: (name: String, src: String, want: [String])) {
        #expect(Self.clicked(c.src) == c.want, "\(c.name)")
    }

    @Test("of twins, the one clicked: the hidden line stays")
    func twins() throws {
        let src = "<!--\n- [ ] b\n-->\n\n- [ ] b\n\ntext\n\n- [ ] b\n"
        let tasks = MarkdownParser.parse(src).tasks
        #expect(tasks == [DrawnTask(line: "- [ ] b", nth: 1, copies: 3), DrawnTask(line: "- [ ] b", nth: 2, copies: 3)])
        let at = try #require(MarkdownTasks.offset(of: tasks[1], in: src))
        #expect((src as NSString).substring(from: at) == " ] b\n")
    }

    @Test("text that changed between the drawing and the click: the line is followed, or nothing is written")
    func changed() throws {
        let src = "- [ ] a\n- [ ] b\n"
        let b = try #require(MarkdownParser.parse(src).tasks.last)
        // tasks came in above: still b
        let moved = "- [ ] new\n<!-- - [ ] x -->\n- [ ] a\n- [ ] b\n"
        let at = try #require(MarkdownTasks.offset(of: b, in: moved))
        #expect((moved as NSString).substring(from: at) == " ] b\n")
        // b is gone, renamed, already done, or has a twin now
        for now in ["- [ ] a\n", "- [ ] a\n- [ ] c\n", "- [ ] a\n- [x] b\n", "- [ ] b\n- [ ] a\n- [ ] b\n", ""] {
            #expect(MarkdownTasks.offset(of: b, in: now) == nil, "\(now)")
        }
    }

    @Test("a file with CRLF line ends")
    func crlf() throws {
        let src = "# T\r\n\r\n- [ ] a\r\n- [ ] b\r\n"
        let b = try #require(MarkdownParser.parse(src).tasks.last)
        let at = try #require(MarkdownTasks.offset(of: b, in: src))
        #expect((src as NSString).substring(with: NSRange(location: at, length: 4)) == " ] b")
    }

    @Test("the tasks are those of the blocks, in their order; every one has its line")
    func count() {
        for c in Self.cases {
            func n(_ blocks: [MarkdownBlock]) -> Int {
                blocks.reduce(0) { sum, b in
                    switch b {
                    case let .unorderedList(items), let .orderedList(_, items):
                        return sum + items.reduce(0) { $0 + ($1.checkbox == nil ? 0 : 1) + n($1.blocks) }
                    case let .blockQuote(inner): return sum + n(inner)
                    case let .callout(callout): return sum + n(callout.blocks)
                    default: return sum
                    }
                }
            }
            let doc = MarkdownParser.parse(c.src)
            #expect(doc.tasks.count == n(doc.blocks) && doc.tasks.allSatisfy { $0.copies > 0 }, "\(c.name)")
        }
    }

    @MainActor
    @Test("a card's description: the drawn task, past one in a comment; a line that is gone changes nothing")
    func card() throws {
        let board = "---\nkanban-plugin: board\n---\n\n## A fazer\n\n- [ ] Card\n\t<!--\n\t- [ ] hidden\n\t-->\n\t- [ ] um\n\t- [ ] dois\n\n## Feito\n"
        let doc = MemoryLiveText(board)
        let m = KanbanBoardModel(doc: doc)
        let vm = try #require(m.lanes.first?.cards.first)
        let tasks = MarkdownParser.parse(vm.meta.body).tasks
        #expect(tasks.map(\.line) == ["- [ ] um", "- [ ] dois"])
        m.setCardTask(vm, drawn: try #require(tasks.last), .cycle)
        #expect(doc.read() == board.replacingOccurrences(of: "- [ ] dois", with: "- [/] dois"))
        let now = doc.read()
        m.setCardTask(vm, drawn: try #require(tasks.last), .cycle)
        #expect(doc.read() == now)
    }
}
