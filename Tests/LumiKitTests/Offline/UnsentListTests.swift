import Foundation
import Testing
@testable import LumiKit

/// "Textos não enviados": what its keys may do, and what it says.
@MainActor
@Suite("Unsent list: discarding, exporting, drafts")
struct UnsentListTests {
    let ana = AccountKey(serverURL: "https://a.test", username: "ana"), bia = AccountKey(serverURL: "https://a.test", username: "bia")
    let vault = UUID()
    func op(_ t: String, _ who: AccountKey) -> UnsentOp {
        UnsentOp(kind: .comment, account: who, vaultID: vault, note: "n", path: "A.md", op: "comment.add", args: .obj(["body": .str(GS(t))]), text: t)
    }

    @Test("N2: `d` pressed ten times discards nothing")
    func tenTimes() {
        var ops = (1...5).map { op("t\($0)", ana) } + [op("de bia", bia)], gone: [String] = []
        var m: UnsentListModel!
        func show() { m.show(UnsentList(ops: ops, copies: [], notes: [], signedIn: [ana], books: [])) }
        m = UnsentListModel(actions: .init(retry: { _ in }, discard: { e in gone.append(e.id); ops.removeAll { "op." + $0.id == e.id }; show() }, export: { _ in },
                                           open: { _ in }, erase: { gone.append($0.username) }, exportAll: { gone.append($0.username) }, close: {}))
        show()
        for _ in 0..<10 { _ = m.key("d") }
        #expect(gone.isEmpty && ops.count == 6)
        _ = m.key("G")
        for _ in 0..<10 { _ = m.key("d") }
        #expect(gone.isEmpty)
        _ = m.key("g")
        _ = m.key("d")
        _ = m.key("y")
        #expect(gone.count == 1 && m.confirming == nil)
        _ = m.key("y")
        #expect(gone.count == 1, "the next row is not armed")
        _ = m.key("d")
        _ = m.key("y", held: true)
        #expect(gone.count == 1 && m.confirming != nil, "a held key never answers")
        _ = m.key("n")
        _ = m.key("d", held: true)
        #expect(m.confirming == nil)
        _ = m.key("j", held: true)
        #expect(m.selection == m.ids[1])
    }

    @Test("a note that its server lost goes as a new one only after `s` and `y`, one at a time; others have no such key")
    func sendsNewOnlyAsked() {
        let book = Book(id: "b", name: "B", kind: .bound, serverURL: ana.serverURL, account: ana.username, vaultID: vault.uuidString.lowercased(), path: nil, sort: 10, addedAt: Date(), lastOpenedAt: nil)
        let lost = ReplicaKey(account: ana, vaultID: vault, noteID: "perdida"), other = ReplicaKey(account: ana, vaultID: vault, noteID: "outra")
        let notes = [lost, other].map { ReplicaSummary(key: $0, meta: ReplicaMeta(key: $0, title: $0.noteID, dirty: true), byteSize: 1) }
        var sent: [String] = [], gone: [String] = []
        let m = UnsentListModel(actions: .init(retry: { _ in }, discard: { gone.append($0.id) }, export: { _ in }, open: { _ in }, erase: { _ in }, exportAll: { _ in }, close: {},
                                               sendNew: { sent.append($0.id) }))
        m.show(UnsentList(ops: [], copies: [], notes: notes, lacking: [lost], signedIn: [ana], books: [book]))
        #expect(m.list.entries.map(\.isLacking) == [true, false] && m.list.entries.map(\.canDiscard) == [true, false])
        for _ in 0..<5 { _ = m.key("s") }
        #expect(sent.isEmpty && m.sending && m.confirming == "note.\(lost)")
        _ = m.key("n")
        _ = m.key("s")
        _ = m.key("y")
        #expect(sent == ["note.\(lost)"] && gone.isEmpty)
        _ = m.key("j")
        _ = m.key("s")
        _ = m.key("y")
        #expect(sent.count == 1 && m.confirming == nil)
        // The two questions are not mixed up.
        _ = m.key("k")
        _ = m.key("s")
        _ = m.key("n")
        _ = m.key("d")
        _ = m.key("y")
        #expect(sent.count == 1 && gone == ["note.\(lost)"])
    }

    @Test("M4: the question says that only the text goes, except for a canvas, which has no properties")
    func saysWhatStays() {
        func entry(_ path: String?) -> UnsentEntry {
            let key = ReplicaKey(account: ana, vaultID: vault, noteID: "n")
            return UnsentEntry(item: .note(key, title: "n"), bookID: "b", bookName: "B", path: path)
        }
        #expect(entry("a.md").losesProperties && entry(nil).losesProperties && !entry("Mapas/a.CANVAS").losesProperties)
    }

    @Test("N2, N3: the question about an account gives the count and what goes; it never shows a text")
    func copy() {
        for lang in [ResolvedLanguage.ptBR, .en] {
            L10n.$override.withValue(lang) {
                let erase = L("sync.list.confirm_account", 2, "@bia"), out = L("sync.list.confirm_export", 2, "@bia")
                #expect([erase, out].allSatisfy { $0.contains("2 ") && $0.contains("@bia") } && erase.contains("offline"))
                #expect(out.contains(lang == .en ? "stay here" : "continuam aqui"), "exporting keeps them")
                #expect(erase.contains(lang == .en ? "cannot be undone" : "Não dá para desfazer"))
                #expect(L("sync.list.confirm").contains(lang == .en ? "cannot be undone" : "Não dá para desfazer"))
            }
        }
    }

