import SwiftUI
import LumiKit
import LumiUI

// Projects v2 (SPEC-PROJECTS-V2 §6, P3 core): on a model-2 book a
// `lumi: project` note reads as the v2 project view — Lista, Quadro and
// Árvore (and the six views of SPEC-NAVEGACAO-PROJETOS) over the book's
// issues — in whatever pane holds it (the overview note, `scope: all`,
// included). v1 books keep the old sheet. Keys reach `P2ViewModel`
// through the pane's structured key sink, once: the view draws and never
// handles keys itself; a whole shell chord the view held (`g b`) is
// handed to the shell, and `Space` is never the view's.

extension AppState {
    /// The book runs projects model 2.
    func isModel2(_ book: ProjectBook) -> Bool { settings(of: book).projects2.isModel2 }

    /// A v2 project note: model-2 book, frontmatter `lumi: project`.
    func isProjectV2Note(_ path: String, in book: ProjectBook) -> Bool {
        guard isModel2(book), path.hasSuffix(".md"), let fm = tableFrontmatter(path: path, in: book) else { return false }
        return fm.pmString("lumi") == "project"
    }

    /// The key a v2 view gets from a shell stroke (nil: not the view's).
    static func p2KeyToken(_ k: StructuredKey, picking: Bool) -> String? {
        if k.meta || k.alt { return nil }
        if k.ctrl {
            guard k.key.count == 1 else { return nil }
            return "<C-" + k.key.lowercased() + ">"
        }
        switch k.key {
        case "Enter": return "<CR>"
        case "Escape": return "<Esc>"
        case " ": return "<Space>"
        case "Backspace": return "<BS>"
        case "Tab": return k.shift ? "<S-Tab>" : "<Tab>"
        case "ArrowDown": return picking ? "<Down>" : "j"
        case "ArrowUp": return picking ? "<Up>" : "k"
        case "ArrowLeft": return picking ? nil : "h"
        case "ArrowRight": return picking ? nil : "l"
        default: return k.key.count == 1 ? k.key : nil
        }
    }
}

/// The v2 project view of one pane.
struct P2ProjectPane: View {
    let leaf: PaneLeafID
    let path: String
    let revision: Int

    @Environment(AppState.self) private var appState
    @State private var model: P2ViewModel?
    /// One owner per view instance: when the pane remounts (a server book
    /// reopening its session, a revision change) the new instance appears
    /// before the old one disappears, and a path-only owner let the old
    /// `onDisappear` wipe the new key sink, so hjkl fell through to the
    /// reader ("no link here") while the mouse still worked (LUMI-251).
    @State private var instance = UUID().uuidString
    private var owner: String { "project2:" + path + "#" + instance }

    var body: some View {
        Group {
            if let model {
                P2ProjectView(model: model, resign: { appState.resignTextResponder() })
                    // the panel's body is the note's own editor (SPEC-QUADRO-VIVO §11)
                    .environment(\.panelNoteEditor, appState.panelNoteEditor(leaf: leaf))
                    .environment(\.panelEditorConfig, appState.panelEditorConfig(leaf: leaf))
                    // full screen, the open grid may sit in the Lateral rail (§11.1)
                    .environment(\.issuePropsPlacement, IssuePropsPlacement(stored: appState.preferences.issueProps))
                    // links in the panel's prose (rendered body, comments) hover like the reader's
                    .environment(\.markdownLinkHover, appState.linkHover(from: leaf))
                    // the panel's prose resolves, hovers and drags its links
                    // from the issue note (§11); a card dragged off the board
                    // is a link drag (SPEC-NAVEGACAO §5.6)
                    .environment(\.markdownLinkScope, appState.linkScope(from: leaf))
                    .environment(\.markdownLinkDrag, appState.linkDrag(from: leaf))
            } else {
                NoteSkeleton()
            }
        }
        .onAppear(perform: mount)
        .onDisappear {
            appState.structuredKeySinks.set(nil, for: leaf, owner: owner)
            if let model, appState.p2Models[leaf] === model { appState.p2Models[leaf] = nil }
        }
        .task(id: revision) {
            guard let model, revision > 0 else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await model.reload()
        }
        .onChange(of: appState.focusedLeaf) { _, leaf in
            register()
            // landing (§3.1): arriving in the pane focuses the body
            if leaf == self.leaf, let model, !model.panelEditing { model.land() }
        }
    }

