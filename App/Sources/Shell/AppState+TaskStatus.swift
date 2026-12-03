import AppKit
import Foundation
import LumiKit
import LumiUI

// Task statuses from the editor (SPEC-PROJECTS §2.3): `gt` toggles done
// on the caret's task line (the modifier stays), `gs` opens the status
// picker there (elsewhere `gs` keeps meaning sync details).
extension AppState {
    /// The task marker on the caret's line of the focused editor.
    func taskAtCaret() -> (editor: VimController, marker: MarkdownTasks.Located)? {
        let leaf = focusedLeaf
        guard let editor = paneEditor(leaf) else { return nil }
        let text = editor.buffer.text
        let line = Transclusion.line(ofUTF16: editor.cursorUTF16Offset, in: text)
        guard let m = MarkdownTasks.located(in: text).first(where: { $0.line == line }) else { return nil }
        return (editor, m)
    }

    /// `gt` / `Space t t`: one status change on the caret's task.
    func changeTaskAtCaret(_ change: TaskStatusChange) {
        guard let (editor, m) = taskAtCaret() else {
            showToast("nenhuma tarefa nesta linha", tone: .info)
            return
        }
        guard editor.isEditable else {
            showToast("Somente leitura: seu papel neste livro não permite editar notas.", tone: .warning)
            return
        }
        guard let edits = MarkdownTasks.statusEdits(in: editor.buffer.text, markerOffset: m.offset, change: change) else {
            if change == .toggle, !OpsLive.activeStatuses.of(GS(m.marker.symbol)).isTask {
                showToast("“\(OpsLive.activeStatuses.of(GS(m.marker.symbol)).name.str)” não é uma tarefa: use gs para mudar o status", tone: .info)
            }
            return
        }
        editor.applyOpEdits(edits)
    }

    /// `gS` on a task line: the status picker under the caret.
    func pickTaskStatusAtCaret() {
        guard let (editor, m) = taskAtCaret() else {
            showToast("gS: coloque o cursor numa tarefa para escolher o status.", tone: .info)
            return
        }
        guard editor.isEditable else {
            showToast("Somente leitura: seu papel neste livro não permite editar notas.", tone: .warning)
            return
        }
        let menu = TaskStatusMenu.make(symbol: m.marker.symbol, modifier: m.marker.modifier) { [weak self, weak editor] change in
            guard let editor else { return }
            self?.applyCaretStatus(editor, offset: m.offset, change: change)
        }
        editor.popUpMenuAtCaret(menu)
    }

    private func applyCaretStatus(_ editor: VimController, offset: Int, change: TaskStatusChange) {
        guard let edits = MarkdownTasks.statusEdits(in: editor.buffer.text, markerOffset: offset, change: change) else { return }
        editor.applyOpEdits(edits)
    }
}

extension AppState {
    /// `gs` off a task line: the book's sync details (book settings).
    func openSyncDetailsFromEditor() {
        guard openBook != nil else { return }
        showBookSettings = true
    }
}
