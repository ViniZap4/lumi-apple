import SwiftUI
import LumiKit
import LumiUI

// The issue panel's body IS the note (SPEC-QUADRO-VIVO §11): the panel
// mounts the app's own note editor (Live, the vim engine, the user's
// `.vimrc`) over the note's document in the pane's book: the live session
// on a bound book (minimal ranged ops, the CRDT's own-edit undo, shared
// with any pane on the same note through the fan-out), the pooled buffer
// on a local book (saved shortly after each change). The editor shows the
// note's editable window only (no frontmatter, no comments section).

extension AppState {
    /// The editor settings the panels' body editors use.
    func panelEditorConfig(leaf: PaneLeafID) -> PanelEditorConfig {
        PanelEditorConfig(vimEnabled: preferences.vimEnabled, options: vimEditorOptions, vimrc: preferences.parsedVimrc,
                          blockCursor: preferences.vimBlockCursor, jjEscape: preferences.jjEscapeMapping,
                          presentation: livePresentation(baseURL: nil, vaultRoot: paneSource(leaf)?.localRoot, live: true,
                                                         statusBook: paneBookSettings(leaf)),
                          onOpenLink: { [weak self] in self?.openLiveLink($0, from: leaf) },
                          // the hover card: the pane's delay and lifecycle (SPEC-PARTE2 §4.1)
                          onHoverLink: { [weak self] link, rect in self?.liveLinkHovered(link, rect: rect, from: leaf) },
                          onKeyHover: { [weak self] link in self?.hoverPanelLink(link, leaf: leaf) },
                          onHostCommand: { [weak self] in self?.performHostCommand($0) })
    }

    /// `K` in a panel body: the hover card of the link under the cursor,
    /// as `K` in a pane's editor (keyboard card, focus returns after it).
    func hoverPanelLink(_ link: LinkAt?, leaf: PaneLeafID) {
        guard let link else { showToast(L("links.toast.no_link_cursor"), tone: .warning); return }
        guard let target = hoverTarget(href: link.href, from: leaf, wiki: link.wiki) else { return }
        let extras = hoverExtras(link.href, from: leaf, wiki: link.wiki)
        let frame = paneGlobalFrames[leaf] ?? CGRect(origin: hintRegistry.globalOrigin, size: hintRegistry.bounds.size)
        let rect = CGRect(x: frame.maxX - 420, y: frame.minY + 120, width: 1, height: 1)
        hoverReturnSlot = currentSlot
        resignTextResponder()
        hoverIntent.showNow(HoverRequest(target: target, rect: rect, fromLeaf: leaf, keyboard: true,
                                         notice: extras.0, source: extras.1), key: target.key)
    }

    /// The note editor factory of a project pane's issue panel.
    func panelNoteEditor(leaf: PaneLeafID) -> PanelNoteEditorFactory {
        PanelNoteEditorFactory { req in
            AnyView(PanelNoteEditorHost(leaf: leaf, path: req.path, hooks: req.hooks, config: req.config, editing: req.editing))
        }
    }
}

/// Binds the panel's editor to the note's document for as long as the
/// panel shows the note. The editor itself mounts only while `editing`:
/// the panel reads first (SPEC-QUADRO-VIVO §11 "Reading first"), and the
/// bound document keeps feeding its text meanwhile.
struct PanelNoteEditorHost: View {
    let leaf: PaneLeafID
    let path: String
    let hooks: PanelEditorHooks
    let config: PanelEditorConfig
    var editing = true

    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var local: EditorState?
    @State private var localKey: String?
    @State private var session: OpenNoteSession?
    @State private var window: PanelBodyDocument?
    @State private var saveTask: Task<Void, Never>?

    private var owner: String { "ipanel\(leaf.raw)" }

    var body: some View {
        // one container: its task / onDisappear bind the note for the
        // host's whole life, whichever branch shows
        ZStack(alignment: .topLeading) {
            if !editing {
                Color.clear.frame(width: 0, height: 0)
            } else if let local {
                PanelBodyEditorView(text: Binding(
                    get: { P2BodyEdit.shown(local.currentText) },
                    set: { new in
                        let full = P2BodyEdit.splice(local.currentText, shown: new)
                        guard full != local.currentText else { return }
                        local.currentText = full
                        hooks.text(full)
                        scheduleSave(local)
                    }), config: config, hooks: hooks)
            } else if let window, let session, session.hasSynced {
                PanelBodyEditorView(document: window, config: config, hooks: hooks)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L("panes.connecting_live")).font(.system(size: 11)).foregroundStyle(theme.ramp.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
            }
        }
        .task(id: path) { bind() }
        // the panel's header and timeline start from the note's text
        .onChange(of: session?.hasSynced ?? false) { _, synced in if synced, let s = session { mountWindow(s) } }
        .onDisappear { unbind() }
    }

    private func scheduleSave(_ doc: EditorState) {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, doc.isDirty else { return }
            doc.save()
        }
    }

    private func bind() {
        unbind()
        switch appState.paneSource(leaf) {
        case let .local(root)?:
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return }
            let key = appState.paneDocKey(path, leaf: leaf)
            let p = path
            localKey = key
            local = appState.localDocs.acquire(key) {
                let e = EditorState()
                e.load(noteID: p, at: url, vaultRoot: root)
                return e
            }
            if let local { hooks.text(local.currentText) }
        case let .remote(vault, store)?:
            guard LumiCRDT.isSupported, let row = store.notes.first(where: { $0.path == path || $0.id == path }) else { return }
            guard let s = store.acquireSession(vaultID: vault, noteID: row.id, user: appState.paneAwarenessUser(leaf), mode: .edit) else { return }
            session = s
            if s.hasSynced { mountWindow(s) }
        case nil:
            break
        }
    }

    /// The editor's window over the synced note (never before the first
    /// SyncStep2: an editor starts from the replica's text, CRDT §2.2.4).
    private func mountWindow(_ s: OpenNoteSession) {
        guard window == nil, s.hasSynced else { return }
        let doc = PanelBodyDocument(base: appState.docView(for: s, owner: owner))
        doc.onFullText = hooks.text
        window = doc
        hooks.text(s.text)
    }

    private func unbind() {
        if let local, let key = localKey {
            saveTask?.cancel()
            if local.isDirty { local.save() }
            appState.localDocs.release(key, session: local, defer: true)
            // the board's rows (progress, counts) follow the saved note
            appState.projectIssuesChanged()
        }
        local = nil
        localKey = nil
        if let s = session {
            appState.fanoutViews = appState.fanoutViews.filter { !$0.key.hasPrefix(owner + "#") }
            if let store = appState.storeHolding(s) { store.releaseSession(s, defer: true) } else { s.destroy() }
        }
        session = nil
        window = nil
    }
}
