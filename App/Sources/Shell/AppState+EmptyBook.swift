import Foundation
import LumiKit

// "No dead ends" (SPEC-PARTE2 §2, HOME2): the open book never sits blank.
// Every path that leaves the book with nothing in view — opening it on
// nothing, closing the last note or pane (`q`, `⌃w q`, `:q`), a note
// deleted or renamed (here or outside), a deep link / Início item /
// cross-book hand-off whose note is gone, closing the agenda, a server
// book that finished loading — ends with the floating explorer up at the
// right folder. One guard (`EmptyBookGuard`, LumiKit) watches the shell's
// snapshot instead of each path remembering to do it.

extension AppState {
    /// What the shell shows of the open book now.
    var emptyBookSnapshot: EmptyBookSnapshot {
        EmptyBookSnapshot(
            bookID: openBook?.id,
            inicio: inicio.shown,
            noteOpen: isNoteOpen,
            surface: paneSurface(primaryLeaf) != nil,
            available: openBookAvailable,
            loading: bookLoading != nil && bookLoading == openBook?.id,
            explorerShown: showFloatingExplorer,
            modal: showPalette || showHelp || templatePicker != nil || projectSheet != nil || projectPicker != nil
                || hintSession != nil || showSettings || showBookSettings || showAddServer || showNewBook
                || showManageBooks || showLinkFolder
        )
    }

    /// The open book can show something (RootView's "indisponível" rule).
    var openBookAvailable: Bool {
        if selectedVaultID != nil { return session != nil }
        if let remote = selectedRemoteVaultID { return remoteVaultsStore.vaults.contains { $0.id == remote } }
        return false
    }

    /// Feed the guard; bring the explorer up when the book arrived at
    /// showing nothing.
    func settleEmptyBook() {
        guard case let .explore(reason) = emptyBookGuard.step(emptyBookSnapshot), let book = openBook else { return }
        switch reason {
        case .closed:
            // The closed note's row is already selected (closeNote).
            openFloatingExplorer(level: .files)
        case .entered:
            exploreEmptyBook(book)
        }
        // The explorer is up now: tell the guard (no second arrival).
        _ = emptyBookGuard.step(emptyBookSnapshot)
    }

    /// The explorer where "Ao abrir um livro" points when no note is going
    /// to open: the last note's folder with it selected (`last_folder`),
    /// else the root. `last_note` lands here only when its note could
    /// not open, so it falls back to the root (SPEC-PARTE2 §2).
    func exploreEmptyBook(_ book: Book) {
        guard explorer.source != .none else {
            openFloatingExplorer(level: .books)
            return
        }
        let last = bookMemory.lastNote(forBook: book.id)
        let target = bookOpenOverride ?? preferences.onBookOpen
        switch BookOpenPlan.resolve(target, lastNote: last, exists: { self.noteExists($0) }).exploring {
        case let .explore(dir, select):
            if let select { explorer.revealPath(select) } else { explorer.nav.goTo(dir); explorer.nav.top() }
        case .note:
            break
        }
        openFloatingExplorer(level: .files)
    }
}
