import SwiftUI
import LumiKit
import LumiUI

// Typed properties of an issue note (SPEC-PROPRIEDADES): the rail or the
// top line of a model-2 issue note shows every property typed (built-ins
// first, then the note's other keys), each with its editor. A built-in
// field writes through `issue.set`, any other key through
// `note.meta.set`: one op, one changeset, "Desfazer" on the toast.

/// The property rows that hold the keyboard (one issue note pane).
@MainActor
@Observable
final class PropsFocus {
    let leaf: PaneLeafID
    let path: String
    var keys: PropRowKeys
    /// The rows on screen, in order (the view keeps them current).
    var rows: [PropRow] = []
    /// The key whose editor is open.
    var editing: String?
    /// The `a` key box is open.
    var adding = false

    init(leaf: PaneLeafID, path: String, cursor: Int = 0) {
        self.leaf = leaf
        self.path = path
        keys = PropRowKeys(cursor: cursor)
    }
}

extension AppState {
    /// The suggestion sources of `book` (the notes, the tags and keys
    /// index, members, the schema and the issue registry).
    func propSources(for book: ProjectBook) -> PropSources {
        let settings = settings(of: book)
        var notes: [PropNoteItem] = []
        var metas: [JV?] = []
        var members: [String] = []
        if case let .remote(vault) = book.source {
            let store = book.store
            notes = store.notes.map { n in
                let kind = store.frontmatters[n.id].flatMap { AppProjectBackend.jv($0).pmString("lumi") } ?? ""
                return PropNoteItem(path: n.path.isEmpty ? n.id + ".md" : n.path, title: n.title, kind: kind)
            }
            metas = store.frontmatters.values.map { AppProjectBackend.jv($0) }
            members = propMembers[vault.uuidString.lowercased()] ?? []
        } else if !book.isForeign {
            notes = linkNotes.map { PropNoteItem(path: $0.path.isEmpty ? $0.id + ".md" : $0.path, title: $0.title) }
        }
        let index = book.isForeign ? SuggestIndex.empty : suggestStore.index
        return PropSources(today: DateChips.today(), notes: notes, members: members, tags: index.tags, bookKeys: index.fmKeys,
                           schema: settings.propertiesSchema, registry: settings.projects2.registry,
                           valuesUsed: { key in PropValues.valuesUsed(key, metas) })
    }

    /// Fetch the members of a server book once (the `@` suggestions).
    func loadPropMembers(_ book: ProjectBook) async {
        guard case let .remote(vault) = book.source else { return }
        let id = vault.uuidString.lowercased()
        guard propMembers[id] == nil else { return }
        let client = book.isForeign ? book.store.apiClient : activeAccountKey.flatMap { accounts.client(for: $0) }
        guard let client, let ms = try? await client.listMembers(vaultID: vault) else { return }
        propMembers[id] = ms.map(\.username)
    }

    /// One property write (§4): one op, its undo on the toast.
    @discardableResult
    func writeProp(_ path: String, row: PropRow, input: PropInput, in target: ProjectBook? = nil, removed: Bool = false) async -> Bool {
        let target = target ?? openProjectBook
        let w = PropValues.write(row.desc, input, builtin: row.builtin)
        if w == .invalid {
            showToast(L(row.desc.type == .number ? "props.number_invalid" : "props.date_invalid"), tone: .warning)
            return false
        }
        if case let .value(v) = w, (row.value ?? .null).jsonEqual(v) { return false }
        if w == .unset, row.isEmpty { return false }
        guard let call = PropValues.call(path: path, row: row, w) else { return false }
        do {
            let backend = AppProjectBackend(app: self, book: target)
            _ = try await backend.runCall(call)
            let text = L(removed ? "props.removed" : "props.updated", row.label)
            if target.isForeign {
                if let token = backend.undoToken() {
                    showToast(text, tone: .success, action: ShellToast.Action(title: L("projects.toast.undo")) { [weak self] in
                        Task { @MainActor [weak self] in
                            do {
                                try await backend.revert(token)
                                self?.showToast(L("projects.toast.undone"), tone: .info)
                            } catch {
                                self?.showToast(ProjectError.message(error, fallback: L("projects.error.undo")), tone: .warning)
                            }
                            if let id = self?.noteID(path, in: target) { await target.store.refreshFrontmatter(noteID: id) }
                        }
                    })
                } else {
                    showToast(text, tone: .success)
                }
            } else {
                offerProjectUndo(text, token: backend.undoToken()) { [weak self] in
                    if let id = self?.remoteNoteID(path) { Task { await self?.remoteVaultsStore.refreshFrontmatter(noteID: id) } }
                }
            }
            if let id = noteID(path, in: target) { await target.store.refreshFrontmatter(noteID: id) }
            if !target.isForeign { projectIssuesChanged(path) }
            for m in projectPanes.values { await m.changed() }
            return true
        } catch {
            showToast(ProjectError.message(error, fallback: L("projects.error.save")), tone: .warning)
            return false
        }
    }

