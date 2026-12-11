import Foundation
import Testing
@testable import LumiKit

/// Início's book list after LUMI-144 / LUMI-165 (SPEC-PARTE2 §2.1, §2.2):
/// the book actions' keys, `J`/`K` reorder within an account group, the
/// account groups and the access level.
@Suite("Início — book actions, reorder, groups, access")
@MainActor
struct InicioBooksTests {
    private func book(_ id: String, sort: Int, server: String? = nil, user: String? = nil) -> Book {
        Book(id: id, name: id, kind: server == nil ? .local : .bound, serverURL: server, account: user,
             vaultID: server == nil ? nil : UUID().uuidString, sort: sort, addedAt: Date(timeIntervalSince1970: 0))
    }

    private func route(_ c: String) -> InicioCommand? {
        var km = ShellKeymap()
        return InicioKeys.route(KeyStroke(c), shift: false, keymap: &km, now: 0)
    }

    @Test("u links a book, s opens the accounts, J / K move the book (books.move)")
    func keys() {
        #expect(route("u") == .linkBook)
        #expect(route("s") == .accounts)
        #expect(route("J") == .moveBook(1))
        #expect(route("K") == .moveBook(-1))
    }

    @Test("J / K swap with the next book of the same account, skipping others")
    func reorder() {
        let books = [
            book("a", sort: 10, server: "https://s", user: "u"),
            book("loc", sort: 20),
            book("b", sort: 30, server: "https://s", user: "u"),
            book("c", sort: 40, server: "https://s", user: "other"),
        ]
        #expect(InicioBooks.move("a", by: 1, in: books) == ["b", "loc", "a", "c"])
        #expect(InicioBooks.move("b", by: -1, in: books) == ["b", "loc", "a", "c"])
        #expect(InicioBooks.move("b", by: 1, in: books) == nil, "the last of its account")
        #expect(InicioBooks.move("loc", by: 1, in: books) == nil, "the only local book")
        #expect(InicioBooks.move("c", by: -1, in: books) == nil)
    }

    @Test("groups keep the list order inside, the most recent group first; headers only with several")
    func groups() {
        let list = [book("x", sort: 1, server: "https://s", user: "u"), book("loc", sort: 2),
                    book("y", sort: 3, server: "https://s", user: "u")]
        #expect(InicioBooks.grouped(list).map(\.id) == ["x", "y", "loc"])
        #expect(InicioBooks.showsHeaders(list))
        #expect(!InicioBooks.showsHeaders([list[0], list[2]]))
        #expect(InicioBooks.groupTitle(list[1]) == "Este aparelho")
        #expect(InicioBooks.groupTitle(list[0]) == "u@s")
    }

    @Test("spec/vectors/home: manual order grouped by account, J / K within the group (LUMI-292)")
    func orderVectors() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/home/books-order.cases.json")
        let doc = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try #require(doc["cases"] as? [[String: Any]])
        for c in cases {
            let id = c["id"] as? String ?? "?"
            var list: [Book] = ((c["books"] as? [[String: Any]]) ?? []).map { v in
                let acct = v["account"] as? String ?? ""
                let parts = acct.split(separator: "@", maxSplits: 1).map(String.init)
                return book(v["id"] as? String ?? "", sort: v["sort"] as? Int ?? 0,
                            server: parts.count == 2 ? "https://" + parts[1] : nil,
                            user: parts.count == 2 ? parts[0] : nil)
            }
            let want = c["expect"] as? [String: Any] ?? [:]
            if let mv = c["move"] as? [String: Any] {
                let ids = InicioBooks.move(mv["id"] as? String ?? "", by: (mv["dir"] as? String) == "up" ? -1 : 1,
                                           in: list, filtering: c["filtering"] as? Bool ?? false)
                if let moved = want["moved"] as? Bool { #expect((ids != nil) == moved, "\(id) moved") }
                if let ids {
                    let pos = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, ($0 + 1) * 10) })
                    list = list.map { var b = $0; b.sort = pos[b.id] ?? b.sort; return b }
                }
            }
            #expect(InicioBooks.ordered(list).map(\.id) == (want["order"] as? [String] ?? []), "\(id) order")
        }
    }

    @Test("access level: the §2.2 table, first match wins")
    func access() {
        #expect(BookAccessLevel.of(role: "Admin", canEdit: true, mirror: true) == .mirror)
        #expect(BookAccessLevel.of(role: "Commenter", canEdit: false, mirror: false) == .comments)
        #expect(BookAccessLevel.of(role: "Viewer", canEdit: false, mirror: false) == .read)
        #expect(BookAccessLevel.of(role: "Admin", canEdit: true, mirror: false) == .admin)
        #expect(BookAccessLevel.of(role: "Editor", canEdit: true, mirror: false) == .edit)
        #expect(BookAccessLevel.of(role: "Revisores", canEdit: nil, mirror: false) == .edit, "unknown role: by can_edit")
        #expect(BookAccessLevel.read.readOnly && !BookAccessLevel.edit.readOnly)
        #expect(BookAccessLevel.admin.rowWord.isEmpty && BookAccessLevel.read.rowWord.isEmpty)
        #expect(BookAccessLevel.edit.rowWord == "edição" && BookAccessLevel.mirror.rowWord == "espelho")
    }
}
