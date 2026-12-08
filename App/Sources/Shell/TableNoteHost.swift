import SwiftUI
import LumiKit
import LumiUI

// The generic "visão de tabela" (SPEC-PROJECTS §4.5) in every reader: a
// markdown note whose frontmatter says `lumi-view: table` reads as a
// table of its folder's notes (or a hand-written `folder:`), with
// L("projects.table.show_note") / L("projects.table.show_table") to switch. Read-only; Live and Source keep
// editing the definition. Keys (j/k, gg/G, ↩, v) reach it through the
// pane's structured key sink.

extension AppState {
    /// The frontmatter of a note, as the table view needs it (local:
    /// the file on disk; server: the frontmatter learned from /content).
    func tableFrontmatter(path: String) -> JV? {
        switch explorer.source {
        case let .local(root):
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root),
                  let t = (localDocs.peek(path)?.currentText).flatMap({ $0.hasPrefix("---") ? $0 : nil })
                    ?? (try? String(contentsOf: url, encoding: .utf8)) else { return nil }
            return Ops.readFrontmatter(GS(t))
        case .remote:
            guard let id = remoteNoteID(path), let fm = remoteVaultsStore.frontmatters[id] else { return nil }
            return AppProjectBackend.jv(fm)
        case .none:
            return nil
        }
    }

    /// The rows of a table view (≤ 300 notes) of `book` (nil: the open
    /// book; a cross-book pane: its own book's notes).
    func loadTableRows(_ def: TableViewDef, selfPath: String, book: ProjectBook? = nil) async -> [TableViewRow] {
        let book = book ?? openProjectBook
        switch book.source {
        case let .local(root):
            return await Task.detached(priority: .userInitiated) { () -> [TableViewRow] in
                let scan = LinkOps.scanLocalBook(root: root)
                return def.sources(scan.paths, selfPath: selfPath).prefix(300).map { p in
                    let url = root.appendingPathComponent(p)
                    let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    return TableViewRow.make(path: p, frontmatter: scan.texts[p].flatMap { Ops.readFrontmatter(GS($0)) }, columns: def.columns,
                                             updatedAt: mod.map { ISO8601DateFormatter().string(from: $0) })
                }
            }.value
        case let .remote(vaultID):
            let notes = book.store.notes
            let byPath = Dictionary(notes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            let paths = Array(def.sources(notes.map(\.path), selfPath: selfPath).prefix(300))
            let client = book.store.apiClient
            var out: [Int: TableViewRow] = [:]
            await withTaskGroup(of: (Int, TableViewRow).self) { group in
                var next = 0
                func add() {
                    guard next < paths.count else { return }
                    let i = next, p = paths[i]
                    next += 1
                    let n = byPath[p]
                    group.addTask {
                        let fm = n == nil ? nil : (try? await client.getNoteContent(vaultID: vaultID, noteID: n!.id))?.frontmatter
                        let updated = n?.updatedAt.map { ISO8601DateFormatter().string(from: $0) }
                        return (i, TableViewRow.make(path: p, frontmatter: fm.map(AppProjectBackend.jv), columns: def.columns,
                                                     updatedAt: updated, title: n?.title))
                    }
                }
                for _ in 0..<6 { add() }
                for await (i, r) in group {
                    out[i] = r
                    add()
                }
            }
            return paths.indices.compactMap { out[$0] }
        case .none:
            return []
        }
    }
}

/// Wraps a reader: a table-view note shows the table instead.
struct TableViewGate<Content: View>: View {
    let leaf: PaneLeafID
    let path: String
    /// Changes when the note changes (re-reads the definition).
    let revision: Int
    @ViewBuilder var content: Content

    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var model: TableNoteModel?
    @State private var showNote = false
    /// Per-instance sink owner: a remount shows the new host before the old
    /// one disappears, so a per-path owner let the old onDisappear clear the
    /// new sink (same fix as P2NoteHost).
    @State private var instance = UUID().uuidString
    private var sinkOwner: String { "table:" + path + "#" + instance }

    /// The pane's book (a cross-book pane: its own, SPEC-PARTE2 §3.1);
    /// nil while that book cannot be reached — just the note.
    private var book: ProjectBook? { appState.projectBook(for: leaf) }

    var body: some View {
        if book != nil { gated } else { content }
    }

    private var gated: some View {
        Group {
            if let model, !showNote {
                TableNoteView(model: model, title: NoteTree.stem(path))
                    .overlay(alignment: .topTrailing) {
                        switchButton(L("projects.table.show_note"), "doc.text") { showNote = true }
                    }
                    .onAppear { register(model) }
                    .onDisappear { appState.structuredKeySinks.set(nil, for: leaf, owner: sinkOwner) }
            } else {
                ProjectViewGate(leaf: leaf, path: path, revision: revision) { content }
                    .overlay(alignment: .topTrailing) {
                        if model != nil { switchButton(L("projects.table.show_table"), "tablecells") { showNote = false } }
                    }
            }
        }
        .task(id: "\(path)#\(revision)#\(book?.id ?? "")") { await load() }
    }

    private func switchButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).font(.system(size: 11, weight: .medium)) }
            .buttonStyle(.plain)
            .foregroundStyle(theme.textDim)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(theme.overlayBackground))
            .padding(10)
            .help(L("projects.table.help"))
    }

    private func register(_ m: TableNoteModel) {
        appState.structuredKeySinks.set({ k in
            guard !k.ctrl, !k.meta else { return false }
            let name = k.key == "ArrowDown" ? "Down" : k.key == "ArrowUp" ? "Up" : k.key
            return m.handleKey(name)
        }, for: leaf, owner: sinkOwner)
    }

    private func load() async {
        guard let book else {
            model = nil
            return
        }
        await appState.ensureFrontmatter(path: path, in: book)
        guard let fm = appState.tableFrontmatter(path: path, in: book), TableViewDef.isTable(fm) else {
            model = nil
            return
        }
        let def = TableViewDef.from(fm, notePath: path)
        let m = model?.def == def ? model! : TableNoteModel(def: def)
        m.onOpen = { [weak appState] p, split in
            guard let appState else { return }
            // A row of a cross-book table opens in that book (sameBook).
            appState.openNoteIn(p, where: split ? .vsplit : .current, from: leaf, sameBook: true)
        }
        if model !== m { model = m }
        m.loading = true
        m.rows = await appState.loadTableRows(def, selfPath: path, book: book)
        m.loading = false
        if !showNote { register(m) }
    }
}