    /// A key on property rows with the keyboard (§9); false = not theirs.
    func handlePropsKey(_ k: KeyStroke) -> Bool {
        guard let pf = propsFocus else { return false }
        guard pf.leaf == focusedLeaf else { propsFocus = nil; return false }
        // an open editor (a popover) has its own keys
        if pf.editing != nil || pf.adding { return false }
        if k.command || k.option { return false }
        let tok: String
        switch k.special {
        case .enter?: tok = "<CR>"
        case .escape?: tok = "<Esc>"
        case .down?: tok = "<Down>"
        case .up?: tok = "<Up>"
        case nil:
            guard !k.control, let c = k.chars else { return false }
            tok = c
        default: return false
        }
        let rows = pf.rows
        let readOnly = !can("note.edit", inBook: paneBookID(pf.leaf))
        switch pf.keys.key(tok, count: rows.count) {
        case .moved, .pending: return true
        case let .edit(i):
            let r = rows[i]
            if readOnly || r.desc.readonly { showToast(L("props.read_only"), tone: .warning); return true }
            if r.desc.type == .checkbox {
                let book = projectBook(for: pf.leaf)
                Task { await writeProp(pf.path, row: r, input: .bool(!(r.value?.isBool == true && r.value!.b)), in: book) }
            } else {
                pf.editing = r.key
            }
            return true
        case .add:
            if readOnly { showToast(L("props.read_only"), tone: .warning); return true }
            pf.adding = true
            return true
        case let .remove(i):
            let r = rows[i]
            if readOnly || r.desc.readonly { showToast(L("props.read_only"), tone: .warning); return true }
            if r.builtin, Props.requiredIssueFields.contains(r.key) {
                showToast(L("props.cannot_remove", r.label), tone: .warning)
                return true
            }
            let book = projectBook(for: pf.leaf)
            Task { await writeProp(pf.path, row: r, input: .clear, in: book, removed: true) }
            return true
        case .leave:
            propsFocus = nil
            return true
        case .ignored:
            return false
        }
    }
}

/// The typed properties of a model-2 issue note: the rail (label column,
/// values, the layout / hide buttons) or the top line.
struct TypedIssueProps: View {
    let leaf: PaneLeafID
    let path: String
    let issueKey: String?
    let meta: JV
    let layout: IssuePropsLayout
    let onChanged: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var showEmpty = false
    /// A key just added (its editor opens on a fresh row).
    @State private var pendingKey: String?

    private var book: ProjectBook? { appState.projectBook(for: leaf) }

    private var sources: PropSources {
        book.map { appState.propSources(for: $0) } ?? PropSources(today: DateChips.today())
    }

    private var rows: [PropRow] {
        let s = sources
        var r = PropRows.rows(meta, ctx: PropCtx(issue: true, schema: s.schema, notes: s.notePaths))
        if let k = pendingKey, !r.contains(where: { $0.key == k }) {
            let d = Props.resolve(k, nil, PropCtx(issue: true, schema: s.schema, notes: s.notePaths))
            r.append(PropRow(key: k, label: PropRows.label(k), desc: d, value: nil, builtin: false))
        }
        return r
    }

    private var focus: PropsFocus? {
        guard let f = appState.propsFocus, f.leaf == leaf, f.path == path else { return nil }
        return f
    }

