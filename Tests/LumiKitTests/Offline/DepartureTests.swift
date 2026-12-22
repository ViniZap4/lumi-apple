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
        let v = FakeView(ana, vault, ["linha"])
        #expect(departure(c, [v], live: 1).keep() == .stuck(1) && v.held.count == 1 && here(c) == [1, 1, 1, 1], "L1: the typed line did not move")
        // ended elsewhere: it cannot stop, and what was lost is said as lost
        #expect(d.keep(ended: true) == .ended(open: 0, lost: 2) && closed == 1)
        for lang in [ResolvedLanguage.ptBR, .en] {
            L10n.$override.withValue(lang) {
                let said = L("sync.purge.lost", 2)
                #expect(said.contains("2 ") && said.contains(lang == .en ? "lost" : "perderam") && !said.contains(lang == .en ? "open" : "abert"))
            }
        }
        for f in ["keepUnsent(", "purgeOffline("] { #expect(try LeavingTests.function(f, in: "Shell/AppState+Offline.swift").contains("L(\"sync.purge.lost\", lost)"), "\(f)") }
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

    @Test("B1: exporting with a withheld edit asks first: nothing is written, closed or erased; it goes only when that is said")
    func withheld() throws {
        let c = try filled()
        try replicas.save(ReplicaMeta(key: key("salarios"), title: "Segredo", dirty: true), state: Data([1]))
        replicas.withhold(account: ana, vaultID: vault, noteIDs: ["salarios"])
        func files() -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: replicas.root.path)) ?? []).filter { $0.contains("withheld") }.sorted() }
        let before = files(), was = here(c)
        #expect(!before.isEmpty && replicas.withheldCount(account: ana) == 1)
        var closed = 0, wrote: [String] = []
        let d = departure(c, letGo: { closed += 1 })
        for reason in [RecoveredNote.Reason.sessionEnded, .accountRemoved] {
            #expect(d.export(reason: reason, write: { _ in Issue.record("asked first") }) == .withheld(1))
            #expect(closed == 0 && here(c) == was && files() == before && replicas.exists(key("sent")))
        }
        // Signing out and keeping everything keeps it too.
        #expect(d.keep() == .gone && files() == before)
        #expect(d.export(reason: .sessionEnded, eraseWithheld: true, write: { wrote = $0.map(\.text) }) == .gone)
        #expect(Set(wrote) == ["fila", "rascunho", "nota", "cópia"] && wrote.count == 4)
        #expect(files().isEmpty && replicas.withheldCount(account: ana) == 0)
    }

    @Test("B1: what erasing does to withheld edits is said before Remove and before the sign-out that erases, in both languages")
    func withheldSaid() throws {
        #expect(UnsentCount(going: 3).withheldMessage == nil)
        var n = UnsentCount(going: 3)
        n.withheld = 2
        for lang in [ResolvedLanguage.ptBR, .en] {
            L10n.$override.withValue(lang) {
                let said = n.withheldMessage ?? ""
                #expect(said.contains("2 ") && said.contains(lang == .en ? "for good" : "para sempre"))
            }
        }
        let root = try BookSettingsFileTests.appSource("RootView.swift")
        #expect(root.components(separatedBy: "+ withheld(prompt)").count == 3)
        #expect(root.contains("prompt.kind == .remove ? \"account.withheld.only_sign_out\""), "M1: from Remove it is said that the account stays")
        #expect(root.contains("prompt.kind == .remove ? \"account.withheld.erase_remove\""))
        #expect(try LeavingTests.function("leaveTexts(", in: "Shell/AppState+Offline.swift").contains("case let .withheld(n)"))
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
        #expect(!replicas.discard(left[0]) { _ in "nota" }, "L4: it reads now")
        #expect(replicas.discard(left[0]) { _ in nil } && replicas.owners().isEmpty)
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

    func files(_ r: ReplicaStore) -> [String] {
        let all = FileManager.default.enumerator(at: r.root, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        return all.filter { $0.contains(".") }.map { String($0.drop { $0 != "." }) }.sorted()
    }

    /// `x.replica` with a header of noise and a log with an unsent edit.
    func damaged(_ r: ReplicaStore, _ k: ReplicaKey) throws {
        try r.save(ReplicaMeta(key: k, title: "T"), state: Data([1]))
        try r.append(k, [.local(Data([7, 7]))])
        try Data("LRP1".utf8 + [0, 0, 0, 3, 1, 2, 3]).write(to: r.replicaURL(k))
    }

    @Test("M1: a damaged header with a log beside it: opening the note deletes neither")
    func damagedHeader() throws {
        let r = replicas, k = key("n1")
        try damaged(r, k)
        let log = try Data(contentsOf: r.logURL(k))
        #expect(r.load(k) == nil && r.strangers(account: ana).count == 1)
        try r.save(ReplicaMeta(key: k), state: Data([2]))
        let aside = FileManager.default.enumerator(at: r.root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "unread-log" } ?? []
        #expect(try aside.count == 1 && Data(contentsOf: aside[0]) == log, "the edits, byte for byte")
    }

    @Test("M1: files that cannot be moved aside are never written over, nor is their log deleted")
    func cannotMove() throws {
        let r = replicas, k = key("n1")
        try damaged(r, k)
        let log = r.logURL(k), before = try [Data(contentsOf: log), Data(contentsOf: r.replicaURL(k))]
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: log.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: log.path) }
        let b = ReplicaBinding(store: r, key: k)
        b.stateProvider = { Data([2]) }
        #expect(b.restored == nil && !b.checkpoint(), "says it is not saved")
        #expect(try [Data(contentsOf: log), Data(contentsOf: r.replicaURL(k))] == before)
        #expect(r.strangers(account: ana).count == 1)
    }

    @Test("L6: a sent note a newer lumi wrote is no unsent text; with a log it may be one")
    func newerButSent() throws {
        let r = replicas, k = key("n1")
        var meta = ReplicaMeta(key: k, title: "T")
        meta.version = 9
        try r.save(meta, state: Data([1]))
        #expect(r.strangers(account: ana).isEmpty)
        try Data([1, 0, 0, 0, 1, 7]).write(to: r.logURL(k))
        #expect(r.strangers(account: ana).count == 1)
        try FileManager.default.removeItem(at: r.logURL(k))
        #expect(r.load(k) == nil && !r.exists(k) && r.strangers(account: ana).isEmpty)
    }

    @Test("5178e03 L8: a log whose note never followed it aside (the app died in between) is listed as an unreadable note")
    func orphanLog() throws {
        let r = replicas, k = key("n1")
        try damaged(r, k)
        #expect(r.setAside(k))
        let all = FileManager.default.enumerator(at: r.root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        try FileManager.default.removeItem(at: #require(all.first { $0.pathExtension == "unread" }))
        let left = r.unread(account: ana)
        #expect(left.count == 1 && left.first?.isAside == true && r.owners() == [ana])
        r.dropReplicas(account: ana, vaultID: vault, keeping: ["n1"])
        #expect(r.strangers(account: ana).count == 1)
        for u in left { #expect(r.discard(u)) }
        #expect(r.strangers(account: ana).isEmpty && r.owners().isEmpty && files(r).isEmpty)
    }

    @Test("L2: when the last copy of an account is gone, by any way, its name and its folders are gone", arguments: ["discard", "delete", "visible", "ids", "purge", "read"])
    func nothingLeft(_ way: String) throws {
        let r = replicas, k = key("n1")
        try damaged(r, k)
        _ = r.load(k)
        #expect(files(r).contains(".json") && r.owners() == [ana])
        switch way {
        case "discard": for u in r.unread(account: ana) { r.discard(u) }
        case "delete": r.delete(k, andAside: true)
        case "visible": r.dropReplicas(account: ana, vaultID: vault, keeping: [])
        case "ids": r.dropReplicas(account: ana, vaultID: vault, noteIDs: ["n1"])
        case "purge": r.purge(account: ana, vaultID: vault, reason: .accessRevoked, offer: false) { _ in nil }
        default:
            // a version that reads it: only the recovered text stays
            let aside = try #require(FileManager.default.enumerator(at: r.root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.first { $0.pathExtension == "unread" })
            let other = ReplicaStore(root: root.appendingPathComponent("other"))
            try other.save(ReplicaMeta(key: k, dirty: true), state: Data([1]))
            try Data(contentsOf: other.replicaURL(k)).write(to: aside)
            #expect(r.unread(account: ana) { _ in "texto" }.isEmpty && r.recovered().map(\.text) == ["texto"])
        }
        #expect(r.owners().isEmpty && !FileManager.default.fileExists(atPath: r.accountDir(ana).path), "\(way)")
    }

    @Test("L2: the owner's file names the account and nothing else")
    func ownerFile() throws {
        let r = replicas
        try damaged(r, key("n1"))
        _ = r.load(key("n1"))
        let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: r.accountDir(ana).appendingPathComponent("account.json"))) as? [String: String]
        #expect(doc == ["server": "https://a.test", "account": "ana"])
    }

    @Test("L3: a note that changes id takes its set-aside copy along: a folder change keeps it, a hidden note erases it", arguments: [true, false])
    func rekeyed(_ hasFresh: Bool) throws {
        let r = replicas, k = key("velho")
        try damaged(r, k)
        _ = r.load(k)
        if hasFresh { try r.save(ReplicaMeta(key: k), state: Data()) }
        r.rekey(k, to: "novo")
        r.dropReplicas(account: ana, vaultID: vault, keeping: ["novo"])
        #expect(r.strangers(account: ana).count == 1)
        r.dropReplicas(account: ana, vaultID: vault, noteIDs: ["novo"])
        #expect(r.strangers(account: ana).isEmpty)
    }

    @Test("L5: an export that fails halfway takes back what it wrote, and only that")
    func halfExport() throws {
        let out = root.appendingPathComponent("out")
        func n(_ t: String) -> RecoveredNote { RecoveredNote(key: key(t), title: t, path: nil, text: t, reason: .sessionEnded, uploadable: false) }
        var wrote = 0
        let second: (Data, URL) throws -> Void = { d, u in wrote += 1; if wrote == 2 { throw Full() }; try d.write(to: u) }
        #expect(throws: Full.self) { try ReplicaStore.export([n("a"), n("b")], to: out, write: second) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        #expect(try ReplicaStore.export([n("a")], to: out).count == 1)
        wrote = 0
        #expect(throws: Full.self) { try ReplicaStore.export([n("a"), n("b")], to: out, write: second) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).count == 1, "the one from before stays")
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

        @Test("M2: a sent note whose copy does not decode starts over, and what is typed after that is saved")
        func cleanUndecodable() async throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            try r.save(ReplicaMeta(key: k, title: "T"), state: Data([0xff, 0xff, 0xff]))
            let b = ReplicaBinding(store: r, key: k), connector = FakeConnector(room: FakeRoom(text: "do servidor"))
            b.flushDelay = 0
            let s = NoteSyncSession(vaultID: k.vaultID, noteID: "n1", connector: connector, user: nil, replica: b)
            #expect(!r.exists(k) && r.strangers(account: accountA).isEmpty, "a cache: it just goes")
            s.start()
            #expect(await eventually { s.phase == .live })
            s.applyLocal(Replica.ins(0, "novo "))
            #expect(s.hasPendingLocalChanges && s.saveUnsent())
            #expect(r.load(k).flatMap { LumiCRDT.materializeText($0.updates) } == "novo do servidor")
            #expect(r.pending().count == 1)
            s.destroy()
        }

        @Test("M2: edits of a session whose binding is closed are only in memory, and it says so")
        func closedBinding() async throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            let b = ReplicaBinding(store: r, key: k)
            let s = NoteSyncSession(vaultID: k.vaultID, noteID: "n1", connector: FakeConnector(room: FakeRoom(text: "a")), user: nil, replica: b)
            s.start()
            #expect(await eventually { s.phase == .live })
            b.close()
            s.applyLocal(Replica.ins(0, "b"))
            #expect(s.hasPendingLocalChanges && !s.saveUnsent())
            s.destroy()
        }

        @Test("M3: a note set aside that this version can read becomes a recovered text; its files go only once that is saved")
        func triedAgain() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            let doc = Replica.server("texto escrito offline")
            try r.save(ReplicaMeta(key: k, title: "Ata", dirty: true), state: doc.encodeStateAsUpdate())
            r.setAside(k)
            try Data().write(to: r.root.appendingPathComponent("recovered"))
            #expect(r.unread(account: accountA).count == 1, "nowhere to save it: it stays")
            try FileManager.default.removeItem(at: r.root.appendingPathComponent("recovered"))
            #expect(r.unread(account: accountA).isEmpty)
            #expect(r.recovered().map(\.text) == ["texto escrito offline"] && r.recovered()[0].title == "Ata")
            #expect(r.strangers(account: accountA).isEmpty)
        }

        // MARK: the review of 5178e03

        func texts(_ r: ReplicaStore) -> [String] {
            _ = r.unread(account: accountA)
            return (r.recovered().map(\.text) + r.pending().compactMap { r.load($0.key).flatMap { LumiCRDT.materializeText($0.updates) } }).sorted()
        }

        @Test("5178e03 L1: an unsent note that cannot take its new id is kept apart under that id, not deleted as absent", arguments: [true, false])
        func rekeyStuck(_ decodes: Bool) throws {
            let r = ReplicaStore(root: tempReplicaRoot()), vault = UUID()
            let old = ReplicaKey(account: accountA, vaultID: vault, noteID: "velho"), new = ReplicaKey(account: accountA, vaultID: vault, noteID: "novo")
            try r.save(ReplicaMeta(key: old, title: "Ata", dirty: true),
                       state: decodes ? Replica.server("offline").encodeStateAsUpdate() : Data([0xff, 0xff, 0xff]))
            if decodes { try r.save(ReplicaMeta(key: new), state: Replica.server("do servidor").encodeStateAsUpdate()) }
            r.rekey(old, to: "novo")
            #expect(!r.exists(old))
            r.dropReplicas(account: accountA, vaultID: vault, keeping: ["novo"])
            if decodes {
                #expect(texts(r) == ["offline"] && r.recovered().map(\.noteID) == ["novo"])
                #expect(r.load(new).flatMap { LumiCRDT.materializeText($0.updates) } == "do servidor", "the one there is as it was")
            } else {
                #expect(r.unread(account: accountA).map(\.displayTitle) == ["Ata"])
            }
            r.dropReplicas(account: accountA, vaultID: vault, noteIDs: ["novo"])
            #expect(texts(r).isEmpty && r.unread(account: accountA).isEmpty, "hidden later: it goes with the note")
        }

        @Test("5178e03 L1: a sent note that finds a copy under its new id just goes")
        func rekeySent() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), vault = UUID()
            let old = ReplicaKey(account: accountA, vaultID: vault, noteID: "velho"), new = ReplicaKey(account: accountA, vaultID: vault, noteID: "novo")
            try r.save(ReplicaMeta(key: old), state: Replica.server("a").encodeStateAsUpdate())
            try r.save(ReplicaMeta(key: new, dirty: true), state: Replica.server("b").encodeStateAsUpdate())
            r.rekey(old, to: "novo")
            #expect(!r.exists(old) && texts(r) == ["b"] && r.strangers(account: accountA).isEmpty)
        }

        @Test("5178e03 L2: an open note that changes id never writes over an unsent note already there: both stay")
        func sessionFindsOne() async throws {
            let r = ReplicaStore(root: tempReplicaRoot()), vault = UUID()
            let old = ReplicaKey(account: accountA, vaultID: vault, noteID: "velho"), new = ReplicaKey(account: accountA, vaultID: vault, noteID: "novo")
            try r.save(ReplicaMeta(key: old, dirty: true), state: Replica.server("da sessão").encodeStateAsUpdate())
            try r.save(ReplicaMeta(key: new, dirty: true), state: Replica.server("de antes").encodeStateAsUpdate())
            let connector = FakeConnector(room: FakeRoom(text: "x"))
            connector.goneReason = .rekeyed(newID: "novo")
            connector.modes = [.closeBeforeOpen(4404)]
            let b = ReplicaBinding(store: r, key: old)
            let s = NoteSyncSession(vaultID: vault, noteID: "velho", connector: connector, user: nil, replica: b)
            s.start()
            #expect(await eventually { s.termination == .notFound })
            #expect(s.movedToNoteID == "novo" && s.saveUnsent() && !r.exists(old))
            r.dropReplicas(account: accountA, vaultID: vault, keeping: ["novo"])
            #expect(texts(r) == ["da sessão", "de antes"])
            s.destroy()
            #expect(texts(r) == ["da sessão", "de antes"])
        }

        @Test("5178e03 L3: the recovered text of a note set aside goes when the note is hidden, and follows its new id", arguments: ["ids", "visible", "delete", "rekeyed"])
        func recoveredThenHidden(_ way: String) throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            try r.save(ReplicaMeta(key: k, title: "Salários", dirty: true), state: Replica.server("segredo").encodeStateAsUpdate())
            r.setAside(k)
            // a conflict copy was offered before access went: not one of these
            try r.saveRecovered(RecoveredNote(key: k, title: "C", path: nil, text: "conflito", reason: .noteDeleted, uploadable: true))
            #expect(texts(r) == ["conflito", "segredo"])
            r.dropReplicas(account: accountA, vaultID: k.vaultID, keeping: ["n1"])
            r.dropReplicas(account: accountA, vaultID: k.vaultID, noteIDs: ["outra"])
            #expect(texts(r) == ["conflito", "segredo"])
            switch way {
            case "ids": r.dropReplicas(account: accountA, vaultID: k.vaultID, noteIDs: ["n1"])
            case "visible": r.dropReplicas(account: accountA, vaultID: k.vaultID, keeping: [])
            case "delete": r.delete(k, andAside: true)
            default:
                r.rekey(k, to: "n2")
                r.dropReplicas(account: accountA, vaultID: k.vaultID, keeping: ["n2"])
                #expect(texts(r) == ["conflito", "segredo"] && r.recovered().first { $0.text == "segredo" }?.noteID == "n2")
                r.dropReplicas(account: accountA, vaultID: k.vaultID, noteIDs: ["n2"])
            }
            #expect(texts(r) == ["conflito"], "\(way)")
        }

        @Test("5178e03 L3: set aside, then the note changes id, then it reads again: the text has the id of now")
        func movedThenRead() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            try r.save(ReplicaMeta(key: k, dirty: true), state: Replica.server("t").encodeStateAsUpdate())
            r.setAside(k)
            r.moveAside(k, to: "n2")
            #expect(texts(r) == ["t"] && r.recovered().map(\.noteID) == ["n2"])
            r.dropReplicas(account: accountA, vaultID: k.vaultID, keeping: ["n2"])
            #expect(texts(r) == ["t"])
            r.dropReplicas(account: accountA, vaultID: k.vaultID, keeping: ["n1"])
            #expect(texts(r).isEmpty)
        }

        // MARK: the review of eb8598e

        @Test("eb8598e L1: access ended with no export: the recovered text of a note set aside goes too, another book's stays")
        func revokedAside() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            let other = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            for (key, text) in [(k, "segredo"), (other, "outro livro")] {
                try r.save(ReplicaMeta(key: key, dirty: true), state: Replica.server(text).encodeStateAsUpdate())
                r.setAside(key)
            }
            try r.saveRecovered(RecoveredNote(key: k, title: "C", path: nil, text: "conflito", reason: .noteDeleted, uploadable: true))
            #expect(texts(r) == ["conflito", "outro livro", "segredo"])
            r.purge(account: accountA, vaultID: k.vaultID, reason: .accessRevoked, offer: false, materialize: ReplicaText.materialize)
            #expect(texts(r) == ["conflito", "outro livro"])
        }

        /// The note "velho" with an unsent edit and a copy of it under its
        /// new id, both from the same server text.
        func pair(_ r: ReplicaStore, epochs: (String?, String?) = ("e1", "e1"), sent: Bool = true) throws -> (old: ReplicaKey, new: ReplicaKey) {
            let vault = UUID(), old = ReplicaKey(account: accountA, vaultID: vault, noteID: "velho"), new = ReplicaKey(account: accountA, vaultID: vault, noteID: "novo")
            let server = Replica.server("plano"), mine = LumiCRDT()
            try mine.applyRemote(update: server.encodeStateAsUpdate())
            mine.applyLocal(Replica.ins(0, "meu "))
            var a = ReplicaMeta(key: old, title: "Ata", dirty: true), b = ReplicaMeta(key: new, title: "Ata", dirty: !sent)
            (a.crdtEpoch, b.crdtEpoch) = epochs
            try r.save(a, state: mine.encodeStateAsUpdate())
            try r.save(b, state: server.encodeStateAsUpdate())
            return (old, new)
        }

        @Test("eb8598e M2: a sent copy of the same lineage under the new id takes the edit, which then goes out by itself")
        func rekeyMerges() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), (old, new) = try pair(r)
            #expect(r.rekey(old, to: "novo") == .moved)
            #expect(!r.exists(old) && r.pending().map(\.key) == [new])
            #expect(r.load(new).flatMap { LumiCRDT.materializeText($0.updates) } == "meu plano" && r.unread(account: accountA).isEmpty && r.recovered().isEmpty)
        }

        @Test("eb8598e M2: never merged: another lineage, one not known, an unsent copy there", arguments: 0..<4)
        func rekeyApart(_ i: Int) throws {
            let r = ReplicaStore(root: tempReplicaRoot())
            let epochs: [(String?, String?)] = [("e1", "e2"), (nil, nil), ("e1", nil), ("e1", "e1")]
            let (old, new) = try pair(r, epochs: epochs[i], sent: i != 3)
            #expect(r.rekey(old, to: "novo") == .aside)
            #expect(r.load(new).flatMap { LumiCRDT.materializeText($0.updates) } == "plano")
            #expect(r.unread(account: accountA).isEmpty && r.recovered().map(\.text) == ["meu plano"])
        }

        @Test("eb8598e M2: a note open under the new id is not touched: its next save would drop the edit")
        func rekeyOpen() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), (old, new) = try pair(r)
            var b: ReplicaBinding? = ReplicaBinding(store: r, key: new)
            #expect(r.rekey(old, to: "novo") == .aside)
            #expect(r.unread(account: accountA).isEmpty && r.recovered().map(\.text) == ["meu plano"])
            b?.close()
            b = nil
            // closed: the next one merges again
            let again = LumiCRDT()
            try again.applyRemote(update: try #require(r.load(new)).updates[0])
            again.applyLocal(Replica.ins(0, "outro "))
            var m = ReplicaMeta(key: old, dirty: true)
            m.crdtEpoch = "e1"
            try r.save(m, state: again.encodeStateAsUpdate())
            #expect(r.rekey(old, to: "novo") == .moved)
            #expect(r.load(new).flatMap { LumiCRDT.materializeText($0.updates) } == "outro plano")
        }

        @Test("c6c0c38 M-A: a note a session holds under its old id is left to it: the edit is neither copied nor told unsent")
        func rekeyHeld() async throws {
            let r = ReplicaStore(root: tempReplicaRoot()), (old, new) = try pair(r, epochs: ("e1", "e2"))
            let store = RemoteVaultsStore(client: LumiAPIClient())
            store.replicaStore = r
            store.setClient(store.apiClient, account: accountA)
            var told = 0
            store.onTextsSetAside = { _ in told += 1 }
            // another window's store, or a flush, has it open
            var b: ReplicaBinding? = ReplicaBinding(store: r, key: old)
            #expect(r.rekey(old, to: "novo") == .nothing)
            var gone = CatchUpOutcome(deleted: ["velho"], newCursor: 9, accessChanges: [.init(id: "velho", seq: 9, reason: "rekeyed", newID: "novo")])
            store.applyAccessChanges(gone, account: accountA, vaultID: old.vaultID)
            // the full list has only the new id: the old one is not "hidden"
            gone.fullList = [RemoteNote(id: "novo", vaultID: old.vaultID, path: "n.md", title: "Ata", createdAt: .now, updatedAt: .now)]
            gone.foldersChanged = true
            #expect(store.applyAccessChanges(gone, account: accountA, vaultID: old.vaultID).isEmpty)
            #expect(r.pending().map(\.key) == [old] && r.recovered().isEmpty && told == 0)
            #expect(r.load(old).flatMap { LumiCRDT.materializeText($0.updates) } == "meu plano")
            #expect(b?.meta.dirty == true)
            b?.close()
            b = nil
            // nobody holds it now
            #expect(r.rekey(old, to: "novo") == .aside && !r.exists(old) && r.exists(new))
        }

        @Test("c6c0c38 M-A: what was set aside before still follows the note while a session holds it")
        func heldAside() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), k = ReplicaKey(account: accountA, vaultID: UUID(), noteID: "n1")
            try r.save(ReplicaMeta(key: k, dirty: true), state: Replica.server("antes").encodeStateAsUpdate())
            r.setAside(k)
            let b = ReplicaBinding(store: r, key: k)
            #expect(r.rekey(k, to: "n2") == .nothing)
            r.dropReplicas(account: accountA, vaultID: k.vaultID, keeping: ["n2"])
            #expect(texts(r) == ["antes"])
            b.close()
        }

        @Test("c6c0c38 L-B: a log that cannot be removed: nothing is joined, or the edit would read as sent")
        func joinStuckLog() throws {
            let r = ReplicaStore(root: tempReplicaRoot()), (old, new) = try pair(r)
            // a folder with something in it, named like the log, stays there
            let fm = FileManager.default
            let log = r.logURL(new)
            try fm.createDirectory(at: log, withIntermediateDirectories: true)
            try Data([1]).write(to: log.appendingPathComponent("x"))
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: log.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: log.path) }
            #expect(r.rekey(old, to: "novo") == .aside)
            #expect(r.unread(account: accountA).isEmpty && r.recovered().map(\.text) == ["meu plano"])
        }

        @Test("c6c0c38 L-D: an edit that joined the copy under the new id is counted there and goes out at once")
        func joinedGoesOut() async throws {
            let r = ReplicaStore(root: tempReplicaRoot()), (old, new) = try pair(r)
            let connector = FakeConnector(room: FakeRoom(text: "plano"))
            var asked: [String] = []
            let store = RemoteVaultsStore(client: LumiAPIClient())
            store.makeConnector = { _ in connector }
            store.replicaStore = r
            store.setClient(store.apiClient, account: accountA)
            store.selectedVaultID = old.vaultID
            store.onReplicasMoved = { asked.append(r.pending().map(\.key.noteID).joined()) }
            store.applyAccessChanges(CatchUpOutcome(deleted: ["velho"], newCursor: 9, accessChanges: [.init(id: "velho", seq: 9, reason: "rekeyed", newID: "novo")]),
                                     account: accountA, vaultID: old.vaultID)
            #expect(asked == ["novo"])
            #expect(await eventually { !connector.transports.isEmpty })
            #expect(r.pending().allSatisfy { $0.key == new })
        }

        @Test("eb8598e M2: a text set aside by a new id is counted and said at once, closed or open", arguments: [true, false])
        func rekeyTold(_ open: Bool) async throws {
            let r = ReplicaStore(root: tempReplicaRoot()), (old, _) = try pair(r, epochs: ("e1", "e2"))
            let connector = FakeConnector(room: FakeRoom(text: "x"))
            connector.goneReason = .rekeyed(newID: "novo")
            connector.modes = [.closeBeforeOpen(4404)]
            let store = RemoteVaultsStore(client: LumiAPIClient())
            store.makeConnector = { _ in connector }
            store.replicaStore = r
            store.setClient(store.apiClient, account: accountA)
            var told: [AccountKey] = []
            store.onTextsSetAside = { told.append($0) }
            if open {
                let s = try #require(store.acquireSession(vaultID: old.vaultID, noteID: "velho", user: nil))
                #expect(await eventually { s.movedToNoteID == "novo" })
            } else {
                store.applyAccessChanges(CatchUpOutcome(deleted: ["velho"], newCursor: 9, accessChanges: [.init(id: "velho", seq: 9, reason: "rekeyed", newID: "novo")]),
                                         account: accountA, vaultID: old.vaultID)
            }
            #expect(store.recoveredNotes.map(\.text) == ["meu plano"] && r.pending().isEmpty && told == [accountA])
        }
    }
}
#endif
