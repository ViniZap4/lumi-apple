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

extension AppState {
    /// The device's whole-note properties preference for the panel in
    /// full screen (SPEC-QUADRO-VIVO §11; `issue_props`, `issue_props_hidden`).
    var issuePropsFull: IssuePropsFullPrefs {
        let prefs = preferences
        return IssuePropsFullPrefs(placement: IssuePropsPlacement(stored: prefs.issueProps), hidden: prefs.issuePropsHidden,
                                   setPlacement: { prefs.issueProps = $0.rawValue; if $0 == .rail { prefs.issuePropsHidden = false } },
                                   setHidden: { prefs.issuePropsHidden = $0 })
    }
}

/// The reader of an issue note: its header, then the body.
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
    /// (SPEC-PROPRIEDADES); nil = the model-1 header.
    @State private var meta: JV?

    var body: some View {
        let prefs = appState.preferences
        let hidden = prefs.issuePropsHidden
        // The rail only when the pane is a whole note (>= 1100 pt,
        // SPEC-QUADRO-VIVO §11); narrower panes use the top line.
        let rail = IssuePropsPlacement(stored: prefs.issueProps).effective(width: Double(width)) == .rail
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                if !hidden, !rail, fields != nil { header(.top) }
                content
            }
            if !hidden, rail, fields != nil { header(.rail) }
        }
        .overlay(alignment: .topTrailing) {
            if hidden, fields != nil {
                Button { prefs.issuePropsHidden = false } label: {
                    Image(systemName: "sidebar.trailing").font(.system(size: 11))
                        .padding(6)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(L("projects2.props.show") + " (␣vp)")
                .padding(.top, 6).padding(.trailing, 10)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(appState.animation(.standard), value: fields == nil)
        .animation(appState.animation(.standard), value: hidden)
        .onAppear { morph = appState.issueMorphPath == path }
        .task(id: "\(path)#\(revision)#\(appState.paneBookID(leaf) ?? "")") {
            if let book = appState.projectBook(for: leaf) { await appState.ensureFrontmatter(path: path, in: book) }
            load()
        }
    }

    @ViewBuilder
    private func header(_ layout: IssuePropsLayout) -> some View {
        if let meta {
            TypedIssueProps(leaf: leaf, path: path, issueKey: key, meta: meta, layout: layout, onChanged: { load() })
                .lumiEnter(morph ? MotionFrom(scale: 0.92, y: 18, opacity: 0, anchor: .topLeading) : MotionFrom(y: -6, opacity: 0),
                           spring: morph ? .bouncy : .gentle)
                .onAppear { if morph { DispatchQueue.main.async { appState.issueMorphPath = nil } } }
        } else if let fields {
            let prefs = appState.preferences
            IssuePropertiesHeader(path: path, issueKey: key, fields: fields,
                                  readOnly: !appState.can("note.edit", inBook: appState.paneBookID(leaf)),
                                  registry: registry, layout: layout,
                                  onHide: { prefs.issuePropsHidden = true },
                                  onLayout: layout == .rail ? { prefs.issueProps = $0.rawValue } : nil) { field, raw in
                Task { @MainActor in
                    if await appState.setIssueField(path, field: field, raw: raw, in: appState.projectBook(for: leaf)) { load() }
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
            return
        }
        let v2 = appState.isModel2(book)
        meta = v2 ? fm : nil
        fields = v2 ? IssueField.fromV2(fm) : IssueField.from(fm)
        registry = v2 ? appState.settings(of: book).projects2.registry : nil
        key = fm.pmString("key") ?? NoteTree.stem(path).split(separator: " ").first.map(String.init)
    }
}

