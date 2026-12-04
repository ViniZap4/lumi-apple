import Foundation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// MARK: - Transclusion and heading / block links (LFM 1.2 §3.16,
// SPEC-PARTE2 "Links para títulos e blocos")
//
// The open book is the only place transclusions resolve from: notes are
// found with the wikilink router over the book's notes, their text comes
// from an open session (live replica / unsaved buffer) first, else a
// REST get (server books, cached per (note, updated_at)) or the file
// (local books). Nothing crosses books or servers.

extension AppState {
    /// Book-relative path a note is keyed by (cycle detection, hosts).
    func transclusionKey(_ n: ExplorerNote) -> String { n.path.isEmpty ? n.id : n.path }

    /// Install the open book's transclusion source (once; it reads the
    /// current book at call time).
    func installTransclusionSource() {
        TransclusionCenter.shared.source = TransclusionSource(
            resolve: { [weak self] name, host in self?.transclusionNote(named: name, host: host) },
            liveText: { [weak self] note in self?.transclusionLiveText(note) },
            load: { [weak self] note in await self?.transclusionLoad(note) },
            open: { [weak self] note, target in self?.openTransclusion(note, target: target) }
        )
    }

    /// The book a transclusion host / note key is in: a cross-book
    /// pane's notes carry it (`CrossBookKey`, SPEC-PARTE2 §3.1); a plain
    /// path is the open book's.
    private func transclusionScope(_ key: String?) -> (book: String?, path: String?) {
        guard let key, let k = CrossBookKey.parse(key), k.book != openBook?.id else { return (nil, key) }
        return (k.book, k.path)
    }

    private func transclusionSource(_ book: String?) -> PaneNoteSource? {
        if let book { return foreignSource(book) }
        switch explorer.source {
        case let .local(root): return .local(root: root)
        case let .remote(vault): return .remote(vault: vault, store: remoteVaultsStore)
        case .none: return nil
        }
    }

