import Foundation
import Testing
@testable import LumiKit

/// A file that does not say its note's id, under another name; and a server
/// that went back to a backup while a pass ran.
@Suite("Folder mirror: renamed files with no id, and restores", .serialized)
struct FolderRenameTests {
    typealias M = FolderMirrorTests

    private static let file = "---\ntitle: T\n---\n\none\n"

    private func move(_ root: URL, _ from: String, _ to: String) throws {
        try FileManager.default.moveItem(at: root.appendingPathComponent(from), to: root.appendingPathComponent(to))
    }
    private func notes(_ root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".md") }.sorted()
    }
    /// The note `id` at `n.md`, and its folder after a first pass.
    private func start(_ id: String = "x9", body: String = "one\n") async throws -> (URL, FakeMirrorServer, M.Box) {
        let root = makeTempDir("rename"), s = FakeMirrorServer(), box = M.Box()
        await s.putBare(id, "n.md", body)
        try await M.pass(root, s, box)
        #expect(try notes(root) == ["n.md"] && box.cache.notes[id]?.unnamed == true)
        return (root, s, box)
    }

    @Test("H1: renamed while signed in: the same note, nothing is sent, and the next change goes to one file", arguments: ["n", "x9"])
    func renamedSignedIn(id: String) async throws {
        let (root, s, box) = try await start(id); defer { try? FileManager.default.removeItem(at: root) }
        try move(root, "n.md", "novo.md")
        for _ in 0..<2 {
            let st = try await M.pass(root, s, box)
            #expect(st.sent == 0 && st.left.isEmpty && st.holding.isEmpty && st.dirty.isEmpty)
        }
        #expect(box.cache.notes[id]?.path == "novo.md" && box.cache.notes[id]?.gone == nil)
        await s.putBare(id, "n.md", "two\n")
        try await M.pass(root, s, box)
        let all = try notes(root)
        #expect(all.count == 1 && all.allSatisfy { M.read(root, $0)?.hasSuffix("two\n") == true })
        #expect(await s.imports.isEmpty)
    }

    @Test("H1: copied to a new file and the old one removed: known by its text")
    func renamedByCopy() async throws {
        let (root, s, box) = try await start(); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "novo.md", Self.file)
        try FileManager.default.removeItem(at: root.appendingPathComponent("n.md"))
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 0 && st.left.isEmpty && box.cache.notes["x9"]?.path == "novo.md")
        #expect(await s.imports.isEmpty)
    }

    @MainActor
    @Test("H1: renamed across a sign-out, with the note still listed: one note, one file", arguments: ["n", "x9"])
    func renamedSignedOut(id: String) async throws {
        let root = makeTempDir("rename"), dir = makeTempDir("rename-cache"), mem = makeTempDir("rename-memory"), s = FakeMirrorServer()
        defer { for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
        let hub = FolderMirrorHub(cacheDir: dir, memoryDir: mem) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        await s.putBare(id, "n.md", "one\n")
        hub.trigger("b"); await hub.idle()
        hub.forget("b", memory: false)
        try move(root, "n.md", "novo.md")
        for _ in 0..<2 {
            hub.trigger("b"); await hub.idle()
            let st = try #require(try hub.lastResult["b"]?.get())
            #expect(st.sent == 0 && st.left.isEmpty && st.holding.isEmpty)
        }
        #expect(await s.imports.isEmpty)
        #expect(await s.notes.count == 1)
        #expect(try notes(root).count == 1)
    }

    @Test("H1: two equal new files: neither is taken for the note nor sent; the one the person agrees to goes")
    func twoEqualFiles() async throws {
        let (root, s, box) = try await start(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: root.appendingPathComponent("n.md"))
        writeFile(root, "a.md", Self.file)
        writeFile(root, "b.md", Self.file)
        var listed: [FolderLeft] = []
        for _ in 0..<2 {
            let st = try await M.pass(root, s, box)
            listed = st.left.sorted { $0.path < $1.path }
            #expect(st.sent == 0 && listed.map(\.path) == ["a.md", "b.md"] && listed.allSatisfy { $0.reason == .renamed && $0.maySend })
        }
        #expect(await s.realImports.isEmpty)
        let (cache, result) = await FolderMirror.pass(root: root, api: s, cache: box.cache, agreed: [listed[0]])
        box.cache = cache
        #expect(try result.get().sent == 1)
        #expect(await s.realImports.flatMap { $0.notes.map(\.path) } == ["a.md"])
        #expect(try await M.pass(root, s, box).left.map(\.path) == ["b.md"])
        #expect(box.cache.notes["x9"]?.path == "n.md", "the last one is not taken for the note either")
    }

    @Test("N1: a note deleted here, and later a new one from the same template: it waits, on every pass")
    func sameTemplate() async throws {
        let (root, s, box) = try await start(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: root.appendingPathComponent("n.md"))
        try await M.pass(root, s, box)
        writeFile(root, "nova.md", Self.file)
        for _ in 0..<2 {
            let st = try await M.pass(root, s, box)
            #expect(st.sent == 0 && st.left.map(\.path) == ["nova.md"] && st.left.map(\.reason) == [.renamed])
            #expect(box.cache.notes["x9"]?.path == "n.md")
        }
        // Its note changes: written where it was, not over the new file.
        await s.putBare("x9", "n.md", "two\n")
        try await M.pass(root, s, box)
        #expect(M.read(root, "nova.md") == Self.file && M.read(root, "n.md")?.hasSuffix("two\n") == true)
    }

    @Test("N2: renamed while a pass runs: nothing is sent", arguments: ["n", "x9"])
    func renamedMeanwhile(id: String) async throws {
        let (root, s, box) = try await start(id); defer { try? FileManager.default.removeItem(at: root) }
        let from = root.appendingPathComponent("n.md"), to = root.appendingPathComponent("novo.md")
        await s.put("z", "z.md", "z\n")
        await s.setMeanwhile { if $0 == "z" { try? FileManager.default.moveItem(at: from, to: to) } }
        for _ in 0..<2 {
            let st = try await M.pass(root, s, box)
            #expect(st.sent == 0 && st.left.isEmpty && st.holding.isEmpty)
            #expect(box.cache.notes[id]?.path == "novo.md")
        }
        #expect(try notes(root) == ["novo.md", "z.md"])
        #expect(await s.imports.isEmpty)
    }

    @Test("N9: a file that cannot be read may be the missing one: that is not settled until it can be")
    func unreadable() async throws {
        let (root, s, box) = try await start(); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "novo.md", Self.file)
        try FileManager.default.removeItem(at: root.appendingPathComponent("n.md"))
        let at = root.appendingPathComponent("novo.md").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: at)
        _ = try? await M.pass(root, s, box)
        #expect(box.cache.notes["x9"].map { $0.gone == nil && $0.path == "n.md" } == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: at)
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 0 && box.cache.notes["x9"]?.path == "novo.md")
    }

    @Test("H1: renamed and edited: in the same file it is the note; saved as another file it waits, edited again or not", arguments: [true, false])
    func renamedAndEdited(inPlace: Bool) async throws {
        let (root, s, box) = try await start(); defer { try? FileManager.default.removeItem(at: root) }
        let at = root.appendingPathComponent("novo.md"), mine = Data((Self.file + "mine\n").utf8)
        if inPlace {
            try move(root, "n.md", "novo.md")
            try mine.write(to: at)
        } else {
            try mine.write(to: at, options: .atomic)
            try FileManager.default.removeItem(at: root.appendingPathComponent("n.md"))
        }
        for round in 0..<2 {
            let st = try await M.pass(root, s, box)
            #expect(st.sent == 0 && st.left.map(\.reason) == (inPlace ? [] : [.renamed]))
            #expect(box.cache.notes["x9"]?.path == (inPlace ? "novo.md" : "n.md"))
            if round == 0, !inPlace { try (mine + Data("more\n".utf8)).write(to: at, options: .atomic) }
        }
        #expect(await s.realImports.isEmpty)
        #expect(M.read(root, "novo.md")?.contains("mine\n") == true)
    }

    @Test("H1: an empty text ties nothing: the new file waits")
    func emptyBody() async throws {
        let (root, s, box) = try await start(body: ""); defer { try? FileManager.default.removeItem(at: root) }
        let text = try #require(M.read(root, "n.md"))
        writeFile(root, "novo.md", text)
        try FileManager.default.removeItem(at: root.appendingPathComponent("n.md"))
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 0 && box.cache.notes["x9"]?.path == "n.md" && st.left.map(\.reason) == [.renamed])
    }

    @Test("a note's file deleted here, and a new file on a later day: that one goes up on its own")
    func deletedThenNew() async throws {
        let (root, s, box) = try await start(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: root.appendingPathComponent("n.md"))
        #expect(try await M.pass(root, s, box).left.isEmpty)
        writeFile(root, "nova.md", "another text\n")
        let st = try await M.pass(root, s, box)
        #expect(st.sent == 1 && st.left.isEmpty)
    }

    @Test("L5: a record from an older version learns once what its file says")
    func oldRecords() async throws {
        let (root, s, box) = try await start(); defer { try? FileManager.default.removeItem(at: root) }
        box.cache.notes["x9"]?.bare = nil
        box.cache.notes["x9"]?.unnamed = nil
        box.cache.notes["x9"]?.file = nil
        try await M.pass(root, s, box)
        #expect(box.cache.notes["x9"].map { $0.bare == true && $0.unnamed == true && $0.file != nil } == true)
    }

    // MARK: A server that went back

    @Test("a pass that stops halfway after a restore, and the head past the old cursor by the next one: no newer text and no only copy is lost")
    func interruptedRestore() async throws {
        let root = makeTempDir("restore"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "one\n")
        await s.put("a", "a.md", "two\n")
        await s.put("c", "c.md", "only here\n")
        try await M.pass(root, s, box)
        await s.restore(seq: 1, [("a", "a.md", "one\n")])
        await s.answer("a", .transient("HTTP 503"))
        await #expect(throws: FolderMirrorError.self) { try await M.pass(root, s, box) }
        #expect(box.cache.relisting == true)
        await s.answer("a", nil)
        for i in 0..<4 { await s.put("z\(i)", "z\(i).md", "z\n") }
        await s.put("a", "a.md", "one, by somebody else\n")
        // Someone put `c` back and deleted it: not the text that is here.
        await s.delete("c")
        for _ in 0..<2 {
            let st = try await M.pass(root, s, box)
            #expect(st.deleted == 0)
            #expect(M.read(root, "a.md")?.hasSuffix("two\n") == true && M.read(root, "c.md")?.hasSuffix("only here\n") == true)
        }
        #expect(box.cache.relisting == nil)
        #expect(box.cache.cursor == (await s.head))
        #expect(await s.realImports.isEmpty)
    }

    @Test("a deletion that waits for its file, and a restore: the restore is noticed first", arguments: [false, true])
    func owedAfterRestore(isPast: Bool) async throws {
        let root = makeTempDir("restore"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = M.Box()
        await s.put("a", "a.md", "one\n")
        await s.put("c", "c.md", "only here\n")
        try await M.pass(root, s, box)
        box.cache.undeleted = ["c"]
        await s.restore(seq: 1, [("a", "a.md", "one\n")])
        if isPast {
            await s.answer("a", .transient("HTTP 503"))
            await #expect(throws: FolderMirrorError.self) { try await M.pass(root, s, box) }
            await s.answer("a", nil)
            for i in 0..<4 { await s.put("z\(i)", "z\(i).md", "z\n") }
        }
        let st = try await M.pass(root, s, box)
        #expect(st.deleted == 0 && M.read(root, "c.md")?.hasSuffix("only here\n") == true)
    }

    @MainActor
    @Test("a deletion from an earlier life of a note, a sign-out and a restore: its file stays", arguments: [false, true])
    func oldTombstoneSignedOut(isPast: Bool) async throws {
        let root = makeTempDir("restore"), dir = makeTempDir("restore-cache"), mem = makeTempDir("restore-memory"), s = FakeMirrorServer()
        defer { for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
        let hub = FolderMirrorHub(cacheDir: dir, memoryDir: mem) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        await s.put("c", "c.md", "first\n")
        await s.delete("c")
        await s.put("c", "c.md", "only here\n")
        await s.put("a", "a.md", "one\n")
        hub.trigger("b"); await hub.idle()
        hub.forget("b", memory: false)
        await s.restore(seq: 2, [])
        if isPast { for i in 0..<4 { await s.put("z\(i)", "z\(i).md", "z\n") } }
        for _ in 0..<2 {
            hub.trigger("b"); await hub.idle()
            let st = try #require(try hub.lastResult["b"]?.get())
            #expect(st.deleted == 0 && st.sent == 0)
            #expect(M.read(root, "c.md")?.hasSuffix("only here\n") == true)
        }
    }

    @MainActor
    @Test("N3: a sign-out, a restore, and the head past the old cursor: a file does not take older text; with no restore nothing is said", arguments: [true, false])
    func olderTextSignedOut(isRestored: Bool) async throws {
        let root = makeTempDir("restore"), dir = makeTempDir("restore-cache"), mem = makeTempDir("restore-memory"), s = FakeMirrorServer()
        defer { for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
        let hub = FolderMirrorHub(cacheDir: dir, memoryDir: mem) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        await s.put("a", "a.md", "one\n")
        await s.put("a", "a.md", "two\n")
        hub.trigger("b"); await hub.idle()
        hub.forget("b", memory: false)
        if isRestored { await s.restore(seq: 1, [("a", "a.md", "one\n")]) }
        for i in 0..<4 { await s.put("z\(i)", "z\(i).md", "z\n") }
        for _ in 0..<2 {
            hub.trigger("b"); await hub.idle()
            #expect(try #require(try hub.lastResult["b"]?.get()).sent == 0)
            #expect(M.read(root, "a.md")?.hasSuffix("two\n") == true)
        }
        // The file is the server's again, or an edit made here.
        await s.put("a", "a.md", "three\n")
        hub.trigger("b"); await hub.idle()
        #expect(M.read(root, "a.md")?.hasSuffix(isRestored ? "two\n" : "three\n") == true)
    }

    @MainActor
    @Test("N10: a second sign-out after a pass that did not finish keeps how far the first one had read")
    func secondSignOut() async throws {
        let root = makeTempDir("restore"), dir = makeTempDir("restore-cache"), mem = makeTempDir("restore-memory"), s = FakeMirrorServer()
        defer { for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
        let hub = FolderMirrorHub(cacheDir: dir, memoryDir: mem) { _ in .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true) }
        defer { hub.stopAll() }
        for id in ["a", "b", "c"] { await s.put(id, id + ".md", id + "\n") }
        hub.trigger("b"); await hub.idle()
        func seen() -> Int64? { FolderMirrorCache.load(dir: dir, memory: mem, bookID: "b", vaultID: "v", serverURL: "https://s").seen?.cursor }
        hub.forget("b", memory: false)
        #expect(seen() == 3)
        await s.answer("c", .transient("HTTP 503"))
        hub.trigger("b"); await hub.idle()
        hub.forget("b", memory: false)
        #expect(seen() == 3)
    }

    /// Behind what it said before, every time it is asked.
    private actor Falling: FolderMirrorAPI {
        var head: Int64 = 100
        private(set) var lists = 0
        func changes(after: Int64, limit: Int) async throws(FolderMirrorError) -> VaultChangesResponse {
            head = max(0, head - 10)
            return VaultChangesResponse(notes: [], deleted: [], head: head, more: false, maxSeq: nil)
        }
        func allNotes() async throws(FolderMirrorError) -> [RemoteNote] { lists += 1; return [] }
        func noteContent(_ id: String) async throws(FolderMirrorError) -> RemoteNoteContent { throw .refused(status: 404, code: "not_found") }
        func importNotes(_ request: LinkImportRequest) async throws(FolderMirrorError) -> LinkImportResponse { throw .transient("no") }
    }

    @Test("L7: a server that goes back again right after a full list: one list in a pass")
    func oneResync() async throws {
        let root = makeTempDir("restore"); defer { try? FileManager.default.removeItem(at: root) }
        let s = Falling()
        var cache = FolderMirrorCache(vaultID: "v", serverURL: "https://s")
        cache.cursor = 200
        let (_, result) = await FolderMirror.pass(root: root, api: s, cache: cache)
        #expect(throws: FolderMirrorError.self) { try result.get() }
        #expect(await s.lists == 1)
    }
}
