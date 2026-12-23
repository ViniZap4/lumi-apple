import SwiftUI
import LumiKit
import LumiUI

/// The note area: one pane, or the split tree (SPEC-PARTE2 §3). The
/// primary pane keeps the full single-note machinery (note bar, banners,
/// split preview); the others are `SecondaryNotePane`s.
struct NoteArea: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let tree = appState.visibleLayout
        if tree.notePanes.count <= 1 {
            Group {
                if appState.paneSurface(tree.mainLeaf) != nil {
                    DatesPane(leaf: tree.mainLeaf)
                } else {
                    PrimaryNoteContent()
                }
            }
            .registerPaneFrame(tree.mainLeaf)
        } else {
            PaneLayoutView(root: tree.root, focused: appState.focusedLeaf, showsFocus: true, zoomed: appState.zoomedLeaf,
                           onResize: { path, i, at in appState.resizeDivider(path: path, index: i, at: at) }) { id, content in
                Group {
                    if appState.paneSurface(id) != nil {
                        DatesPane(leaf: id)
                    } else if id == tree.mainLeaf {
                        VStack(spacing: 0) {
                            NoteBar().zenHidden()
                            PrimaryNoteContent()
                        }
                    } else if case let .note(path, view) = content {
                        SecondaryNotePane(leaf: id, path: path, view: view)
                    } else {
                        theme.background
                    }
                }
                .registerPaneFrame(id)
                .paneDropTarget(id)
            }
            // A book that leaves the device closes its cross-book panes (§3.1).
            .onChange(of: appState.books.books.map(\.id)) { _, _ in appState.syncCrossBookPanes() }
        }
    }
}

extension View {
    /// Remember the pane's geometry: a click focuses the pane.
    func registerPaneFrame(_ id: PaneLeafID) -> some View {
        modifier(PaneFrameModifier(id: id))
    }

    /// A note dragged from the explorer onto this pane: edge highlight,
    /// split on drop.
    func paneDropTarget(_ id: PaneLeafID) -> some View {
        modifier(PaneDropModifier(id: id))
    }
}

private struct PaneFrameModifier: ViewModifier {
    let id: PaneLeafID
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                appState.paneGlobalFrames[id] = frame
            }
            #if os(macOS)
            .background(PaneProbe(id: id, registry: appState.paneProbes))
            #endif
    }
}

private struct PaneDropModifier: ViewModifier {
    let id: PaneLeafID
    @Environment(AppState.self) private var appState
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay {
                if let drop = appState.paneDrop, drop.leaf == id, appState.noteDrag != nil {
                    PaneDropHighlight(zone: drop.zone)
                        .transition(appState.transition(.opacity))
                }
            }
            .animation(appState.animation(.fast), value: appState.paneDrop)
            .onDrop(of: [ExplorerDrag.type], delegate: PaneDropDelegate(leaf: id, size: size, appState: appState))
    }
}

/// The primary pane's note (local or server), exactly as before splits.
struct PrimaryNoteContent: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        content
            // Transclusions resolve `![[#x]]` against this note; headings
            // offer the `#` copy-link affordance.
            .environment(\.markdownEmbedHost, appState.openNotePath)
            .environment(\.markdownHeadingLink, appState.headingLink(for: appState.primaryLeaf))
            // An edit here may change what other panes transclude.
            .onChange(of: appState.openNoteText) { _, _ in appState.transclusionsMayHaveChanged() }
    }

    @ViewBuilder
    private var content: some View {
        if let entry = appState.selectedEntry, let session = appState.session {
            NoteDetailView(entry: entry, baseURL: entry.url.deletingLastPathComponent(), vaultRoot: session.rootURL)
                .transition(appState.transition(.opacity.combined(with: .offset(y: 8))))
        } else if let remoteID = appState.selectedRemoteVaultID,
                  let remote = appState.remoteVaultsStore.vaults.first(where: { $0.id == remoteID }),
                  let noteID = appState.selectedRemoteNoteID,
                  let row = appState.remoteVaultsStore.notes.first(where: { $0.id == noteID }) {
            RemoteNoteDetailView(vault: remote, listRow: row)
                .id(noteID)
                .transition(appState.transition(.opacity.combined(with: .offset(y: 8))))
        } else {
            NoteSkeleton()
        }
    }
}

