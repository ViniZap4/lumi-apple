import Foundation
import LumiKit
import LumiUI

/// Sign out / remove account with offline edits still pending.
struct AccountActionPrompt: Identifiable, Equatable {
    enum Kind: Equatable { case signOut, signOutEverywhere, remove }
    let id = UUID()
    let kind: Kind
    let key: AccountKey
    /// Texts of the account the server does not have: notes, comments,
    /// drafts, issues and recovered copies.
    let pending: Int
}

/// Offline editing of server books: replica lifecycle (LGPD wipes),
/// pending counts and the "needs a connection" guard for explorer
/// actions. Storage lives in `ReplicaStore`; sessions in
/// `RemoteVaultsStore`.
extension AppState {
    private var replicas: ReplicaStore? { remoteVaultsStore.replicaStore }

    /// The open server book cannot reach its server (listing from cache,
    /// or the book status says Offline).
    var isRemoteOffline: Bool {
        guard let book = openBook, book.kind == .bound else { return false }
        if remoteVaultsStore.isOffline { return true }
        return sync.status(for: book) == .offline
    }

    /// Creating, renaming, deleting and duplicating server notes need the
    /// server (metadata is not replicated). Returns false and explains.
    func requireOnline(_ action: String) -> Bool {
        guard !explorer.isLocal, isRemoteOffline else { return true }
        showToast(L("sync.offline.needs_connection", action), tone: .warning)
        return false
    }

    /// Recompute `sync.pendingReplicas` from disk plus the open session.
    func refreshPendingReplicas() {
        guard let replicas else { return }
        var byBook: [String: Set<String>] = [:]
        for s in replicas.pending() {
            guard let book = books.book(vaultID: s.key.vaultID.uuidString.lowercased()),
                  book.accountKey == s.key.account else { continue }
            byBook[book.id, default: []].insert(s.key.noteID)
        }
        if let session = remoteVaultsStore.openSession, !session.isDestroyed, let book = openBook {
            if session.hasPendingLocalChanges {
                byBook[book.id, default: []].insert(session.noteID)
            } else {
                byBook[book.id]?.remove(session.noteID)
            }
        }
        let counts = byBook.mapValues(\.count).filter { $0.value > 0 }
        if counts != sync.pendingReplicas { sync.pendingReplicas = counts }
    }

    /// Pending notes of the open book (status line).
    var openBookPendingCount: Int {
        openBook.flatMap { sync.pendingReplicas[$0.id] } ?? 0
    }

    // MARK: LGPD wipes

    /// The first window's state wires them (it lives as long as the app)
    /// and each one reaches every window.
    func wireOfflineHooks() {
        sync.onAccessRevoked = { [weak self] book, why in
            guard let self, let key = book.accountKey, let vault = book.vaultUUID else { return }
            self.purgeOffline(account: key, vaultID: vault, reason: .accessRevoked,
                              why: L("sync.purge.access_ended", book.name),
                              offerExport: RevokeReason.offersExport(why))
            self.forgetTraces([book.id])
        }
        sync.onSessionEnded = { [weak self] key in
            guard let self else { return }
            self.purgeOffline(account: key, vaultID: nil, reason: .sessionEnded,
                              why: L("sync.purge.session_ended", key.description))
            self.accountTraces(key)
        }
        accounts.onLeft = { [weak self] key, removed in
            guard let self else { return }
            if removed {
                self.purgeOffline(account: key, vaultID: nil, reason: .accountRemoved,
                                  why: L("sync.purge.session_ended", key.description))
            } else {
                let n = self.unsentTexts(key)
                self.keepUnsent(key)
                if n > 0 {
                    (AppWindows.shared.front ?? self).showToast(L("sync.purge.waits", n, self.accountDisplay(key)), tone: .warning, action: self.unsentListAction)
                }
            }
            self.accountTraces(key)
        }
    }

    /// Titles and recents of an account that left, in every window.
    private func accountTraces(_ key: AccountKey) {
        inicioRecents.clear(account: key.description)
        forgetTraces(bookIDs(of: key))
    }

