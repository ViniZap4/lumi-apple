import Foundation
import Testing
@testable import LumiKit

/// Link job: batching, retries, job file, conflicts, the disclosure gate
/// and the book becoming bound (SPEC-LIVROS-SERVIDORES §2, §3.4).
@Suite("Link to a server — job, batches, flow", .serialized)
struct BookLinkTests {
    // MARK: Helpers

    static func note(_ root: URL, _ name: String, id: String? = nil, body: String = "body\n") {
        let fm = id.map { "---\nid: \($0)\n---\n\n" } ?? ""
        writeFile(root, name, fm + body)
    }

    static func job(_ root: URL, _ cache: URL, mode: LinkMode = .create) throws -> LinkJob {
        var j = LinkJob(path: LinkJob.cachePath(cacheDir: cache, bookID: "b"), server: "https://s", account: "alice",
                        mode: mode, name: "Book", manifest: try LinkScan.scan(root: root))
        if mode == .merge { j.vault = "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f" }
        return j
    }

    static func hooks(_ root: URL) -> LinkHooks {
        var h = LinkHooks(root: root)
        h.sleep = { _ in }
        return h
    }

    @Test("the shared vectors are found next to this checkout")
    func vectorsPresent() {
        let umbrella = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("spec/vectors/books-servers")
        if FileManager.default.fileExists(atPath: umbrella.path) {
            #expect(BooksServersVectors.url("manifest.scan.json") != nil)
            #expect(BooksServersVectors.url("link-job.crash.json") != nil)
        }
    }

    // MARK: Scan

    @Test("ids: frontmatter id, else the path slug; a canvas is its path; new keys per file")
    func noteIDs() throws {
        let root = makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        Self.note(root, "A Note.md")
        Self.note(root, "x.md", id: "custom")
        writeFile(root, "b.canvas", "{}")
        let m = try LinkScan.scan(root: root)
        let byPath = Dictionary(uniqueKeysWithValues: m.entries.map { ($0.path, $0) })
        #expect(byPath["A Note.md"]?.noteID == "a-note")
        #expect(byPath["x.md"]?.noteID == "custom")
        #expect(byPath["b.canvas"]?.noteID == "b.canvas")
        #expect(Set(m.entries.map(\.key)).count == 3)
    }

    @Test("sensitive hints and totals (largest five, top folders, skipped not counted)")
    func totals() throws {
        let root = makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        Self.note(root, "senhas.md")
        Self.note(root, "pasta/a.md", body: String(repeating: "x", count: 100))
        writeFile(root, "pasta/pic.png", Data(repeating: 1, count: 10))
        writeFile(root, "bad.md", Data([0x80, 0xFF]))
        let m = try LinkScan.scan(root: root)
        let t = LinkScan.totals(m.entries)
        #expect(t.notes == 2 && t.files == 1 && t.skipped == 1)
        #expect(t.topFolders == ["pasta"])
        #expect(t.sensitive.map(\.path) == ["senhas.md"])
        #expect(t.largest.first?.path == "pasta/a.md")
    }

    @Test("disclosure re-prompts on a new server, growth over 20 percent, or a new top folder")
    func disclosureRule() {
        var t = LinkTotals(); t.notes = 100; t.bytes = 1000; t.topFolders = ["a"]
        #expect(LinkScan.needsDisclosure(accepted: false, sameServer: true, prevFiles: 100, prevBytes: 1000, totals: t))
        #expect(LinkScan.needsDisclosure(accepted: true, sameServer: false, prevFiles: 100, prevBytes: 1000, totals: t))
        #expect(!LinkScan.needsDisclosure(accepted: true, sameServer: true, prevFiles: 100, prevBytes: 1000, totals: t))
        t.notes = 120
        #expect(!LinkScan.needsDisclosure(accepted: true, sameServer: true, prevFiles: 100, prevBytes: 1000, totals: t))
        t.notes = 121
        #expect(LinkScan.needsDisclosure(accepted: true, sameServer: true, prevFiles: 100, prevBytes: 1000, totals: t))
        t.notes = 100; t.topFolders = ["a", "b"]
        #expect(LinkScan.needsDisclosure(accepted: true, sameServer: true, prevFiles: 100, prevBytes: 1000, totals: t, prevFolders: ["a"]))
    }

