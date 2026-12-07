import Foundation
import Testing
@testable import LumiKit

@Suite("Books and servers overview (SPEC-LIVROS-SERVIDORES §7)")
struct BooksOverviewTests {
    static let acc = AccountKey(serverURL: "https://a.example", username: "ana")
    static func local(_ id: String) -> Book { Book(id: id, name: id, kind: .local, path: "~/\(id)", sort: 10, addedAt: Date(timeIntervalSince1970: 0)) }
    static func bound(_ id: String, vault: String? = "v1") -> Book {
        Book(id: id, name: id, kind: .bound, serverURL: acc.serverURL, account: acc.username, vaultID: vault, sort: 20, addedAt: Date(timeIntervalSince1970: 0))
    }
    static func row(_ b: Book, manage: Bool = false, signedIn: Bool = true) -> BooksOverviewRow {
        BooksOverviewRow(book: b, status: b.kind == .local ? .local : .upToDate, role: b.kind == .bound ? "Editor" : nil,
                         signedIn: signedIn, canManage: manage)
    }

    @Test("where, and the menu disables entries with a reason")
    func rowsAndMenu() {
        let l = Self.row(Self.local("l")), b = Self.row(Self.bound("b"))
        #expect(l.whereLabel == "local")
        #expect(b.whereLabel.contains("a.example") && b.whereLabel.contains("ana"))
        let lm = Dictionary(uniqueKeysWithValues: l.menu.map { ($0.action, $0) })
        #expect(lm[.link]?.enabled == true && lm[.people]?.enabled == false && lm[.remove] != nil && lm[.unlink] == nil)
        let bm = Dictionary(uniqueKeysWithValues: b.menu.map { ($0.action, $0) })
        #expect(bm[.link]?.enabled == false && bm[.people]?.enabled == true && bm[.unlink] != nil)
        #expect(bm[.rename]?.enabled == false)   // not vault.manage
        #expect(Self.row(Self.bound("b"), manage: true).menu.first { $0.action == .rename }?.enabled == true)
        #expect(Self.row(Self.bound("b"), signedIn: false).menu.contains { $0.action == .signIn })
    }

    @Test("j/k move, Enter opens, Esc closes")
    func navigation() {
        var m = BooksOverviewModel(rows: [Self.row(Self.local("a")), Self.row(Self.bound("b"))])
        #expect(m.press(.char("j")) == .none && m.current?.id == "b")
        #expect(m.press(.char("j")) == .none && m.current?.id == "b")
        #expect(m.press(.char("k")) == .none && m.current?.id == "a")
        #expect(m.press(.down) == .none && m.press(.enter) == .run(.open, bookID: "b"))
        #expect(m.press(.escape) == .close)
    }

    @Test("p opens People for a server book and explains why not for a local one")
    func people() {
        var m = BooksOverviewModel(rows: [Self.row(Self.local("a")), Self.row(Self.bound("b"))])
        #expect(m.press(.char("p")) == .none && m.notice != nil && m.lastCommand == "books.people")
        m.press(.char("j"))
        #expect(m.press(.char("p")) == .run(.people, bookID: "b") && m.lastCommand == "books.people")
    }

    @Test("the menu opens with m or ., picks by letter, and Esc backs out one level")
    func menu() {
        var m = BooksOverviewModel(rows: [Self.row(Self.local("a"))])
        m.press(.char("m"))
        #expect(m.menu != nil && m.lastCommand == "menu.open")
        #expect(m.press(.char("u")) == .run(.link, bookID: "a") && m.menu == nil)
        m.press(.char("."))
        #expect(m.menu != nil)
        #expect(m.press(.escape) == .none && m.menu == nil)       // the menu, not the screen
        m.press(.char("m")); m.press(.char("p"))                  // disabled: stays open with a reason
        #expect(m.menu != nil && m.notice != nil)
        m.press(.char("j")); #expect(m.menuCursor == 1)
    }

    @Test("destructive entries confirm inline; anything but Enter or y cancels")
    func confirm() {
        var m = BooksOverviewModel(rows: [Self.row(Self.bound("b"))])
        m.press(.char("m"))
        #expect(m.press(.char("x")) == .none && m.confirming == .unlink)
        #expect(m.press(.char("n")) == .none && m.confirming == nil)        // cancelled, nothing ran
        m.press(.char("m")); m.press(.char("x"))
        #expect(m.press(.enter) == .run(.unlink, bookID: "b"))
        m.press(.char("m")); m.press(.char("x"))
        #expect(m.press(.escape) == .none && m.confirming == nil && m.menu == nil)
        var l = BooksOverviewModel(rows: [Self.row(Self.local("a"))])
        l.press(.char("m")); l.press(.char("x"))
        #expect(l.confirming == .remove && l.press(.char("y")) == .run(.remove, bookID: "a"))
    }

    @Test("update keeps the cursor on the same book")
    func update() {
        var m = BooksOverviewModel(rows: [Self.row(Self.local("a")), Self.row(Self.local("b"))])
        m.press(.char("j"))
        m.update([Self.row(Self.local("z")), Self.row(Self.local("b"))])
        #expect(m.current?.id == "b")
    }

    @Test("the pt-BR and English copy of the overview exists")
    func copy() {
        for k in ["books.overview.hint", "books.overview.act.open", "books.overview.confirm.unlink"] {
            #expect(L(k, "x") != k)
        }
    }
}

@Suite("Books overview: keymap vectors (context books.overview)", .enabled(if: SettingsSpecDir.url != nil))
struct BooksOverviewKeymapVectorTests {
    @Test("every books.overview case that names apple resolves to its command")
    func cases() throws {
        let doc = try SettingsSpecDir.json("vectors/keymap/keymap.cases.json")
        let all = try #require(doc.mapValue?["cases"]?.listValue)
        let cases = all.filter { c in
            c.mapValue?["context"]?.stringValue == "books.overview"
                && ((c.mapValue?["clients"]?.listValue?.compactMap(\.stringValue)).map { $0.contains("apple") } ?? true)
        }
        #expect(cases.count >= 3)
        for c in cases {
            let m = try #require(c.mapValue)
            var model = BooksOverviewModel(rows: [BooksOverviewTests.row(BooksOverviewTests.bound("b"))])
            for k in (m["keys"]?.listValue ?? []).compactMap(\.stringValue) {
                switch k {
                case "<Space>": model.press(.char(" "))
                case let s where s.hasPrefix("<C-") && s.count == 5: model.press(.ctrl(s[s.index(s.startIndex, offsetBy: 3)]))
                case let s where s.hasPrefix("<D-") && s.count == 5: model.press(.command(s[s.index(s.startIndex, offsetBy: 3)]))
                default: model.press(.char(try #require(k.first)))
                }
            }
            #expect(model.lastCommand == m["expect"]?.mapValue?["command"]?.stringValue, "\(m["id"]?.stringValue ?? "?")")
        }
    }
}
