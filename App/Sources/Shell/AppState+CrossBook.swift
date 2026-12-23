import Foundation
import SwiftUI
import LumiKit
import LumiUI

// MARK: - Cross-book panes (SPEC-PARTE2 §3.1, owner 2026-12-03)
//
// A pane can hold a note of another book the user can open (any account
// on this device); the open book does not change. Everything inside such
// a pane uses the pane's book: its folder (local) or its account's store
// and live sessions (server), its read-only rule, link resolution, hover
// cards and transclusions. The primary pane is always the open book's.
// Other books' note lists load on demand, live in memory only and go
// with the last pane that needed them (LGPD). Port of web 2845fb0.

/// Where a pane's note lives.
enum PaneNoteSource: Sendable {
    case local(root: URL)
    case remote(vault: UUID, store: RemoteVaultsStore)

    var localRoot: URL? {
        if case let .local(root) = self { return root }
        return nil
    }

    var remoteStore: RemoteVaultsStore? {
        if case let .remote(_, store) = self { return store }
        return nil
    }

    /// The server row of `path` (a path or a note id).
    @MainActor func row(_ path: String) -> RemoteNote? {
        remoteStore?.notes.first { $0.path == path || $0.id == path }
    }
}

extension AppState {
    // MARK: Which book a pane shows

    /// The other book pane `leaf` shows (nil: the open book).
    func paneBookID(_ leaf: PaneLeafID?) -> String? {
        guard let leaf, let b = noteLayout.book(leaf), b != openBook?.id else { return nil }
        return b
    }

    /// The registry row of a cross-book pane's book.
    func paneBook(_ leaf: PaneLeafID?) -> Book? { paneBookID(leaf).flatMap { books.book($0) } }

    func isCrossBook(_ leaf: PaneLeafID?) -> Bool { paneBookID(leaf) != nil }

    /// Where pane `leaf`'s note lives: the open book, or its own book.
    func paneSource(_ leaf: PaneLeafID?) -> PaneNoteSource? {
        if let b = paneBookID(leaf) { return foreignSource(b) }
        switch explorer.source {
        case let .local(root): return .local(root: root)
        case let .remote(vault): return .remote(vault: vault, store: remoteVaultsStore)
        case .none: return nil
        }
    }

    /// Another book's folder (local) or account store (server), opened
    /// on first use.
    func foreignSource(_ bookID: String) -> PaneNoteSource? {
        guard let book = books.book(bookID) else { return nil }
        switch book.kind {
        case .local:
            if let s = foreignSessions[bookID] { return .local(root: s.rootURL) }
            guard let s = VaultSession.open(book: book, bookmark: books.bookmarks.bookmark(for: book.id)) else { return nil }
            foreignSessions[bookID] = s
            // Edits made outside the app reach the pane (SPEC-PARTE2 §3.1).
            watchForeignBook(bookID, root: s.rootURL)
            return .local(root: s.rootURL)
        case .bound:
            guard let vault = book.vaultUUID, let store = foreignStore(book) else { return nil }
            return .remote(vault: vault, store: store)
        }
    }

    /// A store for a server book shown in a cross-book pane, through the
    /// book's own account (never the open book's).
    private func foreignStore(_ book: Book) -> RemoteVaultsStore? {
        if let s = foreignStores[book.id] { return s }
        guard let key = book.accountKey, accounts.state(key).isSignedIn, let client = accounts.client(for: key) else { return nil }
        let s = RemoteVaultsStore(client: client)
        s.replicaStore = remoteVaultsStore.replicaStore
        s.makeConnector = remoteVaultsStore.makeConnector
        s.setClient(client, account: key)
        hidesWaiting(in: s)
        tellTextsSetAside(by: s)
        foreignStores[book.id] = s
        return s
    }

    /// The key a pane's local buffer is pooled under (and its
    /// transclusion key): the path in the open book, the book + path in
    /// a cross-book pane (two books may share a path).
    func paneDocKey(_ path: String, leaf: PaneLeafID?) -> String {
        paneBookID(leaf).map { CrossBookKey.make(book: $0, path: path) } ?? path
    }

    /// The transclusion host of a pane's note.
    func paneEmbedHost(_ path: String, leaf: PaneLeafID?) -> String { paneDocKey(path, leaf: leaf) }

    /// Notes pane `leaf` resolves its links in.
    var paneScope: PaneBookScope {
        PaneBookScope(homeNotes: linkNotes) { [foreignNotes] in foreignNotes.notes($0) }
    }

    func linkNotes(for leaf: PaneLeafID?) -> [ExplorerNote] {
        guard let b = paneBookID(leaf) else { return linkNotes }
        return foreignNotes.notes(b)
    }

