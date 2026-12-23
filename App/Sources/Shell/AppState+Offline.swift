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
    let pending: UnsentCount
}

/// Leaving with an export, and offline notes that cannot be read.
struct UnreadPrompt: Identifiable, Equatable {
    let id = UUID()
    let kind: AccountActionPrompt.Kind
    let key: AccountKey
    let notes: [UnreadReplica]
    /// Titles only of an account that is signed in.
    let showsTitles: Bool

    var message: String {
        let names = showsTitles ? " " + notes.map(\.displayTitle).prefix(5).joined(separator: ", ") + "." : ""
        return L("account.unread.message", notes.count) + names + " " + L("account.unread.stay")
    }
}

/// Leaving with an export while edits wait for the server's answer: they are
/// never exported, so the person says what becomes of them.
struct WithheldPrompt: Identifiable, Equatable {
    let id = UUID()
    let kind: AccountActionPrompt.Kind
    let key: AccountKey
    let count: Int
    let withoutUnread: Bool
    /// There is a session to end while everything stays.
    let canKeep: Bool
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
        tellUnsentRemoved(replicas.takeUnsentRemoved())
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

    /// Said once, with no title: the person may not see the note any more.
    private func tellUnsentRemoved(_ n: Int) {
        if n > 0 { (AppWindows.shared.front ?? self).showToast(L("sync.access.unsent_removed", n), tone: .warning) }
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
                let n = self.unsentCounts(key)
                self.keepUnsent(key)
                if n.total > 0 {
                    (AppWindows.shared.front ?? self).showToast(L("sync.purge.waits", n.total, self.accountDisplay(key)) + " " + n.message,
                                                                tone: .warning, action: self.unsentListAction)
                }
            }
            self.accountTraces(key)
        }
    }

    /// Titles and recents of an account that left, in every window.
    private func accountTraces(_ key: AccountKey) {
        FollowedHosts.shared.forget(key)
        inicioRecents.clear(account: key.description)
        forgetTraces(bookIDs(of: key))
    }

    /// Delete replicas + listing caches; unsent texts (notes, comments,
    /// drafts, issues) become export-only records and the user is asked to
    /// export or discard them. Without an export (T24) they go too, and
    /// the user is told how many. `atStart`: found when the app opened.
    func purgeOffline(account: AccountKey, vaultID: UUID?, reason: RecoveredNote.Reason, why: String,
                      offerExport: Bool = true, atStart: Bool = false) {
        let store = replicas ?? .shared
        let held = Departure.rescue(heldViews(account, vaultID: vaultID), reason: reason, offer: offerExport, save: store.saveRecovered)
        // What is only in memory cannot stay: these sessions end now.
        let lost = offerExport ? AppWindows.shared.all.reduce(0) { $0 + $1.saveLive(account, vaultID: vaultID) } : 0
        letGo(account: account, vaultID: vaultID)
        var dropped = held.dropped + (offerExport ? 0 : store.pending(account: account, vaultID: vaultID).count)
        let left = unsent.leave(account: account, vault: vaultID, reason: reason, offerExport: offerExport, drafts: .shared, into: store)
        dropped += left.dropped
        remoteVaultsStore.purgeReplicas(account: account, vaultID: vaultID, reason: reason, offerExport: offerExport)
        // Out of sight, so never offered (§8.8).
        let unseen = store.takeUnsentRemoved()
        if offerExport { tellUnsentRemoved(unseen) } else { dropped += unseen }
        let unread = offerExport ? store.unread(account: account, vaultID: vaultID) : []
        let kept = held.kept + left.kept + (offerExport ? store.pending(account: account, vaultID: vaultID).count - unread.count { $0.isPending } : 0)
        // LGPD: cached attachment bytes and temp media copies go too.
        AttachmentCenter.shared.purge()
        FaviconCenter.shared.purge()
        Task { await FaviconStore.shared.clear() }
        for w in AppWindows.shared.all { w.remoteVaultsStore.reloadRecovered(); w.refreshPendingReplicas() }
        let window = AppWindows.shared.front ?? self
        if dropped > 0 { window.showToast(why + " " + L("sync.purge.dropped", dropped), tone: .warning) }
        if kept > 0 { window.showToast(L("sync.purge.kept", kept), tone: .error) }
        if lost > 0 { window.showToast(L("sync.purge.lost", lost), tone: .error) }
        // said once, not at every reconnect
        if !Set(unread.map(\.id)).subtracting(AppWindows.shared.toldUnread).isEmpty {
            AppWindows.shared.toldUnread.formUnion(unread.map(\.id))
            window.showToast(L("sync.purge.unread", unread.count), tone: .warning, action: unsentListAction)
        }
        let stranded = store.recovered(account: account).filter {
            !$0.uploadable && (vaultID == nil || $0.vaultID == vaultID)
        }
        guard offerExport, !stranded.isEmpty else { return }
        window.recovery.offer(RecoveryPrompt(notes: stranded, why: why, isHidden: atStart && !accounts.state(account).isSignedIn),
                              besides: AppWindows.shared.askedTexts)
    }

    func heldViews(_ account: AccountKey, vaultID: UUID?) -> [P2ViewModel] {
        AppWindows.shared.all.flatMap { Array($0.p2Models.values) }
            .filter { m in m.unsentScope.map { $0.account == account && (vaultID == nil || $0.vault == vaultID) } ?? false }
    }

    private func departure(_ key: AccountKey) -> Departure {
        Departure(account: key, views: heldViews(key, vaultID: nil), unsent: unsent, drafts: .shared, replicas: replicas ?? .shared,
                  saveLive: { AppWindows.shared.all.reduce(0) { $0 + $1.saveLive(key, vaultID: nil) } },
                  letGo: { [self] in letGo(account: key, vaultID: nil) })
    }

    /// Live notes and drafts of this window, written to this device: how
    /// many could not be.
    private func saveLive(_ key: AccountKey, vaultID: UUID?) -> Int {
        let vault = vaultID?.uuidString.lowercased()
        return allConversations.count { $0.key?.account == key && (vault == nil || $0.key?.book == vault) && !$0.saved() }
            + ([remoteVaultsStore] + Array(foreignStores.values)).reduce(0) { $0 + $1.saveUnsentSessions(account: key, vaultID: vaultID) }
    }

    /// The session is over: unsent texts stay for the same account, as its
    /// unsent notes do; read markers and everything the server has go.
    private func keepUnsent(_ key: AccountKey) {
        if case let .ended(open, lost) = departure(key).keep(ended: true) {
            let window = AppWindows.shared.front ?? self
            if open > 0 { window.showToast(L("sync.purge.stuck", open), tone: .error) }
            if lost > 0 { window.showToast(L("sync.purge.lost", lost), tone: .error) }
        }
        AttachmentCenter.shared.purge()
    }

    /// The unsent texts before the account goes: kept, exported or erased.
    /// False: something could not be done, nothing was closed or erased,
    /// and the account stays.
    private func leaveTexts(_ key: AccountKey, kind: AccountActionPrompt.Kind, texts: SignOutTexts, withoutUnread: Bool, eraseWithheld: Bool) -> Bool {
        let d = departure(key)
        let how: Departure.Outcome
        switch texts {
        case .keep: how = d.keep()
        case .export: how = d.export(reason: kind == .remove ? .accountRemoved : .sessionEnded, withoutUnread: withoutUnread, eraseWithheld: eraseWithheld) { try self.writeToDocuments($0) }
        case .erase:
            d.erase()
            how = .gone
        }
        textsChanged()
        let stays = " " + L(kind == .remove ? "account.remove.stopped" : "account.sign_out.stopped", accountDisplay(key))
        switch how {
        case .gone:
            AttachmentCenter.shared.purge()
            return true
        case let .stuck(n), let .ended(n, _): showToast(L("sync.purge.stuck", n) + stays, tone: .error)
        case let .notExported(why): showToast(L("sync.recovery.export_failed", why) + stays, tone: .error)
        case let .withheld(n):
            let prompt = WithheldPrompt(kind: kind, key: key, count: n, withoutUnread: withoutUnread, canKeep: accounts.state(key).isSignedIn)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.withheldPrompt = prompt
            }
        case let .unread(notes):
            let prompt = UnreadPrompt(kind: kind, key: key, notes: notes, showsTitles: accounts.state(key).isSignedIn)
            // once the question before it is off the screen
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.unreadPrompt = prompt
            }
        }
        return false
    }

    /// Everything of an account that is not signed in, from the list.
    func eraseTexts(_ key: AccountKey) {
        departure(key).erase()
        textsChanged()
    }

    private func textsChanged() {
        for w in AppWindows.shared.all { w.remoteVaultsStore.reloadRecovered(); w.refreshPendingReplicas() }
    }

    /// Write recovered texts as `.md` files under Documents/lumi recovered
    /// and drop the records. Returns the folder.
    @discardableResult
    func exportRecovered(_ notes: [RecoveredNote]) -> URL? {
        guard !notes.isEmpty else { return nil }
        do {
            let dir = try writeToDocuments(notes)
            remoteVaultsStore.deleteRecovered(notes.map(\.id))
            return dir
        } catch {
            showToast(L("sync.recovery.export_failed", error.localizedDescription), tone: .error)
            return nil
        }
    }

    /// The texts of an account that is not signed in, written to Documents.
    /// They stay here: whoever is at the screen may not be their author.
    func exportUnsent(_ key: AccountKey) {
        let copies = unsent.copies(account: key, drafts: .shared, replicas: replicas ?? .shared)
        do {
            if !copies.notes.isEmpty { try writeToDocuments(copies.notes) }
            let withheld = (replicas ?? .shared).withheldCount(account: key)
            if withheld > 0 { showToast(L("account.withheld.message", withheld) + withheldHint(key), tone: .warning) }
            if !copies.unread.isEmpty { showToast(L("sync.purge.unread", copies.unread.count), tone: .warning) }
        } catch {
            showToast(L("sync.recovery.export_failed", error.localizedDescription), tone: .error)
        }
    }

    @discardableResult
    private func writeToDocuments(_ notes: [RecoveredNote]) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let dir = docs.appendingPathComponent("lumi recovered", isDirectory: true)
            .appendingPathComponent(stamp, isDirectory: true)
        let urls = try ReplicaStore.export(notes, to: dir)
        showToast(L("sync.recovery.exported", urls.count, dir.path), tone: .success)
        return dir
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
        let n = unsentCounts(key)
        if n.total > 0 {
            accountActionPrompt = AccountActionPrompt(kind: .signOut, key: key, pending: n)
        } else {
            Task { await performSignOut(key) }
        }
    }

    func requestRemoveAccount(_ key: AccountKey) {
        let n = unsentCounts(key)
        if n.total > 0 {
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
    func performSignOut(_ key: AccountKey, everywhere: Bool = false, texts: SignOutTexts = .keep, withoutUnread: Bool = false, eraseWithheld: Bool = false) async {
        guard leaveTexts(key, kind: everywhere ? .signOutEverywhere : .signOut, texts: texts, withoutUnread: withoutUnread, eraseWithheld: eraseWithheld) else { return }
        // Its notes close first: the server may take a minute to answer.
        accountTraces(key)
        var told = true
        if everywhere { told = await accounts.signOutEverywhereOnThisMac(key) } else { await accounts.signOut(key) }
        accountTraces(key)
        RemoteMedia.eraseFiles()
        let why = accounts.readOnlyReason ?? ""
        // a window may have opened a note again while the server answered
        keepUnsent(key)
        await accountsChanged()
        if everywhere, told { showToast(L("account.signed_out_mac", accountDisplay(key)), tone: .info) }
        if everywhere, !told { showToast(L("account.signed_out_not_written", accountDisplay(key), why), tone: .warning) }
        reloadInicio()
    }

    /// Account removal wipes everything of the account on this device
    /// (LGPD); `export` first writes unsent texts to Documents.
    func performRemoveAccount(_ key: AccountKey, export: Bool, withoutUnread: Bool = false, eraseWithheld: Bool = false) async {
        // as it is on disk now, not after an earlier failure
        accounts.reload(force: true)
        // The row could not leave the shared file: nothing is wiped, and
        // the way to erase the texts all the same is said.
        if let why = accounts.readOnlyReason {
            showToast(why + " " + L("account.remove.blocked", accountDisplay(key)), tone: .error)
            return
        }
        guard leaveTexts(key, kind: .remove, texts: export ? .export : .erase, withoutUnread: withoutUnread, eraseWithheld: eraseWithheld) else { return }
        let ids = bookIDs(of: key), who = accountDisplay(key)
        inicioRecents.clear(account: key.description)
        forgetTraces(ids)
        if await !accounts.remove(key) { showToast(L("account.removed_not_written", who, accounts.readOnlyReason ?? ""), tone: .warning) }
        forgetTraces(ids)
        RemoteMedia.eraseFiles()
        for w in AppWindows.shared.all { w.refreshPendingReplicas() }
        await accountsChanged()
        reloadInicio()
    }
}
