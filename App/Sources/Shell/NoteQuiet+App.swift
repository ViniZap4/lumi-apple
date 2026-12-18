import SwiftUI
import LumiKit
import LumiUI

// The quiet note in a pane, a whole note (SPEC-QUADRO-VIVO §10.5, §11.1,
// §20 M2): every note gets the conversation line pinned to the bottom of
// its column and the sheet over it; an issue note gets the properties
// line under its title and the grid in its place (`Space v p`, or the
// Lateral rail on a wide pane). One conversation model per pane; while
// its sheet is open the key router gives it the keys before any editor
// (the editor lets go of the keyboard and gets it back, caret kept, on
// close).

extension AppState {
    /// Where a note's device state lives (D4): the account and book of a
    /// bound book, the folder of a local one.
    func noteStateKey(_ book: ProjectBook, path: String) -> NoteStateKey? {
        switch book.source {
        case let .remote(vault):
            guard let account = book.store.replicaAccount else { return nil }
            return NoteStateKey(account: account, vault: vault, note: path)
        case let .local(root):
            return NoteStateKey(account: nil, book: root.standardizedFileURL.path, note: path)
        case .none:
            return nil
        }
    }

    /// The book's `comments.heading` (§10.1; nil book: the defaults only).
    func commentsHeading(_ book: ProjectBook?) -> String {
        book.map { settings(of: $0).projects2.commentsHeading } ?? ""
    }

    /// The comment author of `book` (§10.2).
    func commentAuthor(_ book: ProjectBook) -> String {
        if case .local = book.source { return QVLocalAuthor.name() }
        return book.store.replicaAccount?.username ?? activeAccount?.username ?? ""
    }

    /// Every live conversation (panes and issue panels).
    var allConversations: [NoteConversation] {
        Array(noteConversations.values) + p2Models.values.map(\.conversation)
    }

    /// The LGPD wipe of conversation state (D4): what memory holds goes
    /// first, so no later flush can write it back, then the files.
    func wipeNoteState(account: AccountKey, vaultID: UUID?) {
        let vault = vaultID?.uuidString.lowercased()
        for c in allConversations where c.key?.account == account && (vault == nil || c.key?.book == vault) { c.forget() }
        NoteStateStore.shared.wipe(account: account, vault: vaultID)
    }

    /// A book leaves this device (removed, unlinked).
    func wipeNoteState(book: Book) {
        if let key = book.accountKey, let vault = book.vaultUUID {
            wipeNoteState(account: key, vaultID: vault)
        } else if let path = book.path {
            let folder = URL(fileURLWithPath: path).standardizedFileURL.path
            for c in allConversations where c.key?.account == nil && c.key?.book == folder { c.forget() }
            NoteStateStore.shared.wipe(localBook: folder)
        }
    }

    /// The conversation of a pane's note (created on first use).
    func noteConversation(_ leaf: PaneLeafID) -> NoteConversation {
        if let c = noteConversations[leaf] { return c }
        let c = NoteConversation()
        noteConversations[leaf] = c
        c.run = { [weak self, weak c] path, op, args in
            guard let self, let book = self.projectBook(for: leaf) else { return nil }
            let backend = AppProjectBackend(app: self, book: book)
            _ = try await backend.runNote(op, path: path, args: .obj(pairs: args.map { (GS($0.0), $0.1) }))
            if c?.path == path { c?.update(text: self.paneText(leaf)) }
            return backend.undoToken()
        }
        // "não verificado" (§10.5): the ledger's word, on bound books only
        c.onOpen = { [weak self, weak c] in
            guard let self, let c else { return }
            self.takeKeysFromEditor(leaf)
            guard let book = self.projectBook(for: leaf), case .remote = book.source else { return }
            c.verify { path in try? await AppProjectBackend(app: self, book: book).runNote("comment.list", path: path, args: .obj([:])) }
        }
        c.onClose = { [weak self] in self?.returnKeysToEditor(leaf) }
        c.onReplay = { [weak self] toks in self?.replayKeysToShell(toks) }
        c.undo = { [weak self] token in
            guard let self else { return }
            let book = self.projectBook(for: leaf) ?? self.openProjectBook
            do {
                try await AppProjectBackend(app: self, book: book).revert(token)
                self.showToast(L("projects.toast.undone"), tone: .info)
            } catch {
                self.showToast(ProjectError.message(error, fallback: L("projects.error.undo")), tone: .warning)
            }
            self.noteConversations[leaf]?.update(text: self.paneText(leaf))
        }
        c.onFlash = { [weak self] text, warn in self?.showToast(text, tone: warn ? .warning : .success) }
        c.onShell = { [weak self] cmd in
            if cmd == "hints.start" { self?.startHints() } else { self?.showHelp = true }
        }
        return c
    }

    /// `C` in a whole note: a new conversation (the sheet with the composer).
    func commentNewInPane() {
        guard noteLayout.notePath(focusedLeaf) != nil else { return }
        let c = noteConversation(focusedLeaf)
        guard c.canComment else { showToast(L("props.read_only"), tone: .warning); return }
        c.open(compose: true)
    }

