import Foundation
import Testing
@testable import LumiKit

/// A save after the body was edited: the header is the person's. Every byte
/// of it stays but the `updated_at` line.
@MainActor
@Suite("Saving a note keeps its header")
struct HeaderSaveTests {
    /// The file `text` after one more letter in the body, saved by the editor.
    static func saved(_ text: String, name: String = "n.md", _ edit: (EditorState) -> Void = { $0.currentText += "x" }) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        let e = EditorState()
        e.load(noteID: name, at: url, vaultRoot: dir)
        edit(e)
        e.save()
        #expect(!e.isUnsettled)
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    /// `text` with no top-level `updated_at` line.
    static func unstamped(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        for l in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) where !l.starts(with: "updated_at:".utf8) { out += Array(l) + [0x0A] }
        return out
    }

    static func stamps(_ text: String) -> Int { text.utf8.split(separator: 0x0A).count { $0.starts(with: "updated_at:".utf8) } }

    nonisolated static let longform = "title: Capítulo 1\nlongform:\n  format: scenes\n  title: Romance\n  workflow: Default"

    @Test("B1: only `updated_at` changes, whatever the header holds", arguments: [
        longform,
        "title: T\nmapa:\n  a:\n    b: 1\n    c:\n      - x\n  id: outro\n  tags: [z]",
        "created_at: 2026-02-16\ntitle: T", "created_at: 2026-02-16T11:00:00Z # à mão\ntitle: T", "created_at: \"ontem\"",
        "tags:\n    - a\n    - b", "tags: [a, b, \"c d\"]", "tags: [a, b] # duas", "tags:\n  - a # uma\n  # outra\n  - b", "tags: []", "tags:\n- a\n- b",
        "title: T\n\n\nid: a\n", "resumo: |\n  um\n\n  dois\n\ntitle: T", "resumo: >-\n  um\n\n   dois\n# fim\nid: a",
        "title: Um\nid: a\ntitle: Dois", "zeta: 1\ntitle: T\nid: a\nalfa: 2", "# antes\ntitle: T # depois\n# fim", "\"title\": T\n'id': a",
        "title: T\nupdated_at: 2020-01-01T00:00:00Z\nid: a", "updated_at: 2020-01-01T00:00:00Z # máquina\ntitle: T", "longform:\n  updated_at: nunca\ntitle: T",
        "Prioridade é: alta\ntitle:   T", "obj: {a: 1, b: [2, 3]}\nancora: &x\n  k: v", "",
    ])
    func bytes(_ yaml: String) throws {
        for eol in ["\n", "\r\n"] {
            for bom in ["", "\u{FEFF}"] {
                let head = bom + ("---\n" + (yaml.isEmpty ? "" : yaml + "\n") + "---\n").replacingOccurrences(of: "\n", with: eol)
                let text = head + "corpo" + eol
                let out = try Self.saved(text)
                #expect(Self.unstamped(out) == Self.unstamped(text + "x"), "\(out)")
                #expect(Self.stamps(out) == 1, "\(out)")
                #expect(eol == "\n" || !out.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "\(out)")
                // and again: nothing grows
                #expect(try Self.unstamped(Self.saved(out)) == Self.unstamped(text + "xx"))
            }
        }
    }

    @Test("a header that never closes, one that is not YAML, and none at all: not one byte is added", arguments: [
        "---\ntitle: T\nid: a\ncorpo\n", "---\r\ntitle: T\r\n", "---\n", "corpo\n", "", "\u{FEFF}corpo\n", "# T\n\n---\n\nid: a\n---\n",
        // what a save made of B1's note, before
        "---\ntitle: Romance\n  workflow: Default\nlongform:\n---\ncorpo\n", "---\n  title: T\n---\ncorpo\n", "---\ntitle: \"T\n---\ncorpo\n",
        "---\ntags: [a, b\n---\ncorpo\n", "---\num texto entre linhas\n---\ncorpo\n",
    ])
    func untouched(_ text: String) throws {
        #expect(try Array(Self.saved(text).utf8) == Array((text + "x").utf8))
    }

    @Test("an empty header, and another `---` later in the body: the body starts after the first one")
    func emptyHeader() throws {
        let text = "---\n---\num\n\n---\ntitle: não\n---\nfim\n"
        let out = try Self.saved(text) { e in
            #expect(e.currentText == "um\n\n---\ntitle: não\n---\nfim\n")
            #expect(e.frontmatter.title == nil)
            e.currentText += "x"
        }
        #expect(Self.unstamped(out) == Self.unstamped(text + "x"))
    }

    @Test("a header that ends the file: the first text typed goes on a line of its own")
    func noBody() throws {
        let out = try Self.saved("---\nid: a\n---") { $0.currentText = "oi" }
        #expect(Self.unstamped(out) == Self.unstamped("---\nid: a\n---\noi"))
    }

    @Test("a typed key counts only at the start of a line")
    func columnZero() {
        let fm = FrontmatterParser.split("---\n" + Self.longform + "\n---\n").frontmatter
        #expect(fm.title == "Capítulo 1")
        let nested = FrontmatterParser.split("---\nx:\n  id: a\n  tags: [b]\n  created_at: 2026-01-01T00:00:00Z\n---\n").frontmatter
        #expect(nested.id == nil && nested.tags.isEmpty && nested.createdAt == nil && nested.title == nil)
    }

    /// A small, repeatable generator.
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (state ^ (state >> 29)) &* 0x9E3779B97F4A7C15
        }
    }

    @Test("property: random headers, the body edited, the same bytes")
    func random() throws {
        var g = Dice(state: 20261222)
        let pieces = [
            "title: Capítulo 1", "title: \"a\\u00e9: b\" # c", "title: >-\n  um\n\n  dois", "id: x-1", "tags: [a, 'b c']", "tags:\n    - a\n\n    - b # c", "tags:\n- a",
            "created_at: 2026-02-16", "created_at: 2026-02-16T11:00:00-03:00", "updated_at: 2020-01-01T00:00:00Z", "updated_at:", "", "", "# comentário", "   ",
            "longform:\n  format: scenes\n  title: Romance\n  updated_at: x", "resumo: |+\n  a\n\n    b\n", "projects:\n  - \"[[X]]\"\n  - ../a b.md", "a.b_c: {x: [1, 2]}",
            "url: https://x.y/z#k", "'com: dois': 1", "emoji 😀: ação", "nulo: ~", "mapa:\n  - a: 1\n    b: 2\n  -\n    c",
        ]
        for n in 0..<400 {
            let eol = Bool.random(using: &g) ? "\n" : "\r\n"
            let yaml = (0..<Int.random(in: 0...8, using: &g)).map { _ in pieces.randomElement(using: &g)! + "\n" }.joined()
            let body = ["", "\n", "# T\n", "a\n---\nb\n", "---\n", "😀 fim"].randomElement(using: &g)!
            let text = (Int.random(in: 0..<5, using: &g) == 0 ? "\u{FEFF}" : "") + ("---\n" + yaml + "---\n" + body).replacingOccurrences(of: "\n", with: eol)
            let out = try Self.saved(text)
            // Of two `updated_at`, only the one that counts is written.
            #expect(Self.unstamped(out) == Self.unstamped(text + "x"), "\(n): \(text.debugDescription) \(out.debugDescription)")
            if Self.unstamped(out) != Self.unstamped(text + "x") { break }
        }
    }

    // MARK: One key changed, and the file's text

    @Test("a title changes the line that counts, and only that one", arguments: [
        ("title: Um\nid: a # x\ntitle: Dois # fica", "title: Um\nid: a # x\ntitle: Novo # fica"),
        (longform, longform.replacingOccurrences(of: "Capítulo 1", with: "Novo")),
        ("longform:\n  title: Romance", "longform:\n  title: Romance"), ("title:   >-\n    um\n\n    dois\n\nid: a", "title:   Novo\n\nid: a"),
        ("\"title\" : 'x'  \nid: a", "\"title\" : Novo\nid: a"), ("title: \"T\nid: a", "title: \"T\nid: a"),
        ("title: T\u{A0} # x", "title: Novo # x"), ("title: T\u{A0}", "title: Novo"), ("tags: [\n  a\n]\ntitle: T", "tags: [\n  a\n]\ntitle: Novo"),
        ("\"a\\\"b\": 1\ntitle: T", "\"a\\\"b\": 1\ntitle: Novo"),
    ])
    func retitled(_ yaml: String, _ want: String) {
        for eol in ["\n", "\r\n"] {
            func file(_ y: String) -> String { ("---\n" + y + "\n---\ntitle: corpo\n").replacingOccurrences(of: "\n", with: eol) }
            #expect(Array(FileOperations.retitled(file(yaml), "Novo").utf8) == Array(file(want).utf8))
        }
    }

    @Test("an id goes into the header there is, whatever its line endings, and never makes a second one")
    func ids() {
        #expect(LinkScan.withID("---\r\ntitle: T\r\n---\r\nx", id: "n") == "---\r\nid: n\r\ntitle: T\r\n---\r\nx")
        #expect(LinkScan.withID("---\n---\nx", id: "n") == "---\nid: n\n---\nx")
        #expect(LinkScan.withID("\u{FEFF}---\ntitle: T\n---\nx", id: "n") == "\u{FEFF}---\nid: n\ntitle: T\n---\nx")
        #expect(LinkScan.setID("---\nx:\n  id: a\n---\n", id: "n") == "---\nid: n\nx:\n  id: a\n---\n")
        #expect(!LinkScan.hasFrontmatterID("---\nx:\n  id: a\n---\n") && LinkScan.hasFrontmatterID("---\nid:\n---\n"))
    }

    /// An open note, its folder gone at the end.
    static func opened<T>(_ text: String, _ run: (EditorState, URL) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("n.md")
        try Data(text.utf8).write(to: url)
        let e = EditorState()
        e.load(noteID: "n.md", at: url, vaultRoot: dir)
        return try run(e, url)
    }

    /// `note.meta.set`, as the issue panel and the properties plan it.
    static func setMeta(_ e: EditorState, _ key: String, _ value: String, live: EditorState.Live? = nil) throws -> (before: String, after: String, ok: Bool) {
        let before = e.file(live.map(\.text))
        let ctx = OpCtx(kind: "markdown", frontmatter: "inline", meta: Ops.readFrontmatter(GS(before)))
        let out = try Ops.run("note.meta.set", GS(before), JV.obj(["set": JV.obj(pairs: [(GS(key), .str(GS(value)))])]), ctx)
        return (before, try OpsEdits.applyWire(before, out.edits), e.applyFile(out.edits.reversed().map(\.textEdit), before: before, live: live))
    }

    @Test("a property set on an open note goes to the header it has: no second header in the body")
    func openNoteProperty() throws {
        for mark in ["", "\u{FEFF}"] {
            let text = mark + "---\n" + Self.longform + "\nstatus: todo\n---\ncorpo\n"
            try Self.opened(text) { e, url in
                #expect(e.file() == String(text.unicodeScalars.dropFirst(mark.isEmpty ? 0 : 1)))
                let r = try Self.setMeta(e, "status", "doing")
                #expect(r.ok && e.currentText == "corpo\n" && !e.isUnsettled)
                let disk = String(decoding: try Data(contentsOf: url), as: UTF8.self)
                #expect(Self.unstamped(disk) == Self.unstamped(text.replacingOccurrences(of: "todo", with: "doing")))
                #expect(NoteHeader.same(e.file(), r.after))
                // undone, though the save wrote its time in between
                #expect(e.applyFile([TextDiff.edit(from: r.after, to: r.before)!], before: r.after))
                #expect(Self.unstamped(e.file()) == Self.unstamped(r.before) && Self.stamps(e.file()) == 1)
                // another text by now: nothing changes
                e.currentText += "mais\n"
                let held = e.file()
                #expect(!e.applyFile([TextEdit(location: 0, length: 1, replacement: "x")], before: r.before) && e.file() == held)
            }
        }
    }

    @Test("with an editor on the note, its unsaved text is what is planned on; the body's edits are the editor's, the header's are saved")
    func openEditor() throws {
        try Self.opened("---\nstatus: todo\n---\ncorpo\n") { e, url in
            var typed = "corpo e mais\n", got: [[TextEdit]] = []
            func live() -> EditorState.Live { .init(text: typed) { got.append($0); typed = TextEdit.apply($0, to: typed) } }
            let set = try Self.setMeta(e, "status", "doing", live: live())
            #expect(set.ok)
            #expect(got.isEmpty && e.header.text.contains("status: doing"))
            #expect(try String(contentsOf: url, encoding: .utf8).hasSuffix("corpo e mais\n"))
            let before = e.file(typed), at = (before as NSString).range(of: "corpo").location
            #expect(e.applyFile([TextEdit(location: at, length: 5, replacement: "texto")], before: before, live: live()))
            #expect(got == [[TextEdit(location: 0, length: 5, replacement: "texto")]] && typed == "texto e mais\n" && e.currentText == typed)
        }
    }

    @Test("a header change that cannot be saved leaves the note as it was")
    func notSaved() throws {
        try Self.opened("---\nstatus: todo\n---\ncorpo\n") { e, url in
            try Data("---\nstatus: fora\n---\ncorpo\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
            let set = try Self.setMeta(e, "status", "doing")
            #expect(!set.ok)
            #expect(e.file() == "---\nstatus: todo\n---\ncorpo\n" && !e.isDirty && e.status == .conflict)
            #expect(try String(contentsOf: url, encoding: .utf8).contains("fora"))
        }
    }

    @Test("a header typed in the editor of a plain note: the body's edits are counted from the note, and a failed save gives it all back", arguments: [true, false])
    func typedHeader(saves: Bool) throws {
        try Self.opened("corpo\n") { e, url in
            let was = "---\nstatus: todo\n---\ncorpo\n"
            var typed = was
            func live() -> EditorState.Live { .init(text: typed) { typed = TextEdit.apply($0, to: typed) } }
            if !saves {
                try Data("de fora\n".utf8).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
            }
            let before = e.file(typed), at = (before as NSString).range(of: "corpo").location
            #expect(before == was)
            #expect(e.applyFile([TextEdit(location: at, length: 5, replacement: "texto")], before: before, live: live()) == saves)
            if saves {
                #expect(typed == "texto\n" && e.currentText == typed && e.header.text.contains("status: todo") && Self.stamps(e.header.text) == 1)
                #expect(try Self.unstamped(String(contentsOf: url, encoding: .utf8)) == Self.unstamped("---\nstatus: todo\n---\ntexto\n"))
            } else {
                #expect(typed == was && e.currentText == was && e.header == NoteHeader() && e.status == .conflict)
                #expect(try String(contentsOf: url, encoding: .utf8) == "de fora\n")
            }
        }
    }

    @Test("two headers that say the same, however written; a difference in any level is one", arguments: [
        ("id: a\ntags: [x, y]", "tags:\n  - x\n  - y\nid: \"a\"", true), ("a: 1 # um", "a: 1", true), ("a: 1", "a: 1\nb: 2", false),
        ("t: |\n  um\n  dois", "t: |\n  um\n  três", false), ("m:\n  a:\n    b: 1", "m:\n  a:\n    b: 2", false), ("m:\n  a: 1", "m:\n    a: 1", true),
        ("m:\n  a:\n    b: 1", "m:\n  a:\n  b: 1", false), ("t: |\n  um\n    dois", "t: |\n  um\n  dois", false),
        ("a: x", "a: y", false), ("a: [x]", "a: [x, y]", false),
    ])
    func says(_ a: String, _ b: String, _ same: Bool) {
        func h(_ y: String) -> NoteHeader { NoteHeader.split("---\n" + y + "\n---\n").header }
        #expect(h(a).says(h(b)) == same && h(b).says(h(a)) == same)
    }

    @Test("a board and a canvas are saved as they are")
    func structured() throws {
        let board = "---\nkanban-plugin: board\n---\n\n## A\n"
        #expect(try Self.saved(board) == board + "x")
        #expect(try Self.saved("{}", name: "c.canvas") == "{}x")
    }

    @Test("a copy gets its own id and title, and keeps the rest of the header")
    func duplicate() throws {
        try Self.opened("---\n" + Self.longform + "\nid: a\n---\ncorpo\n") { _, url in
            let copy = try FileOperations.duplicateNote(at: url)
            let want = "---\n" + Self.longform.replacingOccurrences(of: "Capítulo 1", with: "Capítulo 1 (copy)") + "\nid: n-copy\n---\ncorpo\n"
            #expect(try String(contentsOf: copy, encoding: .utf8) == want)
        }
    }

    @Test("a copy of a canvas is a canvas, with the same text")
    func duplicateCanvas() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("mapa.canvas")
        try Data(FileOperations.emptyCanvas.utf8).write(to: url)
        for name in ["mapa-copy.canvas", "mapa-copy-2.canvas"] {
            let copy = try FileOperations.duplicateNote(at: url)
            #expect(copy.lastPathComponent == name)
            #expect(try String(contentsOf: copy, encoding: .utf8) == FileOperations.emptyCanvas)
        }
    }
}