    private func transclusionNote(named name: String, host rawHost: String?) -> TransclusionSource.Note? {
        let (book, host) = transclusionScope(rawHost)
        let notes = book.map { foreignNotes.notes($0) } ?? linkNotes
        let found: ExplorerNote?
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            guard let host else { return nil }
            found = notes.first { transclusionKey($0) == host || $0.id == host }
        } else {
            found = LinkRouting.findNoteByWiki(notes, trimmed, from: host ?? "")
                ?? LinkRouting.findNoteByHref(notes, from: host ?? "", trimmed)
        }
        guard let n = found else { return nil }
        let path = transclusionKey(n)
        let key = book.map { CrossBookKey.make(book: $0, path: path) } ?? path
        let title = n.title.isEmpty ? NoteTree.stem(path) : n.title
        switch transclusionSource(book) {
        case let .local(root)?:
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return nil }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return .init(key: key, title: title, version: mtime.map { "\($0.timeIntervalSince1970)" } ?? "",
                         baseURL: url.deletingLastPathComponent())
        case let .remote(_, store)?:
            let row = store.notes.first { $0.id == n.id || $0.path == path }
            let updated = row?.updatedAt ?? n.updatedAt
            return .init(key: key, title: title, version: updated.map { "\($0.timeIntervalSince1970)" } ?? "")
        case nil:
            return nil
        }
    }

    private func transclusionLiveText(_ note: TransclusionSource.Note) -> String? {
        // Pooled buffers use the same key (the path, or book + path).
        if let doc = localDocs.peek(note.key) { return doc.currentText }
        let (book, path) = transclusionScope(note.key)
        guard let path else { return nil }
        if book == nil, openNotePath == path {
            let t = openNoteText
            if !t.isEmpty { return t }
        }
        if case let .remote(vault, store)? = transclusionSource(book),
           let row = store.notes.first(where: { $0.path == path || $0.id == path }),
           let s = store.pooledSession(vaultID: vault, noteID: row.id), s.hasSynced {
            return s.text
        }
        return nil
    }

    private func transclusionLoad(_ note: TransclusionSource.Note) async -> String? {
        let (book, path) = transclusionScope(note.key)
        guard let path else { return nil }
        switch transclusionSource(book) {
        case let .local(root)?:
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return nil }
            return await Task.detached(priority: .userInitiated) {
                guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? h.close() }
                return (try? h.read(upToCount: 1024 * 1024)).map { String(decoding: $0, as: UTF8.self) }
            }.value
        case let .remote(_, store)?:
            guard let row = store.notes.first(where: { $0.path == path || $0.id == path }) else { return nil }
            return try? await store.noteBody(noteID: row.id)
        case nil:
            return nil
        }
    }

    /// A transclusion header / chip was clicked: open the source at the
    /// heading or block (⌘ → split). A cross-book pane's embed opens in
    /// that book (beside, or in the pane itself).
    private func openTransclusion(_ note: TransclusionSource.Note?, target: NoteEmbedTarget) {
        guard let note else {
            showToast(L("markdown.transclusion.not_found", target.note + (target.subpath.map { "#" + $0 } ?? "")), tone: .warning)
            return
        }
        let (book, scoped) = transclusionScope(note.key)
        let path = scoped ?? note.key
        let from = focusedLeaf
        let w = clickWhere
        if path == panePath(from), book == paneBookID(from), w == .current {
            if let sub = target.subpath { revealAnchor(sub, path: path, leaf: from) }
            return
        }
        if let book, book != paneBookID(from) {
            openCrossBookBeside(book: book, path: path, axis: w == .hsplit ? .horizontal : .vertical, target: from)
        } else {
            openNoteIn(path, where: w, from: from, sameBook: book != nil)
        }
        if let sub = target.subpath { revealAnchor(sub, path: path, leaf: nil) }
    }

    /// Embedded notes may have changed (feed catch-up, a save, an edit
    /// in an open session): mounted transclusions re-render.
    func transclusionsMayHaveChanged() {
        TransclusionCenter.shared.invalidate()
    }

    // MARK: Heading / block navigation

    /// Scroll the pane showing `path` to the heading / block `subpath`
    /// names, with a brief highlight. Waits (briefly) for a note that is
    /// still opening to render. `leaf` nil → the focused pane, else any
    /// pane showing the note.
    func revealAnchor(_ subpath: String, path: String, leaf: PaneLeafID?) {
        // The pane is chosen once: the link's pane, else the one focused
        // now (a split just opened on the note). Re-picking on every retry
        // scrolled whichever pane showed the note when the user had moved
        // on (owner report 2026-12-03, a pane jumping on its own).
        let preferred = leaf ?? focusedLeaf
        Task { @MainActor [weak self] in
            var pinned: PaneLeafID?
            for _ in 0..<40 {
                guard let self else { return }
                if pinned == nil {
                    let candidates = [preferred] + self.noteLayout.leaves
                    pinned = candidates.first(where: { self.panePath($0) == path })
                }
                if let target = pinned {
                    // The pane moved to another note meanwhile: drop it.
                    guard self.panePath(target) == path else { return }
                    let text = self.paneEditor(target)?.buffer.text ?? self.paneText(target)
                    if !text.isEmpty {
                        // A missing heading / block: the note stays at the top.
                        guard let line = Transclusion.anchorLine(in: text, subpath: subpath) else { return }
                        if let editor = self.paneEditor(target) {
                            let start = Transclusion.utf16Offset(ofLine: line, in: text)
                            editor.revealUTF16Offset(start)
                            let lineLen = (text as NSString).lineRange(for: NSRange(location: min(start, (text as NSString).length), length: 0)).length
                            editor.flash([NSRange(location: start, length: max(1, lineLen - 1))])
                            return
                        }
                        if MarkdownReading.revealSourceLine(line, in: self.paneScrollView(target)) { return }
                    }
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    // MARK: Copy-link commands (`Space y h`, `Space y b`, the `#` hover)

    /// How a note is written in a wikilink: the shortest unambiguous
    /// path (no `.md`).
    func wikiName(_ path: String) -> String {
        LinkWriter.wikiTarget(path, paths: linkNotes.map(LinkRouting.notePath))
    }

    /// A link to note `path` (+ heading / `^id`) in the user's format
    /// (CONTRACT links §2). `from` = the note it is written in; nil (the
    /// pasteboard) roots a markdown link at the book (`/a/b.md`).
    func writeLink(to path: String, fragment: String? = nil, alias: String? = nil, from: String?) -> String {
        let notes = linkNotes
        let clean = NoteTree.normalizePath(path)
        let title = notes.first { LinkRouting.notePath($0) == clean }?.title
        return LinkWriter.link(preferences.linkFormat, path: clean, title: LinkWriter.title(path: clean, title: title),
                               fragment: fragment, alias: alias, from: from, paths: notes.map(LinkRouting.notePath))
    }

    func copyLinkToPasteboard(_ s: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }

    /// `#` clicked beside a heading (⌥ → transclusion).
    func copyHeadingLink(_ heading: String, embed: Bool, leaf: PaneLeafID?) {
        guard let path = panePath(leaf ?? focusedLeaf) else { return }
        let link = embed ? LinkWriter.embed(path: path, fragment: heading) : writeLink(to: path, fragment: heading, from: nil)
        copyLinkToPasteboard(link)
        showToast(L("markdown.link_copied"))
    }

    /// The reader / Live hook for pane `leaf`.
    func headingLink(for leaf: PaneLeafID?) -> MarkdownHeadingLink {
        MarkdownHeadingLink { [weak self] heading, embed in self?.copyHeadingLink(heading, embed: embed, leaf: leaf) }
    }

    /// The caret line in the focused pane (editor), else the block at the
    /// top of the reader.
    private func focusedLine(_ leaf: PaneLeafID) -> (text: String, line: Int)? {
        if let editor = paneEditor(leaf) {
            let text = editor.buffer.text
            return (text, Transclusion.line(ofUTF16: editor.cursorUTF16Offset, in: text))
        }
        let text = paneText(leaf)
        guard !text.isEmpty else { return nil }
        return (text, MarkdownReading.topSourceLine(in: paneScrollView(leaf)) ?? 0)
    }

    /// `Space y h` / palette "Copiar link para este título".
    func copyHeadingLinkAtCaret() {
        let leaf = focusedLeaf
        guard let path = panePath(leaf), let at = focusedLine(leaf) else {
            showToast(L("markdown.open_note_first"), tone: .warning)
            return
        }
        guard let h = Transclusion.heading(in: at.text, atOrAbove: at.line) else {
            showToast(L("markdown.no_heading_here"), tone: .warning)
            return
        }
        copyLinkToPasteboard(writeLink(to: path, fragment: h.text, from: nil))
        showToast(L("markdown.link_copied"))
    }

    /// `Space y b` / palette "Copiar link para este bloco": the caret's
    /// block id (added as ONE minimal ranged edit, its own undo step,
    /// when it has none; a read-only note only uses existing ids).
    func copyBlockLinkAtCaret() {
        let leaf = focusedLeaf
        guard let path = panePath(leaf), let at = focusedLine(leaf) else {
            showToast(L("markdown.open_note_first"), tone: .warning)
            return
        }
        let id: String
        if let editor = paneEditor(leaf), editor.isEditable, canWritePane(path, leaf: leaf) {
            guard let r = Transclusion.blockLink(in: at.text, at: at.line) else {
                showToast(L("markdown.no_block_here"), tone: .warning)
                return
            }
            if let edit = r.edit { editor.applyProgrammaticEdit(edit) }
            id = r.id
        } else {
            guard let b = Transclusion.block(in: at.text, at: at.line) else {
                showToast(L("markdown.no_block_here"), tone: .warning)
                return
            }
            guard let existing = b.id else {
                showToast(paneEditor(leaf) == nil && canWritePane(path, leaf: leaf)
                    ? L("markdown.block_no_id")
                    : L("markdown.block_read_only"), tone: .warning)
                return
            }
            id = existing
        }
        copyLinkToPasteboard(writeLink(to: path, fragment: "^" + id, from: nil))
        showToast(L("markdown.link_copied"))
    }
}