/// Shimmering placeholder lines while a note loads.
struct NoteSkeleton: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    /// The placeholder bars (width × height), 12 pt apart.
    static let bars: [CGSize] = [CGSize(width: 260, height: 22)]
        + [520, 480, 560, 300, 500, 420].map { CGSize(width: $0, height: 11) }

    /// The bars' rectangles in the stack's coordinates (the shimmer mask).
    static var barRects: [CGRect] {
        var y: CGFloat = 0
        return bars.map { b in
            defer { y += b.height + 12 }
            return CGRect(x: 0, y: y, width: b.width, height: b.height)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Self.bars.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: 4)
                    .fill(theme.text.opacity(0.07))
                    .frame(width: Self.bars[i].width, height: Self.bars[i].height)
            }
        }
        .overlay {
            if appState.motionEnabled {
                // The sweep runs in the render server (<= 30 fps, frozen
                // while occluded or inactive), clipped to the bars.
                AmbientLayer(.band([theme.text.opacity(0), theme.text.opacity(0.08), theme.text.opacity(0)], width: 0.4),
                             loop: AmbientLoop([.shift(from: CGPoint(x: -1, y: 0), to: CGPoint(x: 1.4, y: 0))],
                                               duration: 1.2, autoreverses: false, easeInOut: false),
                             mask: Self.barRects, maskRadius: 4)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityLabel(L("panes.loading_a11y"))
    }
}

/// A secondary pane: its own reader / editor / registered view of one
/// note, with the document (local buffer or live replica) from the pool —
/// two panes on one note share one.
struct SecondaryNotePane: View {
    let leaf: PaneLeafID
    let path: String
    let view: NoteViewMode

    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var boundLocal: EditorState?
    @State private var boundSession: OpenNoteSession?
    /// REST preview while the session connects (generation-guarded).
    @State private var rest = PaneRestPreview()
    @State private var reader = ReadModeCoordinator()
    @State private var generation = 0
    /// The pool key the bound local buffer was taken under.
    @State private var boundKey: String?
    /// The cross-book chip's arrival glow (§3.1), once per pane.
    @State private var arrived = false

    /// Where this pane's note lives: the open book, or (a cross-book
    /// pane, SPEC-PARTE2 §3.1) its own book.
    private var source: PaneNoteSource? { appState.paneSource(leaf) }
    /// The other book's row, for a cross-book pane.
    private var crossBook: Book? { appState.paneBook(leaf) }
    private var docKey: String { appState.paneDocKey(path, leaf: leaf) }

    private var row: RemoteNote? { source?.row(path) }

    // The documents bound to THIS path only. Between a note switch and
    // the `.task` that rebinds, the old note's document is still in the
    // @State: rendering it under the new path showed the previous note
    // (and mounted an editor on its document — typing there edited it).
    private var local: EditorState? {
        guard let l = boundLocal, l.noteID == path, boundKey == docKey else { return nil }
        return l
    }

    private var session: OpenNoteSession? {
        guard let s = boundSession, let row, s.noteID == row.id else { return nil }
        return s
    }

    private var restText: String? { rest.text(for: path) }
    private var restError: String? { rest.error(for: path) ?? crossBookError }

    /// A cross-book pane whose book cannot be read right now (folder
    /// gone, account signed out, list failed): said, not a skeleton.
    private var crossBookError: String? {
        guard let book = crossBook, local == nil, session == nil else { return nil }
        if source == nil { return L("panes.book_unavailable", book.name) }
        if row == nil, source?.remoteStore != nil, appState.foreignNotes.get(book.id).error != nil {
            return L("panes.book_failed", book.name)
        }
        return nil
    }

    private var text: String {
        if let local { return local.currentText }
        if let s = session, s.hasSynced { return s.text }
        return restText ?? ""
    }

    private var title: String {
        if let t = local?.frontmatter.title, !t.isEmpty { return t }
        if let t = row?.title, !t.isEmpty { return t }
        return NoteTree.stem(path)
    }

    private var kind: NoteKind {
        if local?.isKanban == true { return .kanban }
        return appState.noteKind(path: path, text: text, leaf: leaf)
    }
    private var focused: Bool { appState.focusedLeaf == leaf }
    private var canEdit: Bool { appState.canWritePane(path, leaf: leaf) }