    /// The store whose pool holds live session `s` (the open book's, or
    /// a cross-book pane's account store).
    func storeHolding(_ s: OpenNoteSession) -> RemoteVaultsStore? {
        for store in [remoteVaultsStore] + Array(foreignStores.values)
        where store.pooledSession(vaultID: s.vaultID, noteID: s.noteID) === s {
            return store
        }
        return nil
    }

    // MARK: The pane's book rules

    /// Capability check in book `bookID` (nil: the open book). Local
    /// books can do everything; server books match that account's role,
    /// and a mirror book is read-only.
    func can(_ capability: String, inBook bookID: String?) -> Bool {
        guard let bookID, bookID != openBook?.id else { return can(capability) }
        guard let book = books.book(bookID) else { return false }
        if book.kind == .local { return true }
        guard let store = foreignStores[bookID] else { return false }
        if store.selectedVaultIsMirror, capability.hasPrefix("note."), capability != "note.read" { return false }
        guard let user = book.account, let caps = store.capabilities(forUsername: user) else { return false }
        return NoteCapability.grants(caps, capability)
    }

    /// Who the pane's live session announces (that book's account).
    func paneAwarenessUser(_ leaf: PaneLeafID?) -> AwarenessUser? {
        guard let book = paneBook(leaf) else { return awarenessUser }
        guard let key = book.accountKey, let a = accounts.accounts.first(where: { $0.key == key }) else { return nil }
        return AwarenessUser(username: a.username, displayName: a.displayName, userID: a.userID)
    }

    // MARK: Other books' note lists

    /// Fetch book `bookID`'s whole note list (ForeignNoteLists' loader).
    func fetchForeignNotes(_ bookID: String) async throws -> [ExplorerNote] {
        switch foreignSource(bookID) {
        case let .local(root)?:
            return await Task.detached(priority: .utility) { LocalScan.run(root: root).notes }.value
        case let .remote(vault, store)?:
            let rows = try await store.loadForPane(vaultID: vault)
            return rows.filter { $0.vaultID == vault }.map {
                ExplorerNote(id: $0.id, path: $0.path, title: $0.title, updatedAt: $0.updatedAt)
            }
        case nil:
            throw CocoaError(.fileReadNoPermission)
        }
    }

    /// Fetch book `bookID`'s settings (its status registry above all):
    /// `.lumi/book.yaml` for a folder, the server's book settings through
    /// that book's own account.
    func fetchForeignSettings(_ bookID: String) async throws -> BookDateSettings {
        guard let book = books.book(bookID) else { throw CocoaError(.fileNoSuchFile) }
        switch foreignSource(bookID) {
        case let .local(root)?:
            return await Task.detached(priority: .utility) { BookDateSettings.load(root: root) }.value
        case .remote?:
            guard let vault = book.vaultUUID, let key = book.accountKey, let client = accounts.client(for: key) else {
                throw CocoaError(.fileReadNoPermission)
            }
            return try await client.bookSettings(vaultID: vault)
        case nil:
            throw CocoaError(.fileReadNoPermission)
        }
    }

    /// The settings of pane `leaf`'s book when it is another book (nil:
    /// the open book — callers use `bookSettings`). Until that book's
    /// settings load, its defaults (never the open book's registry).
    func paneBookSettings(_ leaf: PaneLeafID?) -> BookDateSettings? {
        guard let b = paneBookID(leaf) else { return nil }
        return foreignNotes.bookSettings(b) ?? BookDateSettings()
    }

    /// The status registry a pane's reader draws with (nil: the open
    /// book's, `OpsLive.activeStatuses`).
    func paneStatuses(_ leaf: PaneLeafID?) -> [TaskStatus]? {
        guard let b = paneBookID(leaf) else { return nil }
        return foreignNotes.statuses(b) ?? StatusSet.default.list
    }

    /// Keep the cross-book panes' books in step with the layout: lists
    /// load for new books, panes of books gone from this device (or of a
    /// signed-out account) and panes whose note is gone close, and books
    /// no pane needs are dropped (lists, sessions, folder scopes).
    func syncCrossBookPanes() {
        let need = Set(noteLayout.foreignBooks.filter { $0 != openBook?.id })
        pruneCrossBookPanes()
        let still = Set(noteLayout.foreignBooks.filter { $0 != openBook?.id })
        for b in still {
            let l = foreignNotes.get(b)
            guard !l.loaded, !l.loading, l.error == nil else { continue }
            Task { @MainActor [weak self] in
                await self?.foreignNotes.ensure(b)
                self?.pruneCrossBookPanes()
            }
        }
        if !holdsStuckText { dropUnneededBooks(keep: still.intersection(need)) }
    }

