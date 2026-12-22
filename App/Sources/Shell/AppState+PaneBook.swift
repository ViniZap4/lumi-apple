import Foundation
import LumiKit
import LumiUI

// The book a pane's project / table / issue views work on (SPEC-PARTE2
// §3.1, web `usePaneNotes()`): the open book, or a cross-book pane's own
// book — its note list, its folder or its account's store and executor,
// its settings. Everything book-wide the project surfaces read or write
// goes through one of these, so a project note opened beside the open
// book reads (and edits) its own book, never the open one.

/// A book as the project and table views see it.
@MainActor
struct ProjectBook {
    /// The book's id when it is not the open book (nil: the open book).
    let id: String?
    let source: ExplorerModel.Source
    /// The store holding the book's server notes (the open book's, or the
    /// cross-book pane's account store).
    let store: RemoteVaultsStore

    var isForeign: Bool { id != nil }
}

extension AppState {
    /// The open book.
    var openProjectBook: ProjectBook { ProjectBook(id: nil, source: explorer.source, store: remoteVaultsStore) }

    /// The book pane `leaf` shows (a cross-book pane: its own; nil when
    /// that book cannot be reached right now).
    func projectBook(for leaf: PaneLeafID?) -> ProjectBook? { projectBook(id: paneBookID(leaf)) }

    /// Book `id` as the project views see it (nil / the open book's id:
    /// the open book).
    func projectBook(id: String?) -> ProjectBook? {
        guard let b = id, b != openBook?.id else { return openProjectBook }
        switch foreignSource(b) {
        case let .local(root)?:
            return ProjectBook(id: b, source: .local(root: root), store: remoteVaultsStore)
        case let .remote(vault, store)?:
            return ProjectBook(id: b, source: .remote(vaultID: vault), store: store)
        case nil:
            return nil
        }
    }

    // MARK: Book-wide facts

    /// The book's settings (registry, templates, dates).
    func settings(of book: ProjectBook) -> BookDateSettings {
        guard let id = book.id else { return bookSettings }
        return foreignNotes.bookSettings(id) ?? BookDateSettings()
    }

    func name(of book: ProjectBook) -> String {
        guard let id = book.id else { return openBook?.name ?? "" }
        return books.book(id)?.name ?? ""
    }

    /// The executor of the book's account.
    func executor(for book: ProjectBook) -> OpsExecutorClient {
        book.isForeign ? OpsExecutorClient(client: book.store.apiClient) : opsExecutor
    }

    /// The server note id of `path` in the book.
    func noteID(_ path: String, in book: ProjectBook) -> String? {
        guard book.isForeign else { return remoteNoteID(path) }
        return book.store.notes.first(where: { $0.id == path || $0.path == path })?.id
    }

    /// The book's listing after a write (a cross-book pane's list too).
    func refreshListing(of book: ProjectBook, vaultID: UUID) async {
        guard let id = book.id else { return await refreshRemoteListing(vaultID) }
        await foreignNotes.refresh(id)
    }

    /// A note appeared in a local book (a project create).
    func localNotesAdded(in book: ProjectBook, reveal: String? = nil) {
        guard let id = book.id else {
            explorer.rescanLocal(reveal: reveal)
            return
        }
        Task { @MainActor [weak self] in await self?.foreignNotes.refresh(id) }
    }

    // MARK: Live text in a book

    /// The editor showing note `path` of a cross-book pane's book.
    func editingEditor(for path: String, inBook id: String) -> VimController? {
        let key = CrossBookKey.make(book: id, path: path)
        for l in [focusedLeaf] + noteLayout.leaves {
            guard let p = panePath(l), paneDocKey(p, leaf: l) == key, let e = paneEditor(l), e.isEditable else { continue }
            return e
        }
        return nil
    }

    /// `liveNoteText` in `book` (a cross-book pane's: its pooled buffer,
    /// its file, its live session).
    func liveNoteText(_ path: String, in book: ProjectBook) -> String? {
        guard let id = book.id else { return liveNoteText(path) }
        if let e = editingEditor(for: path, inBook: id) { return e.buffer.text }
        switch book.source {
        case let .local(root):
            if let doc = localDocs.peek(CrossBookKey.make(book: id, path: path)) { return doc.currentText }
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        case let .remote(vault):
            guard let row = book.store.notes.first(where: { $0.path == path || $0.id == path }),
                  let s = book.store.pooledSession(vaultID: vault, noteID: row.id), s.hasSynced, s.isEditable else { return nil }
            return s.text
        case .none:
            return nil
        }
    }