    var body: some View {
        let resolution = AppState.noteViews.resolve(kind, view)
        let headerStyle: (icon: LumiIcon, tone: String) = {
            switch kind {
            case .markdown: return appState.pathStyle(path)
            case .kanban: return (.board, LumiIcon.board.tone)
            case .canvas: return (.canvas, LumiIcon.canvas.tone)
            }
        }()
        let history = PaneHistoryButtons(
            canBack: appState.paneHistory[leaf]?.canGoBack ?? false,
            canForward: appState.paneHistory[leaf]?.canGoForward ?? false,
            back: { appState.navMove(-1, leaf: leaf) },
            forward: { appState.navMove(1, leaf: leaf) })
        VStack(spacing: 0) {
            PaneHeaderBar(title: title, folder: NoteTree.dirOf(path), views: AppState.noteViews.views(for: kind),
                          selection: resolution?.view ?? view, canEdit: canEdit, focused: focused,
                          badge: local?.isDirty == true ? L("shell.status.modified") : nil,
                          icon: headerStyle.icon.symbolName, iconTone: headerStyle.tone,
                          zoomed: appState.zoomedLeaf == leaf,
                          onZoom: { appState.toggleZoom(leaf) },
                          book: crossBook?.name,
                          history: history,
                          onSelect: { appState.setPaneView(leaf, $0) },
                          onClose: { appState.closeLeaf(leaf) })
                .overlay(alignment: .top) {
                    // A cross-book pane wears an accent hairline on top
                    // (§3.1); it glows in on arrival (springs, Reduce Motion
                    // off: it is simply there).
                    if crossBook != nil {
                        Rectangle()
                            .fill(theme.primary.opacity(arrived ? 0.55 : 1))
                            .frame(height: arrived ? 1 : 2)
                            .allowsHitTesting(false)
                    }
                }
                .animation(appState.animation(.settle), value: crossBook?.id)
                .animation(appState.animation(.slow), value: arrived)
                .onAppear { if crossBook != nil, !arrived { DispatchQueue.main.async { arrived = true } } }
                .zenHidden()
            content(resolution?.route ?? .reader, resolved: resolution?.view ?? view)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // A cross-book pane is unmistakable: a faint accent edge.
                .overlay {
                    if crossBook != nil {
                        Rectangle().strokeBorder(theme.primary.opacity(0.18), lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .leading) {
                    // Vim mode colour on the editing pane's edge (§6.7).
                    if focused, appState.paneView(leaf).isEditing, appState.preferences.vimEnabled {
                        ModeEdge(color: (appState.editorStatus.pane(leaf)?.mode ?? .normal).chromeColor(theme))
                    }
                }
                .clipped()
                .id("\(path)#\(resolution?.view.rawValue ?? "")")
                .transition(appState.transition(.opacity))
        }
        .background(theme.background)
        .environment(\.markdownEmbedHost, appState.paneEmbedHost(path, leaf: leaf))
        .environment(\.markdownSiteIcons, !appState.isCrossBook(leaf))
        .environment(\.markdownHeadingLink, appState.headingLink(for: leaf))
        .onChange(of: text) { _, _ in appState.transclusionsMayHaveChanged() }
        .task(id: "\(docKey)#\(generation)#\(source == nil)") { bind() }
        // A cross-book server pane binds once that book's list is in.
        .onChange(of: row?.id) { old, new in if old == nil, new != nil { generation += 1 } }
        .onDisappear { unbind() }
        .onChange(of: session.map { $0.isDestroyed || $0.termination == .lineageChanged } ?? false) { _, dead in
            if dead { generation += 1 }
        }
        .animation(appState.animation(.fast), value: view)
    }

    @ViewBuilder
    private func content(_ route: NoteRoute, resolved: NoteViewMode) -> some View {
        switch route {
        case .reader:
            readerView
        case let .editor(live):
            editorView(live: live)
        case let .custom(mode):
            let ctx = appState.noteViewContext(view: mode, kind: kind, path: path, leaf: leaf, text: text)
            if let v = NoteViewHooks.view(ctx) { v } else { readerView }
        }
    }

    private var readerView: some View {
        Group {
            if text.isEmpty, local == nil, restError == nil, !(session?.hasSynced ?? false) {
                NoteSkeleton()
            } else if let restError, text.isEmpty {
                Text(restError)
                    .font(ShellFont.chrome)
                    .foregroundStyle(theme.textDim)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                TableViewGate(leaf: leaf, path: path, revision: text.count) {
                // the comments section reads in the conversation sheet (SPEC-QUADRO-VIVO §10.5)
                let shown = NoteLine.reading(text, heading: appState.commentsHeading(appState.projectBook(for: leaf)))
                MarkdownReader(
                    title: title,
                    tags: local?.frontmatter.tags ?? [],
                    text: shown.text,
                    noteURL: shown.hides ? nil : localURL,
                    baseURL: localURL?.deletingLastPathComponent(),
                    vaultRoot: source?.localRoot,
                    isDirty: local?.isDirty ?? false,
                    scale: appState.preferences.readingScale,
                    fontFamily: appState.preferences.readingFontFamily.markdownFamily,
                    readingWidth: appState.preferences.readingWidth,
                    onInAppLink: { url in appState.routeReaderURL(url, from: leaf) },
                    // indices and anchors on the shown text map back to the note's
                    onToggleTask: canEdit ? { appState.togglePaneTask(shown.task($0), leaf: leaf, path: path) } : nil,
                    onTableEdit: canEdit ? { appState.applyPaneTableRequest(shown.table($0), leaf: leaf, path: path) } : nil
                )
                .lumiReveal(trigger: path)
                .environment(\.markdownScrollViewSink, MarkdownScrollViewSink(attach: { scroll in
                    reader.attach(scrollView: scroll)
                    appState.paneReaders[leaf] = reader
                }, shouldAutoFocus: {
                    // The split moved the keyboard here before this reader
                    // existed: claim it now (only the focused pane, never
                    // under an overlay, never from a pane's editor).
                    appState.readerMayTakeFocus(leaf)
                }))
                .environment(\.markdownLinkHover, appState.linkHover(from: leaf))
                .environment(\.markdownLinkDrag, appState.linkDrag(from: leaf))
                .environment(\.markdownLinkNotice, appState.linkNotice(from: leaf))
                .environment(\.markdownLinkKinds, appState.linkKinds(from: leaf))
                .environment(\.markdownTaskStatus, MarkdownTaskStatusAction { appState.changePaneTaskStatus(shown.task($0), $1, leaf: leaf, path: path) })
                }
                // A cross-book pane draws and cycles statuses with its own
                // book's registry (SPEC-PARTE2 §3.1).
                .environment(\.markdownStatuses, appState.paneStatuses(leaf))
                // An outside edit (local book) flashes where it landed.
                .environment(\.markdownChangeFlash, appState.readerFlashes[docKey])
            }
        }
    }

    @ViewBuilder
    private func editorView(live: Bool) -> some View {
        if let local {
            if appState.preferences.vimEnabled {
                VimEditor(
                    text: Binding(get: { local.currentText }, set: { local.currentText = $0 }),
                    onModeChange: { _ in },
                    onEffect: { appState.handlePaneEffect($0, leaf: leaf, path: path) },
                    jjEscapeEnabled: appState.preferences.jjEscapeMapping,
                    showLineNumbers: appState.preferences.showLineNumbers,
                    relativeLineNumbers: appState.preferences.relativeLineNumbers,
                    options: appState.vimEditorOptions,
                    vimrc: appState.preferences.parsedVimrc,
                    blockCursor: appState.preferences.vimBlockCursor,
                    fileName: path,
                    onStatusChange: { appState.editorStatus.setPane(leaf, $0) }
                )
                .presentation(live ? appState.livePresentation(baseURL: localURL?.deletingLastPathComponent(),
                                                               vaultRoot: source?.localRoot, live: true,
                                                               noteKey: docKey, statusBook: appState.paneBookSettings(leaf)) : .source,
                              onOpenLink: { appState.openLiveLink($0, from: leaf) })
                .onHoverLink { link, rect in appState.liveLinkHovered(link, rect: rect, from: leaf) }
                .environment(\.markdownLinkDrag, appState.linkDrag(from: leaf))
                .environment(\.markdownLinkNotice, appState.linkNotice(from: leaf))
                .environment(\.markdownLinkKinds, appState.linkKinds(from: leaf))
                .readableEditorWidth(!live)
                .environment(\.vimControllerSink) { appState.adoptPaneEditor($0, leaf: leaf) }
                // Paste / drop uploads into the pane's own book (§3.1).
                .environment(\.lumiAttachmentUploader, appState.attachmentUploader(for: leaf))
            } else {
                PlainTextEditor(text: Binding(get: { local.currentText }, set: { local.currentText = $0 }))
            }
        } else if let s = session, s.isEditable {
            VimEditor(
                document: appState.docView(for: s, owner: "leaf\(leaf.raw)"),
                vimEnabled: appState.preferences.vimEnabled,
                onModeChange: { _ in },
                onEffect: { appState.handlePaneEffect($0, leaf: leaf, path: path) },
                jjEscapeEnabled: appState.preferences.jjEscapeMapping,
                showLineNumbers: appState.preferences.showLineNumbers,
                relativeLineNumbers: appState.preferences.relativeLineNumbers,
                options: appState.vimEditorOptions,
                vimrc: appState.preferences.parsedVimrc,
                blockCursor: appState.preferences.vimBlockCursor,
                fileName: path,
                onStatusChange: { appState.editorStatus.setPane(leaf, $0) }
            )
            .presentation(live ? appState.livePresentation(baseURL: nil, vaultRoot: nil, live: true, noteKey: docKey,
                                                          statusBook: appState.paneBookSettings(leaf)) : .source,
                          onOpenLink: { appState.openLiveLink($0, from: leaf) })
            .onHoverLink { link, rect in appState.liveLinkHovered(link, rect: rect, from: leaf) }
            .environment(\.markdownLinkDrag, appState.linkDrag(from: leaf))
            .environment(\.markdownLinkNotice, appState.linkNotice(from: leaf))
            .environment(\.markdownLinkKinds, appState.linkKinds(from: leaf))
            .readableEditorWidth(!live)
            .environment(\.vimControllerSink) { appState.adoptPaneEditor($0, leaf: leaf) }
            .environment(\.lumiAttachmentUploader, appState.attachmentUploader(for: leaf))
            .id(ObjectIdentifier(s))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    if session?.termination == nil, canEdit { ProgressView().controlSize(.small) }
                    Text(canEdit ? L("panes.connecting_live") : L("panes.read_only_role"))
                        .font(ShellFont.chrome)
                        .foregroundStyle(theme.textDim)
                }
                readerView
            }
            .padding(.top, 10)
        }
    }

