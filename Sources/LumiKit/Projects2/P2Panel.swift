import Foundation

/// Remembers the Issues display per project, per device (SPEC-NAVEGACAO §2;
/// the web's `lumi:display:<book>:<project>`). A view preference, never in
/// the project note and never synced.
public struct ProjectDisplayMemory: Sendable {
    public let key: String
    nonisolated(unsafe) let defaults: UserDefaults

    public init(book: String, project: String, defaults: UserDefaults = .standard) {
        key = "lumi:display:\(book):\(project)"
        self.defaults = defaults
    }

    public func load() -> P2ViewID? {
        guard let raw = defaults.string(forKey: key), let v = P2ViewID(rawValue: raw), v != .roadmap else { return nil }
        return v
    }

    public func save(_ v: P2ViewID) {
        guard v != .roadmap else { return }
        defaults.set(v.rawValue, forKey: key)
    }
}

/// What the panel's keyboard asks of its rendered body.
public enum P2PanelScroll: Equatable, Sendable {
    case lines(Int)
    case half(Int)
    case top
    case bottom
}

/// Which hint layer `f` computes (SPEC-NAVEGACAO §3.3): the focused panel
/// is the topmost layer; with the board focused the window layer includes
/// the open panel as well.
public enum P2HintLayer: Equatable, Sendable {
    case window
    case panel
}

/// One property of a card panel (a chip of `KanbanCardDetail`): its key
/// (`due`, `lane`, …), its localized label and value. Primary properties
/// always show; the rest fold behind "+N".
public struct P2PanelField: Equatable, Sendable {
    public var key: String
    public var label: String
    public var value: String
    public var primary: Bool
    public init(key: String, value: String, primary: Bool) {
        self.key = key
        self.label = L("projects2.field." + key)
        self.value = value
        self.primary = primary
    }

    /// A property outside the built-in fields (its key is its label).
    public init(key: String, label: String, value: String, primary: Bool) {
        self.key = key
        self.label = label
        self.value = value
        self.primary = primary
    }
}

extension P2ViewModel {
    /// The Issues display is "Issues" (Lista / Quadro / Árvore) unless on Roadmap.
    public var onIssuesTab: Bool { view != .roadmap }

    public func togglePanel() {
        if panelOpen { closePanel() } else { openPanel() }
    }

    /// `Tab` / `Ctrl-w P` on the issue under the cursor: focus moves into the panel.
    public func openPanel() {
        guard selectedRow != nil else { return }
        panelOpen = true
        panelFocused = true
        panelField = 0
        panelInBody = false
        syncPanel()
    }

    /// `Esc` / `q`: the panel closes and the keyboard returns to the card.
    public func closePanel() {
        panelZoomed = false
        bodyDraft = nil
        panelEditing = false
        panelOpen = false
        panelFocused = false
        panelPath = nil
        panelBody = ""
        panelText = ""
        panelInfo = P2PanelInfo()
        panelInBody = false
        panelMeta = nil
        propEdit = nil
        if mode == .bodyEdit { mode = .normal }
        conversation.close()
        conversation.flush()
        panelLoad?.cancel()
    }

    public func setDock(_ side: PanelDock) {
        guard panelOpen, side != panelDock else { return }
        panelDock = side
        onDockChange?(side)
    }

    func moveField(_ d: Int) {
        let n = panelRows.count
        guard n > 0 else { return }
        panelField = min(max(0, panelField + d), n - 1)
    }

    /// `j`/`k` with the panel focused: one list of rows in document order
    /// (the properties line → the flow line → the body → the conversation
    /// line, §11.1); the panel scrolls with the row.
    func panelMove(_ d: Int) {
        panelInBody = false
        moveField(d)
    }

    /// `J`: the body (the live editor or its first task); `K`: back to
    /// the properties line.
    func panelJump(body: Bool) {
        panelInBody = false
        let rows = panelRows
        if body {
            panelField = rows.firstIndex(of: .body) ?? rows.firstIndex { $0.kind == "task" }
                ?? rows.firstIndex { $0.kind != "field" && $0 != .flow } ?? panelField
        } else {
            panelField = 0
        }
    }