    /// Delete replicas + listing caches; unsent texts (notes, comments,
    /// drafts, issues) become export-only records and the user is asked to
    /// export or discard them. Without an export (T24) they go too, and
    /// the user is told how many.
    func purgeOffline(account: AccountKey, vaultID: UUID?, reason: RecoveredNote.Reason, why: String,
                      offerExport: Bool = true) {
        let store = replicas ?? .shared
        let held = keepHeld(account, vaultID: vaultID, reason: reason, offer: offerExport, into: store)
        letGo(account: account, vaultID: vaultID)
        var dropped = held.dropped + (offerExport ? 0 : store.pending(account: account, vaultID: vaultID).count)
        let left = unsent.leave(account: account, vault: vaultID, reason: reason, offerExport: offerExport, drafts: .shared, into: store)
        dropped += left.dropped
        remoteVaultsStore.purgeReplicas(account: account, vaultID: vaultID, reason: reason, offerExport: offerExport)
        let kept = held.kept + left.kept + (offerExport ? store.pending(account: account, vaultID: vaultID).count : 0)
        // LGPD: cached attachment bytes and temp media copies go too.
        AttachmentCenter.shared.purge()
        FaviconCenter.shared.purge()
        Task { await FaviconStore.shared.clear() }
        for w in AppWindows.shared.all { w.remoteVaultsStore.reloadRecovered(); w.refreshPendingReplicas() }
        let window = AppWindows.shared.front ?? self
        if dropped > 0 { window.showToast(why + " " + L("sync.purge.dropped", dropped), tone: .warning) }
        if kept > 0 { window.showToast(L("sync.purge.kept", kept), tone: .error) }
        let stranded = store.recovered(account: account).filter {
            !$0.uploadable && (vaultID == nil || $0.vaultID == vaultID)
        }
        guard offerExport, !stranded.isEmpty else { return }
        var message = why + " " + L("sync.purge.stranded", stranded.count)
        if stranded.contains(where: { $0.mayHaveArrived == true }) { message += " " + L("sync.recovery.some_may_have_arrived") }
        window.recovery.offer(RecoveryPrompt(notes: stranded, message: message))
    }

    /// Lines and bodies typed in a project and never saved live only in
    /// its view: they become recovered texts, or go with the access.
    private func keepHeld(_ account: AccountKey, vaultID: UUID?, reason: RecoveredNote.Reason, offer: Bool, into store: ReplicaStore) -> UnsentLeaving {
        var out = UnsentLeaving()
        for m in heldViews(account, vaultID: vaultID) {
            guard let vault = m.unsentScope?.vault else { continue }
            var failed = 0
            for h in m.held {
                if !offer {
                    out.dropped += 1
                } else if (try? store.saveRecovered(RecoveredNote(h, account: account, vaultID: vault, reason: reason))) != nil {
                    out.offered += 1
                } else {
                    failed += 1
                }
            }
            out.kept += failed
            m.heldStuck = failed > 0
            if failed == 0 { m.dropHeld() }
        }
        return out
    }

    func heldViews(_ account: AccountKey, vaultID: UUID?) -> [P2ViewModel] {
        AppWindows.shared.all.flatMap { Array($0.p2Models.values) }
            .filter { m in m.unsentScope.map { $0.account == account && (vaultID == nil || $0.vault == vaultID) } ?? false }
    }

    /// Sign-out: unsent texts stay for the same account, as its unsent
    /// notes do; read markers and everything the server has go.
    /// False: a text typed in a view could not be written, so it stays there.
    @discardableResult
    private func keepUnsent(_ key: AccountKey) -> Bool {
        let stuck = keepHeld(key, vaultID: nil, reason: .sessionEnded, offer: true, into: replicas ?? .shared).kept
        if stuck > 0 { (AppWindows.shared.front ?? self).showToast(L("sync.purge.kept", stuck), tone: .error) }
        letGo(account: key, vaultID: nil)
        NoteStateStore.shared.keepDrafts(account: key)
        (replicas ?? .shared).wipeSent(account: key)
        AttachmentCenter.shared.purge()
        return stuck == 0
    }

    /// Write recovered texts as `.md` files under Documents/lumi recovered
    /// and drop the records. Returns the folder.
    @discardableResult
    func exportRecovered(_ notes: [RecoveredNote]) -> URL? {
        guard !notes.isEmpty else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let dir = docs.appendingPathComponent("lumi recovered", isDirectory: true)
            .appendingPathComponent(stamp, isDirectory: true)
        do {
            let urls = try ReplicaStore.export(notes, to: dir)
            remoteVaultsStore.deleteRecovered(notes.map(\.id))
            showToast(L("sync.recovery.exported", urls.count, dir.path), tone: .success)
            return dir
        } catch {
            showToast(L("sync.recovery.export_failed", error.localizedDescription), tone: .error)
            return nil
        }
    }

    func discardRecovered(_ notes: [RecoveredNote]) {
        remoteVaultsStore.deleteRecovered(notes.map(\.id))
    }

    // MARK: Sign out / remove account

