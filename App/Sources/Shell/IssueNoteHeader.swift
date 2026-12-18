import SwiftUI
import LumiKit
import LumiUI

// Every issue is a note (projects v2): an issue note (`lumi: issue`)
// reads with its fields as a properties header above the body — status,
// assignee, estimate, dates, priority, labels, epic, milestone, sprint —
// each editable in place (one `issue.set` per field, so the board card
// and the sprint follow and `u` / L("projects.toast.undo") undo it). Keyboard: `gI`
// focuses the first field, Tab / ⇧Tab move, ↩ commits, Esc cancels.

extension AppState {
    /// An issue note's frontmatter, when it is one (in `book`: a
    /// cross-book pane's own; nil = the open book).
    func issueFrontmatter(_ path: String, in book: ProjectBook? = nil) -> JV? {
        guard let fm = tableFrontmatter(path: path, in: book ?? openProjectBook), fm.pmString("lumi") == "issue" else { return nil }
        return fm
    }

    /// One `issue.set` from the header (raw "" = unset), in `book`.
    func setIssueField(_ path: String, field: String, raw: String, in target: ProjectBook? = nil) async -> Bool {
        let target = target ?? openProjectBook
        let value: JV
        let model2 = settings(of: target).projects2.isModel2
        if model2, field == "projects" {
            let names = raw.split(separator: ",").map { GS($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
            guard !names.isEmpty else {
                showToast(L("projects2.toast.keep_project"), tone: .warning)
                return false
            }
            return await setIssueFieldValue(path, field: field, value: .strs(names), in: target)
        }
        switch IssuesTable.editValue(field, raw.isEmpty ? nil : raw) {
        case let .error(m):
            showToast(m, tone: .warning)
            return false
        case let .value(v): value = v
        }
        return await setIssueFieldValue(path, field: field, value: value, in: target)
    }

    private func setIssueFieldValue(_ path: String, field: String, value: JV, in target: ProjectBook) async -> Bool {
        do {
            let backend = AppProjectBackend(app: self, book: target)
            _ = try await backend.runMulti("issue.set", args: .obj(["issue": .str(path), "field": .str(field), "value": value]))
            let label = (IssueField.order + IssueField.orderV2).first { $0.0 == field }?.1 ?? field
            let store = target.store
            if target.isForeign {
                // Undo through the backend (its book's folder / executor).
                if let token = backend.undoToken() {
                    showToast(L("projects.toast.updated", label), tone: .success, action: ShellToast.Action(title: L("projects.toast.undo")) { [weak self] in
                        Task { @MainActor [weak self] in
                            do {
                                try await backend.revert(token)
                                self?.showToast(L("projects.toast.undone"), tone: .info)
                            } catch {
                                self?.showToast(ProjectError.message(error, fallback: L("projects.error.undo")), tone: .warning)
                            }
                            if let id = self?.noteID(path, in: target) { await store.refreshFrontmatter(noteID: id) }
                        }
                    })
                } else {
                    showToast(L("projects.toast.updated", label), tone: .success)
                }
            } else {
                offerProjectUndo(L("projects.toast.updated", label), token: backend.undoToken()) { [weak self] in
                    if let id = self?.remoteNoteID(path) { Task { await self?.remoteVaultsStore.refreshFrontmatter(noteID: id) } }
                }
            }
            if let id = noteID(path, in: target) { await store.refreshFrontmatter(noteID: id) }
            if !target.isForeign { projectIssuesChanged(path) }
            for m in projectPanes.values { await m.changed() }
            return true
        } catch {
            showToast(ProjectError.message(error, fallback: L("projects.error.save")), tone: .warning)
            return false
        }
    }
}

/// The reader of a note: an issue note's properties line (or grid) under
/// its title, inside the reader's flow (`MarkdownAccessory`); every
/// note's conversation line and sheet at the bottom.
struct IssueHeaderGate<Content: View>: View {
    let leaf: PaneLeafID
    let path: String
    let revision: Int
    @ViewBuilder var content: Content

    @Environment(AppState.self) private var appState
    @State private var fields: [IssueField]?
    @State private var key: String?
    /// Opened from a project card (`issueMorphPath`), latched on mount.
    @State private var morph = false

    @State private var width: CGFloat = 1000
    @State private var registry: P2Registry?
    /// A model-2 issue's frontmatter: its properties are typed
    /// (SPEC-PROPRIEDADES); nil = the model-1 grid.
    @State private var meta: JV?
    /// The issue's frontmatter, either model (the quiet line).
    @State private var fm: JV?
    /// The body's task counts, once per text revision.
    @State private var tasks = NoteLine.Tasks()

    var body: some View {
        let prefs = appState.preferences
        let open = prefs.propsOpenNote
        // Lateral: the open grid in a right rail on a whole note (>= 1100 pt, §11.1)
        let rail = open && fields != nil
            && IssuePropsPlacement(stored: prefs.issueProps).rail(inPanel: false, zoomed: false, width: Double(width))
        HStack(alignment: .top, spacing: 0) {
            // The line (or the grid in its place) sits under the note's
            // title, inside the reader's own flow (§11.1; owner 2026-12-17)
            content
                .environment(\.markdownAccessory, accessory(open: open, rail: rail))
            if rail {
                header(open: true, rail: true)
                    .transition(appState.motionPolicy.transition(.move(edge: .trailing).combined(with: .opacity)))
            }
        }
        // every note: the conversation line and its sheet (§10.5)
        .modifier(QuietNoteColumn(leaf: leaf, path: path, revision: revision))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(appState.animation(.standard), value: fields == nil)
        .animation(appState.animation(.standard), value: open)
        .onAppear { morph = appState.issueMorphPath == path }
        .task(id: "\(path)#\(revision)#\(appState.paneBookID(leaf) ?? "")") {
            if let book = appState.projectBook(for: leaf) { await appState.ensureFrontmatter(path: path, in: book) }
            load()
        }
    }

    /// What the reader draws under the title: the quiet line, or the open
    /// grid in its place (with the rail, the line stays), then the issue's
    /// external links (SPEC-PROJECTS §3.4). nil for a note that is no issue.
    private func accessory(open: Bool, rail: Bool) -> MarkdownAccessory? {
        guard fm != nil || fields != nil else { return nil }
        // a hosting root inherits nothing: hand it the app state
        let view = VStack(alignment: .leading, spacing: 0) {
            header(open: open && !rail, rail: false, inFlow: true)
            if let fm { IssueNoteLinks(leaf: leaf, path: path, meta: fm, inFlow: true, onChanged: { load() }) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(appState)
        .environment(\.lumiMotionPolicy, appState.motionPolicy)
        let state = open && !rail ? (meta != nil ? "grid2" : "grid1") : "line"
        return MarkdownAccessory(id: "\(path)#\(state)", view: AnyView(view))
    }

    @ViewBuilder
    private func header(open: Bool, rail: Bool, inFlow: Bool = false) -> some View {
        if !open, let fm {
            // the quiet line, both models (§11.1)
            IssuePropLine(leaf: leaf, meta: fm, registry: registry, tasks: tasks,
                          labels: (fields ?? []).filter { !$0.value.isEmpty }.map { ($0.key, $0.label) }, inFlow: inFlow) { _ in
                appState.preferences.propsOpenNote = true
            }
            .lumiEnter(morph ? MotionFrom(scale: 0.92, y: 18, opacity: 0, anchor: .topLeading) : MotionFrom(y: -6, opacity: 0),
                       spring: morph ? .bouncy : .gentle)
            .onAppear { if morph { DispatchQueue.main.async { appState.issueMorphPath = nil } } }
        } else if let meta {
            TypedIssueProps(leaf: leaf, path: path, issueKey: key, meta: meta, registry: registry, rail: rail, inFlow: inFlow,
                            onChanged: { load() })
                .lumiEnter(morph ? MotionFrom(scale: 0.92, y: 18, opacity: 0, anchor: .topLeading) : MotionFrom(y: -6, opacity: 0),
                           spring: morph ? .bouncy : .gentle)
                .onAppear { if morph { DispatchQueue.main.async { appState.issueMorphPath = nil } } }
        } else if let fields {
            // a model-1 issue: its fields as the grid (one `issue.set` each)
            let grid = IssuePropertiesHeader(path: path, issueKey: key, fields: fields,
                                             readOnly: !appState.can("note.edit", inBook: appState.paneBookID(leaf)),
                                             registry: registry) { field, raw in
                Task { @MainActor in
                    if await appState.setIssueField(path, field: field, raw: raw, in: appState.projectBook(for: leaf)) { load() }
                }
            }
            Group {
                if rail { PropRail { grid } } else if inFlow {
                    grid
                } else {
                    grid.padding(.horizontal, 22).padding(.top, 6).frame(maxWidth: 808, alignment: .leading).frame(maxWidth: .infinity)
                }
            }
            // Opened from its card: the card morphs into the header
            // (a lift and settle on the bouncy spring; Reduce Motion:
            // none). Else a calm fade.
            .lumiEnter(morph ? MotionFrom(scale: 0.92, y: 18, opacity: 0, anchor: .topLeading) : MotionFrom(y: -6, opacity: 0),
                       spring: morph ? .bouncy : .gentle)
            .onAppear { if morph { DispatchQueue.main.async { appState.issueMorphPath = nil } } }
        }
    }

    private func load() {
        // The pane's own book (a cross-book pane, SPEC-PARTE2 §3.1).
        guard let book = appState.projectBook(for: leaf), let fm = appState.issueFrontmatter(path, in: book) else {
            fields = nil
            meta = nil
            self.fm = nil
            return
        }
        let v2 = appState.isModel2(book)
        meta = v2 ? fm : nil
        self.fm = fm
        let p = QVTasks.progress(appState.paneText(leaf), today: DateChips.today())
        tasks = NoteLine.Tasks(total: p.counts.total, done: p.counts.done, late: p.late)
        fields = v2 ? IssueField.fromV2(fm) : IssueField.from(fm)
        registry = appState.settings(of: book).projects2.registry
        key = fm.pmString("key") ?? NoteTree.stem(path).split(separator: " ").first.map(String.init)
    }
}

