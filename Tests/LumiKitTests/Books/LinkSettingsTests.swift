import Foundation
import Testing
@testable import LumiKit

/// LUMI-248: linking a local book to a NEW vault takes `.lumi/book.yaml`
/// along (the TUI's `booklink.SettingsPatch`); a merge keeps the server's.
@Suite("Link — book settings", .serialized)
struct LinkSettingsTests {
    static let yaml = "projects:\n  model: 2\n  overview: true\nissues:\n  prefix: LUMI\n  seq: 247\n  labels:\n    - {id: ui}\n"
        + "issue_types:\n  - {id: bug, name: Bug, level: 2, extra: x}\ntemplates:\n  folder: Modelos\nunknown_section: 1\n"

    @Test("the patch keeps only what the server takes (same body as the TUI)")
    func allowlist() throws {
        let p = try #require(try LinkSettings.patch(yaml: Self.yaml))
        #expect(String(decoding: p.json, as: UTF8.self)
            == #"{"issue_types":[{"id":"bug","level":2,"name":"Bug"}],"issues":{"prefix":"LUMI"},"projects":{"model":2,"overview":true},"templates":{"folder":"Modelos"}}"#)
        #expect(p.keys == ["issue_types", "issues", "projects", "templates"])
    }

    @Test("nested shapes: projects.folders and explorer.folders")
    func nested() throws {
        let y = "projects:\n  folders:\n    issues: Issues\n    other: x\nexplorer:\n  folders:\n    - path: Diário\n      tone: green\n      bogus: 1\n"
        let p = try #require(try LinkSettings.patch(yaml: y))
        #expect(p.body.canonicalJSON()
            == #"{"explorer":{"folders":[{"path":"Diário","tone":"green"}]},"projects":{"folders":{"issues":"Issues"}}}"#)
    }

    @Test("missing file or nothing to send → nil; a bad file throws")
    func edges() throws {
        let root = makeTempDir("settings")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try LinkSettings.patch(root: root) == nil)
        writeFile(root, ".lumi/book.yaml", "issues:\n  seq: 3\nfoo: bar\n")
        #expect(try LinkSettings.patch(root: root) == nil)
        writeFile(root, ".lumi/book.yaml", "a: &x 1\n")
        #expect(throws: LinkSettings.ParseError.self) { try LinkSettings.patch(root: root) }
    }

    @MainActor
    private func flow(_ root: URL, _ cache: URL, _ server: FakeImportServer) -> LinkFlow {
        let reg = BooksRegistry(fileURL: cache.appendingPathComponent("books.yaml"), defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                bookmarks: InMemoryBookmarkStore())
        let local = reg.addLocal(name: "Meu", path: root.path, bookmark: nil)!
        return LinkFlow(book: local, root: root, account: AccountKey(serverURL: "https://s.example", username: "alice"),
                        api: server, registry: reg, cacheDir: cache.appendingPathComponent("jobs"), sleep: { _ in })
    }

    @MainActor
    @Test("a create job PATCHes the new vault's settings")
    func createSends() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        writeFile(root, "a.md", "---\nid: a\n---\n\nbody\n")
        writeFile(root, ".lumi/book.yaml", Self.yaml)
        let server = FakeImportServer()
        let f = flow(root, cache, server)
        try f.scan(); f.accept()
        try await waitFor { f.phase == .report }
        #expect(await server.settingsPatches.count == 1)
        #expect(f.settingsNote == .sent(["issue_types", "issues", "projects", "templates"]))
        #expect(await server.sentRequests.allSatisfy { $0.notes.allSatisfy { !$0.path.hasPrefix(".lumi") } })
    }

    @MainActor
    @Test("a merge keeps the server's settings and says so")
    func mergeKeeps() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        writeFile(root, "a.md", "---\nid: a\n---\n\nbody\n")
        writeFile(root, ".lumi/book.yaml", "templates:\n  folder: Modelos\n")
        let server = FakeImportServer()
        let f = flow(root, cache, server)
        f.mode = .merge
        f.target = LinkRemoteVault(id: "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f", name: "Equipe")
        try f.scan(); f.accept()
        try await waitFor { f.phase == .report }
        #expect(await server.settingsPatches.isEmpty)
        #expect(f.settingsNote == .keptServer)
    }

    @MainActor
    @Test("a refused PATCH is reported; the link stands")
    func refused() async throws {
        let root = makeTempDir(); let cache = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: cache) }
        writeFile(root, "a.md", "---\nid: a\n---\n\nbody\n")
        writeFile(root, ".lumi/book.yaml", "templates:\n  folder: Modelos\n")
        let server = FakeImportServer()
        await server.setSettingsFailure(.http(status: 403, retryAfter: nil, code: "forbidden"))
        let f = flow(root, cache, server)
        try f.scan(); f.accept()
        try await waitFor { f.phase == .report }
        #expect(f.settingsNote == .failed("403 forbidden"))
        #expect(f.report?.incomplete == false)
    }
}
