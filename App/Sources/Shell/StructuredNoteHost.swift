import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// Board / Canvas in any pane (SPEC-PARTE2 §5–6), registered through
// `NoteViewHooks`: kanban → Board | Source, canvas → Canvas | Source. The
// primary pane and every split pane render `StructuredPane`, which wraps
// LumiUI's `StructuredNoteView`:
//   - server notes join the note's live session from the pane shell's
//     pool (`NoteViewContext.acquireSession`) through a DocumentFanout
//     view, so a Board and a Source editor on one note (two panes) edit
//     one replica; the protocol's join rules stay in the host — REST body
//     read-only until the first SyncStep2, "Load file contents" for an
//     uninitialised note;
//   - local notes write through the pooled `EditorState` and save
//     verbatim (no frontmatter rewrite);
//   - file nodes / card links open here, in a split (`⌃w f`, ⌘-click) or
//     in the browser (link nodes);
//   - keys go to the focused pane's board / canvas first
//     (`structuredKeySinks`, see `AppState.routeShellKey`).

extension NoteViewHooks {
    static func registerStructured() {
        // Reading | Edit | Source (SPEC-PARTE2 §5a): Reading is the
        // read-only board / canvas, Edit the interactive one.
        // One host per note: a pane that moves to another note mounts a
        // fresh host (its own buffer, session and token).
        register(.kanban, views: [.reading, .board, .source]) { ctx in AnyView(StructuredPane(context: ctx).id(ctx.notePath)) }
        register(.canvas, views: [.reading, .canvas, .source]) { ctx in AnyView(StructuredPane(context: ctx).id(ctx.notePath)) }
    }
}

/// A live session seen through one fan-out view: edits reach the other
/// editors on the note; the join state comes from the session.
@MainActor
final class FanoutStructuredSession: StructuredSession {
    let session: OpenNoteSession
    let view: DocumentFanout.View

    init(session: OpenNoteSession, view: DocumentFanout.View) {
        self.session = session
        self.view = view
    }

    var text: String { view.text }
    var isEditable: Bool { view.isEditable }
    var changeHandler: ((DocumentChange) -> Void)? {
        get { view.changeHandler }
        set { view.changeHandler = newValue }
    }
    func applyLocal(_ edits: [TextEdit]) { view.applyLocal(edits) }
    func applyOp(_ edits: [TextEdit]) { view.applyOp(edits) }
    func applyAI(_ edits: [TextEdit]) { view.applyAI(edits) }
    func undo() -> Bool { view.undo() }
    func redo() -> Bool { view.redo() }
    func breakUndoGroup() { view.breakUndoGroup() }
    var phase: EditorSnapshot.Phase { session.phase }
    var hasSynced: Bool { session.hasSynced }
    var emptyAtSync: Bool { session.emptyAtSync }
    var termination: SessionTermination? { session.termination }
    var peers: [PeerPresence] { session.peers }
    var isDestroyed: Bool { session.isDestroyed }
    var mode: SyncMode { session.mode }
    func initialiseFromFile(_ body: String) -> Bool { session.initialiseFromFile(body) }
}

extension AppState {
    /// Notes offered by the canvas file-node picker (no canvases).
    var structuredNoteRefs: [CanvasNoteRef] {
        explorer.tree.allNotes.compactMap { e in
            let p = e.note?.path ?? e.path
            guard !p.isEmpty, !NoteKind.isCanvasPath(p) else { return nil }
            return CanvasNoteRef(path: p, title: e.name)
        }
    }

    /// Body of a book note by book-relative path (canvas file previews).
    /// The body of note `path` in pane `leaf`'s book (a cross-book pane:
    /// its own folder buffer / file or its account's store).
    func structuredNoteBody(_ path: String, leaf: PaneLeafID?) async -> String? {
        guard let b = paneBookID(leaf) else { return await structuredNoteBody(path) }
        guard let book = projectBook(id: b) else { return nil }
        switch book.source {
        case .local:
            return liveNoteText(path, in: book).map { FrontmatterParser.split($0).body }
        case .remote:
            guard let id = noteID(path, in: book) else { return nil }
            return try? await book.store.noteBody(noteID: id)
        case .none:
            return nil
        }
    }

    func structuredNoteBody(_ path: String) async -> String? {
        if let doc = localDocs.peek(path) { return doc.currentText }
        switch explorer.source {
        case let .local(root):
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root),
                  let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return FrontmatterParser.split(raw).body
        case .remote:
            guard let row = remoteVaultsStore.notes.first(where: { $0.path == path || $0.id == path }) else { return nil }
            return try? await remoteVaultsStore.noteBody(noteID: row.id)
        case .none:
            return nil
        }
    }

    /// Canvas file nodes and card links (`⏎`/`gf` here, `⌃w f` / ⌘-click
    /// in a vertical split) and link nodes (the browser). Canvas file
    /// paths are book paths (Obsidian), not relative to the canvas.
    func openStructuredLink(_ href: String, _ target: StructuredOpenTarget, from leaf: PaneLeafID?) {
        switch target {
        case .external:
            openExternal(href, from: leaf)
        case .current, .split:
            let where_: LinkOpenWhere = target == .split ? .vsplit : .current
            // A canvas file node's `subpath` (`plan.md#Riscos`, `#^id`).
            let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let path = NoteTree.normalizePath(parts[0])
            let anchor = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
            // A cross-book pane resolves through the link table, in its
            // own book (SPEC-PARTE2 §3.1).
            if !isCrossBook(leaf), noteExists(path) {
                openNoteIn(path, where: where_, from: leaf)
                if let anchor { revealAnchor(anchor, path: path, leaf: where_ == .current ? leaf : nil) }
            } else {
                // A card link (`[[x]]`, `x.md`): the shared link table.
                openLink(href, where: where_, from: leaf)
            }
        }
    }
}