    @Test("N6: drafts are listed, counted for another account, and never `everything was sent` while one is on disk")
    func drafts() throws {
        let store = NoteStateStore(root: tempDir())
        for a in [ana, bia] { store.save(NoteStateKey(account: a, vault: vault, note: "A.md"), NoteDeviceState(draft: "rascunho de " + a.username, path: "A.md")) }
        store.save(NoteStateKey(account: ana, vault: vault, note: "B.md"), NoteDeviceState(seen: "2026-12-01 10:00"))
        #expect(store.draftCount() == 2)
        let all = [ana, bia].flatMap { a in store.drafts(account: a).map { (a, $0) } }
        let l = UnsentList(ops: [], copies: [], notes: [], drafts: all, draftsOnDisk: 2, signedIn: [ana], books: [])
        #expect(l.entries.count == 1 && l.entries[0].path == "A.md" && l.hidden.map(\.count) == [1] && l.otherDrafts == 0)
        #expect(!"\(l)".contains("rascunho de bia"))
        store.save(NoteStateKey(account: nil, book: "/tmp/livro", note: "C.md"), NoteDeviceState(draft: "x", path: "C.md"))
        let local = UnsentList(ops: [], copies: [], notes: [], draftsOnDisk: 1, signedIn: [ana], books: [])
        #expect(!local.isEmpty && local.otherDrafts == 1 && store.draftCount() == 3)
    }

    @Test("withheld edits of an account that is not signed in are counted, with no row")
    func withheldHidden() {
        let l = UnsentList(ops: [], copies: [], notes: [], withheld: [ana: 1, bia: 2], signedIn: [ana], books: [])
        #expect(l.entries.isEmpty && l.hidden.map(\.account) == [bia] && l.hidden.map(\.count) == [2] && !l.isEmpty)
    }

    @Test("the same note offline in two accounts makes two rows")
    func rowIDs() {
        let notes = [ana, bia].map { a in
            let k = ReplicaKey(account: a, vaultID: vault, noteID: "n")
            return ReplicaSummary(key: k, meta: ReplicaMeta(key: k, dirty: true), byteSize: 1)
        }
        let l = UnsentList(ops: [], copies: [], notes: notes, signedIn: [ana, bia], books: [])
        #expect(Set(l.entries.map(\.id)).count == 2)
    }

    @Test("L3: prompts of two accounts wait for each other; one whose texts are gone is skipped")
    func queue() {
        func p(_ t: String) -> RecoveryPrompt {
            RecoveryPrompt(notes: [RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: t), title: t, path: nil, text: t, reason: .sessionEnded, uploadable: false)], why: t)
        }
        let a = p("a"), b = p("b"), c = p("c")
        var q = RecoveryQueue()
        for x in [a, b, c] { q.offer(x) }
        #expect(q.current == a)
        q.next { $0 != b.notes[0].id }
        #expect(q.current == c)
        q.next { _ in true }
        #expect(q.current == nil)
    }

    @Test("F2: the same texts offered again, at every reconnect, ask once; what got `Depois` is not asked again")
    func offeredTwice() {
        func n(_ t: String) -> RecoveredNote { RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: t), title: t, path: nil, text: t, reason: .accessRevoked, uploadable: false) }
        let a = n("a"), b = n("b"), c = n("c")
        var q = RecoveryQueue()
        q.offer(RecoveryPrompt(notes: [a], why: "x"))
        q.offer(RecoveryPrompt(notes: [a], why: "x"))
        q.offer(RecoveryPrompt(notes: [a, b], why: "x"))
        q.offer(RecoveryPrompt(notes: [b], why: "x"))
        #expect(q.current?.notes == [a])
        q.next { _ in true }
        #expect(q.current?.notes == [b])
        q.next { _ in true }
        #expect(q.current == nil)
        q.offer(RecoveryPrompt(notes: [a, b], why: "x"))
        #expect(q.current == nil)
        q.offer(RecoveryPrompt(notes: [a, c], why: "x"))
        #expect(q.current?.notes == [c])
    }

    @Test("L8: books with texts here and no row are found; one that passed to another account is not")
    func leftBehind() {
        let gone = UUID()
        let book = Book(id: "b", name: "L", kind: .bound, serverURL: bia.serverURL, account: "bia", vaultID: vault.uuidString.lowercased(), path: nil, sort: 1, addedAt: Date(), lastOpenedAt: nil)
        var o = op("x", ana)
        o.vaultID = gone
        let r = [ReplicaKey(account: ana, vaultID: vault, noteID: "n"), ReplicaKey(account: bia, vaultID: gone, noteID: "n")]
        #expect(LeftBehind.places(replicas: r, ops: [o], drafts: [], books: [book]) == [.init(account: ana, vaultID: gone), .init(account: bia, vaultID: gone)])
        #expect(LeftBehind.places(replicas: [r[0]], ops: [], drafts: [], books: [book]).isEmpty)
    }
}
