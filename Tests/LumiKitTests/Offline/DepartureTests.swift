import Foundation
import Testing
@testable import LumiKit

/// Leaving an account: nothing unsent is lost, nothing is closed or erased
/// before everything that can fail is done.
@MainActor
@Suite("Departure: signing out and removing an account")
struct DepartureTests {
    final class FakeView: HoldsTexts {
        var unsentScope: (account: AccountKey, vault: UUID)?
        var held: [P2ViewModel.Held]
        var heldStuck = false
        init(_ a: AccountKey, _ v: UUID, _ texts: [String]) { unsentScope = (a, v); held = texts.map { .init(text: $0) } }
        func drop(_ h: P2ViewModel.Held) { if let i = held.firstIndex(of: h) { held.remove(at: i) } }
    }
    struct Full: Error {}

    let root = tempDir(), vault = UUID()
    let ana = AccountKey(serverURL: "https://a.test", username: "ana")
    var replicas: ReplicaStore { ReplicaStore(root: root.appendingPathComponent("replicas")) }
    var drafts: NoteStateStore { NoteStateStore(root: root.appendingPathComponent("notestate")) }
    func key(_ id: String) -> ReplicaKey { ReplicaKey(account: ana, vaultID: vault, noteID: id) }

    /// One text of each kind: queue, draft, offline note, recovered copy.
    func filled() throws -> UnsentCenter {
        let c = UnsentCenter(store: UnsentStore(root: root.appendingPathComponent("unsent")))
        try c.add(UnsentOp(kind: .comment, account: ana, vaultID: vault, note: "n", path: "A.md", op: "comment.add", args: .obj([:]), text: "fila"))
        drafts.save(NoteStateKey(account: ana, vault: vault, note: "A.md"), NoteDeviceState(draft: "rascunho", path: "A.md"))
        try replicas.save(ReplicaMeta(key: key("n1"), title: "Nota", dirty: true), state: Data([1]))
        try replicas.save(ReplicaMeta(key: key("sent"), title: "Enviada", dirty: false), state: Data([1]))
        try replicas.saveRecovered(RecoveredNote(key: key("n9"), title: "Ata", path: nil, text: "cópia", reason: .noteDeleted, uploadable: true))
        return c
    }

    func here(_ c: UnsentCenter) -> [Int] {
        [c.items(ana).count, drafts.drafts(account: ana).count, replicas.pending(account: ana).count, replicas.recovered(account: ana).count]
    }

    /// State `[0]` cannot be read.
    func departure(_ c: UnsentCenter, _ views: [FakeView] = [], live: Int = 0, letGo: @escaping () -> Void = {}) -> Departure {
        Departure(account: ana, views: views, unsent: c, drafts: drafts, replicas: replicas,
                  materialize: { $0.first == Data([0]) ? nil : "nota" }, saveLive: { live }, letGo: letGo)
    }

