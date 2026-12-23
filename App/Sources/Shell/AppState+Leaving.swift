import Foundation
import LumiKit
import LumiUI

// Texts the server does not have yet (comments, captured issues) and what
// leaves this device with an account or a book. One queue for every
// window; it is sent for every signed-in account on reconnect, whatever
// is on screen, and never through another account.

extension AppState {
    // MARK: The queue

    /// First window only: the queue sends through each account's own
    /// client, at start, on every `hello` and every 30 s while something waits.
    func startUnsent() {
        let accounts = accounts
        unsent.executor = { key in
            guard accounts.state(key).isSignedIn, let client = accounts.client(for: key) else { return nil }
            return OpsExecutorClient(client: client)
        }
        unsent.onSettled = { [weak self] _, how in
            guard let self, case .refused = how else { return }
            (AppWindows.shared.front ?? self).showToast(L("sync.unsent.settled_refused", self.unsent.items.count { $0.refused != nil }), tone: .warning,
                                                               action: self.unsentListAction)
        }
        unsent.onStuck = { [weak self] ops in
            guard let self, let t = ops.last?.trouble else { return }
            (AppWindows.shared.front ?? self).showToast(t.disk == true ? t.reason : L("sync.unsent.stuck", ops.count, t.reason), tone: .warning,
                                                               action: self.unsentListAction)
        }
        unsentTicker?.cancel()
        unsentTicker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.sendUnsent()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// Send what waits (of one account, or of all). `fresh`: its server is
    /// back, so nothing waits out an earlier failure.
    func sendUnsent(_ key: AccountKey? = nil, fresh: Bool = false) {
        for a in unsent.waitingAccounts where (key == nil || a == key) && accounts.state(a).isSignedIn {
            Task { await unsent.send(a, fresh: fresh) }
        }
    }

    /// The account and book `book` is written through now. Read before the
    /// request: a book that passed to another account keeps the text here.
    private func unsentHome(_ book: ProjectBook) throws -> (AccountKey, UUID)? {
        guard case let .remote(vaultID) = book.source else { return nil }
        guard let account = book.store.replicaAccount, let row = books.book(vaultID: vaultID.uuidString.lowercased()),
              row.accountKey == account else { throw ProjectError(L("sync.unsent.moved")) }
        return (account, vaultID)
    }

    /// A comment on a bound book as a text to queue (nil: a local book).
    func unsentComment(_ path: String, op: String, args: [(String, JV)], in book: ProjectBook) throws -> UnsentOp? {
        guard let (account, vaultID) = try unsentHome(book) else { return nil }
        guard let id = noteID(path, in: book) else { throw ProjectError(L("projects.error.note_not_found", path), code: "not_found") }
        func arg(_ k: String) -> String? { args.first { $0.0 == k }?.1.s.str }
        return UnsentOp(kind: .comment, account: account, vaultID: vaultID, note: id, path: path, op: op,
                        args: .obj(pairs: args.map { (GS($0.0), $0.1) }), text: arg("body") ?? "", re: arg("re"),
                        wikiLinks: preferences.linkFormat == .wiki)
    }

    /// A captured issue on a bound book as a text to queue.
    func unsentIssue(_ line: String, args: JV, in book: ProjectBook) throws -> UnsentOp? {
        guard let (account, vaultID) = try unsentHome(book) else { return nil }
        return UnsentOp(kind: .issue, account: account, vaultID: vaultID, op: "issue.create", args: args, text: line,
                        wikiLinks: preferences.linkFormat == .wiki)
    }

    // MARK: Traces

    var deviceTraces: DeviceTraces { DeviceTraces(layouts: layoutStore, memory: bookMemory, recents: inicioRecents, defaults: .standard) }

    /// Titles and paths of these books leave every window: histories,
    /// layouts, last notes, recents, and what is on screen. `removed`: the
    /// server book whose row is gone from the list already.
    func forgetTraces(_ ids: Set<String>, removed: UUID? = nil) {
        guard !ids.isEmpty else { return }
        deviceTraces.forget(ids)
        forgetMirrors(ids)
        for w in AppWindows.shared.all {
            if w.holdsStuckText { continue }
            for id in ids { w.dropNavHistory(book: id) }
            w.closeIfOpen(ids, removed: removed)
            w.closeCrossBookPanes(of: ids)
            w.syncCrossBookPanes()
            let cache = w.inicio.cache
            Task { for id in ids { await cache.invalidate(id) } }
            if w.inicioVisible { w.reloadInicio(); w.loadInicioToday(soon: true) }
        }
        // a window may have saved its layout while it closed
        deviceTraces.forget(ids)
        AttachmentCenter.shared.purge()
        FaviconCenter.shared.purge()
        Task { await FaviconStore.shared.clear() }
        AppWindows.shared.primary?.reminders.replanSoon()
    }

    /// A text that could not be written anywhere is only on this window's
    /// screen: nothing closes it.
    var holdsStuckText: Bool { p2Models.values.contains { $0.heldStuck && !$0.held.isEmpty } }

    /// The window shows one of these books: its notes leave the screen and
    /// the book says why it cannot be opened.
    private func closeIfOpen(_ ids: Set<String>, removed: UUID?) {
        let book = openBook
        let gone = removed != nil && selectedRemoteVaultID == removed
        guard gone || (book?.kind == .bound && ids.contains(book?.id ?? "")) else { return }
        selectedRemoteNoteID = nil
        remoteVaultsStore.closeOpenNote()
        remoteEditor.reset()
        remoteVaultsStore.clear()
        explorer.reset()
        sync.openEditor = nil
        if gone { selectedRemoteVaultID = nil }
        restoreLayout(for: book)
    }

    func bookIDs(of key: AccountKey) -> Set<String> { Set(books.books.filter { $0.accountKey == key }.map(\.id)) }

    /// Start: books and accounts that left while the app was closed.
    func sweepTraces() {
        guard books.isWhole, accounts.isWhole else { return }
        deviceTraces.sweep(listed: Set(books.books.filter { b in b.accountKey.map { accounts.account($0) != nil } ?? true }.map(\.id)))
        FollowedHosts.shared.sweep(listed: Set(accounts.accounts.map(\.key)))
        // Books that left while their texts did not (the app quit in between).
        let store = remoteVaultsStore.replicaStore ?? .shared
        // One that cannot be read has nothing to offer: the list has it.
        let dark = Set(knownAccounts().flatMap { store.unread(account: $0) }.compactMap(\.replicaKey))
        let left = LeftBehind.places(replicas: store.summaries().map(\.key).filter { !dark.contains($0) }, ops: unsent.items, drafts: drafts(), books: books.books)
        for p in left {
            purgeOffline(account: p.account, vaultID: p.vaultID, reason: .accessRevoked, why: L("sync.purge.left_behind", accountDisplay(p.account)), atStart: true)
        }
    }

    /// Accounts listed here, and those that left texts behind.
    func knownAccounts() -> [AccountKey] {
        let store = remoteVaultsStore.replicaStore ?? .shared
        return Set(accounts.accounts.map(\.key) + unsent.items.map(\.account) + store.recovered().map(\.account)).union(store.owners())
            .sorted { $0.description < $1.description }
    }

    /// Comments being written, of every account this device knows.
    func drafts() -> [(AccountKey, NoteStateStore.Draft)] {
        knownAccounts().flatMap { a in NoteStateStore.shared.drafts(account: a).map { (a, $0) } }
    }

    // MARK: Leaving

    /// Every live conversation of the account stores its draft and forgets
    /// it, and every live session ends: nothing writes back after a wipe.
    func letGo(account: AccountKey, vaultID: UUID?) {
        let vault = vaultID?.uuidString.lowercased()
        for w in AppWindows.shared.all {
            for c in w.allConversations where c.key?.account == account && (vault == nil || c.key?.book == vault) {
                c.flush()
                c.forget()
            }
            for s in [w.remoteVaultsStore] + Array(w.foreignStores.values) { s.letGo(account: account, vaultID: vaultID) }
        }
    }

    /// Texts of the account (or of one book) the server does not have.
    func unsentTexts(_ key: AccountKey, vaultID: UUID? = nil) -> Int { unsentCounts(key, vaultID: vaultID).total }

    func unsentCounts(_ key: AccountKey, vaultID: UUID? = nil) -> UnsentCount {
        let vault = vaultID?.uuidString.lowercased()
        var notes = Set((remoteVaultsStore.replicaStore?.pending(account: key, vaultID: vaultID) ?? []).map(\.key))
        for w in AppWindows.shared.all {
            // a draft typed a moment ago counts too
            for c in w.allConversations where c.key?.account == key && (vault == nil || c.key?.book == vault) { c.flush() }
            for s in [w.remoteVaultsStore] + Array(w.foreignStores.values) { notes.formUnion(s.unsentSessions(account: key, vaultID: vaultID)) }
        }
        let store = remoteVaultsStore.replicaStore
        // Out of sight, and unsent all the same.
        let withheld = store?.withheldCount(account: key, vaultID: vaultID) ?? 0
        var n = UnsentCount(notes: notes.count + withheld, ops: unsent.items(key, vault: vaultID), copies: store?.recovered(account: key, vaultID: vaultID) ?? [],
                           others: NoteStateStore.shared.drafts(account: key, vault: vaultID).count + (store?.strangers(account: key, vaultID: vaultID).count ?? 0)
                               + heldViews(key, vaultID: vaultID).reduce(0) { $0 + $1.held.count })
        n.withheld = withheld
        return n
    }

    /// "Tirar da lista" (and a book deleted on the server): the row first,
    /// then its copies, with unsent texts offered. What is withheld is never
    /// offered, so without `anyway` the person is asked first (false).
    @discardableResult
    func removeBook(_ book: Book, anyway: Bool = false) -> Bool {
        if !anyway, asksWithheld(book, unlinks: false) { return false }
        guard books.remove(book.id) else { return registryRefused(book.id) }
        if let key = book.accountKey, let vault = book.vaultUUID {
            purgeOffline(account: key, vaultID: vault, reason: .accessRevoked, why: L("books.manage.removed_why", book.name))
        } else if let path = book.path {
            let folder = URL(fileURLWithPath: path).standardizedFileURL.path
            for w in AppWindows.shared.all {
                for c in w.allConversations where c.key?.account == nil && c.key?.book == folder { c.flush(); c.forget() }
            }
            // the folder stays on disk, and so do its drafts
            NoteStateStore.shared.keepDrafts(localBook: folder)
        }
        sync.forgetBook(book.id)
        forgetTraces([book.id], removed: book.vaultUUID)
        return true
    }

    /// "Desligar": the book is a local folder again. Asks as `removeBook`.
    @discardableResult
    func unlinkBook(_ book: Book, anyway: Bool = false) -> Bool {
        if !anyway, asksWithheld(book, unlinks: true) { return false }
        guard books.unlink(book.id) else { return registryRefused(book.id) }
        if let key = book.accountKey, let vault = book.vaultUUID {
            purgeOffline(account: key, vaultID: vault, reason: .accessRevoked, why: L("books.manage.unlinked_why", book.name))
        }
        sync.forgetBook(book.id)
        let showing = AppWindows.shared.all.filter { $0.selectedRemoteVaultID != nil && $0.selectedRemoteVaultID == book.vaultUUID }
        forgetTraces([book.id], removed: book.vaultUUID)
        // the folder opens again, as the local book it is now
        if let local = books.book(book.id) { for w in showing { Task { await w.selectBook(local, markOpened: false) } } }
        return true
    }

    /// Unsent edits of the book that wait for the server's answer.
    func bookWithheld(_ book: Book) -> Int {
        guard let key = book.accountKey, let vault = book.vaultUUID else { return 0 }
        return remoteVaultsStore.replicaStore?.withheldCount(account: key, vaultID: vault) ?? 0
    }

    private func asksWithheld(_ book: Book, unlinks: Bool) -> Bool {
        let n = bookWithheld(book)
        guard n > 0 else { return false }
        let prompt = BookLeavePrompt(book: book, unlinks: unlinks, count: n)
        // once the sheet or the panel it came from is off the screen
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.bookLeavePrompt = prompt
        }
        return true
    }

