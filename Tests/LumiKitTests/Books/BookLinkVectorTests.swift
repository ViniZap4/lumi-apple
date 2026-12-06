import Foundation
import Testing
@testable import LumiKit

/// `spec/vectors/books-servers/{manifest.scan,link-job.crash}.json`, the
/// same vectors the TUI's booklink package passes.
@Suite("Link to a server — shared vectors (spec/vectors/books-servers)")
struct BookLinkVectorTests {
    @Test("manifest.scan: every client builds the same manifest")
    func scanVectors() throws {
        guard let doc = BooksServersVectors.json("manifest.scan.json"), let cases = doc["cases"] as? [[String: Any]] else {
            return // spec/ not checked out
        }
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let root = makeTempDir("scan")
            defer { try? FileManager.default.removeItem(at: root) }
            for (p, body) in (c["files"] as? [String: String]) ?? [:] { writeFile(root, p, body) }
            for (p, b64) in (c["files_b64"] as? [String: String]) ?? [:] { writeFile(root, p, Data(base64Encoded: b64) ?? Data()) }
            let m = try LinkScan.scan(root: root, maxFileBytes: Int64(c["max_file_bytes"] as? Int ?? 0))
            struct Row: Equatable { var path, kind, noteID, state, err: String }
            let got = m.entries.map { Row(path: $0.path, kind: $0.kind.rawValue, noteID: $0.noteID, state: $0.state.rawValue, err: $0.err) }
            let want = ((c["expect"] as? [[String: Any]]) ?? []).map {
                Row(path: $0["path"] as? String ?? "", kind: $0["kind"] as? String ?? "", noteID: $0["note_id"] as? String ?? "",
                    state: $0["state"] as? String ?? "", err: $0["err"] as? String ?? "")
            }
            #expect(got == want, "\(name)")
            #expect(m.ignored == (c["ignored"] as? Int ?? -1), "\(name): ignored")
        }
    }

    @Test("link-job.crash: killed after batch k, resume finishes; nothing lands twice")
    func crashVectors() async throws {
        guard let doc = BooksServersVectors.json("link-job.crash.json"), let cases = doc["cases"] as? [[String: Any]] else { return }
        #expect(!cases.isEmpty)
        let old = LinkRunner.batchNotes
        defer { LinkRunner.batchNotes = old }
        for c in cases {
            let name = c["name"] as? String ?? "?"
            LinkRunner.batchNotes = c["batch_notes"] as? Int ?? 100
            let root = makeTempDir("crash")
            let cache = makeTempDir("crashjob")
            defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
            for n in (c["notes"] as? [String]) ?? [] {
                writeFile(root, n, "---\nid: \(n.replacingOccurrences(of: ".md", with: ""))\n---\n\nbody\n")
            }
            let server = FakeImportServer()
            let crashAfter = c["crash_after_batch"] as? Int ?? 0
            let lose = c["lose_answer_of_batch"] as? Int ?? 0
            await server.setLose(lose)
            let manifest = try LinkScan.scan(root: root)
            let jobURL = LinkJob.cachePath(cacheDir: cache, bookID: "book")
            var job = LinkJob(path: jobURL, server: "https://x", account: "alice", mode: .create, name: "Book", manifest: manifest)
            var hooks = LinkHooks(root: root)
            hooks.sleep = { _ in if lose > 0 { throw CancellationError() } }
            if crashAfter > 0 {
                hooks.afterBatch = { n in if n == crashAfter { throw LinkAPIError.network("killed") } }
            }
            do { try await LinkRunner.run(api: server, job: &job, hooks: hooks) } catch {
                #expect(crashAfter > 0 || lose > 0, "\(name): unexpected \(error)")
            }
            if let ac = c["after_crash"] as? [String: Any] {
                let reloaded = try #require(try LinkJob.load(jobURL))
                await check(reloaded, server, ac, batches: false, "\(name) after crash")
            }
            // Resume from the file, as a new process would.
            var again = try #require(try LinkJob.load(jobURL))
            await server.setLose(0)
            var h2 = LinkHooks(root: root)
            h2.sleep = { _ in }
            try await LinkRunner.run(api: server, job: &again, hooks: h2)
            await check(again, server, (c["after_resume"] as? [String: Any]) ?? [:], batches: true, "\(name) after resume")
        }
    }

    private func check(_ j: LinkJob, _ s: FakeImportServer, _ want: [String: Any], batches: Bool, _ label: String) async {
        func n(_ st: LinkState) -> Int { j.files.filter { $0.state == st }.count }
        #expect(n(.sent) == (want["sent"] as? Int ?? 0), "\(label): sent")
        #expect(n(.exists) == (want["exists"] as? Int ?? 0), "\(label): exists")
        #expect(n(.pending) == (want["pending"] as? Int ?? 0), "\(label): pending")
        #expect(await s.noteCount == (want["server_notes"] as? Int ?? 0), "\(label): server notes")
        if batches { #expect(await s.batchSizes == (want["server_batches"] as? [Int] ?? []), "\(label): batches") }
    }
}