/// A pending `g` (for `g p` over the board's own keys).
final class GPending { var g = false }

/// Board / Canvas for one pane.
struct StructuredPane: View {
    let context: NoteViewContext
    @Environment(AppState.self) private var appState
    @State private var handle: NoteViewSession?
    @State private var localText: MemoryLiveText?
    /// This host's token: its key handler, fan-out view and retained
    /// session are its own, so the view that replaces it in the pane
    /// (Reading ⇄ Edit, another note) keeps them when this one leaves.
    @State private var host = UUID().uuidString

    var body: some View {
        VStack(spacing: 0) {
            if let project = boardProject {
                ProjectBoardBar(project: project, board: context.notePath) {
                    appState.openBoardProject(project, leaf: context.leaf)
                }
            }
            boardBody
        }
        .environment(\.kanbanIssuePanel, issuePanel)
        // the card panel's body is the app's editor; a link-only card's
        // note edits in place (SPEC-QUADRO-VIVO §11)
        .environment(\.panelEditorConfig, appState.panelEditorConfig(leaf: context.leaf))
        .environment(\.panelNoteEditor, appState.panelNoteEditor(leaf: context.leaf))
        .environment(\.markdownLinkHover, appState.linkHover(from: context.leaf))
        // card links drag (SPEC-NAVEGACAO §5.6); a card panel's prose
        // resolves from its note (SPEC-QUADRO-VIVO §11)
        .environment(\.markdownLinkDrag, appState.linkDrag(from: context.leaf))
        .environment(\.markdownLinkScope, appState.linkScope(from: context.leaf))
        .task(id: issueKey.map { "\($0)|\(appState.projectChangeSignal($0))" }) {
            if let k = issueKey { appState.loadProjectIssues(k) }
        }
        .onChange(of: appState.focusedLeaf) { _, l in
            // Back on the board (an issue was edited in another pane).
            if l == context.leaf, let k = issueKey { appState.loadProjectIssues(k, soon: true) }
        }
    }

    /// The project of this board (a backlog / sprint board).
    /// In the pane's book (a cross-book board: its own project).
    private var boardProject: String? {
        context.kind == .kanban ? appState.projectOfBoard(context.notePath, leaf: context.leaf) : nil
    }

    /// Where the board's issues are indexed (book-scoped across books).
    private var issueKey: String? { boardProject.map { appState.projectIssueKey($0, leaf: context.leaf) } }

    private var issuePanel: KanbanIssuePanelBuilder? {
        guard boardProject != nil else { return nil }
        let leaf = context.leaf
        return KanbanIssuePanelBuilder { model, vm in AnyView(IssueCardPanel(model: model, vm: vm, leaf: leaf)) }
    }

    /// `g p` on a project board opens its project (the keymap's
    /// board.read/board.edit state project).
    private func projectKeys(_ h: ((StructuredKey) -> Bool)?) -> ((StructuredKey) -> Bool)? {
        guard let h, let project = boardProject else { return h }
        let leaf = context.leaf
        let gate = GPending()
        return { [weak appState] k in
            if gate.g {
                gate.g = false
                if k.key == "p", !k.ctrl, !k.meta {
                    appState?.openBoardProject(project, leaf: leaf)
                    return true
                }
                _ = h(StructuredKey("g"))
                return h(k)
            }
            if k.key == "g", !k.ctrl, !k.meta, !k.shift {
                gate.g = true
                return true
            }
            return h(k)
        }
    }

