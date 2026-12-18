import Foundation

// The view picker and the pane history state of a v2 project
// (SPEC-NAVEGACAO-PROJETOS §2, §5).

extension P2ViewModel {
    // MARK: view picker (`v`)

    func openViewPicker() {
        viewPicker = P2ViewPicker(on: view)
    }

    public func closeViewPicker() { viewPicker = nil }

    /// Run a picker row (`Enter`, a digit, a click).
    public func pickView(_ row: P2ViewPicker.Row) {
        viewPicker = nil
        switch row {
        case let .view(v): setView(v)
        case .overview: onOverview?()
        }
    }

    /// The picker's keys (context `picker`): a digit picks at once, with
    /// or without a query; the rest per `ProjNavPickerKeys`.
    func viewPickerKey(_ tok: String, text: String?) -> Bool {
        guard var p = viewPicker else { return false }
        let query = p.typing || !p.query.isEmpty
        if tok.count == 1, let d = Int(tok), let v = P2ViewID.byDigit(d) {
            pickView(.view(v))
            return true
        }
        let rows = p.rows
        switch ProjNavPickerKeys.command(tok, query: query) {
        case "palette.next": p.cursor = min(rows.count - 1, p.cursor + 1)
        case "palette.prev": p.cursor = max(0, p.cursor - 1)
        case "cursor.bottom": p.cursor = rows.count - 1
        case "palette.run":
            if rows.indices.contains(p.cursor) { pickView(rows[p.cursor]) } else { viewPicker = nil }
            return true
        case "picker.clear":
            p.query = ""
            p.typing = false
        case "palette.close":
            viewPicker = nil
            return true
        case "project.fold":
            break   // no groups in the view picker
        default:
            if tok == "<BS>" {
                if !p.query.isEmpty { p.query.removeLast() } else { p.typing = false }
            } else if tok == "/", !query {
                p.typing = true
            } else if let t = text, t.count == 1, !t.unicodeScalars.contains(where: { $0.value < 32 }) {
                p.query += t
                p.cursor = 0
            }
        }
        p.cursor = max(0, min(p.cursor, p.rows.count - 1))
        viewPicker = p
        return true
    }

    /// Landing (§3.1): entering the pane focuses the body, its cursor on
    /// the cursor issue (else the first item).
    public func land() {
        panelFocused = false
        keymap.reset()
    }

    // MARK: pane history (§5)

    /// What the pane's history entry holds for this view.
    public var navState: ProjectNavState {
        ProjectNavState(view: view.rawValue, filter: query, group: group.rawValue, cursor: sharedCursor?.issue ?? cursorPath ?? "",
                        cycle: cyc.viewed ?? "")
    }

    /// Re-apply a history entry: view, filter, grouping, cursor issue and
    /// the viewed cycle (§5; an empty or gone cycle falls back to the
    /// default on load). The panel is never restored.
    public func restore(_ s: ProjectNavState) {
        if let v = P2ViewID.parse(s.view) { view = v; viewChosen = true }
        query = s.filter
        if let g = P2Group(rawValue: s.group) { group = g }
        cursorPath = s.cursor.isEmpty ? nil : s.cursor
        sharedCursor = nil
        let cycle = s.cycle.isEmpty ? nil : s.cycle
        if cyc.viewed != cycle {
            cyc.viewed = cycle
            cyc.report = nil
        }
        rebuild()
        refreshRoadmapIfShown()
        refreshCyclesIfShown()
    }
}

extension P2ViewModel {
    /// The narrow menu chip and the palette: open the view picker (§2).
    public func openViews() { openViewPicker() }
}
