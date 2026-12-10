import Foundation
import LumiKit

// The open book's settings (SPEC-TEMPLATES §3, SPEC-PROJECTS §2.1,
// SPEC-DATES §5): one copy per window, refreshed when a book opens, when
// the feed says a bound book's settings changed, and after a save.
extension AppState {
    /// Re-read the open book's settings (local file or server).
    func refreshBookSettings() {
        guard let book = openBook else {
            bookSettings = BookDateSettings()
            return
        }
        switch explorer.source {
        case let .local(root):
            applyBookSettings(BookDateSettings.load(root: root))
        case let .remote(vaultID):
            guard let key = book.accountKey, let client = accounts.client(for: key) else { return }
            let id = book.id
            Task { [weak self] in
                guard let s = try? await client.bookSettings(vaultID: vaultID) else { return }
                guard let self, self.openBook?.id == id else { return }
                self.applyBookSettings(s)
            }
        case .none:
            bookSettings = BookDateSettings()
        }
    }

    func applyBookSettings(_ s: BookDateSettings) {
        let statusesChanged = s.taskStatuses != bookSettings.taskStatuses
        let typesChanged = s.projects2.types != bookSettings.projects2.types
        bookSettings = s
        if statusesChanged { statusRegistryVersion += 1 }
        // Issue types tone the kind index of a bound book's note list.
        if typesChanged { learnRemoteMeta(remoteVaultsStore.notes) }
    }

    /// Feed hook: `vault.updated` with `settings`.
    func installBookSettingsFeed() {
        sync.onSettingsChanged = { [weak self] book in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A cross-book pane's book: its registry follows too.
                if self.openBook?.id != book.id {
                    if self.noteLayout.foreignBooks.contains(book.id) { await self.foreignNotes.refreshSettings(book.id) }
                    return
                }
                self.refreshBookSettings()
            }
        }
    }
}