    /// The palette's "Issue: vincular link externo" (`link.item.add`,
    /// SPEC-KEYMAP §4.1): the paste box of the issue open in the focused
    /// pane's panel, or of the issue under its cursor, or of the issue note
    /// open in the pane (the empty section never shows: this, `a` and
    /// `+ propriedade` add the first link); else a notice.
    func linkAddFromPalette() {
        if let vm = p2Models[focusedLeaf], vm.paletteLinkAdd() { return }
        if let path = noteLayout.notePath(focusedLeaf), issueFrontmatter(path, in: projectBook(for: focusedLeaf)) != nil {
            guard can("note.edit", inBook: paneBookID(focusedLeaf)) else { showToast(L("props.read_only"), tone: .warning); return }
            let f = IssueLinksFocus(leaf: focusedLeaf, path: path)
            f.box = IssueLinkBox()
            propsFocus = nil
            issueLinksFocus = f
            return
        }
        showToast(L("palette.link_add.no_issue"), tone: .warning)
    }

    /// `Space v c`: the open issue panel's sheet, else the pane's.
    func toggleComments() {
        if let vm = p2Models[focusedLeaf], vm.panelOpen {
            vm.commentSheet()
            return
        }
        guard noteLayout.notePath(focusedLeaf) != nil else { return }
        noteConversation(focusedLeaf).toggle()
    }

    /// `Space v p`: the open issue panel's grid, else the pane's
    /// (remembered per device for panes, `props_open_note`).
    func togglePropsGrid() {
        if let vm = p2Models[focusedLeaf], vm.panelOpen {
            vm.togglePanelGrid()
            return
        }
        preferences.propsOpenNote.toggle()
    }

    /// The focused pane's sheet reads the keyboard (open, not typing in
    /// the composer): the key router asks before any editor sees a key.
    var paneSheetHasKeys: Bool { focusedSheet != nil }

    /// The focused pane's open sheet: its issue panel's, else the note's.
    private var focusedSheet: NoteConversation? {
        if let vm = p2Models[focusedLeaf], vm.panelOpen, vm.conversation.wantsKeys { return vm.conversation }
        if let c = noteConversations[focusedLeaf], c.wantsKeys { return c }
        return nil
    }

    /// Keys with a pane's sheet open (context `comments`); false: not its.
    func handleConversationKey(_ k: KeyStroke) -> Bool {
        guard let c = focusedSheet, let tok = ConvKeys.token(k) else { return false }
        return c.handle(tok)
    }

    /// The sheet opened over a pane in Live / Source: its editor lets go
    /// of the keyboard (the caret stays in the text view).
    func takeKeysFromEditor(_ leaf: PaneLeafID) {
        #if canImport(AppKit)
        if let window = NSApp.keyWindow, let text = window.firstResponder as? NSTextView, text.isEditable {
            sheetEditor[leaf] = SheetEditorRef(view: text)
            window.makeFirstResponder(nil)
        }
        #endif
    }

    /// The sheet closed: the editor it came from takes the keyboard back,
    /// caret where it was.
    func returnKeysToEditor(_ leaf: PaneLeafID) {
        #if canImport(AppKit)
        guard let view = sheetEditor.removeValue(forKey: leaf)?.view, let window = view.window else { return }
        let sel = view.selectedRanges
        window.makeFirstResponder(view)
        view.selectedRanges = sel
        #endif
    }

    /// A pane closed: its conversation goes (after its last flush).
    func pruneNoteConversations() {
        for leaf in noteConversations.keys where noteLayout.notePath(leaf) == nil {
            noteConversations[leaf]?.flush()
            noteConversations[leaf] = nil
            #if canImport(AppKit)
            sheetEditor[leaf] = nil
            #endif
        }
    }
}

/// A pane's note with its quiet line and conversation (§10.5).
struct QuietNoteColumn: ViewModifier {
    let leaf: PaneLeafID
    let path: String
    let revision: Int
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let c = appState.noteConversation(leaf)
        content
            .modifier(ConversationColumn(conversation: c, lineFocused: false,
                                         keyboard: appState.focusedLeaf == leaf, hintPrefix: "note.\(leaf.raw)",
                                         measure: 760,
                                         tapLine: { if c.conv.show { c.open() } else { appState.commentNewInPane() } }))
            // the sheet takes the pane's surface (NotePanes paints theme.background)
            .environment(\.noteColumnSurface, theme.background)
            .task(id: "\(path)#\(revision)#\(appState.paneBookID(leaf) ?? "")") {
                guard let book = appState.projectBook(for: leaf) else { return }
                c.bind(path: path, key: appState.noteStateKey(book, path: path))
                c.me = appState.commentAuthor(book)
                c.canComment = appState.can("note.edit", inBook: appState.paneBookID(leaf)) || appState.can("note.comment", inBook: appState.paneBookID(leaf))
                // the pane's text may lag the first pass (a session joining)
                for _ in 0..<20 {
                    let text = appState.paneText(leaf)
                    if !text.isEmpty { c.update(text: text); break }
                    try? await Task.sleep(for: .milliseconds(150))
                    if Task.isCancelled { return }
                }
                await appState.loadPropMembers(book)
                c.members = appState.propSources(for: book).members
            }
            .onDisappear {
                c.flush()
                DispatchQueue.main.async { appState.pruneNoteConversations() }
            }
    }
}

#if canImport(AppKit)
/// The editor a pane's sheet took the keyboard from (weak: the view may go).
struct SheetEditorRef {
    weak var view: NSTextView?
}
#endif