    /// Of a signed-out account no server can say anything.
    func withheldHint(_ key: AccountKey?) -> String {
        guard let key, !accounts.state(key).isSignedIn else { return "" }
        return " " + L("account.withheld.sign_in")
    }

    @discardableResult
    func registryRefused(_ bookID: String? = nil) -> Bool {
        let kept = bookID.flatMap { books.keptElsewhereReason($0) }
        showToast(books.readOnlyReason ?? kept ?? L("books.registry.not_saved"), tone: .error)
        return false
    }

    /// "Trocar servidor": texts of the current account would stay behind,
    /// so they go (or are discarded) first. What is withheld can do neither,
    /// and a server that is gone never answers about it: with `anyway` it
    /// stays on this device under the old account, and is back if the book
    /// is. False: the person is asked first.
    @discardableResult
    func switchServer(_ bookID: String, to key: AccountKey, anyway: Bool = false) async -> Bool {
        if let book = books.book(bookID), let from = book.accountKey, let vault = book.vaultUUID {
            let withheld = remoteVaultsStore.replicaStore?.withheldCount(account: from, vaultID: vault) ?? 0
            if unsentTexts(from, vaultID: vault) > withheld {
                showToast(L("sync.switch.unsent"), tone: .warning)
                return true
            }
            if withheld > 0, !anyway {
                let prompt = SwitchPrompt(bookID: bookID, to: key, count: withheld)
                // once the menu or the sheet it came from is off the screen
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(400))
                    self?.switchPrompt = prompt
                }
                return false
            }
        }
        await sync.switchServer(bookID, to: key)
        for w in AppWindows.shared.all {
            w.closeCrossBookPanes(of: [bookID])
            w.syncCrossBookPanes()
        }
        for w in AppWindows.shared.all where w.openBook?.id == bookID {
            if let book = books.book(bookID) { await w.selectBook(book, markOpened: false, explore: false) }
        }
        return true
    }
}

/// A book leaves the list, or its server, with edits the server has not
/// answered about: they would be erased.
struct BookLeavePrompt: Identifiable, Equatable {
    let id = UUID()
    let book: Book
    let unlinks: Bool
    let count: Int
}

/// "Trocar servidor" of a book with edits the old server has not answered
/// about.
struct SwitchPrompt: Identifiable, Equatable {
    let id = UUID()
    let bookID: String
    let to: AccountKey
    let count: Int
}