    /// `applyNoteEdits` in `book`.
    @discardableResult
    func applyNoteEdits(_ path: String, _ edits: [TextEdit], before: String, in book: ProjectBook) -> Bool {
        guard let id = book.id else { return applyNoteEdits(path, edits, before: before) }
        if edits.isEmpty { return true }
        if let e = editingEditor(for: path, inBook: id) {
            guard e.buffer.text == before else { return false }
            e.applyOpEdits(edits)
            return true
        }
        switch book.source {
        case let .local(root):
            if let doc = localDocs.peek(CrossBookKey.make(book: id, path: path)) {
                guard doc.currentText == before else { return false }
                doc.currentText = TextEdit.apply(edits, to: before)
                doc.save()
                if !doc.isUnsettled { return true }
                // Not written: the buffer goes back to what it was.
                doc.currentText = before
                return false
            }
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root),
                  let cur = try? String(contentsOf: url, encoding: .utf8), cur == before else { return false }
            do {
                try Data(TextEdit.apply(edits, to: before).utf8).write(to: url, options: .atomic)
                return true
            } catch {
                return false
            }
        case let .remote(vault):
            guard let row = book.store.notes.first(where: { $0.path == path || $0.id == path }),
                  let s = book.store.pooledSession(vaultID: vault, noteID: row.id), s.isEditable, s.text == before
            else { return false }
            fanout(for: s).applyExternal(edits, asOp: true)
            return true
        case .none:
            return false
        }
    }

    /// The live texts of the book's open notes (what a local plan must
    /// see instead of the files), after saving dirty buffers.
    func liveTexts(in book: ProjectBook) -> [String: String] {
        guard let id = book.id else {
            flushLocalDocs()
            var live: [String: String] = [:]
            for p in localDocs.keys where CrossBookKey.parse(p) == nil { if let t = liveNoteText(p) { live[p] = t } }
            for l in [focusedLeaf] + noteLayout.leaves where !isCrossBook(l) {
                if let p = panePath(l), let e = editingEditor(for: p) { live[p] = e.buffer.text }
            }
            return live
        }
        var live: [String: String] = [:]
        for key in localDocs.keys {
            guard let k = CrossBookKey.parse(key), k.book == id, let d = localDocs.peek(key) else { continue }
            if d.isDirty { d.save() }
            if let t = liveNoteText(k.path, in: book) { live[k.path] = t }
        }
        return live
    }

    // MARK: Frontmatter and tables in a book

    /// `tableFrontmatter(path:)` in `book`.
    func tableFrontmatter(path: String, in book: ProjectBook) -> JV? {
        guard let id = book.id else { return tableFrontmatter(path: path) }
        switch book.source {
        case let .local(root):
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root),
                  let t = (localDocs.peek(CrossBookKey.make(book: id, path: path))?.currentText).flatMap({ $0.hasPrefix("---") ? $0 : nil })
                    ?? (try? String(contentsOf: url, encoding: .utf8)) else { return nil }
            return Ops.readFrontmatter(GS(t))
        case .remote:
            guard let nid = noteID(path, in: book), let fm = book.store.frontmatters[nid] else { return nil }
            return AppProjectBackend.jv(fm)
        case .none:
            return nil
        }
    }

    /// A server note's frontmatter is learned from /content: fetch it
    /// once when the book's store does not know it yet.
    func ensureFrontmatter(path: String, in book: ProjectBook) async {
        guard case .remote = book.source, let id = noteID(path, in: book), book.store.frontmatters[id] == nil else { return }
        await book.store.refreshFrontmatter(noteID: id)
    }

    /// A project note of `book`: `project.md` whose frontmatter says
    /// `lumi: project` (or whose frontmatter is not known yet).
    func isProjectNote(_ path: String, in book: ProjectBook) -> Bool {
        guard (path as NSString).lastPathComponent.lowercased() == "project.md" else { return false }
        if isModel2(book) { return false }
        guard let fm = tableFrontmatter(path: path, in: book) else { return true }
        return fm.pmString("lumi") == "project"
    }
}
