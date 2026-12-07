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
        syncPanel()
    }

    /// `Esc` / `q`: the panel closes and the keyboard returns to the card.
    public func closePanel() {
        panelOpen = false
        panelFocused = false
        panelPath = nil
        panelBody = ""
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
