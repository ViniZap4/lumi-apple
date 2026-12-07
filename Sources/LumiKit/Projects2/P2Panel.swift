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

/// One property row of the panel header.
public struct P2PanelField: Equatable, Sendable {
    public var label: String
    public var value: String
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
        panelOpen = false
        panelFocused = false
        panelPath = nil
        panelBody = ""
        panelInBody = false
        panelLoad?.cancel()
    }

    public func setDock(_ side: PanelDock) {
        guard panelOpen, side != panelDock else { return }
        panelDock = side
        onDockChange?(side)
    }

    func moveField(_ d: Int) {
        let n = panelFields.count
        guard n > 0 else { return }
        panelField = min(max(0, panelField + d), n - 1)
    }

    /// `j`/`k` with the panel focused: along the property rows, then on
    /// into the body (where they scroll); `k` in the body scrolls, `K` goes
    /// back up to the rows.
    func panelMove(_ d: Int) {
        if panelInBody {
            panelScroller?(.lines(d))
        } else if d > 0, panelField >= panelFields.count - 1 {
            panelInBody = true
        } else {
            moveField(d)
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
                if let self, self.panelPath == path { self.panelBody = await backend.body(path) ?? self.panelBody }
            } catch {
                self?.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
            }
        }
    }

    /// A click / hint on a property row: focus it; the keys edit it.
    public func panelFieldClicked(_ i: Int) {
        panelFocused = true
        panelInBody = false
        panelField = min(max(0, i), max(0, panelFields.count - 1))
    }

    /// `gg` / `G` with the panel focused.
    func panelEdge(top: Bool) {
        if panelInBody { panelScroller?(top ? .top : .bottom) } else { panelField = top ? 0 : max(0, panelFields.count - 1) }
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
        panelBody = ""
        panelInBody = false
        panelLoad?.cancel()
        let backend = backend
        panelLoad = Task { @MainActor [weak self] in
            let body = await backend.body(path) ?? ""
            guard !Task.isCancelled, let self, self.panelPath == path else { return }
            self.panelBody = body
        }
    }

    /// The pencil / fullscreen button: the issue note opens in the pane.
    public func openPanelNote(split: Bool = false) {
        guard let p = panelPath else { return }
        onOpen?(p, split)
    }

    public var hintLayer: P2HintLayer { panelOpen && panelFocused ? .panel : .window }

    public var panelRow: P2Row? { panelPath.flatMap { row($0) } }

    /// The panel's properties header (SPEC-PROJECTS-V2 §6.1).
    public var panelFields: [P2PanelField] {
        guard let r = panelRow else { return [] }
        var f: [P2PanelField] = [
            P2PanelField(label: "status", value: status(of: r)?.name ?? r.status),
            P2PanelField(label: "type", value: r.type),
        ]
        if !r.priority.isEmpty { f.append(P2PanelField(label: "priority", value: r.priority)) }
        if !r.assignee.isEmpty { f.append(P2PanelField(label: "assignee", value: r.assignee)) }
        if !r.due.isEmpty { f.append(P2PanelField(label: "due", value: r.due)) }
        if let e = r.est { f.append(P2PanelField(label: "est", value: String(e))) }
        if let c = r.cycle { f.append(P2PanelField(label: "cycle", value: cycleTitle(c))) }
        if let rel = r.release { f.append(P2PanelField(label: "release", value: releaseTitle(rel))) }
        if !r.projects.isEmpty { f.append(P2PanelField(label: "projects", value: r.projects.map(projectTitle).joined(separator: ", "))) }
        if !r.labels.isEmpty { f.append(P2PanelField(label: "labels", value: r.labels.joined(separator: ", "))) }
        return f
    }
}
