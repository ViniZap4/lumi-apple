import SwiftUI
import LumiKit
import LumiUI

/// "Textos não enviados" (palette, status line, toasts): a view over the
/// panes, like Settings, so it opens with any book or none. Discarding and
/// exporting act on what every window shows.
extension AppState {
    func openUnsentList() {
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        if bookSwitcher != nil { closeBookSwitcher(restore: false) }
        showSettings = false
        resignTextResponder()
        keymap.reset()
        let m = UnsentListModel(actions: .init(
            retry: { [weak self] op in Task { await self?.unsent.retry(op.id); self?.reloadUnsentList() } },
            discard: { [weak self] e in self?.discardUnsent(e) },
            export: { [weak self] c in
                guard let self else { return }
                self.exportRecovered([c])
                self.recoveredChanged()
            },
            open: { [weak self] e in self?.openUnsent(e) },
            erase: { [weak self] key in
                guard let self else { return }
                self.eraseTexts(key)
                self.reloadUnsentList()
            },
            exportAll: { [weak self] key in
                guard let self else { return }
                self.exportUnsent(key)
                self.reloadUnsentList()
            },
            close: { [weak self] in self?.closeUnsentList() }))
        withMotion(.standard) { unsentList = m }
        reloadUnsentList()
    }

    func closeUnsentList() { withMotion(.fast) { unsentList = nil } }

    func reloadUnsentList() {
        guard let m = unsentList else { return }
        for w in AppWindows.shared.all { for c in w.allConversations { c.flush() } }
        let store = remoteVaultsStore.replicaStore ?? .shared
        // before the copies: one that reads again becomes a copy
        let unread = knownAccounts().flatMap { store.unread(account: $0) }
        m.show(UnsentList(ops: unsent.items, copies: store.recovered(), notes: store.pending(), drafts: drafts(), draftsOnDisk: NoteStateStore.shared.draftCount(),
                          unread: unread, withheld: Dictionary(uniqueKeysWithValues: knownAccounts().map { ($0, store.withheldCount(account: $0)) }),
                          signedIn: Set(accounts.accounts.map(\.key).filter { accounts.state($0).isSignedIn }), books: books.books))
    }

    /// Texts of signed-in accounts that wait or were refused (status line).
    var unsentShown: (count: Int, refused: Bool) {
        let mine = unsent.items.filter { accounts.state($0.account).isSignedIn }
        let copies = remoteVaultsStore.recoveredNotes
        return (mine.count + copies.count, mine.contains { $0.refused != nil } || !copies.isEmpty)
    }

    var unsentListAction: ShellToast.Action {
        ShellToast.Action(title: L("sync.list.see")) { (AppWindows.shared.front ?? AppWindows.shared.primary)?.openUnsentList() }
    }

    private func recoveredChanged() {
        for w in AppWindows.shared.all { w.remoteVaultsStore.reloadRecovered() }
        reloadUnsentList()
    }

    /// A note changed id and an unsent text could not go with it: no longer
    /// "Pendente", but counted and listed in every window, and said once.
    func tellTextsSetAside(by store: RemoteVaultsStore) {
        store.onReplicasMoved = { for w in AppWindows.shared.all { w.refreshPendingReplicas() } }
        store.onTextsSetAside = { [weak self] _ in
            for w in AppWindows.shared.all {
                w.remoteVaultsStore.reloadRecovered()
                w.refreshPendingReplicas()
                w.reloadUnsentList()
            }
            guard let self else { return }
            (AppWindows.shared.front ?? self).showToast(L("sync.aside.notice"), tone: .warning, action: self.unsentListAction)
        }
    }

    private func discardUnsent(_ e: UnsentEntry) {
        switch e.item {
        case let .op(op): unsent.discard(op.id)
        case let .copy(c): discardRecovered([c])
        case let .draft(d, account):
            let vault = d.vaultID.uuidString.lowercased()
            for w in AppWindows.shared.all {
                for c in w.allConversations where c.key?.account == account && c.key?.book == vault && c.key?.note == d.state.path { c.discardDraft() }
            }
            NoteStateStore.shared.remove(d)
        case let .unread(u): (remoteVaultsStore.replicaStore ?? .shared).discard(u)
        case let .note(k, _): (remoteVaultsStore.replicaStore ?? .shared).delete(k)
        }
        recoveredChanged()
    }

    private func openUnsent(_ e: UnsentEntry) {
        guard let id = e.bookID, let book = books.book(id) else { return }
        closeUnsentList()
        if let path = e.path, !path.isEmpty {
            openNoteInOwnBook(id, path: path)
        } else {
            Task { await selectBook(book) }
        }
    }

    /// Its keys; `:` and `?` stay the shell's, nothing else reaches the
    /// panes behind it.
    func handleUnsentListKey(_ k: KeyStroke) -> Bool {
        guard let m = unsentList, !k.command else { return false }
        let key: String
        switch k.special {
        case .escape: key = "Escape"
        case .enter: key = "Enter"
        case .down: key = "Down"
        case .up: key = "Up"
        case .some: return true
        case nil: key = k.control ? "" : k.chars ?? ""
        }
        if m.key(key, held: k.isRepeat) { return true }
        switch key {
        case ":": openPalette(commands: true)
        case "?": showHelp = true
        case "f": startHints()
        default: break
        }
        return true
    }

    static var unsentLegend: [LegendItem] {
        [LegendItem("j k", L("sync.list.key_move")), LegendItem("⏎", L("sync.list.open"), .keys("⏎")), LegendItem("r", L("note.sheet.retry"), .keys("r")),
         LegendItem("d", L("note.sheet.discard"), .keys("d")), LegendItem("e", L("sync.list.key_export"), .keys("e")), LegendItem("Esc q", L("sync.list.close"), .keys("q"))]
    }
}