    var body: some View {
        let rows = rows
        let f = focus
        let readOnly = !appState.can("note.edit", inBook: appState.paneBookID(leaf))
        let view = PropRowsView(
            rows: rows, layout: layout == .rail ? .rail : .top, sources: sources, readOnly: readOnly,
            cursor: f?.keys.cursor, editing: f?.editing, adding: f?.adding ?? false,
            showEmpty: layout == .rail || showEmpty,
            tap: { i in tap(i, rows) },
            commit: { r, input in commit(r, input) },
            addKey: { k in addKey(k) },
            cancel: { cancel() },
            add: { take().adding = true })
            .onChange(of: rows) { _, r in focus?.rows = r }
            .onAppear { focus?.rows = rows }
            .task(id: appState.paneBookID(leaf) ?? "") { if let book { await appState.loadPropMembers(book) } }
        Group {
            if layout == .rail {
                rail(view)
            } else {
                top(view, empties: rows.filter(\.isEmpty).count)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("projects.issue.properties"))
    }

    private func rail(_ content: some View) -> some View {
        let ramp = theme.ramp
        let prefs = appState.preferences
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let issueKey {
                        Text(issueKey).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(theme.accent)
                    }
                    Text(L("props.title")).font(.system(size: LumiType.xxs, weight: .medium)).foregroundStyle(ramp.ink3)
                    Spacer(minLength: 0)
                    Button { prefs.issueProps = IssuePropsLayout.top.rawValue } label: {
                        Image(systemName: "rectangle.topthird.inset.filled").font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain).foregroundStyle(ramp.ink3)
                    .help(L("projects2.props.layout_top"))
                    hideButton
                }
                content
                if focus != nil {
                    Text(L("props.hint_edit")).font(.system(size: 10.5)).foregroundStyle(ramp.ink3).padding(.top, 4)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 268)
        .overlay(alignment: .leading) { Rectangle().fill(ramp.hairlineSoft).frame(width: 1) }
    }

    private func top(_ content: some View, empties: Int) -> some View {
        let ramp = theme.ramp
        return HStack(alignment: .top, spacing: 8) {
            if let issueKey {
                Text(issueKey).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(theme.accent)
                    .padding(.vertical, 5)
            }
            content
            if empties > 0 || showEmpty {
                Button { showEmpty.toggle() } label: {
                    Text(showEmpty ? L("projects2.props.fewer") : "+\(empties)")
                        .font(.system(size: LumiType.xxs, weight: .medium)).foregroundStyle(ramp.ink3).padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .help(L("projects2.props.more_help"))
            }
            Spacer(minLength: 0)
            hideButton.padding(.vertical, 5)
        }
        .padding(.horizontal, 28).padding(.top, 8).padding(.bottom, 7)
        .frame(maxWidth: 860, alignment: .leading)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
    }

    private var hideButton: some View {
        let prefs = appState.preferences
        return Button { prefs.issuePropsHidden = true } label: {
            Image(systemName: "sidebar.trailing").font(.system(size: 10.5))
        }
        .buttonStyle(.plain).foregroundStyle(theme.ramp.ink3)
        .help(L("projects2.props.hide") + " (␣vp)")
    }

    /// The focus of these rows (created on first use).
    private func take() -> PropsFocus {
        if let f = focus { return f }
        let f = PropsFocus(leaf: leaf, path: path)
        f.rows = rows
        appState.propsFocus = f
        return f
    }

    /// A click on a row: the keyboard moves there and its editor opens
    /// (a checkbox toggles).
    private func tap(_ i: Int, _ rows: [PropRow]) {
        let f = take()
        f.keys.cursor = i
        guard rows.indices.contains(i) else { return }
        let r = rows[i]
        guard appState.can("note.edit", inBook: appState.paneBookID(leaf)), !r.desc.readonly else { return }
        if r.desc.type == .checkbox {
            commit(r, .bool(!(r.value?.isBool == true && r.value!.b)))
        } else {
            f.editing = r.key
        }
    }

    private func commit(_ r: PropRow, _ input: PropInput) {
        focus?.editing = nil
        pendingKey = nil
        let book = book
        Task { @MainActor in
            if await appState.writeProp(path, row: r, input: input, in: book) { onChanged() }
        }
    }

    private func addKey(_ k: String) {
        let f = take()
        f.adding = false
        if let i = rows.firstIndex(where: { $0.key == k }) {
            f.keys.cursor = i
            f.editing = k
            return
        }
        pendingKey = k
        // the fresh row is on screen next pass; its editor opens there
        DispatchQueue.main.async {
            if let i = rows.firstIndex(where: { $0.key == k }) { f.keys.cursor = i }
            f.editing = k
        }
    }

    private func cancel() {
        focus?.editing = nil
        focus?.adding = false
        pendingKey = nil
    }
}
