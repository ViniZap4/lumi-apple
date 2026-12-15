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
    func entryIcon(_ entry: ExplorerEntry) -> LumiIcon { entryStyle(entry).icon }

    /// Icon and tone of an explorer / palette row (SPEC-CORES-TIPOS §6):
    /// one cache lookup, never a file read.
    func entryStyle(_ entry: ExplorerEntry) -> (icon: LumiIcon, tone: String) {
        if entry.kind == .folder {
            return folderStyle(entry.path)
        }
        let path = entry.path.isEmpty ? (entry.note?.id ?? entry.path) : entry.path
        switch entryKind(entry) {
        case .canvas: return (.canvas, LumiIcon.canvas.tone)
        case .kanban: return (.board, LumiIcon.board.tone)
        case .markdown: return pathStyle(path)
        }
    }

    /// The SF Symbol and tone a row draws: a restricted folder the caller
    /// can see shows a lock as its kind icon, in a tone name (SPEC-ENTERPRISE
    /// §8, E5); everything else its kind style.
    func entrySymbol(_ entry: ExplorerEntry) -> (symbol: String, tone: String) {
        if entry.kind == .folder, explorer.isLocked(entry.path) { return (RestrictedFolders.lockSymbol, RestrictedFolders.lockTone) }
        let s = entryStyle(entry)
        return (s.icon.symbolName, s.tone)
    }

    /// Icon and tone of a book path from the kind index (learned heads),
    /// else the path-only result (§3.1).
    func pathStyle(_ path: String) -> (icon: LumiIcon, tone: String) {
        if let learned = noteIconCache[path] { return (learned, noteToneCache[path] ?? learned.tone) }
        let r = KindStyle.kindOf(path: path, book: bookSettings.kindBook)
        return (r.lumiIcon, r.tone)
    }

    /// Icon and tone of an Início recent: the kind index of the open book,
    /// the path-only result for other books.
    func recentStyle(_ r: InicioRecent) -> KindIconStyle {
        switch r.kind {
        case .kanban: return KindIconStyle(icon: .board, tone: LumiIcon.board.tone)
        case .canvas: return KindIconStyle(icon: .canvas, tone: LumiIcon.canvas.tone)
        case .markdown:
            if r.bookID == activeBookID { let s = pathStyle(r.path); return KindIconStyle(icon: s.icon, tone: s.tone) }
            let k = KindStyle.kindOf(path: r.path)
            return KindIconStyle(icon: k.lumiIcon, tone: k.tone)
        }
    }

    /// Read a local note's head once to learn whether it is a board.
    func learnKind(_ entry: ExplorerEntry) {
        guard entry.kind == .note else { return }
        guard explorer.isLocal else { learnRemoteKind(entry); return }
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
            if self.noteKindCache[path] != kind {
                self.noteKindCache[path] = kind
                if kind == .kanban { self.linkKindsLearned() }
            }
            self.learnIcon(path, text: head)
        }
    }

    /// A bound book's row on screen whose list sent no `meta` and whose
    /// frontmatter is unknown: fetch `/content` once in the background
    /// (bounded, never during render) so boards and typed notes get their
    /// icon before anyone opens them (LUMI-273). The store records the
    /// frontmatter; `learnRemoteFrontmatters` takes it from there.
    func learnRemoteKind(_ entry: ExplorerEntry) {
        guard let id = entry.note?.id, !NoteKind.isCanvasPath(entry.path) else { return }
        let store = remoteVaultsStore
        let path = entry.path
        guard !serverKindPaths.contains(path), store.kanbanFormats[id] == nil, store.frontmatters[id] == nil,
              !noteKindPending.contains(path), noteKindPending.count < 6 else { return }
        noteKindPending.insert(path)
        Task { @MainActor [weak self] in
            await store.learnFrontmatter(noteID: id)
            self?.noteKindPending.remove(path)
        }
    }

    /// Cache the per-type icon of `path` from (the head of) its text. A
    /// text that says nothing (a server body without frontmatter) never
    /// clears what the index learned elsewhere (LUMI-273).
    func learnIcon(_ path: String, text: String?) {
        guard let text else { return }
        guard let meta = KindLearning.meta(text: text) else {
            if explorer.isLocal, noteIconCache[path] != nil {
                noteIconCache[path] = nil
                noteToneCache[path] = nil
                linkKindsLearned()
            }
            return
        }
        if !explorer.isLocal {
            learnKindMetas([path: meta])
            return
        }
        if applyKindMeta(path, KindStyle.kindOf(path: path, meta: meta, book: bookSettings.kindBook)) {
            // Internal link icons to this note swap in place (§8.2).
            linkKindsLearned()
        }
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