    /// `Space v p`, `Enter` / a click on the properties line: the grid
    /// opens in place of the line (or closes back to it), remembered per
    /// device for the panel (§11.1).
    public func togglePanelGrid() {
        setPanelGrid(!panelPropsOpen)
    }

    public func setPanelGrid(_ open: Bool, focus key: String? = nil) {
        propEdit = nil
        panelPropsOpen = open
        onPropsOpen?(open)
        guard panelFocused else { return }
        if open, let key, let i = panelGridRows.firstIndex(where: { $0.key == key }) {
            panelField = i
        } else if let i = panelRows.firstIndex(where: { $0 == .props || $0 == .field(0) }) {
            panelField = i
        } else {
            panelField = 0
        }
    }

    /// A checkbox of the panel body (click or hint): the N-th task of the
    /// body advances through `task.setStatus {cycle}` on the issue note (the
    /// executor / local op path every task toggle uses), then the body reloads.
    public func togglePanelTask(_ index: Int) {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        guard let path = panelPath else { return }
        let text = panelBody
        let markers = MarkdownTasks.markers(in: text)
        guard markers.indices.contains(index), let addr = OpsLive.taskAddress(text, markerOffset: markers[index]) else { return }
        let req = TaskStatusChange.cycle.op("task", addr, board: false)
        let backend = backend
        Task { @MainActor [weak self] in
            do {
                _ = try await backend.runNote(req.name, path: path, args: req.args)
                if let self, self.panelPath == path { await self.loadPanelText(path) }
            } catch {
                self?.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
            }
        }
    }

    /// A click / hint on a property row: focus it; the keys edit it.
    public func panelFieldClicked(_ i: Int) {
        panelFocused = true
        panelInBody = false
        panelField = min(max(0, i), max(0, panelRows.count - 1))
    }

    /// A click / hint on a task or comment row: focus it.
    public func panelRowClicked(_ row: P2PanelRow) {
        guard let i = panelRows.firstIndex(of: row) else { return }
        panelFocused = true
        panelInBody = false
        panelField = i
    }

    /// `gg` / `G` with the panel focused.
    func panelEdge(top: Bool) {
        panelInBody = false
        panelField = top ? 0 : max(0, panelRows.count - 1)
    }

    /// With the panel open, moving the cursor replaces its content in place.
    public func syncPanel() {
        guard panelOpen else { return }
        guard let path = cursorPath, row(path) != nil else {
            if panelPath != nil, selectedRow == nil { closePanel() }
            return
        }
        guard path != panelPath else { return }
        panelPath = path
        panelEditing = false
        panelMeta = nil
        propEdit = nil
        panelBody = ""
        panelText = ""
        panelInfo = P2PanelInfo()
        panelInBody = false
        conversation.bind(path: path, key: noteStateKey?(path))
        conversation.canComment = canWrite || backend.canComment
        conversation.me = commentAuthor
        panelLoad?.cancel()
        panelLoad = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.loadPanelText(path)
        }
    }

    /// The pencil / fullscreen button: the issue note opens in the pane.
    public func openPanelNote(split: Bool = false) {
        guard let p = panelPath else { return }
        onOpen?(p, split)
    }

    public var hintLayer: P2HintLayer { panelOpen && panelFocused ? .panel : .window }

    public var panelRow: P2Row? { panelPath.flatMap { row($0) } }

    /// The open grid's rows: only the set properties (§11.1), plus a key
    /// just added (its editor opens on a fresh row).
    public var panelGridRows: [PropRow] {
        var rows = panelPropRows.filter { !$0.isEmpty }
        if case let .edit(k)? = propEdit, !rows.contains(where: { $0.key == k }) { rows.append(panelPropRow(k)) }
        return rows
    }

    /// The properties line of the panel's note (§11.1, `NoteLine.compose`).
    public var panelLine: NoteLine.Line {
        let closed = panelRow.map { [P2Category.done, P2Category.canceled].contains(status(of: $0)?.category ?? "") } ?? false
        let c = panelInfo.progress
        return NoteLine.compose(NoteLine.Input(today: backend.today, closed: closed,
                                               props: panelPropRows.map { NoteLine.Prop($0.key, $0.value) },
                                               tasks: NoteLine.Tasks(total: c?.counts.total ?? 0, done: c?.counts.done ?? 0, late: c?.late ?? 0)))
    }

    /// The line has something to show.
    public var panelHasPropLine: Bool { let l = panelLine; return !l.items.isEmpty || l.more > 0 }

    /// The day overdue is measured against (the backend's today).
    public var panelToday: String { backend.today }

}

