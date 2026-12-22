import Foundation
import Testing
@testable import LumiKit

/// An instruction hidden in a note must not make the AI read or write another
/// file through a link of the book.
@Suite("AI and a local book: only its own notes")
struct AILocalNotesTests {
    let base = makeTempDir("ai-book")
    var root: URL { base.appendingPathComponent("livro") }
    var outside: URL { base.appendingPathComponent("fora") }
    var notes: AILocalNotes { AILocalNotes(root: root) }

    private func link(_ rel: String, _ to: String) throws {
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(rel).path, withDestinationPath: to)
    }

    private func book() throws {
        writeFile(root, "a.md", "palavra comum\n")
        writeFile(root, "sub/b.md", "palavra na pasta\n")
        writeFile(outside, "id_rsa", "CHAVE palavra\n")
        writeFile(outside, "nota.md", "CHAVE palavra\n")
        writeFile(root, "chave.pem", "CHAVE palavra\n")
        writeFile(root, ".env.md", "CHAVE palavra\n")
        try link("rsa.md", outside.appendingPathComponent("id_rsa").path)
        try link("fora.md", "../fora/nota.md")
        try link("pem.md", "chave.pem")
        try link("oculta.md", ".env.md")
        try link("morta.md", outside.appendingPathComponent("nova.md").path)
        try link("docs", outside.path)
        try link("dentro.md", "sub/b.md")
        #expect(mkfifo(root.appendingPathComponent("cano.md").path, 0o600) == 0)
    }

    @Test("reading, finding and editing stop at the book: linked files, linked folders, hidden files, other kinds")
    func reads() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try book()
        #expect(notes.text("a.md") == "palavra comum\n" && notes.resolve("a") == "a.md" && notes.resolve("B") == "sub/b.md")
        #expect(notes.text("dentro.md") == "palavra na pasta\n") // a link to a note of the book
        for p in ["rsa.md", "rsa", "fora.md", "pem.md", "oculta.md", "morta.md", "docs/nota.md", "docs/nota", "docs/id_rsa", "chave.pem", ".env.md", "cano.md",
                  "../fora/nota.md", outside.appendingPathComponent("nota.md").path] {
            #expect(notes.resolve(p) == nil, "\(p)")
            #expect(notes.text(p) == nil, "\(p)")
            #expect(!notes.replace(p, "CHAVE palavra\n", with: "x"), "\(p)")
        }
        #expect(notes.paths() == ["a.md", "dentro.md", "sub/b.md"])
        #expect(Set(notes.search("palavra", limit: 20).map(\.path)) == ["a.md", "dentro.md", "sub/b.md"])
        #expect(notes.search("CHAVE", limit: 20).isEmpty)
        #expect(notes.replace("a.md", "palavra comum\n", with: "outra\n") && notes.text("a.md") == "outra\n")
    }

    @Test("a new note goes in the book and over nothing")
    func creates() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try book()
        for p in ["docs/CLAUDE.md", "docs/novo/x.md", "morta.md", "rsa.md", "a.md", "x.sh", "x", ".git/x.md", "../x.md", "sub/../../x.md"] {
            #expect(throws: (any Error).self, "\(p)") { try notes.create(p, "x") }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).sorted() == ["id_rsa", "nota.md"])
        #expect(try String(contentsOf: outside.appendingPathComponent("id_rsa"), encoding: .utf8) == "CHAVE palavra\n")
        try notes.create("nova/pasta/n.md", "oi\n")
        #expect(notes.text("nova/pasta/n.md") == "oi\n")
    }
}
