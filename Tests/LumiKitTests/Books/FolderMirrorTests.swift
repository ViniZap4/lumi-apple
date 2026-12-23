import Foundation
import Testing
@testable import LumiKit

/// In-memory server for the mirror: notes with change seqs, tombstones,
/// `410` on demand, per-note refusals and the import route (dry run,
/// `keep_both`, id/path conflicts).
actor FakeMirrorServer: FolderMirrorAPI {
    struct Note { var id: String; var path: String; var body: String; var fm: AuditJSONValue?; var seq: Int64 }

    var notes: [String: Note] = [:]
    var tombstones: [(id: String, seq: Int64, reason: String?, newID: String?)] = []
    var wait: TimeInterval = 0
    func setWait(_ s: TimeInterval) { wait = s }
    func pause() async -> TimeInterval { wait }
    var seq: Int64 = 0
    var refuse: Set<String> = []
    var resyncNext = false
    /// Live notes that the next full list leaves out.
    var unlisted: Set<String> = []
    /// What a note answers instead of itself.
    var answers: [String: FolderMirrorError] = [:]
    func resync(leavingOut ids: Set<String>) { unlisted = ids; resyncNext = true }
    func answer(_ id: String, _ e: FolderMirrorError?) { answers[id] = e }
    var imports: [LinkImportRequest] = []
    /// It takes no import now.
    var isDown = false
    func setDown(_ d: Bool) { isDown = d }
    /// The code a new file gets instead of being taken, by its path.
    var codes: [String: String] = [:]
    func refuse(_ path: String, with code: String?) { codes[path] = code }
    /// The id a new note gets, when it is not the one of its path.
    var given: [String: String] = [:]
    func name(_ path: String, _ id: String) { given[path] = id }
    /// What every import answers instead.
    var importAnswer: FolderMirrorError?
    func answerImports(_ e: FolderMirrorError?) { importAnswer = e }
    var contentCalls = 0
    /// Runs while a note is being served: the person saves meanwhile.
    var meanwhile: (@Sendable (String) -> Void)?
    func setMeanwhile(_ f: (@Sendable (String) -> Void)?) { meanwhile = f }

    /// A note with these properties.
    func put(_ id: String, _ path: String, _ body: String, props: [String: AuditJSONValue]) {
        seq += 1
        notes[id] = Note(id: id, path: path, body: body, fm: .object(props.merging(["id": .string(id)]) { $1 }), seq: seq)
    }

    /// A note whose properties do not say its id.
    func putBare(_ id: String, _ path: String, _ body: String, title: String = "T") {
        seq += 1
        notes[id] = Note(id: id, path: path, body: body, fm: .object(["title": .string(title)]), seq: seq)
    }

    func put(_ id: String, _ path: String, _ body: String, fm: Bool = true) {
        seq += 1
        notes[id] = Note(id: id, path: path, body: body, fm: fm ? .object(["id": .string(id)]) : nil, seq: seq)
    }

    func delete(_ id: String, reason: String? = nil, newID: String? = nil) {
        seq += 1
        notes[id] = nil
        tombstones.append((id, seq, reason, newID))
    }

    /// Out of sight with no entry about it in `/changes`: a folder rule.
    func vanish(_ id: String) { notes[id] = nil }

    /// A backup from an earlier day takes the place of all there is.
    func restore(seq: Int64, _ old: [(id: String, path: String, body: String)]) {
        self.seq = seq
        tombstones = tombstones.filter { $0.seq <= seq }
        notes = Dictionary(uniqueKeysWithValues: old.map { ($0.id, Note(id: $0.id, path: $0.path, body: $0.body, fm: .object(["id": .string($0.id)]), seq: seq)) })
    }

    /// The same note under another id.
    func rekey(_ old: String, _ new: String, _ path: String) {
        let n = notes[old]!
        delete(old, reason: "rekeyed", newID: new)
        put(new, path, n.body)
    }

    /// Prune the change log: the next `/changes` answers 410.
    func forget(_ id: String) { notes[id] = nil; resyncNext = true }
    func setRefuse(_ ids: Set<String>) { refuse = ids }
    var head: Int64 { seq }
    var realImports: [LinkImportRequest] { imports.filter { !$0.dryRun } }
    var dryImports: [LinkImportRequest] { imports.filter(\.dryRun) }

    private func remote(_ n: Note) -> RemoteNote {
        RemoteNote(id: n.id, vaultID: UUID(), path: n.path, title: n.id, createdAt: nil, updatedAt: nil)
    }

    func changes(after: Int64, limit: Int) async throws(FolderMirrorError) -> VaultChangesResponse {
        if resyncNext { resyncNext = false; throw .resyncRequired(head: seq) }
        let ns = notes.values.filter { $0.seq > after }.sorted { $0.seq < $1.seq }
        let ds = tombstones.filter { $0.seq > after }
        let maxSeq = (ns.map(\.seq) + ds.map(\.seq)).max()
        return VaultChangesResponse(notes: ns.map(remote), deleted: ds.map { .init(id: $0.id, seq: $0.seq, reason: $0.reason, newID: $0.newID) },
                                    head: seq, more: false, maxSeq: maxSeq,
                                    noteSeqs: Dictionary(uniqueKeysWithValues: ns.map { ($0.id, $0.seq) }))
    }

    func allNotes() async throws(FolderMirrorError) -> [RemoteNote] { notes.values.filter { !unlisted.contains($0.id) }.map(remote) }

    func noteContent(_ id: String) async throws(FolderMirrorError) -> RemoteNoteContent {
        contentCalls += 1
        if let e = answers[id] { throw e }
        if refuse.contains(id) { throw .refused(status: 404, code: "not_found") }
        guard let n = notes[id] else { throw .refused(status: 404, code: "not_found") }
        meanwhile?(id)
        return RemoteNoteContent(id: n.id, vaultID: UUID(), path: n.path, body: n.body, frontmatter: n.fm)
    }

    func importNotes(_ request: LinkImportRequest) async throws(FolderMirrorError) -> LinkImportResponse {
        if isDown { throw .transient("HTTP 503") }
        imports.append(request)
        if let importAnswer { throw importAnswer }
        var out: [LinkImportResult] = []
        for e in request.notes {
            if let code = codes[e.path] {
                out.append(LinkImportResult(key: e.key, status: "invalid", error: code))
                continue
            }
            let id = given[e.path] ?? LinkScan.noteID(path: e.path, content: e.content)
            let body = FrontmatterParser.split(e.content).body
            if let hit = notes[id] {
                if hit.path == e.path, FolderMirror.bodyHash(hit.body) == FolderMirror.bodyHash(body) {
                    out.append(LinkImportResult(key: e.key, noteID: id, path: e.path, status: "exists"))
                } else {
                    out.append(LinkImportResult(key: e.key, noteID: id + "-2", path: e.path.replacingOccurrences(of: ".md", with: " (importado).md"),
                                                status: "created", conflict: LinkConflict(kind: "id", otherNoteID: id, otherPath: hit.path),
                                                resolution: "keep_both"))
                }
                continue
            }
            if let other = notes.values.first(where: { $0.path == e.path }) {
                out.append(LinkImportResult(key: e.key, noteID: id, path: e.path, status: "created",
                                            conflict: LinkConflict(kind: "path", otherNoteID: other.id, otherPath: other.path),
                                            resolution: "keep_both"))
                continue
            }
            if !request.dryRun {
                seq += 1
                notes[id] = Note(id: id, path: e.path, body: body, fm: LinkScan.hasFrontmatterID(e.content) ? .object(["id": .string(id)]) : nil, seq: seq)
            }
            out.append(LinkImportResult(key: e.key, noteID: id, path: e.path, status: "created"))
        }
        return LinkImportResponse(dryRun: request.dryRun, vaultHead: seq, results: out)
    }
}

