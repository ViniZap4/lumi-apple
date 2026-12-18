import Foundation

/// The open property editor of the floating panel (SPEC-PROPRIEDADES §9).
public enum P2PropEdit: Equatable, Sendable {
    /// Editing the property with this key.
    case edit(String)
    /// The `a` key box (then that key's typed editor).
    case add
}

// Typed properties in the floating issue panel (SPEC-PROPRIEDADES): on a
// property row `Enter` / `e` open the row's typed editor (a checkbox
// toggles), `a` adds a property, `d d` removes one. A built-in field
// writes through `issue.set`, any other key through `note.meta.set`: one
// op, one changeset, one "Desfazer".
extension P2ViewModel {
    /// Every property of the panel issue, typed (built-ins first).
    public var panelPropRows: [PropRow] {
        guard panelPath != nil else { return [] }
        return PropRows.rows(panelMeta, ctx: PropCtx(issue: true, schema: propSources?().schema, notes: backend.notePaths()))
    }

    /// The suggestion sources of the panel's editors.
    public var panelPropSources: PropSources {
        if let s = propSources?() { return s }
        let paths = backend.notePaths()
        let notes = paths.filter { $0.hasSuffix(".md") }.map { p in
            PropNoteItem(path: p, title: row(p)?.title ?? "", kind: row(p) != nil ? "issue" : "")
        }
        return PropSources(today: backend.today, notes: notes, registry: registry)
    }

    /// The property under the panel's cursor (a row of the open grid).
    public var panelPropUnderCursor: PropRow? {
        guard case let .field(i)? = panelCurrentRow else { return nil }
        let rows = panelGridRows
        return rows.indices.contains(i) ? rows[i] : nil
    }

    /// `Enter` / `e` on a property row: its editor opens (a checkbox toggles).
    public func beginPropEdit() {
        guard let row = panelPropUnderCursor else { return }
        guard canWrite, !row.desc.readonly else { onFlash?(L("props.read_only"), true, nil); return }
        if row.desc.type == .checkbox {
            writePanelProp(row, .bool(!(row.value?.isBool == true && row.value!.b)))
            return
        }
        propEdit = .edit(row.key)
    }

    /// `a` on a property row (the line or the grid): the key box.
    public func beginPropAdd() {
        guard panelPath != nil else { return }
        if !panelPropsOpen { setPanelGrid(true) }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        propEdit = .add
    }

    /// The key box accepted a key: that key's typed editor opens (an
    /// existing key edits its row).
    public func propAddKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespaces)
        // an issue's links have their own box (SPEC-PROJECTS §3.4)
        if k == IssueLinks.key { propEdit = nil; beginLinkAdd(); return }
        guard PropRows.canAdd(k) else { onFlash?(L("props.add_invalid"), true, nil); return }
        if !panelPropsOpen { setPanelGrid(true) }
        propEdit = .edit(k)
        if let i = panelGridRows.firstIndex(where: { $0.key == k }), let r = panelRows.firstIndex(of: .field(i)) { panelField = r }
    }

    /// The row an editor edits (a new key gets a fresh row, typed by its name).
    public func panelPropRow(_ key: String) -> PropRow {
        if let r = panelPropRows.first(where: { $0.key == key }) { return r }
        let ctx = PropCtx(issue: true, schema: propSources?().schema, notes: backend.notePaths())
        return PropRow(key: key, label: PropRows.label(key), desc: Props.resolve(key, nil, ctx), value: nil, builtin: false)
    }

    /// `Esc` in an editor: nothing is written.
    public func endPropEdit() { propEdit = nil }

    /// `d d` on a property row: unset at once, with "Desfazer".
    public func removePanelProp() {
        guard let row = panelPropUnderCursor else { return }
        guard canWrite, !row.desc.readonly else { onFlash?(L("props.read_only"), true, nil); return }
        if row.builtin, Props.requiredIssueFields.contains(row.key) {
            onFlash?(L("props.cannot_remove", row.label), true, nil)
            return
        }
        writePanelProp(row, .clear, removed: true)
    }

    /// One editor result: one op (`issue.set` / `note.meta.set`).
    public func writePanelProp(_ row: PropRow, _ input: PropInput, removed: Bool = false) {
        propEdit = nil
        guard let path = panelPath else { return }
        let w = PropValues.write(row, input)
        if w == .invalid { onFlash?(L(row.desc.type == .number ? "props.number_invalid" : "props.date_invalid"), true, nil); return }
        if case let .value(v) = w, (row.value ?? .null).jsonEqual(v) { return }
        if w == .unset, row.isEmpty, !removed { return }
        guard let call = PropValues.call(path: path, row: row, w) else { return }
        let backend = backend
        Task { @MainActor [weak self] in
            do {
                _ = try await backend.runCall(call)
                let token = backend.undoToken()
                guard let self else { return }
                await self.reload()
                if self.panelPath == path { await self.loadPanelText(path) }
                self.onWrote?()
                self.onFlash?(L(removed ? "props.removed" : "props.updated", row.label), false, token)
            } catch {
                self?.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
            }
        }
    }
}