    private var boardBody: some View {
        Group {
            if context.isRemote {
                StructuredNoteView(
                    kind: kind, title: context.title, body: context.text,
                    source: remoteSource,
                    notes: appState.structuredNoteRefs,
                    loadNote: { await appState.structuredNoteBody($0) },
                    motion: appState.motionEnabled,
                    openLink: { context.openStructured($0, $1) },
                    // The pane header / note bar carries Board | Source.
                    onSource: nil,
                    onSourceAt: { context.openSourceAt($0) },
                    // One header row per pane (space pass): the pane
                    // header / note bar shows the title and view switch.
                    embedded: true,
                    keySink: { [host] h in context.registerKeys(host, projectKeys(h)) },
                    readOnly: context.view == .reading,
                    onMode: modeRequest,
                    canEdit: !context.isReadOnly && (!context.isRemote || LumiCRDT.isSupported),
                    // A server board's WIP limits live in the note's
                    // frontmatter, outside the CRDT body.
                    meta: appState.remoteVaultsStore.frontmatters[context.noteID],
                    onMetaPatch: { [noteID = context.noteID] in appState.writeServerNoteMeta(noteID: noteID, $0) },
                    onLinkURL: { context.routeURL($0) },
                    linkHover: context.linkHover,
                    uploadAttachment: canUpload ? appState.attachmentUploader(for: context.leaf).map { u in { name, data in await u.upload(name, data) } } : nil,
                    listAttachments: { await appState.attachmentPaths(for: context.leaf) },
                    project: context.kind == .kanban ? appState.kanbanProjectHooks(boardPath: context.notePath, leaf: context.leaf) : nil,
                    projectRevision: appState.projectIssueRevision
                )
                .id(context.noteID)
                .task(id: context.noteID) {
                    if context.kind == .kanban { await appState.remoteVaultsStore.refreshFrontmatter(noteID: context.noteID) }
                }
            } else if let localText {
                StructuredNoteView(
                    kind: kind, title: context.title, body: localText.read(),
                    source: .local(localText),
                    notes: appState.structuredNoteRefs,
                    loadNote: { await appState.structuredNoteBody($0) },
                    motion: appState.motionEnabled,
                    openLink: { context.openStructured($0, $1) },
                    // The pane header / note bar carries Board | Source.
                    onSource: nil,
                    onSourceAt: { context.openSourceAt($0) },
                    // One header row per pane (space pass): the pane
                    // header / note bar shows the title and view switch.
                    embedded: true,
                    keySink: { [host] h in context.registerKeys(host, projectKeys(h)) },
                    readOnly: context.view == .reading,
                    onMode: modeRequest,
                    canEdit: !context.isReadOnly && (!context.isRemote || LumiCRDT.isSupported),
                    // The buffer is the body: WIP limits are in the header.
                    meta: handle?.local.flatMap { Ops.readFrontmatter(GS($0.file(""))) }.map(AuditJSONValue.init(jv:)),
                    onMetaPatch: { [leaf = context.leaf, path = context.notePath] in
                        if let book = appState.projectBook(for: leaf) { appState.writeLocalNoteMeta(path, $0, in: book) }
                    },
                    onLinkURL: { context.routeURL($0) },
                    linkHover: context.linkHover,
                    uploadAttachment: canUpload ? appState.attachmentUploader(for: context.leaf).map { u in { name, data in await u.upload(name, data) } } : nil,
                    listAttachments: { await appState.attachmentPaths(for: context.leaf) },
                    project: context.kind == .kanban ? appState.kanbanProjectHooks(boardPath: context.notePath, leaf: context.leaf) : nil,
                    projectRevision: appState.projectIssueRevision
                )
            } else {
                NoteSkeleton()
            }
        }
        .onAppear(perform: bindLocal)
        .onDisappear {
            if let handle, !context.isRemote { context.releaseSession(handle) }
            handle = nil
            localText = nil
            context.registerKeys(host, nil)
        }
        .onChange(of: handle?.text ?? "") { _, text in
            // Another pane (the Source editor) changed the local note.
            if let localText, localText.read() != text { localText.replaceExternally(text) }
        }
    }

    private var kind: StructuredKind { context.kind == .canvas ? .canvas : .kanban }

    /// The canvas may upload into the book (a writer; not a mirror).
    private var canUpload: Bool { context.kind == .canvas && !context.isReadOnly }

    /// Reading ⇄ Edit from the board's keys (SPEC-PARTE2 §5a).
    private var modeRequest: (StructuredModeKeys.Request) -> Void {
        let ctx = context
        return { r in
            switch r {
            case .edit:
                guard !ctx.isReadOnly else { return }
                ctx.switchView(NoteViewMode.editView(for: ctx.kind, markdown: .live))
            case .reading:
                ctx.switchView(.reading)
            }
        }
    }

    private func bindLocal() {
        guard !context.isRemote, handle == nil, let h = context.acquireSession(host) else { return }
        handle = h
        let lt = MemoryLiveText(h.text, editable: !context.isReadOnly)
        if kind == .kanban { lt.opsFrontmatter = "external" }
        lt.onWrite = { text in h.writeVerbatim(text) }
        localText = lt
    }

    /// Server notes: the pane shell's pooled session, through a fan-out
    /// view; read-only roles and platforms without a CRDT stay read-only.
    private var remoteSource: StructuredSource {
        // Writers get an edit socket, Viewers and mirror books a read
        // socket (M2): live, never written.
        guard LumiCRDT.isSupported else { return .readOnly }
        let ctx = context, host = self.host
        return .session(acquire: {
            guard let h = ctx.acquireSession(host), let s = h.structured else {
                return .failure(StructuredSessionError(L("panes.live_unavailable")))
            }
            ctx.retain(host, h)
            return .success(s)
        }, release: { _ in ctx.releaseRetained(host) })
    }
}

extension AppState {
    /// Shift state for structured-view keys (`KeyStroke` carries none for
    /// Tab / arrows).
    static var shiftHeld: Bool {
        #if canImport(AppKit)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }
}