    private var localURL: URL? {
        guard let root = source?.localRoot else { return nil }
        return try? LumiOpenURL.localNoteURL(path, in: root)
    }

    // MARK: Documents

    private func bind() {
        unbind()
        switch source {
        case let .local(root)?:
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return }
            let p = path
            let key = docKey
            boundKey = key
            boundLocal = appState.localDocs.acquire(key) {
                let e = EditorState()
                e.load(noteID: p, at: url, vaultRoot: root)
                return e
            }
        case let .remote(vault, store)?:
            guard let row else { return }
            if LumiCRDT.isSupported {
                // Writers edit live; Viewers and mirror books read live (M2).
                // A cross-book pane: that book's role, through its account.
                let mode: SyncMode = canEdit ? .edit : .read
                boundSession = store.acquireSession(vaultID: vault, noteID: row.id, user: appState.paneAwarenessUser(leaf), mode: mode)
            }
            if boundSession?.hasSynced != true {
                let id = row.id
                let token = rest.begin(path)
                Task { @MainActor in
                    do {
                        let body = try await store.noteBody(noteID: id)
                        rest.deliver(token, text: body)
                    } catch {
                        rest.fail(token, error: appState.describe(error))
                    }
                }
            }
        case nil:
            break
        }
    }

    private func unbind() {
        if let l = boundLocal, let key = boundKey ?? l.noteID {
            appState.localDocs.release(key, session: l, defer: true)
        }
        boundLocal = nil
        boundKey = nil
        if let s = boundSession {
            appState.fanoutViews = appState.fanoutViews.filter { !$0.key.hasPrefix("leaf\(leaf.raw)#") }
            // Released through whichever store pooled it (the open book's,
            // or a cross-book pane's own account store).
            if let store = appState.storeHolding(s) { store.releaseSession(s, defer: true) } else { s.destroy() }
        }
        boundSession = nil
        rest.reset()
    }
}