    @Test("F1: signing out with a full disk: the view keeps its text, and nothing was closed or erased")
    func stuck() throws {
        let c = try filled(), v = FakeView(ana, vault, ["linha"])
        var closed = 0
        let copy = root.appendingPathComponent("replicas/recovered"), away = root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: copy, to: away)
        try Data().write(to: copy)
        #expect(departure(c, [v], letGo: { closed += 1 }).keep() == .stuck(1))
        #expect(closed == 0 && v.heldStuck && v.held.map(\.text) == ["linha"])
        #expect(replicas.exists(key("sent")) && here(c) == [1, 1, 1, 0])
        // room again: the second try goes
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.moveItem(at: away, to: copy)
        #expect(departure(c, [v], letGo: { closed += 1 }).keep() == .gone)
        #expect(closed == 1 && !v.heldStuck && v.held.isEmpty && here(c) == [1, 1, 1, 2] && !replicas.exists(key("sent")))
    }

    @Test("F1: a live note or draft that cannot be written stops signing out and exporting too")
    func liveStuck() throws {
        let c = try filled()
        var closed = 0, wrote = 0
        let d = departure(c, live: 2, letGo: { closed += 1 })
        #expect(d.keep() == .stuck(2))
        #expect(d.export(reason: .accountRemoved, write: { _ in wrote += 1 }) == .stuck(2))
        #expect(closed == 0 && wrote == 0 && here(c) == [1, 1, 1, 1])
        // ended elsewhere: it cannot stop, and it says so
        #expect(d.keep(ended: true) == .stuck(2) && closed == 1)
    }

    @Test("F9: each line leaves its view as it is saved: a second try copies none twice")
    func eachLine() {
        let a = FakeView(ana, vault, ["um", "dois", "tres"]), b = FakeView(ana, vault, ["quatro"])
        var saved: [String] = []
        let first = Departure.rescue([a, b], reason: .sessionEnded) { if $0.text == "dois" { throw Full() }; saved.append($0.text) }
        #expect(first == UnsentLeaving(offered: 3, kept: 1))
        #expect(a.held.map(\.text) == ["dois"] && a.heldStuck && b.held.isEmpty && !b.heldStuck)
        #expect(Departure.rescue([a, b], reason: .sessionEnded) { saved.append($0.text) } == UnsentLeaving(offered: 1))
        #expect(saved == ["um", "tres", "quatro", "dois"] && !a.heldStuck)
        let c = FakeView(ana, vault, ["x"])
        #expect(Departure.rescue([c], reason: .accessRevoked, offer: false) { _ in Issue.record("T24") } == UnsentLeaving(dropped: 1) && c.held.isEmpty)
    }

    @Test("F3: an unreadable note is asked about before anything moves; going on without it exports the rest and keeps it")
    func unread() throws {
        let c = try filled(), v = FakeView(ana, vault, ["linha"])
        try replicas.save(ReplicaMeta(key: key("bad"), title: "Ruim", dirty: true), state: Data([0]))
        var closed = 0, wrote: [[String]] = []
        let d = departure(c, [v], letGo: { closed += 1 })
        for _ in 0..<2 {
            guard case let .unread(notes) = d.export(reason: .sessionEnded, write: { _ in Issue.record("asked first") }) else { Issue.record("should ask"); return }
            #expect(notes.map(\.displayTitle) == ["Ruim"])
            #expect(closed == 0 && here(c) == [1, 1, 2, 1] && v.held.count == 1)
        }
        #expect(d.export(reason: .sessionEnded, withoutUnread: true, write: { wrote.append($0.map(\.text)) }) == .gone)
        #expect(wrote.map(Set.init) == [["fila", "rascunho", "nota", "cópia", "linha"]])
        #expect(closed == 1 && here(c) == [0, 0, 1, 0] && v.held.isEmpty && !replicas.exists(key("sent")))
        // marked in the list, and discarded there
        let left = replicas.unread(account: ana) { _ in nil }
        #expect(left.count == 1 && replicas.owners() == [ana])
        let shown = UnsentList(ops: [], copies: [], notes: replicas.pending(), unread: left, signedIn: [ana], books: [])
        #expect(shown.entries.count == 1 && shown.entries[0].canDiscard && !shown.entries[0].canOpen)
        let other = UnsentList(ops: [], copies: [], notes: replicas.pending(), unread: left, signedIn: [], books: [])
        #expect(other.entries.isEmpty && other.hidden.map(\.count) == [1] && !"\(other)".contains("Ruim"))
        replicas.discard(left[0])
        #expect(replicas.pending().isEmpty && !replicas.exists(key("bad")))
    }

    @Test("F3: the export cannot be written: everything stays where it was, and nothing was closed")
    func exportFails() throws {
        let c = try filled(), v = FakeView(ana, vault, ["linha"])
        let how = departure(c, [v], letGo: { Issue.record("closed") }).export(reason: .sessionEnded) { _ in throw Full() }
        guard case .notExported = how else { Issue.record("\(how)"); return }
        #expect(here(c) == [1, 1, 1, 1] && v.held.count == 1)
    }

    @Test("erasing takes everything of the account, unreadable notes included")
    func erase() throws {
        let c = try filled()
        try replicas.save(ReplicaMeta(key: key("bad"), dirty: true), state: Data([0]))
        try Data("LRP9".utf8 + [0, 0, 0, 0]).write(to: replicas.replicaURL(key("newer")))
        departure(c).erase()
        #expect(here(c) == [0, 0, 0, 0] && replicas.owners().isEmpty && replicas.strangers(account: ana).isEmpty)
    }

    @Test("N3: exporting an account's texts from the list keeps every one of them here")
    func copies() throws {
        let c = try filled(), before = here(c)
        try replicas.save(ReplicaMeta(key: key("bad"), dirty: true), state: Data([0]))
        let out = c.copies(account: ana, drafts: drafts, replicas: replicas) { $0.first == Data([0]) ? nil : "nota" }
        #expect(Set(out.notes.map(\.text)) == ["fila", "rascunho", "nota", "cópia"] && out.unread.count == 1)
        #expect(try ReplicaStore.export(out.notes, to: root.appendingPathComponent("out")).count == 4)
        #expect(before == [1, 1, 1, 1] && here(c) == [1, 1, 2, 1])
        let app = try LeavingTests.function("exportUnsent(", in: "Shell/AppState+Offline.swift")
        #expect(app.contains("writeToDocuments") && !["delete", "discard(", "leave(", "purge(", "purgeReplicas", "erase(", "departure("].contains(where: app.contains))
        #expect(try !LeavingTests.function("writeToDocuments(", in: "Shell/AppState+Offline.swift").contains("delete"))
    }

    // MARK: files that cannot be read

    @Test("F4: opening a note whose replica a newer lumi wrote sets it aside; it stays through sign-out, is listed, and goes with the access")
    func aside() throws {
        let r = replicas, k = key("n1")
        var meta = ReplicaMeta(key: k, title: "Nova", dirty: true)
        meta.version = 9
        try r.save(meta, state: Data([1]))
        try Data([1, 0, 0, 0, 1, 7]).write(to: r.logURL(k))
        #expect(r.strangers(account: ana).count == 1)
        #expect(r.load(k) == nil && !r.exists(k))
        try r.save(ReplicaMeta(key: k, title: "Do servidor"), state: Data([1]))
        r.wipeSent(account: ana)
        r.purge(account: ana, reason: .sessionEnded) { _ in "x" }
        #expect(r.strangers(account: ana).count == 1 && r.owners() == [ana] && r.unread(account: ana).count == 1)
        r.dropReplicas(account: ana, vaultID: vault, noteIDs: ["outra"])
        r.dropReplicas(account: ana, vaultID: vault, keeping: ["n1"])
        #expect(r.strangers(account: ana).count == 1)
        r.dropReplicas(account: ana, vaultID: vault, keeping: ["outra"])
        #expect(r.strangers(account: ana).isEmpty)
        try r.save(meta, state: Data([1]))
        _ = r.load(k)
        r.dropReplicas(account: ana, vaultID: vault, noteIDs: ["n1"])
        #expect(r.strangers(account: ana).isEmpty)
    }

    @Test("a note whose edits cannot be written says so")
    func checkpointFails() throws {
        let file = root.appendingPathComponent("file")
        try Data().write(to: file)
        let b = ReplicaBinding(store: ReplicaStore(root: file), key: key("n1"))
        b.stateProvider = { Data([1]) }
        #expect(!b.checkpoint())
    }

    // MARK: what is said

    @Test("F6, F7, F8: what stays is said as it is, in both languages")
    func words() {
        var refused = UnsentOp(kind: .comment, account: ana, vaultID: vault, op: "comment.add", args: .obj([:]), text: "a")
        let waits = refused
        refused.refused = "não"
        func copy(_ up: Bool) -> RecoveredNote { RecoveredNote(key: key("n"), title: "segredo", path: nil, text: "t", reason: .sessionEnded, uploadable: up) }
        #expect(UnsentCount(notes: 1, ops: [waits, refused], copies: [copy(true), copy(false)], others: 2) == UnsentCount(going: 3, waiting: 4))
        for lang in [ResolvedLanguage.ptBR, .en] {
            L10n.$override.withValue(lang) {
                let again = lang == .en ? "sign in again" : "entrar de novo", list = L("sync.list.title")
                #expect(!L("sync.purge.waits", 2, "@ana").contains(again) && !L("account.sign_out.pending", 2, "@ana").contains(again))
                let only = UnsentCount(waiting: 2).message, both = UnsentCount(going: 1, waiting: 2).message
                #expect(!only.contains(again) && only.contains(list) && both.contains(again) && both.contains(list))
                #expect(!UnsentCount(going: 1).message.contains(list))
                let hidden = RecoveryPrompt(notes: [copy(false), copy(false)], why: "Fim.", isHidden: true).message
                #expect(hidden.contains("2 ") && hidden.contains(list) && !hidden.contains("segredo"))
                #expect(RecoveryPrompt(notes: [copy(false)], why: "Fim.").message.contains("segredo"))
                #expect(L("account.sign_out.stopped", "@ana").contains(lang == .en ? "still signed in" : "continua na conta"))
            }
        }
    }

    @Test("F1, F7, F8: the app's side")
    func appSide() throws {
        let off = "Shell/AppState+Offline.swift", leaving = "Shell/AppState+Leaving.swift"
        let texts = try LeavingTests.function("leaveTexts(", in: off)
        #expect(texts.contains("account.sign_out.stopped") && texts.contains("account.remove.stopped"))
        #expect(!texts.contains("letGo(") && !texts.contains("forgetTraces("))
        #expect(try LeavingTests.function("sweepTraces(", in: leaving).contains("atStart: true"))
        #expect(try LeavingTests.function("purgeOffline(", in: off).contains("isHidden: atStart && !accounts.state(account).isSignedIn"))
        #expect(try LeavingTests.function("pruneCrossBookPanes(", in: "Shell/AppState+CrossBook.swift").contains("!holdsStuckText"))
        #expect(try LeavingTests.function("syncCrossBookPanes(", in: "Shell/AppState+CrossBook.swift").contains("if !holdsStuckText { dropUnneededBooks("))
        let root = try BookSettingsFileTests.appSource("RootView.swift")
        let branch = try #require(root.range(of: "if prompt.isHidden {")), other = try #require(root[branch.upperBound...].range(of: "} else {"))
        #expect(!root[branch.upperBound..<other.lowerBound].contains("discard") && root[branch.upperBound..<other.lowerBound].contains("openUnsentList()"))
    }
}

#if canImport(YSwift)
extension YrsSerial {
    @Suite("Departure: a note that does not decode")
    @MainActor
    struct UndecodableTests {
        @Test("F3: an unsent note whose state does not decode is not deleted when it opens; a fresh replica takes its place")
        func openUndecodable() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            try r.save(ReplicaMeta(key: k, title: "Ruim", dirty: true), state: Data([0xff, 0xff, 0xff]))
            #expect(r.unread(account: accountA).map(\.displayTitle) == ["Ruim"], "the state must not decode")
            let b = ReplicaBinding(store: r, key: k)
            let s = NoteSyncSession(vaultID: k.vaultID, noteID: "n1", connector: FakeConnector(room: FakeRoom(text: "do servidor")), user: nil, replica: b)
            #expect(!s.hasSynced && s.text.isEmpty && !r.exists(k) && r.pending().isEmpty)
            #expect(r.unread(account: accountA).map(\.displayTitle) == ["Ruim"], "kept apart")
            #expect(b.checkpoint() && r.exists(k) && !b.meta.dirty)
            // access lost (T24): both go
            s.loseAccess()
            #expect(!r.exists(k) && r.unread(account: accountA).isEmpty)
        }
    }
}
#endif