    private func mount() {
        if model != nil { register(); return }
        guard let book = appState.projectBook(for: leaf) ?? Optional(appState.openProjectBook) else { return }
        let backend = AppProjectBackend(app: appState, book: book)
        let config = appState.settings(of: book).projects2
        let me = appState.activeAccount?.username ?? ""
        let loader: P2ViewModel.Loader = { [weak appState] in
            let today = PMDate.today()
            switch book.source {
            case let .local(root):
                _ = appState
                return await P2Loader.local(root: root, config: config, today: today, me: me)
            default:
                return try await P2Loader.remote(backend: backend, config: config, today: today, me: me)
            }
        }
        let m = P2ViewModel(backend: backend, scope: path, loader: loader)
        if case .local = book.source { m.commentAuthor = QVLocalAuthor.name() } else { m.commentAuthor = me }
        // The view is remembered per project, per device (§2); a history
        // entry (back, forward, a remount) restores its own state (§5) and
        // `Space P c` asks for a view explicitly.
        m.displayMemory = ProjectDisplayMemory(book: appState.openBook?.id ?? "", project: path)
        if let state = appState.p2EntryState(leaf, path: path) {
            m.restore(state)
        } else {
            m.restoreDisplay()
            if let want = appState.pendingP2View, want.path == path { m.setView(want.view) }
        }
        if appState.pendingP2View?.path == path { appState.pendingP2View = nil }
        m.panelDock = appState.panelDockPreference
        // typed properties: the book's notes, tags, members and schema (SPEC-PROPRIEDADES §3)
        m.propSources = { [weak appState] in appState?.propSources(for: book) ?? PropSources(today: PMDate.today()) }
        Task { [weak appState, weak m] in
            await appState?.loadPropMembers(book)
            m?.conversation.members = appState?.propSources(for: book).members ?? []
        }
        // the quiet note (SPEC-QUADRO-VIVO §10.5, §11.1): the device state
        // of each note (D4), the grid remembered open or closed
        m.noteStateKey = { [weak appState] p in appState?.noteStateKey(book, path: p) }
        m.panelPropsOpen = appState.preferences.propsOpenPanel
        m.onPropsOpen = { [weak appState] open in appState?.preferences.propsOpenPanel = open }
        // comments and captures of a bound book go through the device's queue
        if case let .remote(vault) = book.source, let account = book.store.replicaAccount { m.unsentScope = (account, vault) }
        m.unsent = appState.unsent
        m.conversation.queue = { [weak appState] path, op, args in
            guard let appState else { throw ProjectError(L("projects.error.book_closed")) }
            return try appState.unsentComment(path, op: op, args: args, in: book)
        }
        m.queueIssue = { [weak appState] line, call in
            guard let appState else { throw ProjectError(L("projects.error.book_closed")) }
            return try appState.unsentIssue(line, args: call.args, in: book)
        }
        // the panel's editor lets go of the keyboard while the sheet is open
        // and takes it back, caret kept, when it closes (§10.5)
        let opened = m.conversation.onOpen, closed = m.conversation.onClose
        m.conversation.onOpen = { [weak appState] in appState?.takeKeysFromEditor(leaf); opened?() }
        m.conversation.onClose = { [weak appState] in closed?(); appState?.returnKeysToEditor(leaf) }
        m.conversation.onReplay = { [weak appState, weak m] toks in
            // the panel's own keys first (`Space v p`), else the shell's
            guard let m else { return }
            let rest = toks.drop { m.handleKey($0) }
            if !rest.isEmpty { appState?.replayKeysToShell(Array(rest)) }
        }
        m.conversation.onShell = { [weak appState] cmd in
            if cmd == "hints.start" { appState?.startHints() } else { appState?.showHelp = true }
        }
        m.onDockChange = { [weak appState] side in appState?.panelDockPreference = side }
        // the panel editor's `Ctrl-w` toward a pane (§3.2): the shell moves
        m.onPaneMove = { [weak appState] dir in appState?.performPane(.move(dir)) ?? false }
        let leaf = self.leaf
        m.onOpen = { [weak appState] p, split in
            appState?.p2StateChanged(leaf)   // back returns to this card (§5)
            appState?.openNoteIn(p, where: split ? .vsplit : .current, from: leaf, sameBook: true)
        }
        m.onOverview = { [weak appState] in
            appState?.navigateToProjectV2(ProjectOpen(view: nil, split: false, plan: false, pick: false, overview: true))
        }
        m.onFlash = { [weak appState, weak m] text, warn, token in
            guard let appState else { return }
            if !warn, let token, let m {
                appState.showToast(text, tone: .success, action: ShellToast.Action(title: L("projects.toast.undo")) { [weak m] in
                    Task { @MainActor in await m?.undo(token: token) }
                })
            } else {
                appState.showToast(text, tone: warn ? .warning : .success)
            }
        }
        m.onCopyLink = { [weak appState] p in appState?.copyProjectLink(p) }
        // issue links (SPEC-PROJECTS §3.4): the system browser, on an explicit act only
        m.onOpenExternal = { [weak appState] url in appState?.openIssueLink(url, from: leaf) }
        m.onCopyText = { [weak appState] text in appState?.copyIssueLink(text) }
        // links in the panel resolve from the issue note (SPEC-QUADRO-VIVO §11)
        m.onLink = { [weak appState, weak m] url, path in
            guard let appState else { return false }
            return appState.routeReaderURL(url, from: leaf, context: path.isEmpty ? nil : LinkContext(path: path, text: m?.panelText ?? ""))
        }
        // Bound books: projects, the overview and issues get their kind
        // icons from the index the view already loaded (LUMI-273).
        if case .remote = book.source, !book.isForeign {
            m.onLoaded = { [weak appState] b in appState?.learnKindMetas(KindLearning.metas(book: b)) }
        }
        m.onReplay = { [weak appState] toks in appState?.replayKeysToShell(toks) }
        m.onWrote = { [weak appState] in
            guard let appState else { return }
            appState.projectIssuesChanged()
            for other in appState.projectPanes.values { Task { await other.changed() } }
        }
        m.onStateChange = { [weak appState] in appState?.p2StateChanged(leaf) }
        model = m
        appState.p2Models[leaf] = m
        appState.p2StateChanged(leaf)
        register(m)
        if appState.focusedLeaf == leaf { DispatchQueue.main.async { appState.resignTextResponder() } }
        Task { @MainActor in await m.reload() }
    }

    private func register(_ m: P2ViewModel? = nil) {
        guard let model = m ?? model else { return }
        appState.structuredKeySinks.set({ k in
            let picking = model.picker != nil || model.viewPicker != nil || model.groupPicker != nil
            guard let tok = AppState.p2KeyToken(k, picking: picking) else { return false }
            return model.handleKey(tok, text: k.key.count == 1 ? k.key : nil)
        }, for: leaf, owner: owner)
    }
}
