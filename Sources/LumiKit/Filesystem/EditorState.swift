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
    /// What the header says.
    public private(set) var frontmatter = Frontmatter()
    public private(set) var loadedMTime: Date?
    /// The file's bytes before the body, and the ones it was loaded with. A
    /// save writes them back; only an edit of the file's text changes them.
    public private(set) var header = NoteHeader() {
        didSet { if header != oldValue { readHeader() } }
    }
    private var originalHeader = NoteHeader()
    /// An Obsidian Kanban board (`kanban-plugin` in the frontmatter):
    /// saved without an `updated_at`.
    public private(set) var isKanban = false

    public var originalText: String = ""
    public var currentText: String = ""

    public private(set) var status: Status = .idle

    public var isDirty: Bool { currentText != originalText || header != originalHeader }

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
            (self.header, self.originalHeader) = (loaded.header, loaded.header)
            self.noteID = noteID
            self.noteURL = url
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
        (header, currentText) = (originalHeader, originalText)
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
        (header, originalHeader) = (NoteHeader(), NoteHeader())
        loadedMTime = nil
        originalText = ""
        currentText = ""
        status = .idle
    }

    private func readHeader() {
        frontmatter = FrontmatterParser.parse(header)
        isKanban = Kanban.isKanbanText(NoteHeader.unmarked(header.text))
    }

    private func commit(to url: URL) {
        status = .saving
        // A canvas is JSON and a board is the plugin's: no `updated_at`.
        let plain = isKanban || url.pathExtension.lowercased() == "canvas"
        let written = plain ? header : header.stamped(Date())
        do {
            loadedMTime = try NoteFile.write(header: written, body: currentText, to: url)
            (header, originalHeader, originalText) = (written, written, currentText)
            status = .saved(at: Date())
        } catch {
            status = .error(message: L("books.note.write_failed", error.localizedDescription))
        }
    }

    // MARK: Edits of the whole file

    /// An editor on this note: its text may be ahead of `currentText`.
    public struct Live {
        var text: String
        var apply: ([TextEdit]) -> Void

        public init(text: String, apply: @escaping ([TextEdit]) -> Void) { (self.text, self.apply) = (text, apply) }
    }

    /// The file as it would be saved now, header and body: what an operation
    /// is planned on. Planned on the body alone, one that changes the header
    /// would find none and write a second.
    public func file(_ body: String? = nil) -> String { NoteHeader.unmarked(header.file(body ?? currentText)) }

    /// `edits`, planned on `before`, which `file` gave: the header's part
    /// goes to the header, the body's to the editor when there is one (its
    /// own undo and cursor), and the file is saved when nobody else will.
    /// False, and nothing changes: the note says something else by now, or
    /// could not be saved.
    public func applyFile(_ edits: [TextEdit], before: String, live: Live? = nil) -> Bool {
        let was = (header: header, body: live?.text ?? currentText)
        guard let next = NoteHeader.applying(edits, before: before, to: file(was.body)) else { return false }
        var (h, body) = NoteHeader.split(next)
        if was.header.text.utf8.starts(with: "\u{FEFF}".utf8) { h = NoteHeader.split("\u{FEFF}" + next).header }
        // An ending the closing line got is the file's, not the edit's.
        let changed = h != was.header && !(was.header.isClosed && h.text == NoteHeader.split(was.header.file("x")).header.text)
        let retyped = !body.utf8.elementsEqual(was.body.utf8)
        guard retyped || changed else { return true }
        if retyped {
            if let live {
                live.apply(inBody(edits, of: before) ?? TextDiff.edit(from: was.body, to: body).map { [$0] } ?? [])
            }
            currentText = body
        }
        if live != nil, !changed { return true }
        currentText = body
        if changed { header = h }
        save()
        if !isUnsettled { return true }
        // Not written: everything goes back to what it was.
        header = was.header
        if let live, let back = TextDiff.edit(from: body, to: was.body) { live.apply([back]) }
        currentText = was.body
        return false
    }

    /// The same edits counted from the body; nil when one is in the header, or
    /// when that is still text of the body: a header just typed.
    private func inBody(_ edits: [TextEdit], of before: String) -> [TextEdit]? {
        let head = NoteHeader.split(before).header, n = head.text.utf16.count
        guard header.isClosed || !head.isClosed, edits.allSatisfy({ $0.location >= n }) else { return nil }
        return edits.map { TextEdit(location: $0.location - n, length: $0.length, replacement: $0.replacement) }
    }
}

extension EditorState: PoolableSession {
    public var isPoolUsable: Bool { true }
    public func destroy() {
        if isDirty { save() }
    }
}