    // MARK: Job file

    @Test("job file: 0600, atomic, no content, round trip, newer format refused")
    func jobFile() throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        Self.note(root, "a.md", body: "secret body text")
        let j = try Self.job(root, cache)
        try j.save()
        let url = try #require(j.path)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains("secret body text"))
        #expect(!raw.lowercased().contains("password"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path).count == 1)
        let back = try #require(try LinkJob.load(url))
        #expect(back.job == j.job && back.files == j.files && back.vault == nil)
        try Data("{\"v\":9,\"job\":\"x\",\"files\":[]}".utf8).write(to: url)
        #expect(throws: LinkJobError.self) { try LinkJob.load(url) }
        #expect(try LinkJob.load(cache.appendingPathComponent("missing.json")) == nil)
    }

    @Test("a job file written by the TUI loads (shape parity)")
    func tuiJobShape() throws {
        let json = """
        {"v":1,"job":"01JABC","server":"https://s","account":"alice","vault":"8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f","mode":"merge",
         "name":"B","book_id":"bk","root":"/x","accepted":true,"dry_run_done":true,
         "files":[{"path":"a.md","kind":"note","sha256":"ab","size":3,"note_id":"a","key":"K1","state":"conflict",
                   "conflict":{"kind":"id","other_note_id":"a","other_path":"z/a.md"},"status":"conflict"}],
         "started_at":"2026-12-06T12:00:00Z","elapsed_ms":5,"bytes_sent":10,"batches":1,"resumed":2}
        """
        let j = try JSONDecoder().decode(LinkJob.self, from: Data(json.utf8))
        #expect(j.mode == .merge && j.dryRunDone && j.resumed == 2)
        #expect(j.files[0].conflict?.otherPath == "z/a.md")
        let out = try JSONEncoder().encode(j)
        let again = try JSONDecoder().decode(LinkJob.self, from: out)
        #expect(again.files == j.files)
    }

    @Test("resume refresh: edited sent file returns to pending, vanished fails, new file appended")
    func refresh() throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        Self.note(root, "a.md"); Self.note(root, "b.md"); Self.note(root, "c.md")
        var j = try Self.job(root, cache)
        for i in j.files.indices { j.files[i].state = .sent }
        Self.note(root, "a.md", body: "changed\n")
        try FileManager.default.removeItem(at: root.appendingPathComponent("b.md"))
        Self.note(root, "d.md")
        let n = j.refresh(with: try LinkScan.scan(root: root))
        #expect(n == 3)
        let by = Dictionary(uniqueKeysWithValues: j.files.map { ($0.path, $0) })
        #expect(by["a.md"]?.state == .pending)
        #expect(by["b.md"]?.state == .failed && by["b.md"]?.err == LinkReason.vanished)
        #expect(by["c.md"]?.state == .sent)
        #expect(by["d.md"]?.state == .pending)
    }

    // MARK: Batching

    @Test("batches split by count and by 7 MiB; one policy per request")
    func batching() throws {
        let old = LinkRunner.batchNotes; defer { LinkRunner.batchNotes = old }
        LinkRunner.batchNotes = 100
        let items = (0..<250).map { LinkItem(key: "k\($0)", path: "\($0).md", content: "x", mtime: "") }
        #expect(LinkRunner.split(items).map(\.count) == [100, 100, 50])
        let big = String(repeating: "y", count: 4 << 20)
        let two = [LinkItem(key: "a", path: "a.md", content: big, mtime: ""), LinkItem(key: "b", path: "b.md", content: big, mtime: "")]
        #expect(LinkRunner.split(two).map(\.count) == [1, 1])
    }

    @Test("413 halves the batch; 429 honours Retry-After; the same keys are reused")
    func retriesAndSplit() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        for n in ["a", "b", "c", "d"] { Self.note(root, "\(n).md", id: n) }
        let server = FakeImportServer()
        await server.setFailures([.http(status: 413, retryAfter: nil, code: nil), .http(status: 429, retryAfter: 7, code: nil)])
        var j = try Self.job(root, cache)
        let waits = WaitLog()
        var h = Self.hooks(root)
        h.sleep = { await waits.add($0) }
        try await LinkRunner.run(api: server, job: &j, hooks: h)
        #expect(await server.noteCount == 4)
        #expect(await waits.values == [7])
        let reqs = await server.sentRequests
        #expect(reqs.map { $0.notes.count } == [4, 2, 2, 2])  // 413, then halves; the first half hit the 429
        #expect(reqs[1].notes.map(\.key) == reqs[2].notes.map(\.key))
        #expect(reqs.allSatisfy { !$0.dryRun && $0.onConflict == "keep_both" && $0.job == j.job })
        #expect(j.files.allSatisfy { $0.state == .sent })
    }

    @Test("a 401 stops the run with a resumable job")
    func unauthorized() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        Self.note(root, "a.md", id: "a")
        let server = FakeImportServer()
        await server.setFailures([.unauthorized])
        var j = try Self.job(root, cache)
        do { try await LinkRunner.run(api: server, job: &j, hooks: Self.hooks(root)); Issue.record("expected throw") }
        catch { #expect(LinkRunner.isAuth(error)) }
        let url = try #require(j.path)
        let saved = try #require(try LinkJob.load(url))
        #expect(saved.unfinished && saved.remaining == 1)
    }

    // MARK: Merge and conflicts

    @Test("merge: dry run finds conflicts, identical notes become exists, choices are applied")
    func mergeConflicts() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        Self.note(root, "same.md", id: "same"); Self.note(root, "both.md", id: "both", body: "local\n")
        Self.note(root, "mine.md", id: "mine", body: "local\n"); Self.note(root, "srv.md", id: "srv", body: "local\n")
        Self.note(root, "skip.md", id: "skip", body: "local\n"); Self.note(root, "new.md", id: "new")
        let server = FakeImportServer()
        await server.seed(path: "same.md", raw: "---\nid: same\n---\n\nbody\n")
        for id in ["both", "mine", "srv", "skip"] { await server.seed(path: "\(id).md", raw: "---\nid: \(id)\n---\n\nserver\n") }
        var j = try Self.job(root, cache, mode: .merge)
        var h = Self.hooks(root)
        let asked = AskedLog()
        h.resolve = { entries in
            await asked.set(entries.map(\.path))
            return Dictionary(uniqueKeysWithValues: entries.map { e -> (String, LinkResolution) in
                switch e.path {
                case "mine.md": return (e.key, .keepLocal)
                case "srv.md": return (e.key, .keepServer)
                case "skip.md": return (e.key, .skip)
                default: return (e.key, .keepBoth)
                }
            })
        }
        try await LinkRunner.run(api: server, job: &j, hooks: h)
        #expect(await asked.paths.sorted() == ["both.md", "mine.md", "skip.md", "srv.md"])
        let by = Dictionary(uniqueKeysWithValues: j.files.map { ($0.path, $0) })
        #expect(by["same.md"]?.state == .exists)
        #expect(by["new.md"]?.state == .sent)
        #expect(by["both.md"]?.state == .sent && by["both.md"]?.serverPath == "both (importado).md")
        #expect(by["mine.md"]?.status == "updated")
        #expect(by["srv.md"]?.state == .skipped && by["srv.md"]?.err == LinkReason.keepServer)
        #expect(by["skip.md"]?.state == .skipped && by["skip.md"]?.err == "skip")
        let reqs = await server.sentRequests
        #expect(reqs.first?.dryRun == true && reqs.first?.onConflict == "skip")
        #expect(reqs.contains { !$0.dryRun && $0.onConflict == "overwrite" && $0.notes.map(\.path) == ["mine.md"] })
        // The report lists conflicts and the keep_both copy.
        let r = LinkReport.build(j)
        #expect(!r.incomplete)
        #expect(r.problems.contains { $0.path == "both.md" && $0.copyPath == "both (importado).md" })
        #expect(r.plainText(name: "B").contains("skipped skip.md"))
    }

    @Test("conflict plan: one by one, back, and apply to all remaining")
    func conflictPlan() {
        let es = ["a", "b", "c", "d"].map { LinkEntry(path: "\($0).md", kind: .note, key: $0, state: .conflict) }
        var p = LinkConflictPlan(items: es)
        p.choose(.keepLocal)
        p.choose(.skip)
        p.back()
        #expect(p.current?.key == "b" && p.choices["b"] == nil)
        p.choose(.keepServer, applyToRest: true)
        #expect(p.isDone)
        #expect(p.choices == ["a": .keepLocal, "b": .keepServer, "c": .keepServer, "d": .keepServer])
    }

    @Test("keep_server saves the local file under .lumi/replaced first")
    func keepServerBackup() throws {
        let root = makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "n/a.md", "mine\n")
        let rel = try LinkReplace.replaceLocal(root: root, path: "n/a.md", with: "server\n", now: Date(timeIntervalSince1970: 0))
        #expect(rel == ".lumi/replaced/19700101T000000Z/n/a.md")
        #expect(try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) == "mine\n")
        #expect(try String(contentsOf: root.appendingPathComponent("n/a.md"), encoding: .utf8) == "server\n")
        // The backup folder is never scanned back into a manifest.
        #expect(try LinkScan.scan(root: root).entries.map(\.path) == ["n/a.md"])
    }

    // MARK: Ids

    @Test("missing ids are written once, never twice for one derived id, files otherwise byte-identical")
    func idWriter() throws {
        let root = makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        writeFile(root, "a.md", "no frontmatter\r\nline\r\n")
        writeFile(root, "B.md", "---\ntitle: T\n---\nbody\n")
        writeFile(root, "has.md", "---\nid: has\n---\nx\n")
        writeFile(root, "x/a b.md", "dup one\n")
        writeFile(root, "x/a-b.md", "dup two\n")
        var m = try LinkScan.scan(root: root)
        let todo = LinkIDWriter.candidates(root: root, entries: m.entries)
        #expect(todo.count == 3)   // a, B, and one of the two that derive "x-a-b"
        #expect(LinkIDWriter.write(root: root, entries: &m.entries, at: todo) == 3)
        #expect(try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8)
                == "---\r\nid: a\r\n---\r\n\r\nno frontmatter\r\nline\r\n")
        #expect(try String(contentsOf: root.appendingPathComponent("B.md"), encoding: .utf8)
                == "---\nid: b\ntitle: T\n---\nbody\n")
        #expect(try String(contentsOf: root.appendingPathComponent("has.md"), encoding: .utf8) == "---\nid: has\n---\nx\n")
        let rescanned = try LinkScan.scan(root: root)
        #expect(LinkIDWriter.candidates(root: root, entries: rescanned.entries).isEmpty)  // the loser of the x-a-b tie sees the winner's id; CRLF frontmatter is recognised
        #expect(m.entries.filter { $0.path == "a.md" }.first?.sha256 == rescanned.entries.first { $0.path == "a.md" }?.sha256)
    }

    // MARK: Attachments

    @Test("attachments: skipped when identical, uploaded create-only, conflict when different")
    func attachments() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        writeFile(root, "same.png", Data([1, 2, 3])); writeFile(root, "diff.png", Data([4, 5])); writeFile(root, "new.png", Data([6]))
        let server = FakeImportServer()
        _ = try? await server.uploadFile(vaultID: "v", path: "same.png", data: Data([1, 2, 3]), createOnly: true)
        _ = try? await server.uploadFile(vaultID: "v", path: "diff.png", data: Data([9]), createOnly: true)
        var j = try Self.job(root, cache, mode: .merge)
        try await LinkRunner.run(api: server, job: &j, hooks: Self.hooks(root))
        let by = Dictionary(uniqueKeysWithValues: j.files.map { ($0.path, $0) })
        #expect(by["same.png"]?.state == .exists)
        #expect(by["diff.png"]?.state == .conflict && by["diff.png"]?.err == LinkReason.fileExists)
        #expect(by["new.png"]?.state == .sent)
    }

    @Test("an attachment over the server's max_file_mb is skipped, never sent")
    func fileLimit() {
        var m = LinkManifest(entries: [LinkEntry(path: "big.pdf", kind: .file, size: 3 << 20)])
        m.applyFileLimit(maxMB: 2)
        #expect(m.entries[0].state == .skipped && m.entries[0].err == LinkReason.tooLarge)
    }

    // MARK: Flow: the disclosure gate and binding

    @MainActor
    private func flow(root: URL, cache: URL, server: FakeImportServer, book: Book? = nil,
                      serverText: @escaping @Sendable (String) async -> String? = { _ in nil }) -> (LinkFlow, BooksRegistry) {
        let reg = BooksRegistry(fileURL: cache.appendingPathComponent("books.yaml"), defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                bookmarks: InMemoryBookmarkStore())
        let local = reg.addLocal(name: "Meu", path: root.path, bookmark: nil)!
        let f = LinkFlow(book: book ?? local, root: root, account: AccountKey(serverURL: "https://s.example", username: "alice"),
                         api: server, registry: reg, cacheDir: cache.appendingPathComponent("jobs"), sleep: { _ in },
                         serverText: serverText)
        return (f, reg)
    }

    @MainActor
    @Test("no request is made before the disclosure is accepted")
    func disclosureGate() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        Self.note(root, "a.md", id: "a"); Self.note(root, "b.md", id: "b")
        let server = FakeImportServer()
        let (f, _) = flow(root: root, cache: cache, server: server)
        try f.scan()
        #expect(f.totals.notes == 2)
        f.review()
        #expect(f.phase == .disclosure)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(await server.callLog.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cache.appendingPathComponent("jobs").path))
        f.accept()
        try await waitFor { f.phase == .report }
        #expect(!(await server.callLog.isEmpty))
        #expect(await server.callLog.contains("createVault"))
    }

    @MainActor
    @Test("create: the book becomes bound with the disclosure recorded; report is complete")
    func createBinds() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        Self.note(root, "a.md", id: "a"); writeFile(root, "pic.png", Data([1]))
        let server = FakeImportServer()
        let (f, reg) = flow(root: root, cache: cache, server: server)
        f.name = "Meu livro"
        try f.scan(); f.review(); f.accept()
        try await waitFor { f.phase == .report }
        let b = try #require(reg.book(f.book.id))
        #expect(b.kind == .bound && b.vaultID == "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f" && b.name == "Meu livro")
        #expect(b.serverURL == "https://s.example" && b.account == "alice" && b.path != nil)
        #expect(b.disclosure?.files == 2 && b.disclosure?.server == "https://s.example")
        let r = try #require(f.report)
        #expect(!r.incomplete && r.counts["sent"] == 2)
        // books.yaml carries the disclosure block.
        #expect(try String(contentsOf: reg.fileURL, encoding: .utf8).contains("disclosure:"))
    }

    @MainActor
    @Test("an accepted disclosure is not asked again for the same server unless the book grew over 20 percent")
    func disclosureSkipped() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        for i in 0..<10 { Self.note(root, "n\(i).md", id: "n\(i)") }
        let server = FakeImportServer()
        let (f0, reg) = flow(root: root, cache: cache, server: server)
        try f0.scan()
        var book = f0.book
        book.disclosure = BookDisclosure(server: "https://s.example", at: Date(), files: f0.totals.count, bytes: f0.totals.bytes)
        let f1 = LinkFlow(book: book, root: root, account: f0.account, api: server, registry: reg, cacheDir: cache.appendingPathComponent("j"), sleep: { _ in })
        try f1.scan()
        #expect(!f1.needsDisclosure)
        for i in 10..<13 { Self.note(root, "n\(i).md", id: "n\(i)") }  // 30 percent more
        try f1.scan()
        #expect(f1.needsDisclosure)
    }

    @MainActor
    @Test("merge flow: conflicts wait for the person, then the job finishes")
    func mergeFlow() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        Self.note(root, "a.md", id: "a", body: "local\n"); Self.note(root, "b.md", id: "b")
        let server = FakeImportServer()
        await server.seed(path: "a.md", raw: "---\nid: a\n---\n\nserver\n")
        let (f, reg) = flow(root: root, cache: cache, server: server)
        f.mode = .merge
        f.target = LinkRemoteVault(id: "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f", name: "Servidor")
        f.targetMembers = ["bob"]
        try f.scan(); f.review()
        #expect(f.phase == .disclosure)
        #expect(await server.callLog.isEmpty)
        f.accept()
        try await waitFor { f.phase == .conflicts }
        #expect(f.conflictPlan?.items.map(\.path) == ["a.md"])
        #expect(reg.book(f.book.id)?.kind == .bound)   // bound as soon as the target is accepted
        f.chooseConflict(.keepBoth)
        try await waitFor { f.phase == .report }
        #expect(await server.noteCount == 3)
        #expect(f.report?.problems.contains { $0.copyPath == "a (importado).md" } == true)
    }

    @MainActor
    private func mergeKeepBoth(root: URL, cache: URL, _ choice: LinkResolution) async throws -> (LinkFlow, FakeImportServer) {
        let server = FakeImportServer()
        await server.seed(path: "a.md", raw: "---\nid: a\n---\n\nserver a\n")
        let (f, _) = flow(root: root, cache: cache, server: server, serverText: { id in await server.notes[id]?.raw })
        f.mode = .merge
        f.target = LinkRemoteVault(id: "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f", name: "Servidor")
        try f.scan(); f.review(); f.accept()
        try await waitFor { f.phase == .conflicts }
        f.chooseConflict(choice)
        try await waitFor { f.phase == .report }
        return (f, server)
    }

    @MainActor
    @Test("keep_both moves the local file to (importado) with the new id and pulls the server's original")
    func keepBothSettles() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        writeFile(root, "a.md", "---\nid: a\n---\n\nlocal a\n")
        let (_, server) = try await mergeKeepBoth(root: root, cache: cache, .keepBoth)
        let mine = try String(contentsOf: root.appendingPathComponent("a (importado).md"), encoding: .utf8)
        #expect(mine == "---\nid: a-2\n---\n\nlocal a\n")
        #expect(try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8) == "---\nid: a\n---\n\nserver a\n")
        #expect(await server.noteCount == 2)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".lumi/replaced").path))
    }

    @MainActor
    @Test("keep_both moves nothing when the (importado) path is taken locally")
    func keepBothTaken() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        writeFile(root, "a.md", "---\nid: a\n---\n\nlocal a\n")
        writeFile(root, "a (importado).md", "mine already\n")
        _ = try await mergeKeepBoth(root: root, cache: cache, .keepBoth)
        #expect(try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8) == "---\nid: a\n---\n\nlocal a\n")
        let kept = try String(contentsOf: root.appendingPathComponent("a (importado).md"), encoding: .utf8)
        #expect(kept.contains("mine already") && !kept.contains("local a"))
    }

    @MainActor
    @Test("keep_server writes the server note whole, frontmatter included, and backs the local one up")
    func keepServerWritesFrontmatter() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        writeFile(root, "a.md", "---\nid: a\n---\n\nlocal a\n")
        let (f, _) = try await mergeKeepBoth(root: root, cache: cache, .keepServer)
        #expect(try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8) == "---\nid: a\n---\n\nserver a\n")
        _ = f
        let backups = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".lumi/replaced").path)
        #expect(backups.count == 1)
    }

    @Test("a server note renders like the TUI: lumi keys first, rest sorted, timestamps plain")
    func serverTextRender() {
        let fm: AuditJSONValue = .object([
            "tags": .array([.string("x"), .string("true")]),
            "title": .string("Olá: mundo"),
            "kanban-plugin": .string("board"),
            "created_at": .string("2026-02-16T11:00:00-03:00"),
            "updated_at": .string("2026-12-10T00:00:00Z"),
            "publish": .bool(true),
            "count": .number(3),
        ])
        let text = LinkServerText.render(path: "n/a.md", id: "a", frontmatter: fm, body: "body\n\n\n")
        #expect(text == "---\nid: a\ntitle: \"Olá: mundo\"\ncreated_at: 2026-02-16T11:00:00-03:00\nupdated_at: 2026-12-10\ntags:\n  - x\n  - \"true\"\ncount: 3\nkanban-plugin: board\npublish: true\n---\n\nbody\n")
        #expect(LinkServerText.render(path: "c.canvas", id: "c", frontmatter: fm, body: "{}") == "{}")
        #expect(LinkServerText.render(path: "b.md", id: "b", frontmatter: nil, body: "x") == "x")
    }

    @Test("setID replaces an existing id line and keeps the rest byte for byte")
    func setIDReplaces() {
        #expect(LinkScan.setID("---\ntitle: T\nid: old\n---\nbody id: x\n", id: "new") == "---\ntitle: T\nid: new\n---\nbody id: x\n")
        #expect(LinkScan.setID("plain\n", id: "n") == "---\nid: n\n---\n\nplain\n")
        #expect(LinkScan.setID("---\r\nid: o\r\n---\r\nx", id: "n") == "---\r\nid: n\r\n---\r\nx")
    }

    @MainActor
    @Test("an interrupted run keeps the job resumable and resume finishes without repeats")
    func interruptAndResume() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        let old = LinkRunner.batchNotes; defer { LinkRunner.batchNotes = old }
        LinkRunner.batchNotes = 1
        for i in 0..<3 { Self.note(root, "n\(i).md", id: "n\(i)") }
        let server = FakeImportServer()
        let (f, _) = flow(root: root, cache: cache, server: server)
        f.afterBatch = { n in if n == 1 { throw LinkAPIError.network("killed") } }
        try f.scan(); f.review(); f.accept()
        try await waitFor { if case .interrupted = f.phase { return true } else { return false } }
        let again = try #require(f.existingJob())
        #expect(again.remaining == 2)
        f.afterBatch = nil
        f.resume(again)
        try await waitFor { f.phase == .report }
        #expect(await server.noteCount == 3 && f.report?.incomplete == false)
        #expect(await server.batchSizes == [1, 1, 1])
    }
}

actor WaitLog {
    var values: [TimeInterval] = []
    func add(_ v: TimeInterval) { values.append(v) }
}

actor AskedLog {
    var paths: [String] = []
    func set(_ p: [String]) { paths = p }
}

@MainActor
func waitFor(timeout: TimeInterval = 5, _ cond: @MainActor () -> Bool) async throws {
    let end = Date().addingTimeInterval(timeout)
    while !cond() {
        if Date() > end { Issue.record("timed out waiting"); return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}
