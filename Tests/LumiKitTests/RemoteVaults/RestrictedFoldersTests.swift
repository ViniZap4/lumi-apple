import Foundation
import Testing
@testable import LumiKit

/// Restricted folders on the client (SPEC-ENTERPRISE §8, E5): which
/// folders draw a lock, read defensively from the rules route and the
/// per-note flag; hidden notes are simply absent (the client never
/// learns them), and Início forgets recents that left the caller's view.
@Suite("Restricted folders: the lock and hidden notes (E5)")
struct RestrictedFoldersTests {
    static let vault = UUID()

    static func note(_ path: String, restricted: Bool? = nil) -> RemoteNote {
        var n = RemoteNote(id: path, vaultID: vault, path: path, title: "", createdAt: nil, updatedAt: nil)
        n.restricted = restricted
        return n
    }

    @Test("the rules route decodes from a bare array or an envelope; entries without a prefix are skipped")
    func decode() throws {
        let bare = #"[{"id":"r1","prefix":"RH/","restricted":true,"level":"write"},{"id":"bad"}]"#
        let a = try JSONDecoder().decode(RestrictedFolderRuleList.self, from: Data(bare.utf8))
        #expect(a.rules == [RestrictedFolderRule(prefix: "RH/", restricted: true, level: "write")])
        let env = #"{"folders":[{"prefix":"RH/Salários/","folder_level":"read","acl":[{"subject_kind":"user"}]}]}"#
        let b = try JSONDecoder().decode(RestrictedFolderRuleList.self, from: Data(env.utf8))
        #expect(b.rules == [RestrictedFolderRule(prefix: "RH/Salários/", restricted: true, level: "read")])
        let other = try JSONDecoder().decode(RestrictedFolderRuleList.self, from: Data(#"{"rules":[{"prefix":"X/","restricted":false}]}"#.utf8))
        #expect(other.rules.first?.restricted == false)
        let none = try JSONDecoder().decode(RestrictedFolderRuleList.self, from: Data("{}".utf8))
        #expect(none.rules.isEmpty)
    }

    @Test("a note's restricted / folder_level decode when sent and stay nil otherwise; the listing cache round-trips them")
    func noteFields() throws {
        let v = Self.vault.uuidString
        let with = #"{"id":"n01","vault_id":"\#(v)","path":"RH/a.md","title":"a","restricted":true,"folder_level":"read"}"#
        let n = try JSONDecoder().decode(RemoteNote.self, from: Data(with.utf8))
        #expect(n.restricted == true && n.folderLevel == "read")
        let back = try JSONDecoder().decode(RemoteNote.self, from: JSONEncoder().encode(n))
        #expect(back.restricted == true && back.folderLevel == "read")
        let plain = #"{"id":"a","vault_id":"\#(v)","path":"a.md","title":"a"}"#
        let p = try JSONDecoder().decode(RemoteNote.self, from: Data(plain.utf8))
        #expect(p.restricted == nil && p.folderLevel == nil)
        // a wrong type never fails the list
        let odd = #"{"id":"a","vault_id":"\#(v)","path":"a.md","title":"a","restricted":"yes","folder_level":3}"#
        let o = try JSONDecoder().decode(RemoteNote.self, from: Data(odd.utf8))
        #expect(o.restricted == nil && o.folderLevel == nil)
    }

    @Test("rules lock their prefix folders (folded, NFC); nested rules lock both; no rule, no lock")
    func lockedFromRules() {
        let rules = [RestrictedFolderRule(prefix: "RH/"), RestrictedFolderRule(prefix: "RH/Salários/"), RestrictedFolderRule(prefix: "Off/", restricted: false)]
        let locked = RestrictedFolders.locked(rules: rules, notes: [])
        #expect(RestrictedFolders.isLocked("RH", in: locked))
        #expect(RestrictedFolders.isLocked("rh", in: locked))
        // NFD spelling of the same folder
        #expect(RestrictedFolders.isLocked("RH/Sala\u{301}rios", in: locked))
        #expect(!RestrictedFolders.isLocked("RH2", in: locked))
        #expect(!RestrictedFolders.isLocked("Off", in: locked))
        #expect(!RestrictedFolders.isLocked("", in: locked))
        #expect(RestrictedFolders.locked(rules: [], notes: [Self.note("a/b.md")]).isEmpty)
    }

    @Test("a rule the caller holds at none draws no lock (web / TUI parity)")
    func noneLevel() {
        let rules = [RestrictedFolderRule(prefix: "RH/", level: "none"), RestrictedFolderRule(prefix: "Fin/", level: "read"),
                     RestrictedFolderRule(prefix: "Ops/")]
        #expect(RestrictedFolders.locked(rules: rules, notes: []) == ["fin", "ops"])
    }

    @Test("folder_declassify and folder_denied read as people's text; other errors are not ours")
    func messages() {
        #expect(RestrictedFolders.message(for: LumiAPIError.server(status: 403, code: "folder_declassify", detail: nil)) == L("explorer.error.folder_declassify"))
        #expect(RestrictedFolders.message(for: LumiAPIError.server(status: 403, code: "folder_denied", detail: nil)) == L("explorer.error.folder_denied"))
        #expect(RestrictedFolders.message(for: LumiAPIError.server(status: 403, code: "forbidden", detail: nil)) == nil)
        #expect(L("explorer.error.folder_declassify") != "explorer.error.folder_declassify")
    }

    @Test("moved paths: under the folder only, whole segments")
    func movedPath() {
        #expect(RestrictedFolders.movedPath("RH/a.md", from: "RH", to: "Pessoas/RH") == "Pessoas/RH/a.md")
        #expect(RestrictedFolders.movedPath("RH/Sal/b.md", from: "RH", to: "X") == "X/Sal/b.md")
        #expect(RestrictedFolders.movedPath("RH2/a.md", from: "RH", to: "X") == nil)
        #expect(RestrictedFolders.movedPath("a.md", from: "RH", to: "X") == nil)
    }

    static func client(_ host: String) -> LumiAPIClient {
        LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "tok", session: FilesURLProtocol.session)
    }

    @Test("folders/rename: POSTs {from, to}; only GET …/folders 404/405/501 means an older server")
    func renameRoute() async throws {
        let ok = "fr-\(UUID().uuidString.prefix(8).lowercased()).test"
        let log = Log()
        FilesURLProtocol.route(host: ok) { req in
            var body = ""
            if let s = req.httpBodyStream {
                s.open(); var buf = [UInt8](repeating: 0, count: 4096); let n = s.read(&buf, maxLength: 4096); s.close()
                body = String(decoding: buf.prefix(max(0, n)), as: UTF8.self)
            } else if let d = req.httpBody { body = String(decoding: d, as: UTF8.self) }
            log.add("\(req.httpMethod!) \(req.url!.path) \(body)")
            if req.httpMethod == "GET" { return (200, ["Content-Type": "application/json"], Data(#"{"folders":[]}"#.utf8)) }
            return (200, ["Content-Type": "application/json"], Data(#"{"notes":2,"rules":1,"rekeyed":0}"#.utf8))
        }
        let c = Self.client(ok)
        #expect(await c.hasFolderRoutes(vaultID: Self.vault))
        try await c.renameFolder(vaultID: Self.vault, from: "RH", to: "Pessoas/RH")
        let line = try #require(log.all.last)
        #expect(line.hasPrefix("POST /api/vaults/\(Self.vault.uuidString.lowercased())/folders/rename "))
        #expect(line.contains(#""from":"RH""#) && (line.contains(#""to":"Pessoas\/RH""#) || line.contains(#""to":"Pessoas/RH""#)))

        for status in [404, 405, 501] {
            let old = "fo\(status)-\(UUID().uuidString.prefix(8).lowercased()).test"
            FilesURLProtocol.route(host: old) { _ in (status, ["Content-Type": "text/plain"], Data("Cannot GET".utf8)) }
            #expect(await Self.client(old).hasFolderRoutes(vaultID: Self.vault) == false, "\(status)")
        }
        // a 403 on the rules (no folder.manage) is still a new server
        let deny = "fg-\(UUID().uuidString.prefix(8).lowercased()).test"
        FilesURLProtocol.route(host: deny) { _ in (403, ["Content-Type": "application/json"], Data(#"{"error":"forbidden"}"#.utf8)) }
        #expect(await Self.client(deny).hasFolderRoutes(vaultID: Self.vault))
    }

    @Test("every final rename code reads as people's text (404 is nothing to move)",
          arguments: [(403, "folder_declassify", "explorer.error.folder_declassify"), (403, "folder_denied", "explorer.error.folder_denied"),
                      (404, "not_found", "explorer.error.folder_nothing"), (409, "folder_has_files", "explorer.error.folder_has_files"),
                      (409, "rule_exists", "explorer.error.folder_rule_exists"), (409, "conflict", "explorer.error.folder_conflict"),
                      (422, "invalid_folder", "explorer.error.invalid_folder")])
    func renameCodes(status: Int, code: String, key: String) async throws {
        let host = "fc-\(UUID().uuidString.prefix(8).lowercased()).test"
        FilesURLProtocol.route(host: host) { _ in (status, ["Content-Type": "application/json"], Data(#"{"error":"\#(code)"}"#.utf8)) }
        do {
            try await Self.client(host).renameFolder(vaultID: Self.vault, from: "RH", to: "X")
            Issue.record("expected \(code)")
        } catch {
            let text = RestrictedFolders.renameMessage(for: error)
            #expect(text == L(key), "\(code): \(String(describing: text))")
            #expect(L(key) != key)
        }
        #expect(RestrictedFolders.renameMessage(for: LumiAPIError.server(status: 403, code: "forbidden", detail: nil)) == nil)
        #expect(RestrictedFolders.renameMessage(for: LumiAPIError.server(status: 400, code: "invalid_body", detail: nil)) == nil)
    }

    @Test("without rules, the topmost folders whose visible notes all say restricted lock")
    func lockedFromNotes() {
        let notes = [Self.note("RH/a.md", restricted: true), Self.note("RH/Salários/b.md", restricted: true),
                     Self.note("Mix/c.md", restricted: true), Self.note("Mix/d.md", restricted: false), Self.note("Mix/Sec/e.md", restricted: true),
                     Self.note("Open/f.md")]
        let locked = RestrictedFolders.locked(rules: [], notes: notes)
        #expect(locked == ["rh", "mix/sec"])
        // rules win over the per-note fallback
        #expect(RestrictedFolders.locked(rules: [RestrictedFolderRule(prefix: "Open/")], notes: notes) == ["open"])
    }

    @Test("Início forgets recents hidden by a rule, and those absent from a resynced list")
    func inicioForgets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-inicio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = InicioRecentsStore(url: dir.appendingPathComponent("recents.json"))
        let now = Date()
        for p in ["RH/a.md", "RH/b.md", "Open/c.md", "Open/d.md"] {
            store.noteOpened(InicioRecent(bookID: "b1", path: p, title: p, kind: .markdown, openedAt: now))
        }
        store.noteOpened(InicioRecent(bookID: "b2", path: "RH/a.md", title: "x", kind: .markdown, openedAt: now))
        store.forgetHidden(book: "b1", paths: ["RH/a.md"])
        #expect(Set(store.all.filter { $0.bookID == "b1" }.map(\.path)) == ["RH/b.md", "Open/c.md", "Open/d.md"])
        store.forgetHidden(book: "b1", keeping: ["Open/c.md", "Open/d.md"])
        #expect(Set(store.all.filter { $0.bookID == "b1" }.map(\.path)) == ["Open/c.md", "Open/d.md"])
        #expect(store.all.contains { $0.bookID == "b2" })
    }
}