@Suite("Folder mirror — bound book's local folder (LUMI-254)", .serialized)
struct FolderMirrorTests {
    static func read(_ root: URL, _ rel: String) -> String? {
        (try? Data(contentsOf: root.appendingPathComponent(rel))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// One pass with a cache that persists between calls.
    final class Box: @unchecked Sendable { var cache = FolderMirrorCache(vaultID: "v", serverURL: "https://s") }

    @discardableResult
    static func pass(_ root: URL, _ api: FakeMirrorServer, _ box: Box, sendNew: Bool = true) async throws -> FolderMirrorStats {
        let (c, r) = await FolderMirror.pass(root: root, api: api, cache: box.cache, sendNew: sendNew)
        box.cache = c
        return try r.get()
    }

    @Test("server notes land in an empty folder with their frontmatter; the cursor reaches the head")
    func pullsIntoFolder() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "alpha\n")
        await s.put("b", "dir/b.md", "beta\n")
        let box = Box()
        let st = try await Self.pass(root, s, box)
        #expect(st.written == 2)
        #expect(Self.read(root, "a.md") == "---\nid: a\n---\n\nalpha\n")
        #expect(Self.read(root, "dir/b.md") == "---\nid: b\n---\n\nbeta\n")
        #expect(box.cache.cursor == (await s.head))
        #expect(box.cache.notes["b"]?.path == "dir/b.md")
        // Nothing new: a second pass neither writes nor sends.
        let again = try await Self.pass(root, s, box)
        #expect(again.written == 0 && again.sent == 0)
        #expect(await s.realImports.isEmpty)
    }

