import Foundation
import Observation

/// Tracks the open note's load/edit/save lifecycle. One instance lives in
/// `AppState`; switching notes calls `load` again, which discards prior in-memory
/// edits unless the caller saves first.
@Observable
@MainActor
public final class EditorState {
    public enum Status: Sendable, Hashable {
        case idle
        case loaded
        case saving
        case saved(at: Date)
        case conflict
        case error(message: String)
    }

    public private(set) var noteID: String?
    public private(set) var noteURL: URL?
    public private(set) var frontmatter = Frontmatter()
    public private(set) var loadedMTime: Date?
    /// The file's bytes before the body (frontmatter as written), kept so
    /// structured notes save verbatim.
    public private(set) var rawHeader: String?
    /// An Obsidian Kanban board (`kanban-plugin` in the frontmatter):
    /// saved byte for byte — no `updated_at`, no frontmatter rewrite.
    public private(set) var isKanban = false

    public var originalText: String = ""
    public var currentText: String = ""

    public private(set) var status: Status = .idle

    public var isDirty: Bool { currentText != originalText }

    /// Unsaved text, or a file changed under it: neither may be written over.
    public var isUnsettled: Bool { isDirty || status == .conflict }

    public init() {}

    /// The file was moved by lumi: saving goes to where it is now, and a
    /// note known by `path` is `new` from here on.
    public func fileMoved(to url: URL, from path: String, as new: String) {
        noteURL = url
        if noteID == path { noteID = new }
    }

    /// Read a note off disk and seed the editor. Replaces any prior state.
    public func load(noteID: String, at url: URL, vaultRoot: URL) {
        do {
            let loaded = try NoteFile.load(at: url, vaultRoot: vaultRoot)
            let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let body = loaded.note.content
            self.rawHeader = raw.hasSuffix(body) ? String(raw.dropLast(body.count)) : nil
            self.isKanban = Kanban.isKanbanText(raw)
            self.noteID = noteID
            self.noteURL = url
            self.frontmatter = loaded.frontmatter
            self.originalText = loaded.note.content
            self.currentText = loaded.note.content
            self.loadedMTime = loaded.mtime
            self.status = .loaded
        } catch {
            self.status = .error(message: L("books.note.read_failed", error.localizedDescription))
        }
    }

    /// Persist current edits to disk. Detects external mtime changes since
    /// load and surfaces a conflict instead of clobbering. Caller can then
    /// choose to reload or force-save (`forceSave`).
    public func save() {
        guard let url = noteURL, let mtime = loadedMTime else { return }
        if NoteFile.hasChangedExternally(at: url, sinceLoadedAt: mtime) {
            status = .conflict
            return
        }
        commit(to: url)
    }

    /// Save without honoring the conflict guard. Use after the user explicitly
    /// chooses to overwrite external changes.
    public func forceSave() {
        guard let url = noteURL else { return }
        commit(to: url)
    }

    /// Discard in-memory edits, restoring the loaded baseline.
    public func discard() {
        currentText = originalText
        if case .conflict = status { status = .loaded }
    }

    /// Re-read the file from disk. Use when the user resolves a conflict by
    /// taking the disk version.
    public func reloadFromDisk(vaultRoot: URL) {
        guard let url = noteURL, let id = noteID else { return }
        load(noteID: id, at: url, vaultRoot: vaultRoot)
    }

    /// The body the file holds now (what `load` would put in the buffer);
    /// nil when it cannot be read (gone, mid-write).
    public func diskBody(vaultRoot: URL) -> String? {
        guard let url = noteURL else { return nil }
        return (try? NoteFile.load(at: url, vaultRoot: vaultRoot))?.note.content
    }

    /// The file changed outside the app and the buffer takes it: the file
    /// becomes the loaded baseline (text, frontmatter, mtime), so the
    /// next save does not report a conflict.
    public func adoptDisk(vaultRoot: URL) {
        guard let url = noteURL, let id = noteID else { return }
        load(noteID: id, at: url, vaultRoot: vaultRoot)
    }

    /// Drop all editor state. Call when the active vault changes or the app
    /// goes to a state where no note is selected.
    public func reset() {
        noteID = nil
        noteURL = nil
        rawHeader = nil
        isKanban = false
        frontmatter = Frontmatter()
        loadedMTime = nil
        originalText = ""
        currentText = ""
        status = .idle
    }

    private func commit(to url: URL) {
        status = .saving
        // A canvas is raw JSON (never wrap it in frontmatter); a board keeps
        // its frontmatter bytes (structured notes save verbatim).
        let isCanvas = url.pathExtension.lowercased() == "canvas"
        if isCanvas || (isKanban && rawHeader != nil) {
            do {
                try ((isCanvas ? "" : rawHeader ?? "") + currentText).write(to: url, atomically: true, encoding: .utf8)
                originalText = currentText
                loadedMTime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                status = .saved(at: Date())
            } catch {
                status = .error(message: L("books.note.write_failed", error.localizedDescription))
            }
            return
        }
        do {
            let newMTime = try NoteFile.write(
                body: currentText,
                frontmatter: frontmatter,
                to: url
            )
            originalText = currentText
            loadedMTime = newMTime
            status = .saved(at: Date())
        } catch {
            status = .error(message: L("books.note.write_failed", error.localizedDescription))
        }
    }
}

extension EditorState: PoolableSession {
    public var isPoolUsable: Bool { true }
    public func destroy() {
        if isDirty { save() }
    }
}
