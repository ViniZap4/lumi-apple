import Foundation
import SwiftUI
import LumiKit
import LumiUI

/// Note kinds for the explorer, the palette and the previews: canvas by
/// extension, boards by their frontmatter (learned lazily, a few KB per
/// file, never the whole note).
extension AppState {
    func entryKind(_ entry: ExplorerEntry) -> NoteKind {
        let path = entry.path.isEmpty ? (entry.note?.id ?? entry.path) : entry.path
        if NoteKind.isCanvasPath(path) { return .canvas }
        if let k = noteKindCache[path] { return k }
        if let doc = localDocs.peek(path), doc.isKanban { return .kanban }
        if !explorer.isLocal, let id = entry.note?.id, remoteVaultsStore.frontmatterHint(noteID: id) != nil { return .kanban }
        return .markdown
    }

    /// The per-type icon of an explorer / palette row (SPEC-NAVEGACAO §6).
    func entryIcon(_ entry: ExplorerEntry) -> LumiIcon {
        if entry.kind == .folder { return .folder }
        let path = entry.path.isEmpty ? (entry.note?.id ?? entry.path) : entry.path
        switch entryKind(entry) {
        case .canvas: return .canvas
        case .kanban: return .board
        case .markdown:
            if let learned = noteIconCache[path] { return learned }
            return LumiIcon.forPath(path, dailyFolder: bookSettings.dailyFolderForIcons)
        }
    }

    /// Read a local note's head once to learn whether it is a board.
    func learnKind(_ entry: ExplorerEntry) {
        guard entry.kind == .note, explorer.isLocal else { return }
        let path = entry.path
        guard !NoteKind.isCanvasPath(path), noteKindCache[path] == nil, !noteKindPending.contains(path),
              let url = explorer.localURL(for: entry) else { return }
        noteKindPending.insert(path)
        Task { @MainActor [weak self] in
            let head: String? = await Task.detached(priority: .utility) {
                guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? h.close() }
                return (try? h.read(upToCount: 8192)).map { String(decoding: $0, as: UTF8.self) }
            }.value
            guard let self else { return }
            self.noteKindPending.remove(path)
            let kind: NoteKind = head.map { NoteKind.resolve(path: path, text: $0) } ?? .markdown
            if self.noteKindCache[path] != kind { self.noteKindCache[path] = kind }
            self.learnIcon(path, text: head)
        }
    }

    /// Cache the per-type icon of `path` from (the head of) its text.
    func learnIcon(_ path: String, text: String?) {
        guard let text else { return }
        let icon = LumiIcon.forPath(path, text: text, dailyFolder: bookSettings.dailyFolderForIcons,
                                    templatesFolder: bookSettings.templatesFolderForIcons)
        if icon == .note { if noteIconCache[path] != nil { noteIconCache[path] = nil } }
        else if noteIconCache[path] != icon { noteIconCache[path] = icon }
    }

    /// Remember a kind learned from a full read (previews, hover cards).
    func noteKindLearned(_ path: String, text: String) {
        let k = NoteKind.resolve(path: path, text: text)
        if noteKindCache[path] != k { noteKindCache[path] = k }
        learnIcon(path, text: text)
    }
}

extension AppState {
    /// Issues / Ciclos / Releases are hidden in the explorer of a
    /// projects-v2 book unless `books.explorer.show-project-folders`.
    func syncExplorerProjectFolders() {
        explorer.setHiddenFolders(preferences.explorerShowProjectFolders ? [] : bookSettings.projects2.explorerHiddenFolders)
    }
}
