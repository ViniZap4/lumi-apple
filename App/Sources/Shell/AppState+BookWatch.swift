import Foundation
import LumiKit

// Local books edited outside the app (the TUI, `$EDITOR`, a file sync):
// the folder is watched with FSEvents and, once it has been quiet for a
// moment, the project surfaces on screen re-read what changed — the issue
// chips of a project's boards (`issue.list`) and the open project tabs.
// The explorer rescans when a note appeared or went away. The app's own
// saves are skipped (the surfaces already refresh after their writes), so
// typing in a note never costs a re-read.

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
        let external = paths.filter { !isOwnLocalWrite($0, root: root) }
        guard !external.isEmpty else { return }
        // A note created or removed outside: the explorer lists it.
        let known = Set(explorer.tree.allNotes.map(\.path))
        if external.contains(where: { !known.contains($0) || (try? LumiOpenURL.localNoteURL($0, in: root))
            .map { !FileManager.default.fileExists(atPath: $0.path) } ?? false }) {
            explorer.rescanLocal()
        }
        var projects = Set(projectIssueIndex.keys)
        for m in projectPanes.values { if let p = m.path { projects.insert(p) } }
        let touched = BookFolderWatcher.projectsTouched(by: external, projects: projects)
        guard !touched.isEmpty else { return }
        for p in touched where projectIssueIndex[p] != nil { loadProjectIssues(p) }
        for m in projectPanes.values where m.path.map(touched.contains) == true {
            Task { @MainActor in await m.changed() }
        }
    }

    /// The file is what this app last wrote (an open note's own save):
    /// its modification time is the one the editor recorded.
    private func isOwnLocalWrite(_ path: String, root: URL) -> Bool {
        guard let doc = localDocs.peek(path), let loaded = doc.loadedMTime,
              let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return false }
        return !NoteFile.hasChangedExternally(at: url, sinceLoadedAt: loaded, tolerance: 0)
    }
}