    @Test("a clean note follows the server; a locally modified one is never overwritten")
    func dirtyRule() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "one\n")
        await s.put("b", "b.md", "one\n")
        let box = Box()
        try await Self.pass(root, s, box)
        writeFile(root, "b.md", "---\nid: b\n---\n\nmy local edit\n")
        await s.put("a", "a.md", "two\n")
        await s.put("b", "b.md", "server two\n")
        let st = try await Self.pass(root, s, box)
        #expect(Self.read(root, "a.md") == "---\nid: a\n---\n\ntwo\n")
        #expect(Self.read(root, "b.md") == "---\nid: b\n---\n\nmy local edit\n")
        #expect(st.dirty == ["b.md"])
        // The mirror never pushes an edit of an existing note.
        #expect(await s.notes["b"]?.body == "server two\n")
        #expect(await s.realImports.isEmpty)
    }

    @Test("an existing folder: identical files are adopted, different ones left alone")
    func firstPassAdopts() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "a.md", "---\nid: a\ntags: [x]\n---\n\nsame\n")
        writeFile(root, "b.md", "---\nid: b\n---\n\nlocal only text\n")
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "same\n")
        await s.put("b", "b.md", "server text\n")
        let box = Box()
        let st = try await Self.pass(root, s, box)
        #expect(st.written == 0)
        #expect(Self.read(root, "a.md") == "---\nid: a\ntags: [x]\n---\n\nsame\n")
        #expect(Self.read(root, "b.md") == "---\nid: b\n---\n\nlocal only text\n")
        #expect(box.cache.notes["a"] != nil && box.cache.notes["b"] == nil)
        // b is the server's note (an id it knows): never imported as new.
        #expect(await s.realImports.isEmpty)
        #expect(st.held == ["b.md"])
    }

    @Test("a server restored from a backup: the cursor goes down, no file goes or takes the older text, and what it lacks is sent only when asked for")
    func restoredServer() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "one\n")
        await s.put("b", "b.md", "same\n")
        await s.put("a", "a.md", "two\n")
        await s.put("c", "c.md", "only here\n")
        let box = Box()
        try await Self.pass(root, s, box)
        #expect(box.cache.cursor == 4)
        await s.restore(seq: 2, [("a", "a.md", "one\n"), ("b", "b.md", "same\n")])
        let st = try await Self.pass(root, s, box)
        #expect(box.cache.cursor == 2 && st.deleted == 0 && st.written == 0)
        #expect(Self.read(root, "a.md")?.hasSuffix("two\n") == true && Self.read(root, "c.md")?.hasSuffix("only here\n") == true)
        #expect(st.dirty == ["a.md"] && st.left.map(\.path) == ["c.md"] && st.left.allSatisfy(\.maySend))
        #expect(await s.realImports.isEmpty)
        // And it follows the server again.
        await s.put("b", "b.md", "new\n")
        let next = try await Self.pass(root, s, box)
        #expect(next.written == 1 && Self.read(root, "b.md")?.hasSuffix("new\n") == true && box.cache.cursor == 3)
        #expect(Self.read(root, "a.md")?.hasSuffix("two\n") == true)
        #expect(await s.realImports.isEmpty)
    }

    @Test("tombstones remove clean files only; a move follows the server path")
    func deletesAndMoves() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        await s.put("b", "b.md", "b\n")
        await s.put("c", "c.md", "c\n")
        let box = Box()
        try await Self.pass(root, s, box)
        writeFile(root, "b.md", "---\nid: b\n---\n\nedited\n")
        await s.delete("a")
        await s.delete("b")
        await s.put("c", "sub/c.md", "c\n")
        let st = try await Self.pass(root, s, box)
        #expect(Self.read(root, "a.md") == nil)
        #expect(Self.read(root, "b.md") != nil)
        #expect(Self.read(root, "sub/c.md") == "---\nid: c\n---\n\nc\n" && Self.read(root, "c.md") == nil)
        #expect(st.deleted == 1 && st.moved == 1 && st.dirty == ["b.md"])
        // Deleted on the server while edited here: the text stays, and goes
        // up only when the person says so.
        #expect(await s.imports.isEmpty)
        #expect(st.asking == ["b.md": "b"] && box.cache.notes["b"] == nil)
    }

    @Test("a note the server refuses goes to stuck, the rest still mirror, and it is retried")
    func stuckNote() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("bad", "bad.md", "x\n")
        await s.put("ok", "ok.md", "fine\n")
        await s.setRefuse(["bad"])
        let box = Box()
        let st = try await Self.pass(root, s, box)
        #expect(st.refused == ["bad.md"])
        #expect(Self.read(root, "ok.md") != nil)
        #expect(box.cache.stuck?["bad"] != nil)
        #expect(box.cache.cursor == (await s.head))
        await s.setRefuse([])
        let st2 = try await Self.pass(root, s, box)
        #expect(st2.refused.isEmpty && box.cache.stuck == nil)
        #expect(Self.read(root, "bad.md") == "---\nid: bad\n---\n\nx\n")
    }

    @Test("410: relist, and a note the server no longer has stops being synced; its file stays")
    func resync() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        await s.put("b", "b.md", "b\n")
        let box = Box()
        try await Self.pass(root, s, box)
        await s.forget("b")
        let st = try await Self.pass(root, s, box)
        #expect(st.deleted == 0 && st.unsynced == ["b.md"] && Self.read(root, "b.md") != nil && Self.read(root, "a.md") != nil)
        #expect(box.cache.left?["b"]?.reason == .unknown && box.cache.notes["b"] == nil)
        #expect(await s.imports.isEmpty)
        #expect(box.cache.cursor == (await s.head))
    }

    @Test("410: a live note the full list leaves out keeps its file, and follows the server")
    func resyncLeavesOutLive() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        await s.put("b", "b.md", "b\n")
        let box = Box()
        try await Self.pass(root, s, box)
        await s.put("b", "dir/b.md", "b two\n")
        await s.resync(leavingOut: ["b"])
        let calls = await s.contentCalls
        let st = try await Self.pass(root, s, box)
        #expect(st.deleted == 0)
        #expect(Self.read(root, "dir/b.md") == "---\nid: b\n---\n\nb two\n")
        #expect(box.cache.notes["b"]?.path == "dir/b.md")
        #expect(await s.contentCalls == calls + 2, "one GET for the missing note")
        await s.put("b", "dir/b.md", "b three\n")
        try await Self.pass(root, s, box)
        #expect(Self.read(root, "dir/b.md") == "---\nid: b\n---\n\nb three\n")
    }

    @Test("410: no clear answer about a missing note leaves it alone, and it is asked again",
          arguments: [FolderMirrorError.refused(status: 403, code: "forbidden"), .transient("HTTP 500")])
    func resyncUnsure(answer: FolderMirrorError) async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        await s.put("b", "b.md", "b\n")
        let box = Box()
        try await Self.pass(root, s, box)
        await s.resync(leavingOut: ["b"])
        await s.answer("b", answer)
        for _ in 0..<2 {
            let st = try await Self.pass(root, s, box)
            #expect(st.deleted == 0 && st.sent == 0)
            #expect(Self.read(root, "b.md") != nil)
            #expect(box.cache.notes["b"] != nil)
        }
        #expect(box.cache.cursor == (await s.head), "one note does not hold the others back")
        // A third refusal in a row is told; no answer is not one.
        let st = try await Self.pass(root, s, box)
        #expect(st.refused == (answer == .transient("HTTP 500") ? [] : ["b.md"]))
        // A 404 that is not the server's own says nothing.
        await s.answer("b", .refused(status: 404, code: nil))
        try await Self.pass(root, s, box)
        #expect(box.cache.notes["b"] != nil)
        // Not there after all: no longer synced, and the file stays.
        await s.answer("b", .refused(status: 404, code: "not_found"))
        #expect(try await Self.pass(root, s, box).unsynced == ["b.md"])
        #expect(Self.read(root, "b.md") != nil && box.cache.unsure == nil && box.cache.refusals == nil)
    }

    @Test("410: a refused note the full list leaves out is not forgotten; one that is gone is")
    func resyncStuck() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        await s.put("b", "b.md", "b\n")
        await s.answer("b", .refused(status: 403, code: "forbidden"))
        let box = Box()
        try await Self.pass(root, s, box)
        #expect(box.cache.stuck?["b"] != nil)
        await s.resync(leavingOut: ["b"])
        try await Self.pass(root, s, box)
        #expect(box.cache.stuck?["b"] != nil)
        await s.answer("b", nil)
        try await Self.pass(root, s, box)
        #expect(Self.read(root, "b.md") != nil)
        await s.answer("b", .refused(status: 403, code: "forbidden"))
        await s.put("b", "b.md", "b two\n")
        try await Self.pass(root, s, box)
        await s.answer("b", nil)
        await s.forget("b")
        try await Self.pass(root, s, box)
        #expect(box.cache.stuck == nil && box.cache.left?["b"] != nil && Self.read(root, "b.md") != nil)
    }

    @Test("a server note without frontmatter keeps the local head")
    func keepsLocalHead() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "one\n")
        let box = Box()
        try await Self.pass(root, s, box)
        writeFile(root, "a.md", "---\nid: a\ncustom: 1\n---\n\none\n")
        await s.put("a", "a.md", "two\n", fm: false)
        try await Self.pass(root, s, box)
        #expect(Self.read(root, "a.md") == "---\nid: a\ncustom: 1\n---\n\ntwo\n")
    }

    @Test("a note without an id comes down without one, and no later pass writes one in", arguments: ["n", "x9"])
    func noIDIsAdded(id: String) async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = Box()
        await s.putBare(id, "n.md", "one\n")
        try await Self.pass(root, s, box)
        #expect(Self.read(root, "n.md") == "---\ntitle: T\n---\n\none\n")
        let st = try await Self.pass(root, s, box)
        #expect(st.written == 0 && st.sent == 0 && st.dirty.isEmpty && st.holding.isEmpty)
        // A change still finds its file, and a move too.
        await s.putBare(id, "outra/n.md", "two\n")
        try await Self.pass(root, s, box)
        #expect(Self.read(root, "outra/n.md") == "---\ntitle: T\n---\n\ntwo\n" && Self.read(root, "n.md") == nil)
        #expect(await s.imports.isEmpty)
    }

    @Test("a file that got its id before keeps it, and is not written again for it")
    func oldIDStays() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = Box()
        let file = "---\nid: x9\ntitle: T\n---\n\none\n"
        writeFile(root, "n.md", file)
        await s.putBare("x9", "n.md", "one\n")
        for _ in 0..<2 {
            let st = try await Self.pass(root, s, box)
            #expect(st.written == 0 && st.dirty.isEmpty)
            #expect(Self.read(root, "n.md") == file)
        }
        await s.putBare("x9", "n.md", "two\n", title: "U")
        try await Self.pass(root, s, box)
        #expect(Self.read(root, "n.md") == "---\nid: x9\ntitle: U\n---\n\ntwo\n")
    }

    @Test("records lost: a file without an id is still its note's, edited or not, and never a new one", arguments: [true, false], [true, false])
    func recordsLost(edited: Bool, isGone: Bool) async throws {
        let root = makeTempDir("mirror"), dir = makeTempDir("mirror-cache"), mem = makeTempDir("mirror-memory")
        defer { for u in [root, dir, mem] { try? FileManager.default.removeItem(at: u) } }
        let s = FakeMirrorServer(), box = Box()
        await s.putBare("x9", "n.md", "one\n")
        try await Self.pass(root, s, box)
        try box.cache.save(dir: dir, memory: mem, bookID: "b")
        #expect(try !String(contentsOf: FolderMirrorCache.memoryURL(dir: mem, bookID: "b"), encoding: .utf8).contains("n.md"), "only a hash of the place")
        try FileManager.default.removeItem(at: FolderMirrorCache.fileURL(dir: dir, bookID: "b"))
        let mine = "---\ntitle: T\n---\n\nmine\n"
        if edited { writeFile(root, "n.md", mine) }
        if isGone { await s.vanish("x9") } else { await s.putBare("x9", "n.md", "one\n") }
        for _ in 0..<2 {
            box.cache = FolderMirrorCache.load(dir: dir, memory: mem, bookID: "b", vaultID: "v", serverURL: "https://s")
            let st = try await Self.pass(root, s, box)
            try box.cache.save(dir: dir, memory: mem, bookID: "b")
            #expect(st.sent == 0)
            #expect(st.holding == (isGone ? [FolderHeld(path: "n.md", isOldCopy: true)] : []))
        }
        if edited { #expect(Self.read(root, "n.md") == mine) }
        #expect(await s.imports.isEmpty)
        if !isGone, !edited {
            await s.putBare("x9", "n.md", "two\n")
            try await Self.pass(root, s, box)
            #expect(Self.read(root, "n.md")?.hasSuffix("two\n") == true)
        }
    }

    @Test("a file without an id that says what the server's note at its path says is that note's")
    func sameTextAtItsPlace() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer(), box = Box()
        let file = "---\ntitle: T\n---\n\none\n"
        writeFile(root, "n.md", file)
        await s.putBare("x9", "n.md", "one\n")
        let st = try await Self.pass(root, s, box)
        #expect(st.sent == 0 && st.dirty.isEmpty && Self.read(root, "n.md") == file)
        #expect(box.cache.notes["x9"]?.path == "n.md")
        #expect(await s.imports.isEmpty)
    }

    @Test("a new local file goes up through a dry run, then import keep_both, once")
    func sendsNewFiles() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        let box = Box()
        try await Self.pass(root, s, box)
        writeFile(root, "notas/nova.md", "---\nid: nova\n---\n\nfresh\n")
        writeFile(root, "sem-id.md", "no frontmatter\n")
        writeFile(root, ".obsidian/x.md", "hidden\n")
        let st = try await Self.pass(root, s, box)
        #expect(st.sent == 2)
        let real = await s.realImports
        #expect(real.count == 1 && real[0].onConflict == "keep_both")
        #expect(Set(real[0].notes.map(\.path)) == ["notas/nova.md", "sem-id.md"])
        #expect(await s.dryImports.count == 1)
        #expect(await s.notes["nova"]?.path == "notas/nova.md")
        #expect(box.cache.notes["sem-id"]?.path == "sem-id.md")
        // The files are untouched, and the next passes send nothing.
        #expect(Self.read(root, "sem-id.md") == "no frontmatter\n")
        let st2 = try await Self.pass(root, s, box)
        #expect(st2.sent == 0 && st2.written == 0, "\(st2) \(String(describing: Self.read(root, "notas/nova.md")))")
        #expect(await s.realImports.count == 1)
    }

    @Test("a new file that conflicts on the server is held, not copied, and not retried until it changes")
    func heldConflict() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "x.md", "mine\n")             // path-derived id "x"
        let s = FakeMirrorServer()
        await s.put("other", "x.md", "theirs\n")       // a different note at that path
        let box = Box()
        let st = try await Self.pass(root, s, box)
        #expect(Self.read(root, "x.md") == "mine\n")   // never clobbered
        #expect(st.held == ["x.md"])
        #expect(await s.realImports.isEmpty)
        let dry = await s.dryImports.count
        try await Self.pass(root, s, box)
        #expect(await s.dryImports.count == dry)
        writeFile(root, "x.md", "mine, edited\n")
        try await Self.pass(root, s, box)
        #expect(await s.dryImports.count == dry + 1)
        #expect(await s.realImports.isEmpty)
    }

    @Test("read-only access never sends")
    func readOnly() async throws {
        let root = makeTempDir("mirror"); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "n.md", "---\nid: n\n---\n\nnew\n")
        let s = FakeMirrorServer()
        try await Self.pass(root, s, Box(), sendNew: false)
        #expect(await s.imports.isEmpty)
    }

    @Test("the cache round-trips at 0600 and starts over on another vault, keeping hashes")
    func cacheFile() throws {
        let dir = makeTempDir("mirror-cache"); defer { try? FileManager.default.removeItem(at: dir) }
        var c = FolderMirrorCache(vaultID: "v", serverURL: "https://s")
        c.cursor = 9
        c.notes["a"] = .init(path: "a.md", hash: "h")
        try c.save(dir: dir, bookID: "b1")
        let attrs = try FileManager.default.attributesOfItem(atPath: FolderMirrorCache.fileURL(dir: dir, bookID: "b1").path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(FolderMirrorCache.load(dir: dir, bookID: "b1", vaultID: "v", serverURL: "https://s") == c)
        let other = FolderMirrorCache.load(dir: dir, bookID: "b1", vaultID: "w", serverURL: "https://s")
        #expect(other.cursor == 0 && other.notes == c.notes)
    }

    @MainActor
    @Test("the hub runs a pass per trigger and saves the cache")
    func hub() async throws {
        let root = makeTempDir("mirror"); let dir = makeTempDir("mirror-cache")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: dir) }
        let s = FakeMirrorServer()
        await s.put("a", "a.md", "a\n")
        let hub = FolderMirrorHub(cacheDir: dir) { _ in
            .init(root: root, api: s, vaultID: "v", serverURL: "https://s", sendNew: true)
        }
        hub.trigger("book")
        hub.trigger("book") // queued: one more pass after this one
        await hub.idle()
        try await waitFor { !hub.isRunning("book") }
        #expect(Self.read(root, "a.md") != nil)
        #expect(FolderMirrorCache.load(dir: dir, bookID: "book", vaultID: "v", serverURL: "https://s").cursor == (await s.head))
        hub.stopAll()
    }
}