// MARK: - Secondary pane behaviour

extension AppState {
    func adoptPaneEditor(_ controller: VimController, leaf: PaneLeafID) {
        paneEditors[leaf] = WeakVimController(controller)
        if let offset = pendingSourceJumps.removeValue(forKey: leaf) { controller.revealUTF16Offset(offset) }
        controller.paneKeys.ctrlHJKL = preferences.ctrlHJKLPanes
        controller.onPaneCommand = { [weak self] command in self?.performPane(command) ?? false }
        controller.onFocus = { [weak self] in self?.noteSecondaryFocus(leaf) }
        controller.shouldAutoFocus = { [weak self] in self?.editorMayTakeFocus(leaf) ?? false }
        controller.onFollowLink = { [weak self] link in
            self?.openLink(link.href, where: .current, from: leaf, wiki: link.wiki)
            return true
        }
        if secondaryFocus == leaf { controller.focusTextView() }
    }

    /// `:w`, `:q`, `:wq`, ex host commands from a secondary pane's editor.
    func handlePaneEffect(_ effect: VimEffect, leaf: PaneLeafID, path: String) {
        let key = paneDocKey(path, leaf: leaf)
        let local = localDocs.peek(key)
        switch effect {
        case .save:
            local?.save()
        case let .saveAndClose(force):
            if force { local?.forceSave() } else { local?.save() }
            setPaneView(leaf, .reading)
        case let .close(force):
            // `:q` closes the pane (SPEC-PARTE2 §3); a dirty local buffer
            // another pane does not show refuses unless `:q!`.
            if !force, let local, local.isDirty, localDocs.refCount(key) <= 1 {
                showToast(L("panes.unsaved"), tone: .warning)
                return
            }
            if force, let local, localDocs.refCount(key) <= 1 { local.discard() }
            closeLeaf(leaf)
        case .scrollCursor, .scrollLines, .displayLines:
            break
        case let .host(command):
            noteSecondaryFocus(leaf)
            performHostCommand(command)
        }
    }

