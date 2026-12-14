import Foundation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// Pane-local back / forward history (SPEC-NAVEGACAO §1). Every pane owns a
// `NavHistory` of the notes it showed; `nav.back` / `nav.forward` re-open
// the neighbour in that pane only. Memory only: a history is a reading log.

extension AppState {
    /// The pane `nav.back` / `nav.forward` act on (the focused one).
    var navLeaf: PaneLeafID { focusedLeaf }

    func navHistory(_ leaf: PaneLeafID) -> NavHistory { paneHistory[leaf] ?? NavHistory() }

    // MARK: Recording

    /// A pane now shows `path` in `view`: a new place pushes an entry, the
    /// same place with another view only updates its mode (§1.1).
    func recordNav(_ leaf: PaneLeafID, path: String, view: NoteViewMode) {
        let book = paneBookID(leaf) ?? openBook?.id
        var h = paneHistory[leaf] ?? NavHistory()
        if let cur = h.current, cur.book == book, cur.target == path {
            if cur.mode != view.rawValue { h.setMode(view.rawValue); paneHistory[leaf] = h }
            return
        }
        if let vm = p2Models[leaf], h.current?.target == vm.scope { h.setProject(vm.navState) }
        h.push(NavEntry(book: book, target: path, title: NoteTree.stem(path), mode: view.rawValue))
        paneHistory[leaf] = h
    }

    /// Remember where the pane is before it leaves (reader scroll).
    private func saveNavPosition(_ leaf: PaneLeafID) {
        p2StateChanged(leaf)
        guard var h = paneHistory[leaf], h.current != nil else { return }
        #if canImport(AppKit)
        if leaf == primaryLeaf, surface == .reader, let sv = readCoordinator.scrollView, let doc = sv.documentView {
            let room = max(1, doc.frame.height - sv.contentView.bounds.height)
            h.updateCurrent(scroll: Double(min(1, max(0, sv.contentView.bounds.origin.y / room))))
            paneHistory[leaf] = h
        }
        #endif
    }

    private func restoreNavPosition(_ leaf: PaneLeafID, _ entry: NavEntry) {
        #if canImport(AppKit)
        guard leaf == primaryLeaf, entry.scroll > 0 else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, self.primaryLeaf == leaf, let sv = self.readCoordinator.scrollView, let doc = sv.documentView else { return }
            let room = max(0, doc.frame.height - sv.contentView.bounds.height)
            sv.contentView.scroll(to: NSPoint(x: 0, y: room * entry.scroll))
            sv.reflectScrolledClipView(sv.contentView)
        }
        #endif
    }

    // MARK: Moving

    func navBack() { navMove(-1) }
    func navForward() { navMove(1) }

    func navMove(_ step: Int, leaf: PaneLeafID? = nil) {
        let leaf = leaf ?? navLeaf
        guard var h = paneHistory[leaf] else {
            navEdge(start: step < 0)
            return
        }
        saveNavPosition(leaf)
        h = paneHistory[leaf] ?? h
        var staleSeen = false
        while true {
            let move = step < 0 ? h.back() : h.forward()
            switch move {
            case .edge:
                paneHistory[leaf] = h
                if staleSeen { showToast(L("nav.toast.gone"), tone: .warning) } else { navEdge(start: step < 0) }
                return
            case let .moved(entry):
                // A dead target is skipped, one toast for the whole move.
                let ownBook = entry.book == nil || entry.book == openBook?.id
                let alive = ownBook ? noteExists(entry.target) : (entry.book.map { books.book($0) != nil } ?? false)
                if alive {
                    paneHistory[leaf] = h
                    openNavEntry(entry, in: leaf)
                    if staleSeen { showToast(L("nav.toast.gone"), tone: .warning) }
                    return
                }
                h.markStale(target: entry.target)
                staleSeen = true
            }
        }
    }

    /// Jump straight to entry `index` (the long-press list).
    func navJump(_ index: Int, leaf: PaneLeafID) {
        guard var h = paneHistory[leaf] else { return }
        saveNavPosition(leaf)
        h = paneHistory[leaf] ?? h
        guard let entry = h.jump(to: index) else { return }
        paneHistory[leaf] = h
        openNavEntry(entry, in: leaf)
    }

    private func openNavEntry(_ entry: NavEntry, in leaf: PaneLeafID) {
        navApplying = true
        defer { navApplying = false }
        let sameBook = entry.book == nil || entry.book == openBook?.id
        let view = NoteViewMode(rawValue: entry.mode) ?? .reading
        if leaf == primaryLeaf {
            if sameBook {
                _ = openNote(atPath: entry.target, edit: view.isEditing)
                if view != noteViewMode, !view.isEditing { setNoteViewMode(view) }
            } else if let book = entry.book {
                openNoteInOwnBook(book, path: entry.target)
            }
        } else {
            setPaneNote(leaf, path: entry.target, openBook: sameBook)
        }
        restoreNavPosition(leaf, entry)
    }

    /// "início do histórico" / "fim do histórico" in the margin line (1.2 s).
    private func navEdge(start: Bool) {
        navNotice = start ? L("nav.edge.start") : L("nav.edge.end")
        navNoticeToken &+= 1
        let token = navNoticeToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, self.navNoticeToken == token else { return }
            self.navNotice = nil
        }
    }

    // MARK: Splits and panes (§1.5)

    /// A new pane starts with a copy of the source's history truncated to
    /// its current entry, plus its own target.
    func forkNavHistory(from source: PaneLeafID, to leaf: PaneLeafID, path: String, view: NoteViewMode) {
        paneHistory[leaf] = navHistory(source).forkedForSplit()
        recordNav(leaf, path: path, view: view)
    }

    func dropNavHistory(_ leaf: PaneLeafID) { paneHistory[leaf] = nil }

    /// Sign-out and `vault.revoked` drop the entries of that book at once.
    func dropNavHistory(book: String) {
        for (leaf, var h) in paneHistory {
            h.drop(book: book)
            paneHistory[leaf] = h
        }
    }

    /// Entries for a pane's long-press / right-click list.
    func navListing(_ leaf: PaneLeafID) -> [(index: Int, title: String, symbol: String, current: Bool)] {
        navHistory(leaf).listing.map {
            ($0.index, $0.entry.title, LumiIcon.forPath($0.entry.target).symbolName, $0.isCurrent)
        }
    }
}