    /// Close cross-book panes whose book left the device / account signed
    /// out, or whose note is gone from that book's (loaded) list.
    func pruneCrossBookPanes() {
        guard !noteLayout.foreignBooks.isEmpty, !holdsStuckText else { return }
        let gone = noteLayout.pruneForeign { [self] b, path in
            guard let book = books.book(b) else { return false }
            if let key = book.accountKey, !accounts.state(key).isSignedIn || sync.revoked.contains(b) { return false }
            return foreignNotes.contains(path, in: b)
        }
        guard !gone.isEmpty else { return }
        for id in gone { forgetCrossBookPane(id) }
        if let id = openBook?.id { layoutStore.save(noteLayout, forBook: id) }
    }

    /// Close the panes other books lend this window: their sessions ended,
    /// and the book may still be in the list (now local, or on another server).
    func closeCrossBookPanes(of ids: Set<String>) {
        let mine = ids.filter { $0 != openBook?.id }
        let gone = noteLayout.pruneForeign { b, _ in !mine.contains(b) }
        for id in gone { forgetCrossBookPane(id) }
        if !gone.isEmpty, let id = openBook?.id { layoutStore.save(noteLayout, forBook: id) }
        dropUnneededBooks(keep: Set(noteLayout.foreignBooks).subtracting(mine))
    }

    private func dropUnneededBooks(keep: Set<String>) {
        foreignNotes.retain(keep)
        for (b, s) in foreignStores where !keep.contains(b) {
            s.destroyAllSessions()
            foreignStores[b] = nil
        }
        for (b, s) in foreignSessions where !keep.contains(b) {
            stopWatchingForeignBook(b)
            s.close()
            foreignSessions[b] = nil
        }
        for key in localDocs.keys {
            if let k = CrossBookKey.parse(key), !keep.contains(k.book) { localDocs.clear { $0 == key } }
        }
    }

    private func forgetCrossBookPane(_ id: PaneLeafID) {
        paneEditors[id] = nil
        paneReaders[id] = nil
        paneGlobalFrames[id] = nil
        if secondaryFocus == id { secondaryFocus = nil }
        for key in fanoutViews.keys where key.hasPrefix("leaf\(id.raw)#") { fanoutViews[key] = nil }
    }

    /// The account feed reported a change in `bookID`: a cross-book pane
    /// of it refreshes its list (and closes when its note is gone).
    func crossBookNotesChanged(_ bookID: String) {
        guard bookID != openBook?.id, noteLayout.foreignBooks.contains(bookID) else { return }
        transclusionsMayHaveChanged()
        Task { @MainActor [weak self] in
            await self?.foreignNotes.refresh(bookID)
            self?.pruneCrossBookPanes()
        }
    }

    // MARK: Opening

    /// Put `path` of book `bookID` in a pane beside `target` (default:
    /// the focused one). A note of the open book is an ordinary split;
    /// with no note open to sit beside, the note's own book opens.
    func openCrossBookBeside(book bookID: String, path: String, axis: SplitAxis = .vertical, target: PaneLeafID? = nil) {
        if bookID == openBook?.id {
            openNoteIn(path, where: axis == .vertical ? .vsplit : .hsplit, from: target ?? focusedLeaf)
            return
        }
        guard books.book(bookID) != nil else {
            showToast(L("panes.toast.book_gone"), tone: .warning)
            return
        }
        guard isNoteOpen else {
            openNoteInOwnBook(bookID, path: path)
            return
        }
        hideInicio()
        splitPane(axis, note: path, view: .reading, target: target ?? focusedLeaf, book: bookID)
    }

    /// Open `path` in book `bookID` as `Enter` would: the app moves to
    /// that book (the primary always shows the open book's note).
    func openNoteInOwnBook(_ bookID: String, path: String) {
        guard let book = books.book(bookID) else {
            showToast(L("panes.toast.book_gone"), tone: .warning)
            return
        }
        Task { @MainActor in
            if openBook?.id == book.id {
                hideInicio()
            } else {
                await selectBook(book, explore: false)
            }
            if !openNote(atPath: path) { showToast(L("panes.toast.note_not_found", NoteTree.stem(path)), tone: .warning) }
        }
    }

    /// A cross-book pane that cannot stay (`⌃w o` on it, the primary
    /// closing with only cross-book panes left): its note opens in its
    /// own book.
    func openCrossBookPaneInOwnBook(_ leaf: PaneLeafID) {
        guard let b = noteLayout.book(leaf), let path = noteLayout.notePath(leaf) else { return }
        openNoteInOwnBook(b, path: path)
    }

    /// The pane's note in its own book (header chip click).
    func revealCrossBookPane(_ leaf: PaneLeafID) { openCrossBookPaneInOwnBook(leaf) }
}
