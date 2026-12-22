import Foundation
import Testing
@testable import LumiKit

private let vault = UUID(uuidString: "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f")!

private func noteJSON(_ id: String, seq: Int = 1) -> String {
    #"{"id":"\#(id)","vault_id":"\#(vault.uuidString.lowercased())","path":"\#(id).md","title":"\#(id)","change_seq":\#(seq)}"#
}

@Suite("Catch-up via GET /changes, 410 → full resync")
struct CatchUpTests {
    @Test("pages until more=false and advances the cursor to head")
    func pages() async throws {
        let host = "cu-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host) { req in
            let q = req.url?.query ?? ""
            if q.contains("after=10") {
                return (200, Data(#"{"notes":[\#(noteJSON("a", seq: 12))],"deleted":[],"head":13,"more":true}"#.utf8))
            }
            if q.contains("after=12") {
                return (200, Data(#"{"notes":[\#(noteJSON("b"))],"deleted":[{"id":"old","seq":13}],"head":14,"more":false}"#.utf8))
            }
            return (500, Data())
        }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        let out = try await CatchUp.run(client: client, vaultID: vault, cursor: 10)
        #expect(out.upserts.map(\.id) == ["a", "b"])
        #expect(out.deleted == ["old"])
        #expect(out.newCursor == 14)
        #expect(out.fullList == nil)
        let existing = [RemoteNote(id: "old", vaultID: vault, path: "old.md", title: "old", createdAt: nil, updatedAt: nil),
                        RemoteNote(id: "a", vaultID: vault, path: "x.md", title: "stale", createdAt: nil, updatedAt: nil)]
        #expect(CatchUp.apply(out, to: existing).map(\.title) == ["a", "b"])
    }

    @Test("a page holding only file entries with more=true advances to its max seq (no stall); files are reported")
    func filesOnlyPage() async throws {
        let host = "cf-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host) { req in
            let q = req.url?.query ?? ""
            if q.contains("after=5&") {
                return (200, Data(#"{"notes":[],"deleted":[],"files":[{"kind":"file","path":"attachments/a.png","op":"put","sha256":"ab","size":3,"seq":6},{"kind":"file","path":"img/b.png","op":"delete","seq":7}],"head":9,"more":true}"#.utf8))
            }
            if q.contains("after=7&") {
                return (200, Data(#"{"notes":[{"id":"n","vault_id":"\#(vault.uuidString.lowercased())","path":"n.md","title":"n","change_seq":8}],"deleted":[],"files":[],"head":9,"more":false}"#.utf8))
            }
            return (500, Data())
        }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        let out = try await CatchUp.run(client: client, vaultID: vault, cursor: 5)
        #expect(out.files.map(\.path) == ["attachments/a.png", "img/b.png"])
        #expect(out.files.map(\.op) == [.put, .delete])
        #expect(out.upserts.map(\.id) == ["n"])
        #expect(out.newCursor == 9)
    }

    @Test("note change_seq drives the cursor on a more=true page")
    func noteSeqCursor() throws {
        let page = try JSONDecoder().decode(VaultChangesResponse.self, from: Data(#"{"notes":[{"id":"a","vault_id":"\#(vault.uuidString.lowercased())","path":"a.md","title":"a","change_seq":41}],"deleted":[{"id":"x","seq":40}],"head":99,"more":true}"#.utf8))
        #expect(page.nextCursor(after: 30) == 41)
        #expect(VaultChangesResponse(notes: [], deleted: [], head: 99, more: false).nextCursor(after: 30) == 99)
    }

    @Test("a catch-up with file entries invalidates the cached blobs")
    @MainActor
    func invalidates() async {
        let v = vault.uuidString.lowercased()
        AttachmentCache.shared.put(vault: v, path: "attachments/a.png", .init(data: Data([1, 2]), etag: "\"ab\"", mime: "image/png"))
        let before = AttachmentCache.shared.version(vault: v, path: "attachments/a.png")
        AttachmentCache.shared.invalidate(vault: v, paths: ["attachments/a.png"])
        #expect(AttachmentCache.shared.get(vault: v, path: "attachments/a.png") == nil)
        #expect(AttachmentCache.shared.version(vault: v, path: "attachments/a.png") == before + 1)
    }

    @Test("410 resync_required reads head first, lists everything, cursor = that head")
    func resync() async throws {
        let host = "rs-\(UUID().uuidString.prefix(8).lowercased()).test"
        let order = OrderLog()
        HostRoutedURLProtocol.route(host: host) { req in
            let path = req.url?.path ?? ""
            order.append(path)
            if path.hasSuffix("/changes") { return (410, Data(#"{"error":"resync_required","head":99}"#.utf8)) }
            if path.hasSuffix("/notes") {
                return (200, Data(#"{"notes":[\#(noteJSON("x"))],"limit":200,"offset":0}"#.utf8))
            }
            return (200, Data(#"{"id":"\#(vault.uuidString.lowercased())","slug":"w","name":"W","created_by":"\#(UUID().uuidString)","head":99}"#.utf8))
        }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        let out = try await CatchUp.run(client: client, vaultID: vault, cursor: 3)
        #expect(out.fullList?.map(\.id) == ["x"])
        #expect(out.newCursor == 99)
        let paths = order.items
        #expect(paths.firstIndex { !$0.hasSuffix("/changes") && !$0.hasSuffix("/notes") }! < paths.firstIndex { $0.hasSuffix("/notes") }!,
                "head is read before listing")
    }

    /// A book of `total` listed notes in pages, plus what single notes answer.
    private static func book(_ total: Int, notes: [String: Int], order: OrderLog) -> LumiAPIClient {
        let host = "pg-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host) { req in
            let url = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
            func q(_ n: String) -> Int { Int(url.queryItems?.first { $0.name == n }?.value ?? "") ?? 0 }
            if url.path.hasSuffix("/changes") { return (410, Data(#"{"error":"resync_required","head":99}"#.utf8)) }
            if url.path.hasSuffix("/notes") {
                let rows = (q("offset")..<max(q("offset"), min(total, q("offset") + q("limit")))).map { noteJSON("n\($0)") }
                return (200, Data(#"{"notes":[\#(rows.joined(separator: ","))],"limit":\#(q("limit")),"offset":\#(q("offset"))}"#.utf8))
            }
            if url.path.hasSuffix("/vaults") { return (200, Data(#"{"vaults":[]}"#.utf8)) }
            if url.path.hasSuffix("/members") { return (200, Data(#"{"members":[]}"#.utf8)) }
            if let r = url.path.range(of: "/notes/") {
                let id = String(url.path[r.upperBound...])
                order.append(id)
                let status = notes[id] ?? 404
                return (status, Data((status == 200 ? noteJSON(id) : status == 404 ? #"{"error":"not_found"}"# : #"{"error":"x"}"#).utf8))
            }
            return (200, Data(#"{"id":"\#(vault.uuidString.lowercased())","slug":"w","name":"W","created_by":"\#(UUID().uuidString)","head":99}"#.utf8))
        }
        return LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
    }

    private static func row(_ id: String) -> RemoteNote {
        RemoteNote(id: id, vaultID: vault, path: "\(id).md", title: "old", createdAt: nil, updatedAt: nil)
    }

    @Test("410 in a book of several pages: a known note the list leaves out is asked for once; only a 404 is gone")
    func resyncAsksForMissing() async throws {
        let asked = OrderLog()
        let client = Self.book(250, notes: ["live": 200, "gone": 404, "shut": 403, "broken": 500], order: asked)
        let out = try await CatchUp.run(client: client, vaultID: vault, cursor: 3, known: { ["n1", "live", "gone", "shut", "broken"] })
        #expect(asked.items.sorted() == ["broken", "gone", "live", "shut"])
        #expect(out.fullList?.count == 251)
        #expect(out.unsure == ["shut", "broken"])
        let now = CatchUp.apply(out, to: ["n1", "live", "gone", "shut", "broken"].map(Self.row))
        #expect(Set(now.map(\.id)).isSuperset(of: ["n1", "live", "shut", "broken"]))
        #expect(!now.contains { $0.id == "gone" } && now.count == 253)
    }

    @Test("one question with no answer does not take back what the others said")
    func partialAnswers() async throws {
        let client = Self.book(250, notes: ["live": 200, "gone": 404, "ended": 401], order: OrderLog())
        let a = await CatchUp.ask(client: client, vaultID: vault, ["live", "gone", "ended"])
        #expect(a.found.map(\.id) == ["live"] && a.gone == ["gone"] && a.unsure == ["ended"])
    }

    @Test("the round ends on time, with the answers it has")
    func roundIsBounded() async throws {
        let start = Date()
        let a = await CatchUp.ask(client: Self.book(250, notes: ["slow": 200], order: OrderLog()), vaultID: vault, ["slow"], seconds: 0)
        #expect(Date().timeIntervalSince(start) < 4 && a.found.count + a.unsure.count == 1)
    }

    @Test("a book of one page is one answer: nothing is asked for")
    func resyncOnePage() async throws {
        let asked = OrderLog()
        let client = Self.book(3, notes: ["live": 200], order: asked)
        let out = try await CatchUp.run(client: client, vaultID: vault, cursor: 3, known: { ["n1", "live"] })
        #expect(asked.items.isEmpty && out.fullList?.count == 3 && out.unsure.isEmpty)
    }

    @Test("the list read again keeps a live note that the pages leave out")
    @MainActor
    func relist() async throws {
        let asked = OrderLog()
        let store = RemoteVaultsStore(client: Self.book(120, notes: ["live": 200, "shut": 500], order: asked))
        _ = try await store.loadForPane(vaultID: vault)
        await store.applyCatchUp(CatchUpOutcome(upserts: ["live", "gone", "shut"].map(Self.row), newCursor: 4), vaultID: vault)
        await store.applyCatchUp(nil, vaultID: vault)
        #expect(Set(asked.items) == ["live", "gone", "shut"])
        #expect(store.notes.contains { $0.id == "live" } && store.notes.contains { $0.id == "shut" })
        #expect(!store.notes.contains { $0.id == "gone" })
        let rows = try await store.loadForPane(vaultID: vault)
        #expect(rows.contains { $0.id == "live" } && rows.contains { $0.id == "shut" })
    }
}

final class OrderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ s: String) { lock.lock(); storage.append(s); lock.unlock() }
    var items: [String] { lock.lock(); defer { lock.unlock() }; return storage }
}
