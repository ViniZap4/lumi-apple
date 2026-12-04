import Foundation
import LumiKit
import LumiUI

// Accepting an AI proposal (`ga` a / s / Inserir abaixo, `Space a k`,
// `Space a d`). Local books: one `ai:mac` transaction in the editor (one
// undo step). Server books: the accepted hunks go to the executor as
// `note.edit` with the Mac's own `lpk_` (runtime mac), so the server
// derives origin `ai:mac`, records a changeset and offers "Desfazer
// alteração da IA" (SPEC-AI §7, CRDT-CLIENT-PROTOCOL §14.4–14.5). A WS
// edit would be recorded as the person's own: a session never yields
// `ai:*`. The open editor gets the result back as a peer's update.

enum AICommitOutcome: Equatable {
    case applied
    /// The note changed under the proposal: nothing was written.
    case stale
    /// Nothing was written; the message (if any) says why.
    case failed(String?)
}

extension AppState {
    /// Write accepted edits to the note the proposal came from.
    func commitAIEdits(_ edits: [TextEdit], expected: String, near range: NSRange, editor: VimController?,
                       book: Book) async -> AICommitOutcome {
        guard book.kind == .bound else {
            return applyAIEdits(edits, expected: expected, near: range, editor: editor) ? .applied : .stale
        }
        guard let target = aiServerTarget(editor: editor) else {
            return .failed("Abra a nota para aplicar a sugestão.")
        }
        guard can(NoteCapability.edit) else {
            return .failed("Somente leitura: seu papel neste livro não permite editar notas.")
        }
        guard let text = target.text(), let at = AISuggestion.locate(expected, in: text, near: range) else { return .stale }
        let placed = AISuggestion.rebase(edits, from: range.location, to: at)
        guard let args = AIAcceptWire.noteEditArgs(text: text, edits: placed) else { return .stale }
        guard let executor = await aiExecutor(book, provider: inAppAI.settings.provider) else { return .failed(nil) }
        let call = AIOpCall(op: "note.edit", note: target.noteID, args: JSONText.stringify(args, indent: "").str,
                            read: false, destructive: false)
        let status = await executor.execute(call, tainted: false) { [weak self] wait in
            self?.aiServerApprovalWaiting(wait, book: book)
        }
        switch status {
        case let .ok(_, changesetID, _):
            if let cs = changesetID, let key = book.accountKey {
                inAppAI.ownChangesets.insert(cs)
                showToast("Sugestão da IA aplicada", tone: .success, action: ShellToast.Action(title: "Desfazer alteração da IA") { [weak self] in
                    self?.revertAIChangeset(id: cs, account: key)
                })
            } else {
                showToast("Sugestão da IA aplicada", tone: .success)
            }
            // The editor shows it once the server's update arrives; the
            // next accept (`s`) plans against that text.
            await waitForChange(from: text, read: target.text)
            return .applied
        case let .failed(message, code):
            return code == "stale_address" || code == "ambiguous" ? .stale : .failed(message)
        case .denied:
            return .failed("Aprovação negada; nada foi alterado.")
        case .cancelled:
            return .failed(nil)
        }
    }

    /// The server note an accept goes to, and how to read its text now:
    /// the editor the proposal came from (a split pane maps to its note),
    /// else the open note's live session.
    func aiServerTarget(editor: VimController?) -> (noteID: String, text: () -> String?)? {
        if let editor {
            var id = selectedRemoteNoteID
            if editor !== activeEditor,
               let leaf = paneEditors.first(where: { $0.value.value === editor })?.key, let path = panePath(leaf) {
                id = remoteNoteID(path) ?? path
            }
            guard let id else { return nil }
            return (id, { [weak editor] in editor?.buffer.text })
        }
        guard let id = selectedRemoteNoteID else { return nil }
        let store = remoteVaultsStore
        return (id, {
            guard let s = store.openSession, s.noteID == id, !s.isDestroyed, s.hasSynced else { return nil }
            return s.text
        })
    }

    /// Wait (≤ 2 s) until `read` no longer returns `before`.
    private func waitForChange(from before: String, read: () -> String?) async {
        for _ in 0..<40 {
            if let now = read(), now != before { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
