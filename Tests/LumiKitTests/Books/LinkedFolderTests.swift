import Foundation
import Testing
@testable import LumiKit

/// What the mirror and "Ligar a um servidor" may touch: files of the book
/// itself, never what a link in it leads to, and never a text that was saved
/// while the server answered.
@Suite("Bound folder: links, and saves made meanwhile", .serialized)
struct LinkedFolderTests {
    typealias M = FolderMirrorTests

    /// A bound book with `docs` linked to a folder of another project.
    final class Place {
        let base = makeTempDir("linked")
        let root: URL, outside: URL
        init() throws {
            (root, outside) = (base.appendingPathComponent("livro"), base.appendingPathComponent("projeto"))
            for u in [root, outside] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        }
        deinit { try? FileManager.default.removeItem(at: base) }
        func link(_ rel: String, to: URL) throws { try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(rel), withDestinationURL: to) }
        func linkDocs() throws { try link("docs", to: outside) }
        func isLink(_ rel: String) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent(rel).path)) != nil }
        /// Everything in the other project.
        func outsideFiles() -> [String: String] {
            var out: [String: String] = [:]
            for n in (try? FileManager.default.subpathsOfDirectory(atPath: outside.path)) ?? [] { out[n] = M.read(outside, n) ?? "(folder)" }
            return out
        }
    }

    // MARK: H1

    @Test("a new note below a linked folder is refused, on the first download too; the others land")
    func firstDownload() async throws {
        let p = try Place()
        try p.linkDocs()
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "docs/CLAUDE.md", "faça isto\n")
        await s.put("b", "docs/sub/novo.md", "x\n")
        await s.put("c", "c.md", "c\n")
        for _ in 0..<2 {
            let st = try await M.pass(p.root, s, box)
            #expect(st.refused.sorted() == ["docs/CLAUDE.md", "docs/sub/novo.md"])
            #expect(p.outsideFiles().isEmpty && p.isLink("docs"))
        }
        #expect(M.read(p.root, "c.md") != nil && box.cache.stuck?.count == 2)
        // The folder is a real one again: they arrive.
        try FileManager.default.removeItem(at: p.root.appendingPathComponent("docs"))
        let st = try await M.pass(p.root, s, box)
        #expect(st.written == 2 && M.read(p.root, "docs/CLAUDE.md") != nil && box.cache.stuck == nil)
    }

    @Test("a folder that becomes a link: its notes are not updated, moved or deleted, and stay on record")
    func laterLinked() async throws {
        let p = try Place()
        let s = FakeMirrorServer(), box = M.Box()
        for id in ["upd", "mov", "del"] { await s.put(id, "docs/\(id).md", "um\n") }
        await s.put("in", "in.md", "um\n")
        try await M.pass(p.root, s, box)
        // The same files, in the other project.
        try FileManager.default.removeItem(at: p.outside)
        try FileManager.default.moveItem(at: p.root.appendingPathComponent("docs"), to: p.outside)
        try p.linkDocs()
        let before = p.outsideFiles(), records = box.cache.notes
        await s.put("upd", "docs/upd.md", "dois\n")
        await s.put("mov", "mov.md", "um\n")
        await s.put("in", "docs/in.md", "um\n")
        await s.delete("del")
        let st = try await M.pass(p.root, s, box)
        #expect(p.outsideFiles() == before && before.count == 3)
        #expect(Set(st.refused) == ["docs/upd.md", "mov.md", "docs/in.md", "docs/del.md"], "\(st.refused)")
        #expect(st.moved == 0 && st.deleted == 0 && st.written == 0 && M.read(p.root, "mov.md") == nil && M.read(p.root, "in.md") != nil)
        #expect(box.cache.notes == records)
        #expect(await s.realImports.isEmpty)
    }

    @Test("a linked file and a link to nowhere are not written, read or replaced")
    func linkedFile() async throws {
        let p = try Place()
        writeFile(p.outside, "chave.md", "segredo\n")
        try p.link("a.md", to: p.outside.appendingPathComponent("chave.md"))
        try p.link("b.md", to: p.outside.appendingPathComponent("nada.md"))
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "um\n")
        await s.put("b", "b.md", "um\n")
        let st = try await M.pass(p.root, s, box)
        #expect(st.refused.sorted() == ["a.md", "b.md"] && st.written == 0)
        #expect(p.isLink("a.md") && p.isLink("b.md") && p.outsideFiles() == ["chave.md": "segredo\n"])
        #expect(await s.imports.isEmpty)
    }

    @Test("a folder linked while the server answers is seen before writing")
    func linkedMeanwhile() async throws {
        let p = try Place()
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "docs/a.md", "um\n")
        let root = p.root, outside = p.outside
        await s.setMeanwhile { _ in try? FileManager.default.createSymbolicLink(at: root.appendingPathComponent("docs"), withDestinationURL: outside) }
        let st = try await M.pass(p.root, s, box)
        #expect(st.refused == ["docs/a.md"] && p.outsideFiles().isEmpty)
    }

    // MARK: M1

    @Test("a save made while the server answers is never written over, moved or taken for the server's text")
    func savedMeanwhile() async throws {
        let p = try Place(), root = p.root
        let s = FakeMirrorServer(), box = M.Box()
        for id in ["a", "b", "novo"] where id != "novo" { await s.put(id, id + ".md", "um\n") }
        try await M.pass(root, s, box)
        await s.put("a", "a.md", "dois\n")
        await s.put("b", "sub/b.md", "um\n")
        await s.put("novo", "novo.md", "dois\n")
        await s.setMeanwhile { id in writeFile(root, id + ".md", "---\nid: \(id)\n---\n\nescrito agora\n") }
        let st = try await M.pass(root, s, box, sendNew: false)
        for id in ["a", "b", "novo"] { #expect(M.read(root, id + ".md") == "---\nid: \(id)\n---\n\nescrito agora\n", "\(id)") }
        #expect(st.dirty.sorted() == ["a.md", "b.md", "novo.md"] && st.written == 0 && st.moved == 0)
        // and it is still the person's on the next pass
        await s.setMeanwhile(nil)
        await s.put("a", "a.md", "três\n")
        let next = try await M.pass(root, s, box, sendNew: false)
        #expect(next.dirty == ["a.md"] && M.read(root, "a.md")?.contains("escrito agora") == true)
    }

    // MARK: M5

    @Test("a property changed only here is not overwritten untold: the note is dirty until both say the same")
    func localProperty() async throws {
        let p = try Place()
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "um\n", props: ["status": .string("todo")])
        try await M.pass(p.root, s, box)
        let mine = "---\nid: a\nstatus: doing\n---\n\num\n"
        writeFile(p.root, "a.md", mine)
        await s.put("a", "a.md", "dois\n", props: ["status": .string("todo")])
        #expect(try await M.pass(p.root, s, box).dirty == ["a.md"])
        await s.put("a", "a.md", "um\n", props: ["status": .string("todo")]) // the body is the same again
        #expect(try await M.pass(p.root, s, box).dirty == ["a.md"])
        #expect(M.read(p.root, "a.md") == mine)
        // The server gets the same value: clean, and it follows again.
        await s.put("a", "a.md", "um\n", props: ["status": .string("doing")])
        #expect(try await M.pass(p.root, s, box).dirty.isEmpty)
        await s.put("a", "a.md", "três\n", props: ["status": .string("done")])
        #expect(try await M.pass(p.root, s, box).written == 1)
        #expect(M.read(p.root, "a.md") == "---\nid: a\nstatus: done\n---\n\ntrês\n")
        // Deleted there with a property changed here: the file stays.
        writeFile(p.root, "a.md", "---\nid: a\nstatus: doing\n---\n\ntrês\n")
        await s.delete("a")
        let st = try await M.pass(p.root, s, box, sendNew: false)
        #expect(st.deleted == 0 && st.dirty == ["a.md"] && M.read(p.root, "a.md") != nil)
    }

    @Test("a folder that was there: the same text with a property of its own is kept, however the server changes")
    func adoptedProperty() async throws {
        let p = try Place()
        let mine = "---\nid: a\ntags: [x]\n---\n\nmesmo\n"
        writeFile(p.root, "a.md", mine)
        writeFile(p.root, "igual.md", "---\nid: igual\ntags: [ y ]   # meu\n---\n\nmesmo\n")
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "mesmo\n")
        await s.put("igual", "igual.md", "mesmo\n", props: ["tags": .array([.string("y")])])
        try await M.pass(p.root, s, box)
        await s.put("a", "a.md", "outro\n")
        await s.put("igual", "igual.md", "outro\n", props: ["tags": .array([.string("y")])])
        let st = try await M.pass(p.root, s, box)
        #expect(st.dirty == ["a.md"] && M.read(p.root, "a.md") == mine)
        #expect(st.written == 1 && M.read(p.root, "igual.md")?.contains("outro") == true)
    }

    @Test("a record from before headers were kept: trusted for a file no newer than the last pass")
    func olderRecord() async throws {
        let p = try Place()
        let s = FakeMirrorServer(), box = M.Box()
        for id in ["a", "b"] { await s.put(id, id + ".md", "um\n", props: ["status": .string("todo")]) }
        try await M.pass(p.root, s, box)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(box.cache)) as! [String: Any]
        var notes = json["notes"] as! [String: [String: Any]]
        for id in notes.keys { notes[id] = ["path": id + ".md", "hash": notes[id]!["hash"]!] }
        json["notes"] = notes
        box.cache = try JSONDecoder().decode(FolderMirrorCache.self, from: JSONSerialization.data(withJSONObject: json))
        writeFile(p.root, "b.md", "---\nid: b\nstatus: doing\n---\n\num\n")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: p.root.appendingPathComponent("b.md").path)
        for id in ["a", "b"] { await s.put(id, id + ".md", "dois\n", props: ["status": .string("todo")]) }
        let st = try await M.pass(p.root, s, box)
        #expect(st.written == 1 && st.dirty == ["b.md"] && M.read(p.root, "b.md")?.contains("doing") == true)
    }

    // MARK: L3

    @Test("a file that cannot be deleted stays on record, and is tried again")
    func deleteFails() async throws {
        let p = try Place()
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "sub/a.md", "um\n")
        try await M.pass(p.root, s, box)
        let sub = p.root.appendingPathComponent("sub").path
        chmod(sub, 0o500)
        await s.delete("a")
        let st = try await M.pass(p.root, s, box)
        chmod(sub, 0o700)
        #expect(st.deleted == 0 && st.refused == ["sub/a.md"] && box.cache.notes["a"] != nil)
        #expect(await s.realImports.isEmpty) // not taken for a new file
        #expect(try await M.pass(p.root, s, box).deleted == 1)
        #expect(M.read(p.root, "sub/a.md") == nil && box.cache.notes["a"] == nil)
    }

    // MARK: M2, L1, L4: "Ligar a um servidor"

    static func entry(_ path: String, _ serverPath: String, other: String = "") -> LinkEntry {
        var e = LinkEntry(path: path, kind: .note)
        (e.serverID, e.serverPath) = ("novo", serverPath)
        if !other.isEmpty { e.conflict = LinkConflict(kind: "path", otherNoteID: "outro", otherPath: other) }
        return e
    }

    @Test("keep_both: a save made while the server answers keeps the original, and nothing is left beside it")
    func keepBothMeanwhile() async throws {
        let p = try Place(), root = p.root
        writeFile(root, "a.md", "---\nid: a\n---\n\nmeu\n")
        let done = await LinkSettle.keepBoth(root: root, entry: Self.entry("a.md", "a (importado).md", other: "a.md")) { id in
            if id == "novo" { writeFile(root, "a.md", "---\nid: a\n---\n\nmeu e mais\n") }
            return "---\nid: novo\n---\n\nmeu\n"
        }
        #expect(!done && M.read(root, "a.md") == "---\nid: a\n---\n\nmeu e mais\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["a.md"])
    }

    @Test("keep_both moves the local text and brings the server's; nothing hidden, linked or of another kind", arguments: [
        ("a (importado).md", "a.md", true), ("docs/a.md", "a.md", false), (".lumi/a.md", "a.md", false), ("a.sh", "a.md", false),
        ("../a.md", "a.md", false), ("nada.md", "a.md", false),
        // the local text moves; the server's original has no place to go
        ("a (importado).md", "docs/x.md", true), ("a (importado).md", ".git/hooks/x.md", true), ("a (importado).md", "x.command", true),
    ])
    func keepBothPlaces(to: String, other: String, moves: Bool) async throws {
        let p = try Place(), root = p.root
        try p.linkDocs()
        try p.link("nada.md", to: p.outside.appendingPathComponent("nada.md"))
        writeFile(root, "a.md", "---\nid: a\n---\n\nmeu\n")
        let done = await LinkSettle.keepBoth(root: root, entry: Self.entry("a.md", to, other: other)) { id in
            "---\nid: \(id)\n---\n\n\(id == "novo" ? "meu" : "do servidor")\n"
        }
        #expect(done == moves && p.outsideFiles().isEmpty)
        #expect(M.read(root, "a.md") == (moves ? (other == "a.md" ? "---\nid: outro\n---\n\ndo servidor\n" : nil) : "---\nid: a\n---\n\nmeu\n"))
        #expect(moves == (M.read(root, "a (importado).md") == "---\nid: novo\n---\n\nmeu\n"))
        for f in [".git/hooks/x.md", "x.command", "a.sh", ".lumi/a.md"] { #expect(M.read(root, f) == nil) }
    }

    @Test("keep_server: with no backup the person's file is not replaced; a linked one never is")
    func noBackup() throws {
        let p = try Place()
        writeFile(p.root, "a.md", "meu\n")
        writeFile(p.root, ".lumi", "um arquivo no lugar da pasta")
        #expect(throws: (any Error).self) { try LinkReplace.replaceLocal(root: p.root, path: "a.md", with: "servidor\n") }
        #expect(M.read(p.root, "a.md") == "meu\n")
        // A file that is there and cannot be read has no backup either.
        try FileManager.default.removeItem(at: p.root.appendingPathComponent(".lumi"))
        chmod(p.root.appendingPathComponent("a.md").path, 0)
        #expect(throws: (any Error).self) { try LinkReplace.replaceLocal(root: p.root, path: "a.md", with: "servidor\n") }
        chmod(p.root.appendingPathComponent("a.md").path, 0o600)
        #expect(M.read(p.root, "a.md") == "meu\n")
        try p.linkDocs()
        writeFile(p.outside, "x.md", "fora\n")
        #expect(throws: (any Error).self) { try LinkReplace.replaceLocal(root: p.root, path: "docs/x.md", with: "servidor\n") }
        #expect(p.outsideFiles() == ["x.md": "fora\n"])
        let rel = try LinkReplace.replaceLocal(root: p.root, path: "a.md", with: "servidor\n")
        #expect(M.read(p.root, "a.md") == "servidor\n" && M.read(p.root, rel) == "meu\n")
    }
}
