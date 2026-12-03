import SwiftUI
import LumiKit
import LumiUI

// Every issue is a note (projects v2): an issue note (`lumi: issue`)
// reads with its fields as a properties header above the body — status,
// assignee, estimate, dates, priority, labels, epic, milestone, sprint —
// each editable in place (one `issue.set` per field, so the board card
// and the sprint follow and `u` / "Desfazer" undo it). Keyboard: `gI`
// focuses the first field, Tab / ⇧Tab move, ↩ commits, Esc cancels.

extension AppState {
    /// An issue note's frontmatter, when it is one.
    func issueFrontmatter(_ path: String) -> JV? {
        guard let fm = tableFrontmatter(path: path), fm.pmString("lumi") == "issue" else { return nil }
        return fm
    }

    /// One `issue.set` from the header (raw "" = unset).
    func setIssueField(_ path: String, field: String, raw: String) async -> Bool {
        let value: JV
        switch IssuesTable.editValue(field, raw.isEmpty ? nil : raw) {
        case let .error(m):
            showToast(m, tone: .warning)
            return false
        case let .value(v): value = v
        }
        do {
            let backend = AppProjectBackend(app: self, source: explorer.source)
            _ = try await backend.runMulti("issue.set", args: .obj(["issue": .str(path), "field": .str(field), "value": value]))
            if let id = remoteNoteID(path) { await remoteVaultsStore.refreshFrontmatter(noteID: id) }
            for m in projectPanes.values { await m.changed() }
            return true
        } catch {
            showToast(ProjectError.message(error, fallback: "Não foi possível salvar."), tone: .warning)
            return false
        }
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

    var body: some View {
        VStack(spacing: 0) {
            if let fields {
                IssuePropertiesHeader(path: path, issueKey: key, fields: fields) { field, raw in
                    Task { @MainActor in
                        if await appState.setIssueField(path, field: field, raw: raw) { load() }
                    }
                }
                .transition(appState.transition(.opacity.combined(with: .offset(y: -6))))
            }
            content
        }
        .animation(appState.animation(.standard), value: fields == nil)
        .task(id: "\(path)#\(revision)") {
            if case .remote = appState.explorer.source, let id = appState.remoteNoteID(path),
               appState.remoteVaultsStore.frontmatters[id] == nil {
                await appState.remoteVaultsStore.refreshFrontmatter(noteID: id)
            }
            load()
        }
    }

    private func load() {
        guard let fm = appState.issueFrontmatter(path) else {
            fields = nil
            return
        }
        fields = IssueField.from(fm)
        key = fm.pmString("key") ?? NoteTree.stem(path).split(separator: " ").first.map(String.init)
    }
}