    /// The account as sign-out copy names it: `@user`, plus the host when
    /// another account here shares the username (SPEC-LIVROS §8.1).
    func accountDisplay(_ key: AccountKey) -> String {
        key.display(among: accounts.accounts.map(\.key))
    }

    func requestSignOut(_ key: AccountKey) {
        let n = unsentTexts(key)
        if n > 0 {
            accountActionPrompt = AccountActionPrompt(kind: .signOut, key: key, pending: n)
        } else {
            Task { await performSignOut(key) }
        }
    }

    func requestRemoveAccount(_ key: AccountKey) {
        let n = unsentTexts(key)
        if n > 0 {
            accountActionPrompt = AccountActionPrompt(kind: .remove, key: key, pending: n)
        } else {
            Task { await performRemoveAccount(key, export: false) }
        }
    }

    /// What a sign-out does with texts the server does not have.
    enum SignOutTexts { case keep, export, erase }

    /// Sign-out keeps the unsent texts unless told otherwise: they go after
    /// signing in again as the same account. Everything the server already
    /// has leaves, with titles, recents and read markers (LGPD).
    /// `everywhere`: the Terminal's session ends too ("neste Mac").
    func performSignOut(_ key: AccountKey, everywhere: Bool = false, texts: SignOutTexts = .keep) async {
        if texts == .keep {
            guard keepUnsent(key) else { reopen(key); return }
        } else if !emptyTexts(key, reason: .sessionEnded, export: texts == .export) { return }
        // Its notes close first: the server may take a minute to answer.
        accountTraces(key)
        var told = true
        if everywhere { told = await accounts.signOutEverywhereOnThisMac(key) } else { await accounts.signOut(key) }
        accountTraces(key)
        let why = accounts.readOnlyReason ?? ""
        // a window may have opened a note again while the server answered
        keepUnsent(key)
        await accountsChanged()
        if everywhere, told { showToast(L("account.signed_out_mac", accountDisplay(key)), tone: .info) }
        if everywhere, !told { showToast(L("account.signed_out_not_written", accountDisplay(key), why), tone: .warning) }
        reloadInicio()
    }

    /// Every text and copy of the account leaves this device, exported
    /// first when asked. False: not all of it could be exported, so the
    /// rest stays and the account must stay too.
    func emptyTexts(_ key: AccountKey, reason: RecoveredNote.Reason, export: Bool) -> Bool {
        let store = replicas ?? .shared
        let held = keepHeld(key, vaultID: nil, reason: reason, offer: export, into: store)
        letGo(account: key, vaultID: nil)
        let left = unsent.leave(account: key, reason: reason, offerExport: export, drafts: .shared, into: store)
        remoteVaultsStore.purgeReplicas(account: key, reason: reason, offerExport: export)
        let recovered = store.recovered(account: key)
        defer { for w in AppWindows.shared.all { w.remoteVaultsStore.reloadRecovered(); w.refreshPendingReplicas() } }
        guard export else { discardRecovered(recovered); return true }
        let kept = held.kept + left.kept + store.pending(account: key).count
        if kept > 0 { showToast(L("sync.purge.kept", kept), tone: .error) }
        if kept == 0, recovered.isEmpty || exportRecovered(recovered) != nil { return true }
        reopen(key)
        return false
    }

    /// The account stayed after its live sessions were let go: windows on
    /// its books open them again.
    private func reopen(_ key: AccountKey) {
        let ids = bookIDs(of: key)
        for w in AppWindows.shared.all {
            w.closeCrossBookPanes(of: ids)
            if let book = w.openBook, ids.contains(book.id) { Task { await w.selectBook(book, markOpened: false, explore: false) } }
        }
    }

    /// Account removal wipes everything of the account on this device
    /// (LGPD); `export` first writes unsent texts to Documents.
    func performRemoveAccount(_ key: AccountKey, export: Bool) async {
        // as it is on disk now, not after an earlier failure
        accounts.reload(force: true)
        // The row could not leave the shared file: nothing is wiped, and
        // the way to erase the texts all the same is said.
        if let why = accounts.readOnlyReason {
            showToast(why + " " + L("account.remove.blocked", accountDisplay(key)), tone: .error)
            return
        }
        guard emptyTexts(key, reason: .accountRemoved, export: export) else { return }
        let ids = bookIDs(of: key), who = accountDisplay(key)
        inicioRecents.clear(account: key.description)
        forgetTraces(ids)
        if await !accounts.remove(key) { showToast(L("account.removed_not_written", who, accounts.readOnlyReason ?? ""), tone: .warning) }
        forgetTraces(ids)
        for w in AppWindows.shared.all { w.refreshPendingReplicas() }
        await accountsChanged()
        reloadInicio()
    }
}