    /// Task checkbox in a secondary reader: one ranged edit.
    /// `applyTableRequest` for a secondary pane's reader.
    @discardableResult
    func applyPaneTableRequest(_ request: TableRequest, leaf: PaneLeafID, path: String) -> Bool {
        if let editor = paneEditors[leaf]?.value, paneView(leaf).isEditing, editor.isEditable {
            return editor.performTableRequest(request, undoGroup: nil) != nil
        }
        if let local = localDocs.peek(paneDocKey(path, leaf: leaf)) {
            guard let plan = TableOps.plan(request, in: local.currentText) else { return false }
            local.currentText = TextEdit.apply(plan.edits, to: local.currentText)
            if !paneView(leaf).isEditing { local.save() }
            return true
        }
        guard case let .remote(vault, store)? = paneSource(leaf),
              let row = store.notes.first(where: { $0.path == path || $0.id == path }),
              let s = store.pooledSession(vaultID: vault, noteID: row.id), s.isEditable,
              let plan = TableOps.plan(request, in: s.text) else {
            showToast(L("panes.not_connected"), tone: .warning)
            return false
        }
        fanout(for: s).applyExternal(plan.edits)
        return true
    }

    func togglePaneTask(_ task: DrawnTask?, leaf: PaneLeafID, path: String) {
        changePaneTaskStatus(task, .cycle, leaf: leaf, path: path)
    }

