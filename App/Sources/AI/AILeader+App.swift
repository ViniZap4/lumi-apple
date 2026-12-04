import Foundation
import LumiKit
import LumiUI

// `Space a d / a c / a r` (SPEC-KEYMAP §3.1, SPEC-AI R2), beside `a a`
// (ask), `a s` (summarize) and `a k` (cards):
// - `a d` documentar: the selection, else the whole note, reorganised as
//   a structured document — a proposal in the inline diff, accepted like
//   any `ga` proposal (a / s / X / r);
// - `a c` canvas: the selection, else the caret's paragraph, else the note
//   (reader) becomes a concept map, a new "<nota> (mapa).canvas" beside the
//   note (`canvas.create`; on a server book through the Mac's `lpk_`, so
//   origin `ai:mac` and "Desfazer alteração da IA"), opened in a split;
// - `a r` revisar: the panel asked for a review, with read tools only (a
//   review never edits the note).
// All of them go through the gate and the consent first; with AI off
// they show the one "IA não configurada" line.

extension AppState {
    /// `Space a d`.
    func aiDocumentNote() {
        guard inAppAI.isOn else { aiNotConfigured(); return }
        guard isNoteOpen else { showToast("Abra uma nota para documentar.", tone: .info); return }
        if let editor = paneEditor(focusedLeaf) ?? (isEditing ? activeEditor : nil) {
            guard editor.isEditable else {
                showToast("Somente leitura: esta nota não pode ser alterada.", tone: .warning)
                return
            }
            let ns = editor.buffer.text as NSString
            var r = editor.selectionUTF16Range
            if r.length == 0 { r = NSRange(location: 0, length: ns.length) }
            guard r.length > 0, !ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                showToast("A nota está vazia.", tone: .info)
                return
            }
            inAppAI.menuTarget = AISelectionTarget(range: r, text: ns.substring(with: r), base: editor.buffer.text, editor: editor)
        } else {
            let base = openNoteText
            guard !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                showToast("A nota está vazia.", tone: .info)
                return
            }
            let all = NSRange(location: 0, length: (base as NSString).length)
            inAppAI.menuTarget = AISelectionTarget(range: all, text: base, base: base, editor: nil)
        }
        startAISuggestion(.documentar)
    }

    /// `Space a r`.
    func aiReviewNote() {
        guard inAppAI.isOn else { aiNotConfigured(); return }
        guard isNoteOpen else { showToast("Abra uma nota para revisar.", tone: .info); return }
        openAIPanel(note: true, prompt: Self.aiReviewPrompt, readOnly: true)
    }

    static let aiReviewPrompt = """
    Revise esta nota como um editor atento: aponte erros, trechos confusos, contradições, lacunas e o que falta \
    para ela cumprir o objetivo, citando as linhas. Termine com as três mudanças mais importantes. Não altere a nota.
    """

    /// `Space a c`.
    func aiCanvasFromSelection() {
        guard inAppAI.isOn else { aiNotConfigured(); return }
        guard isNoteOpen, let book = openBook, let notePath = panePath(focusedLeaf) ?? openNotePath else {
            showToast("Abra uma nota para gerar um canvas.", tone: .info)
            return
        }
        guard explorer.isLocal || can("note.create") else {
            showToast("Seu papel neste livro não permite criar notas.", tone: .warning)
            return
        }
        let text: String
        if let editor = paneEditor(focusedLeaf) ?? (isEditing ? activeEditor : nil) {
            let ns = editor.buffer.text as NSString
            var r = editor.selectionUTF16Range
            if r.length == 0 { r = Self.paragraphRange(ns, at: editor.cursorUTF16Offset) }
            text = r.length > 0 ? ns.substring(with: r) : ""
        } else {
            text = openNoteText
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("Selecione o texto que vira canvas.", tone: .info)
            return
        }
        let provider: any AIModelProvider
        switch inAppAI.makeProvider() {
        case .success(let p): provider = p
        case .failure(let e): showToast(e.messagePT, tone: .warning); return
        }
        let leaf = focusedLeaf
        Task { @MainActor [weak self] in
            guard let self, let gate = await self.aiGate(provider) else { return }
            guard gate.1 == .write else {
                self.showToast("A política de IA deste livro não permite criar notas.", tone: .warning)
                return
            }
            self.showToast("Gerando o canvas…", tone: .info)
            let sketch: AIHelpers.CanvasSketch
            do {
                sketch = try await AIHelpers.canvasFromText(text, provider: provider)
            } catch {
                self.showToast(aiProviderError(error).messagePT, tone: .warning)
                return
            }
            let existing = Set(self.explorer.tree.allNotes.map(\.path))
            let path = AIHelpers.canvasPath(beside: notePath, existing: existing)
            guard let executor = await self.aiExecutor(book, provider: provider.kind) else { return }
            let args = AIHelpers.canvasCreateArgs(path: path, sketch)
            let call = AIOpCall(op: "canvas.create", note: nil, args: JSONText.stringify(args, indent: "").str,
                                read: false, destructive: false)
            let status = await executor.execute(call, tainted: false) { [weak self] wait in
                self?.aiServerApprovalWaiting(wait, book: book)
            }
            switch status {
            case let .ok(result, changesetID, _):
                let created = (try? JV.parse(result))?["result"]?["path"]?.s.str ?? path
                await self.aiCanvasCreated(created, book: book, changesetID: changesetID, from: leaf)
            case let .failed(message, _):
                self.showToast(message, tone: .warning)
            case .denied:
                self.showToast("Aprovação negada; nada foi criado.", tone: .info)
            case .cancelled:
                break
            }
        }
    }

    /// List the new canvas, open it beside the note, offer the undo.
    private func aiCanvasCreated(_ path: String, book: Book, changesetID: String?, from leaf: PaneLeafID) async {
        switch explorer.source {
        case .local: explorer.rescanLocal()
        case let .remote(vault): await refreshRemoteListing(vault)
        case .none: break
        }
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        if let cs = changesetID, let key = book.accountKey {
            inAppAI.ownChangesets.insert(cs)
            showToast("Canvas criado: \(name)", tone: .success, action: ShellToast.Action(title: "Desfazer alteração da IA") { [weak self] in
                self?.revertAIChangeset(id: cs, account: key)
            })
        } else {
            showToast("Canvas criado: \(name)", tone: .success)
        }
        // The local listing rescans off the main thread: give it a beat.
        if case .local = explorer.source { try? await Task.sleep(for: .milliseconds(250)) }
        guard openBook?.id == book.id else { return }
        openNoteIn(path, where: .vsplit, from: leaf)
    }
}
