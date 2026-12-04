import Foundation
import LumiKit
import LumiUI

// Local books edited outside the app (the TUI, `$EDITOR`, a file sync):
// the folder is watched with FSEvents and, once it has been quiet for a
// moment,
//   - an open note with no unsaved changes takes the file's text live:
//     the editor keeps its cursor and scroll (mapped through the diff)
//     and flashes what arrived; with unsaved changes the buffer is kept
//     and saving shows the conflict flow (reload or overwrite);
//   - the project surfaces on screen re-read what changed — the issue
//     chips of a project's boards (`issue.list`) and the open project
//     tabs;
//   - the explorer rescans when a note appeared or went away.
// The app's own saves are skipped (the surfaces already refresh after
// their writes), so typing in a note never costs a re-read. Cross-book
// panes of a local book get the same watcher on that book's folder.

extension AppState {
    /// Start (or stop, nil) watching the open local book's folder.
    func watchLocalBook(_ root: URL?) {
        bookWatcher?.stop()
        bookWatcher = nil
        guard let root else { return }
        let w = BookFolderWatcher(root: root) { [weak self] paths in self?.localBookFilesChanged(paths) }
        if w.start() { bookWatcher = w }
    }

    /// A quiet batch of changed note paths (book-relative).
    func localBookFilesChanged(_ paths: Set<String>) {
        guard case let .local(root) = explorer.source,
              root.standardizedFileURL.resolvingSymlinksInPath() == bookWatcher?.root else { return }
        let external = paths.filter { !isOwnLocalWrite($0, key: $0, root: root) }
        guard !external.isEmpty else { return }
        reloadExternallyChanged(external, root: root, book: nil)
        // The open note itself went away (deleted, renamed or moved
        // outside): it closes rather than showing a file that is gone,
        // and the explorer comes up on its folder (never a blank book).
        var rescanned = false
        if let open = selectedEntry?.relativePath,
           ExternalFileChange.openNoteGone(open: open, changed: external, existsOnDisk: Self.fileExists(open, in: root),
                                           dirty: editor.isDirty) {
            explorer.rescanLocal()
            rescanned = true
            closePrimaryNoteForRemoval()
            showToast("“\(NoteTree.stem(open))” saiu do livro (apagada ou movida fora do lumi)", tone: .warning)
        }
        // A note created or removed outside: the explorer lists it.
        let known = Set(explorer.tree.allNotes.map(\.path))
        if !rescanned, external.contains(where: { !known.contains($0) || !Self.fileExists($0, in: root) }) {
            explorer.rescanLocal()
        }
        var projects = Set(projectIssueIndex.keys)
        for m in projectPanes.values { if let p = m.path { projects.insert(p) } }
        let touched = BookFolderWatcher.projectsTouched(by: external, projects: projects)
        guard !touched.isEmpty else { return }
        for p in touched where projectIssueIndex[p] != nil { loadProjectIssues(p, soon: false) }
        for m in projectPanes.values where m.path.map(touched.contains) == true {
            Task { @MainActor in await m.changed() }
        }
    }

    // MARK: Cross-book panes of local books

    /// Watch a cross-book pane's local book folder (SPEC-PARTE2 §3.1).
    func watchForeignBook(_ bookID: String, root: URL) {
        foreignWatchers[bookID]?.stop()
        let w = BookFolderWatcher(root: root) { [weak self] paths in self?.foreignBookFilesChanged(bookID, paths) }
        foreignWatchers[bookID] = w.start() ? w : nil
    }

    func stopWatchingForeignBook(_ bookID: String) {
        foreignWatchers[bookID]?.stop()
        foreignWatchers[bookID] = nil
    }

    /// A quiet batch of changes in a cross-book pane's local book: its
    /// open notes reload (or keep their unsaved edits), and its list
    /// follows notes created or removed outside (a pane whose note went
    /// away closes).
    func foreignBookFilesChanged(_ bookID: String, _ paths: Set<String>) {
        guard bookID != openBook?.id, let root = foreignSessions[bookID]?.rootURL else { return }
        let external = paths.filter { !isOwnLocalWrite($0, key: CrossBookKey.make(book: bookID, path: $0), root: root) }
        guard !external.isEmpty else { return }
        reloadExternallyChanged(external, root: root, book: bookID)
        transclusionsMayHaveChanged()
        // That book's project boards on screen re-read their issue chips.
        var projects: [String: String] = [:]
        for key in projectIssueIndex.keys {
            if let k = CrossBookKey.parse(key), k.book == bookID { projects[k.path] = key }
        }
        for p in BookFolderWatcher.projectsTouched(by: external, projects: projects.keys) {
            if let key = projects[p] { loadProjectIssues(key) }
        }
        let known = Set(foreignNotes.notes(bookID).map(\.path))
        if external.contains(where: { !known.contains($0) || !Self.fileExists($0, in: root) }) {
            crossBookNotesChanged(bookID)
        }
    }

    // MARK: Reloading open notes

    /// Open buffers of notes changed on disk: take the file's text when
    /// they have no unsaved changes (live, cursor kept, a remote-edit
    /// flash), keep them otherwise (saving shows the conflict flow).
    /// `book`: a cross-book pane's book (its buffers are pooled under a
    /// `CrossBookKey`); nil = the open book.
    func reloadExternallyChanged(_ paths: Set<String>, root: URL, book: String?) {
        for p in paths {
            let key = book.map { CrossBookKey.make(book: $0, path: p) } ?? p
            guard let doc = localDocs.peek(key), Self.fileExists(p, in: root),
                  let disk = doc.diskBody(vaultRoot: root) else { continue }
            switch ExternalFileChange.decide(buffer: doc.currentText, baseline: doc.originalText, disk: disk) {
            case .same:
                doc.adoptDisk(vaultRoot: root)
            case .reload:
                // Readers flash the blocks the change touched once they
                // render the new text (editors flash their own ranges).
                if let lines = TextDiff.changedLines(from: doc.currentText, to: disk) { flashReaders(key, text: disk, lines: lines) }
                // Every editor showing the buffer moves through the diff
                // first (its binding then already matches the document).
                for e in editors(forDocKey: key) { e.applyExternalReload(disk) }
                doc.adoptDisk(vaultRoot: root)
            case .keepConflict:
                break
            }
        }
    }

    /// Ask readers of buffer `key` to flash `lines` once they show `text`.
    func flashReaders(_ key: String, text: String, lines: ClosedRange<Int>) {
        readerFlashSeq += 1
        let id = readerFlashSeq
        readerFlashes[key] = MarkdownChangeFlash(id: id, text: text, lines: lines)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.readerFlashes[key]?.id == id { self?.readerFlashes[key] = nil }
        }
    }

    /// The text editors showing the pooled buffer `key` (any pane).
    func editors(forDocKey key: String) -> [VimController] {
        var seen = Set<ObjectIdentifier>()
        var out: [VimController] = []
        for l in [primaryLeaf] + noteLayout.leaves {
            guard let p = panePath(l), paneDocKey(p, leaf: l) == key, let e = paneEditor(l),
                  seen.insert(ObjectIdentifier(e)).inserted else { continue }
            out.append(e)
        }
        return out
    }

    private static func fileExists(_ path: String, in root: URL) -> Bool {
        guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// The file is what this app last wrote (an open note's own save):
    /// its modification time is the one the editor recorded.
    private func isOwnLocalWrite(_ path: String, key: String, root: URL) -> Bool {
        guard let doc = localDocs.peek(key), let loaded = doc.loadedMTime,
              let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return false }
        return !NoteFile.hasChangedExternally(at: url, sinceLoadedAt: loaded, tolerance: 0)
    }
}