    func changePaneTaskStatus(_ task: DrawnTask?, _ change: TaskStatusChange, leaf: PaneLeafID, path: String) {
        // The pane's book registry and stamps (a cross-book pane: its own).
        let book = paneBookSettings(leaf)
        if let editor = paneEditors[leaf]?.value, paneView(leaf).isEditing, editor.isEditable {
            guard let at = taskOffset(task, in: editor.buffer.text),
                  let edits = MarkdownTasks.statusEdits(in: editor.buffer.text, markerOffset: at, change: change, book: book) else { return }
            editor.applyOpEdits(edits)
            return
        }
        if let local = localDocs.peek(paneDocKey(path, leaf: leaf)) {
            guard let at = taskOffset(task, in: local.currentText),
                  let edits = MarkdownTasks.statusEdits(in: local.currentText, markerOffset: at, change: change, book: book) else { return }
            local.currentText = TextEdit.apply(edits, to: local.currentText)
            if !paneView(leaf).isEditing { local.save() }
            return
        }
        guard case let .remote(vault, store)? = paneSource(leaf),
              let row = store.notes.first(where: { $0.path == path || $0.id == path }) else { return }
        guard let s = store.pooledSession(vaultID: vault, noteID: row.id), s.isEditable else {
            // No live session: the executor, on the text the pane shows
            // (the open book's only: a cross-book pane edits live).
            let text = paneText(leaf)
            if isCrossBook(leaf) {
                showToast(L("panes.not_connected"), tone: .warning)
            } else if text.isEmpty {
                showToast(L("panes.not_connected"), tone: .warning)
            } else {
                headlessToggleTask(vaultID: vault, noteID: row.id, text: text, epoch: nil, task: task, change: change)
            }
            return
        }
        guard let at = taskOffset(task, in: s.text),
              let edits = MarkdownTasks.statusEdits(in: s.text, markerOffset: at, change: change, book: book) else { return }
        fanout(for: s).applyExternal(edits, asOp: true)
    }

    /// Keys in a focused secondary reader.
    func performSecondaryReader(_ action: ShellAction, leaf: PaneLeafID) -> Bool {
        if performShared(action) { return true }
        // Not the primary's reader: a pane still mounting has nothing to
        // scroll yet, and its keys must not scroll the pane beside it.
        guard let c = paneReaders[leaf] else { return paneReaderPending(action, leaf: leaf) }
        let view = c.scrollView
        switch action {
        case let .move(n): c.glide(by: CGFloat(22 * n))
        case let .halfPage(d): c.scrollHalfPage(direction: CGFloat(d))
        case let .page(d): c.scrollFullPage(direction: CGFloat(d))
        case .top: c.scrollTo(.top)
        case .bottom: c.scrollTo(.bottom)
        case .nextHeading: jumpHeading(next: true, in: view, coordinator: c)
        case .prevHeading: jumpHeading(next: false, in: view, coordinator: c)
        case .find: MarkdownReading.find(.show, in: view)
        case .nextMatch: MarkdownReading.find(.next, in: view)
        case .prevMatch: MarkdownReading.find(.previous, in: view)
        case .edit: setPaneView(leaf, preferences.editMode == .live ? .live : .source)
        case .close: closeLeaf(leaf)
        case .clearOrBack, .parent: _ = MarkdownReading.closeFind(in: view)
        case .explore: openFloatingExplorer()
        case .books: openBookSwitcher()
        case .hover: hoverFromKeyboard()
        case .follow, .open: followLinkInFocusedPane(.current)
        case .historyBack: navBack()
        case .historyForward: navForward()
        case .yank:
            if !MarkdownReading.copySelection(in: view) { showToast(L("panes.select_to_copy")) }
        default: return false
        }
        return true
    }

    /// Keys for a reader pane that has not mounted yet: the pane-level
    /// verbs still work; reading verbs wait for the view (swallowed).
    private func paneReaderPending(_ action: ShellAction, leaf: PaneLeafID) -> Bool {
        switch action {
        case .edit: setPaneView(leaf, preferences.editMode == .live ? .live : .source)
        case .close: closeLeaf(leaf)
        case .explore: openFloatingExplorer()
        case .books: openBookSwitcher()
        case .move, .halfPage, .page, .top, .bottom, .nextHeading, .prevHeading,
             .find, .nextMatch, .prevMatch, .clearOrBack, .parent, .hover, .follow, .open, .yank:
            break
        default: return false
        }
        return true
    }

    /// A pane's reader that just mounted may take the keyboard when its
    /// pane is the focused one, no overlay is up, and no text field (an
    /// editor, the command line) holds it.
    func readerMayTakeFocus(_ leaf: PaneLeafID) -> Bool {
        guard leaf != primaryLeaf, editorMayTakeFocus(leaf), paneView(leaf) == .reading else { return false }
        #if canImport(AppKit)
        if let text = NSApp.keyWindow?.firstResponder as? NSText, text.isEditable { return false }
        #endif
        return true
    }
}