extension P2ViewModel {
    // MARK: full screen (§11, LUMI-291)

    /// `Ctrl-w z` / the expand button: the panel fills the window as the
    /// note; `Esc` leaves full screen before it closes the panel.
    public func setPanelZoom(_ on: Bool) {
        guard panelOpen || !on else { return }
        panelZoomed = on
        if on { panelFocused = true }
    }

    // MARK: the body edited in place (LUMI-245)

    /// The editable part of the panel's note (comments excluded).
    public var panelEditableBody: String { P2BodyEdit.editable(panelBody, comments: panelInfo.comments, heading: commentsHeading) }

    /// `e` / `i` / the pencil in the panel: the body becomes an editor.
    /// With the live body (§11) the keyboard goes into the note's own
    /// editor; without it (no editor host, tests) the draft editor opens.
    public func beginBodyEdit() {
        guard panelPath != nil else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        if conversation.composing { conversation.leaveComposer() }
        if panelLiveBody {
            panelFocused = true
            if let i = panelRows.firstIndex(of: .body) { panelField = i }
            panelEditing = true
            panelEditorFocus += 1
            return
        }
        bodyDraft = panelEditableBody
        panelFocused = true
        mode = .bodyEdit
    }

    /// The live editor took the keyboard (a click in it): the panel is
    /// focused, on the body row.
    public func bodyEditorFocused() {
        panelFocused = true
        if let i = panelRows.firstIndex(of: .body) { panelField = i }
        panelEditing = true
    }

    /// The editor gave the keyboard up (a click elsewhere): the panel's
    /// focus is the click's business.
    public func bodyEditorBlurred() { panelEditing = false }

    /// `Esc` in the editor's normal mode, `Ctrl-w` + a direction, a click
    /// outside: the keyboard is back on the panel's rows, on the body.
    public func leaveBodyEditor() {
        guard panelEditing else { return }
        panelEditing = false
        panelFocused = panelOpen
        if let i = panelRows.firstIndex(of: .body) { panelField = i }
    }

    /// The note changed under the live editor (this user or a peer): the
    /// header's progress, the timeline and the rows follow the new text.
    public func panelNoteChanged(_ text: String, path: String) {
        guard panelPath == path, text != panelText else { return }
        let cur = panelCurrentRow
        panelBody = text
        panelText = text
        panelInfo = Self.panelInfo(text, today: backend.today, heading: commentsHeading)
        conversation.update(text: text)
        if let cur, let i = panelRows.firstIndex(of: cur) { panelField = i }
    }

    /// `Esc`: the draft is dropped, the body reads again.
    public func cancelBodyEdit() {
        bodyDraft = nil
        if mode == .bodyEdit { mode = .normal }
    }

    /// `⌘⏎`: one minimal `note.edit` of the changed span, then reload.
    public func saveBodyEdit() {
        guard let draft = bodyDraft, let path = panelPath else { cancelBodyEdit(); return }
        let old = panelEditableBody
        cancelBodyEdit()
        guard let r = P2BodyEdit.replacement(old: old, new: draft, full: panelBody) else { return }
        let args: JV = .obj(pairs: [("edits", .arr([.obj(pairs: [("old_text", .str(GS(r.old))), ("new_text", .str(GS(r.new)))])]))])
        let backend = backend
        Task { @MainActor [weak self] in
            do {
                _ = try await backend.runNote("note.edit", path: path, args: args)
                let token = backend.undoToken()
                guard let self else { return }
                await self.reload()
                if self.panelPath == path { await self.loadPanelText(path) }
                self.onWrote?()
                self.onFlash?(L("projects2.panel.saved"), false, token)
            } catch {
                self?.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
            }
        }
    }
}
