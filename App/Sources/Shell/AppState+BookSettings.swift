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
            bookSettingsBook = nil
            return
        }
        // Another book's settings never stand in for this one's.
        if bookSettingsBook != book.id {
            bookSettingsBook = nil
            if bookSettings != BookDateSettings() { bookSettings = BookDateSettings() }
        }
        switch explorer.source {
        case let .local(root):
            if let s = try? BookDateSettings.read(root: root) { applyBookSettings(s, for: book.id) }
        case let .remote(vaultID):
            guard let key = book.accountKey, let client = accounts.client(for: key) else { return }
            let id = book.id
            Task { [weak self] in
                guard let s = try? await client.bookSettings(vaultID: vaultID) else { return }
                self?.applyBookSettings(s, for: id)
            }
        case .none:
            bookSettings = BookDateSettings()
            bookSettingsBook = nil
        }
    }

    /// The open book's settings were read: only then may they be edited.
    var bookSettingsRead: Bool { openBook != nil && bookSettingsBook == openBook?.id }

    /// Take settings read for `book`; a late answer of another book is dropped.
    func applyBookSettings(_ s: BookDateSettings, for book: String?) {
        guard let book, openBook?.id == book else { return }
        bookSettingsBook = book
        let statusesChanged = s.taskStatuses != bookSettings.taskStatuses
        let typesChanged = s.projects2.types != bookSettings.projects2.types
        bookSettings = s
        if statusesChanged { statusRegistryVersion += 1 }
        // Issue types tone the kind index of a bound book's note list.
        if typesChanged { learnRemoteMeta(remoteVaultsStore.notes) }
    }

    // MARK: Forms (Pastas, Tarefas, Calendário)

    /// A fresh read of the open book's settings for a form. Throws when
    /// they could not be read: the form then stays closed.
    func readOpenBookSettings() async throws -> BookDateSettings {
        guard let id = openBook?.id else { throw BookSettingsFileError.otherBook }
        let s: BookDateSettings
        switch explorer.source {
        case let .local(root): s = try BookDateSettings.read(root: root)
        case let .remote(vault): s = try await remoteVaultsStore.apiClient.bookSettings(vaultID: vault)
        case .none: throw BookSettingsFileError.unreadable
        }
        applyBookSettings(s, for: id)
        return s
    }

    /// Save one part of the settings `form` read (`BookFormGate.save`:
    /// refused for another book, or when the part changed since).
    func writeBookSettings(_ part: BookSettingsPart, form: BookFormGate, origins: [Int?]? = nil,
                           _ edit: @Sendable (inout BookDateSettings) -> Void) async throws -> BookDateSettings {
        guard let place = bookSettingsPlace else { throw BookSettingsFileError.unreadable }
        let s = try await form.save(part, open: openBook?.id, in: place, origins: origins, edit)
        applyBookSettings(s, for: form.book)
        return s
    }

    /// Where the open book keeps its settings.
    var bookSettingsPlace: BookSettingsPlace? {
        switch explorer.source {
        case let .local(root): return .local(root)
        case let .remote(vault): return .remote(remoteVaultsStore.apiClient.bookSettingsRemote(vaultID: vault))
        case .none: return nil
        }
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
