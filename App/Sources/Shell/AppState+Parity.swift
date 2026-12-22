import Foundation
import SwiftUI
import UniformTypeIdentifiers
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// MARK: - Hint mode

/// One clickable thing hint mode can label.
struct HintTarget {
    let id: String
    var frame: CGRect
    let action: @MainActor () -> Void
    /// `F` (SPEC-NAVEGACAO §3.5): open in a vertical split; nil = the
    /// target has no "other place" and behaves like `f`.
    var elsewhere: (@MainActor () -> Void)?
}

/// Frames of hintable views, kept up to date by `.hintTarget(...)`.
/// Not observed: frames change on every scroll and must not re-render
/// the shell; hint mode snapshots them when it starts.
@MainActor
final class HintRegistry {
    fileprivate(set) var targets: [String: HintTarget] = [:]
    /// Visible shell area (same coordinate space as the frames).
    var bounds: CGRect = .zero
    /// The shell area's origin in window (SwiftUI `.global`)
    /// coordinates: maps rects from AppKit views (links in a rendered
    /// note) into the hint space.
    var globalOrigin: CGPoint = .zero
    /// Sidebar frame in window coordinates (clicks focus it).
    var sidebarGlobalFrame: CGRect = .zero

    func set(_ id: String, frame: CGRect, action: @escaping @MainActor () -> Void, elsewhere: (@MainActor () -> Void)? = nil) {
        targets[id] = HintTarget(id: id, frame: frame, action: action, elsewhere: elsewhere)
    }

    func remove(_ id: String) { targets.removeValue(forKey: id) }

    /// On-screen targets in reading order (top to bottom, left to right).
    var visible: [HintTarget] { onScreen(Array(targets.values)) }

    func onScreen(_ list: [HintTarget]) -> [HintTarget] {
        let area = bounds.insetBy(dx: -1, dy: -1)
        return list
            .filter { $0.frame.width > 2 && $0.frame.height > 2 && area.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            .sorted { abs($0.frame.minY - $1.frame.minY) > 4 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
    }

    /// Links / checkboxes / copy buttons of a rendered note as targets.
    func markdownTargets(_ items: [MarkdownHintTarget], prefix: String) -> [HintTarget] {
        items.enumerated().map { i, item in
            // a hosted control keeps its own id (the props line under the
            // title: `note.<leaf>.props`) and its `F` action
            HintTarget(id: item.id ?? "\(prefix).\(i)", frame: item.rect.offsetBy(dx: -globalOrigin.x, dy: -globalOrigin.y),
                       action: item.action, elsewhere: item.elsewhere)
        }
    }
}

struct HintSession {
    var targets: [HintTarget]
    var labels: [String]
    var picker: HintPicker
    /// `F` / `Space H`: open elsewhere (a split) instead of activating.
    var elsewhere = false

    init(targets: [HintTarget], labels: [String]) {
        self.targets = targets
        self.labels = labels
        picker = HintPicker(labels: labels)
    }

    var typed: String { picker.typed }
    var live: [Int] { picker.live }
}

/// Coordinate space every hint frame is measured in.
let shellHintSpace = "lumi.shell"

extension View {
    /// Register this view as a hint-mode target (`f` / `F`).
    func hintTarget(_ id: String, action: @escaping @MainActor () -> Void) -> some View {
        modifier(HintTargetModifier(id: id, action: action))
    }
}

private struct HintTargetModifier: ViewModifier {
    let id: String
    let action: @MainActor () -> Void
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(shellHintSpace)) } action: { frame in
                appState.hintRegistry.set(id, frame: frame, action: action)
            }
            .onDisappear { appState.hintRegistry.remove(id) }
    }
}

extension AppState {
    /// What LumiUI views (cards, rows, nodes, Início) register with.
    var lumiHintRegistrar: LumiHintRegistrar {
        let registry = hintRegistry
        return LumiHintRegistrar(space: shellHintSpace, set: { id, frame, action, elsewhere in
            registry.set(id, frame: frame, action: action, elsewhere: elsewhere)
        }, remove: { registry.remove($0) })
    }

    func startHints(openElsewhere: Bool = false) {
        var targets: [HintTarget]
        // The floating issue panel (SPEC-NAVEGACAO §3.3): its fields, buttons,
        // body links and checkboxes. Its own layer while it has the focus;
        // otherwise they join the window layer.
        let panelModel = focusedP2Model.flatMap { $0.panelOpen ? $0 : nil }
        var panelLayer = false
        func panelTargets(_ m: P2ViewModel) -> [HintTarget] {
            let prefix = P2PanelHints.prefix(m)
            let items = MarkdownReading.hintTargets(in: m.panelScrollView as? MarkdownPlatformScrollView)
            let body = hintRegistry.markdownTargets(items, prefix: P2PanelHints.bodyPrefix(prefix))
            let own = hintRegistry.targets.values.filter { $0.id.hasPrefix(prefix + ".") }
            return hintRegistry.onScreen(own + body)
        }
        if bookSwitcher != nil {
            // The switcher is modal: its rows and footer actions only.
            targets = hintRegistry.onScreen(hintRegistry.targets.values.filter { $0.id.hasPrefix("switcher.") })
        } else if unsentList != nil {
            targets = hintRegistry.onScreen(hintRegistry.targets.values.filter { $0.id.hasPrefix("unsent.") })
        } else if inicioVisible, !dates.isOpen {
            // Início covers the panes: only its own rows, actions and links
            // (a reader behind it must not lend stale targets).
            targets = hintRegistry.onScreen(hintRegistry.targets.values.filter { $0.id.hasPrefix("inicio.") })
        } else if let m = panelModel, m.hintLayer == .panel {
            panelLayer = true
            targets = panelTargets(m)
        } else if focusedPane == .preview {
            // Reading the split preview: its links, checkboxes and copy
            // buttons only.
            let items = MarkdownReading.hintTargets(in: activeSplit?.previewScrollView)
            targets = hintRegistry.onScreen(hintRegistry.markdownTargets(items, prefix: "preview"))
        } else if surface == .reader {
            let items = MarkdownReading.hintTargets(in: readCoordinator.scrollView)
            targets = hintRegistry.onScreen(Array(hintRegistry.targets.values) + hintRegistry.markdownTargets(items, prefix: "reader"))
        } else {
            targets = hintRegistry.visible
        }
        if let m = panelModel, !panelLayer {
            let have = Set(targets.map(\.id))
            targets += panelTargets(m).filter { !have.contains($0.id) }
        }
        // The book chip (in the window toolbar on the Mac) is always one.
        if !zen.isOn, !panelLayer, let chip = chipHintTarget, !targets.contains(where: { $0.id == chip.id }) {
            targets.insert(chip, at: 0)
        }
        guard !targets.isEmpty else {
            showToast(L("editor.hints.nothing"))
            return
        }
        // At most 196 labels; beyond that the farthest from the focus drop.
        if targets.count > HintLabels.maxTargets {
            let focus = hintFocusPoint
            targets = Array(targets.sorted { Self.distance($0.frame, focus) < Self.distance($1.frame, focus) }
                .prefix(HintLabels.maxTargets))
            targets = hintRegistry.onScreen(targets)
        }
        var session = HintSession(targets: targets, labels: HintLabels.make(targets.count))
        session.elsewhere = openElsewhere
        hintSession = session
        keymap.reset()
    }

    /// Where the focus is, for dropping the farthest targets beyond 196.
    var hintFocusPoint: CGPoint {
        if let f = paneGlobalFrames[focusedLeaf] {
            return CGPoint(x: f.midX - hintRegistry.globalOrigin.x, y: f.midY - hintRegistry.globalOrigin.y)
        }
        return CGPoint(x: hintRegistry.bounds.midX, y: hintRegistry.bounds.midY)
    }

    static func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = r.midX - p.x, dy = r.midY - p.y
        return dx * dx + dy * dy
    }

    /// Keys while hint labels show. Always consumes the key (Esc / an
    /// unknown key cancels), except ⌘ shortcuts.
    func handleHintKey(_ k: KeyStroke) -> Bool {
        guard var session = hintSession else { return false }
        if k.command { hintSession = nil; return false }
        if k.special == .backspace {
            if session.picker.backspace() { hintSession = session } else { hintSession = nil }
            return true
        }
        switch session.picker.type(k.special == nil ? k.chars : nil) {
        case .cancelled:
            hintSession = nil
        case .pending:
            hintSession = session
        case let .hit(i):
            hintSession = nil
            let t = session.targets[i]
            if session.elsewhere, let other = t.elsewhere { other() } else { t.action() }
        }
        return true
    }
}

// MARK: - Explorer context menu (mirrors the keys, shows them)

/// One context-menu row: the key that does the same thing is shown (and
/// works as the menu mnemonic), so the mouse path teaches the keyboard.
struct ShellMenuItem: Identifiable {
    let id: String
    let label: String
    /// Key equivalent shown at the right ("" = none, "⏎" = Return).
    let keys: String
    var enabled = true
    var danger = false
    var separatorAbove = false
    let run: @MainActor () -> Void
}

extension AppState {
    /// Point the explorer cursor at `entry` (current or parent column).
    func selectExplorerEntry(_ entry: ExplorerEntry) {
        let nav = explorer.nav
        if let i = nav.entries.firstIndex(where: { $0.key == entry.key }) {
            explorer.nav.setCursor(i)
        } else {
            explorer.nav.goTo(NoteTree.dirOf(entry.path), select: entry.key)
        }
    }

    /// Web `menuFor`: a note, a folder or empty space (entry == nil).
    func explorerMenu(for entry: ExplorerEntry?) -> [ShellMenuItem] {
        let offline = !explorer.isLocal && isRemoteOffline
        let canPaste = explorer.yanked != nil
        guard let entry else {
            return [
                ShellMenuItem(id: "new", label: L("editor.menu.new_note"), keys: "a", enabled: !offline) { self.beginCreate() },
                ShellMenuItem(id: "new-board", label: L("editor.menu.new_board"), keys: LeaderCommand.newBoard.hint, enabled: !offline) {
                    self.beginCreateBoard()
                },
                ShellMenuItem(id: "new-from-template", label: L("editor.menu.new_from_template"), keys: LeaderCommand.newFromTemplate.hint,
                              enabled: !offline) {
                    self.beginNewFromTemplate(folder: self.explorer.nav.dir)
                },
                ShellMenuItem(id: "new-folder", label: L("editor.menu.new_folder"), keys: "", enabled: !offline && explorer.isLocal) {
                    self.beginCreate()
                    self.explorer.prompt?.text = "/"
                },
                ShellMenuItem(id: "paste", label: L("editor.menu.paste"), keys: "p", enabled: !offline && canPaste) { self.paste() },
                ShellMenuItem(id: "filter", label: L("editor.menu.filter"), keys: "/", separatorAbove: true) {
                    self.explorer.prompt = .init(kind: .filter, text: self.explorer.nav.filter)
                },
                ShellMenuItem(id: "hidden", label: preferences.explorerShowHidden ? L("editor.menu.hide_hidden") : L("editor.menu.show_hidden"), keys: ".") {
                    self.preferences.explorerShowHidden.toggle()
                    self.explorer.setShowHidden(self.preferences.explorerShowHidden)
                },
                ShellMenuItem(id: "refresh", label: L("editor.menu.refresh"), keys: "R") { self.refreshBook() },
            ]
        }
        if entry.kind == .folder {
            return [
                ShellMenuItem(id: "open", label: L("editor.menu.open_folder"), keys: "⏎") { self.explorer.nav.goTo(entry.path) },
                ShellMenuItem(id: "new", label: L("editor.menu.new_note_here"), keys: "a", enabled: !offline, separatorAbove: true) {
                    self.explorer.nav.goTo(entry.path)
                    self.beginCreate()
                },
                ShellMenuItem(id: "rename", label: L("editor.menu.rename"), keys: "r", enabled: explorer.isLocal) {
                    self.selectExplorerEntry(entry)
                    self.beginRename()
                },
                ShellMenuItem(id: "paste", label: L("editor.menu.paste"), keys: "p", enabled: !offline && canPaste) {
                    self.explorer.nav.goTo(entry.path)
                    self.paste()
                },
                ShellMenuItem(id: "style", label: L("folderstyle.menu"), keys: "s") {
                    self.selectExplorerEntry(entry)
                    self.openFolderStyle()
                },
                ShellMenuItem(id: "delete", label: L("editor.menu.delete"), keys: "d", enabled: explorer.isLocal, danger: true, separatorAbove: true) {
                    self.selectExplorerEntry(entry)
                    self.beginDelete()
                },
            ]
        }
        return [
            ShellMenuItem(id: "open", label: L("editor.menu.open"), keys: "⏎") { self.floatingOpen(entry, .current) },
            ShellMenuItem(id: "open-right", label: L("editor.menu.open_right"), keys: "⌃v") { self.floatingOpen(entry, .vsplit) },
            ShellMenuItem(id: "open-below", label: L("editor.menu.open_below"), keys: "⌃s") { self.floatingOpen(entry, .hsplit) },
            ShellMenuItem(id: "edit", label: L("editor.menu.edit"), keys: "e", enabled: explorer.isLocal || can(NoteCapability.edit)) { self.open(entry, edit: true) },
            ShellMenuItem(id: "rename", label: L("editor.menu.rename"), keys: "r", enabled: !offline, separatorAbove: true) {
                self.selectExplorerEntry(entry)
                self.beginRename()
            },
            ShellMenuItem(id: "yank", label: L("editor.menu.yank"), keys: "y") {
                self.explorer.yanked = entry
                self.showToast(L("editor.toast.yanked", entry.name))
            },
            ShellMenuItem(id: "paste", label: L("editor.menu.paste"), keys: "p", enabled: !offline && canPaste) {
                self.explorer.nav.goTo(NoteTree.dirOf(entry.path))
                self.paste()
            },
            ShellMenuItem(id: "link", label: L("editor.menu.copy_link"), keys: "") { self.copyMarkdownLink(entry) },
            ShellMenuItem(id: "delete", label: L("editor.menu.delete"), keys: "d", enabled: !offline, danger: true, separatorAbove: true) {
                self.selectExplorerEntry(entry)
                self.beginDelete()
            },
        ]
    }

    private func copyMarkdownLink(_ entry: ExplorerEntry) {
        let path = entry.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.path
        let link = "[\(entry.name)](\(path))"
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        #else
        UIPasteboard.general.string = link
        #endif
        showToast(L("editor.toast.copied", link))
    }
}

// MARK: - Drag a note onto a folder

/// Drag payload for explorer rows: a note path, tagged so a plain text
/// drop from elsewhere is never mistaken for a move.
enum ExplorerDrag {
    static let prefix = "lumi-note:"
    /// In-app only, and not text: an editor pane never takes the drop as
    /// typed text, so the pane's edge targets get it (SPEC-PARTE2 §3).
    static let type = UTType(exportedAs: "com.vinizap.lumi.note-ref", conformingTo: .data)
    static func payload(_ entry: ExplorerEntry) -> String { prefix + entry.path }

    /// The drag item of a note row.
    static func provider(_ entry: ExplorerEntry) -> NSItemProvider {
        let p = NSItemProvider()
        let data = Data(payload(entry).utf8)
        p.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(data, nil)
            return nil
        }
        return p
    }

    /// Read a note path back from dropped providers.
    static func loadPath(_ providers: [NSItemProvider], _ done: @escaping @Sendable (String) -> Void) -> Bool {
        guard let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) else { return false }
        _ = p.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, let text = String(data: data, encoding: .utf8), let path = path(from: text) else { return }
            done(path)
        }
        return true
    }
    static func path(from payload: String) -> String? {
        payload.hasPrefix(prefix) ? String(payload.dropFirst(prefix.count)) : nil
    }
}

extension AppState {
    /// Move the note at `path` into `folder` (book-relative). Local books
    /// move the file; server books PATCH the note's path (web parity).
    func moveNote(path: String, toFolder folder: String) {
        let path = NoteTree.normalizePath(path)
        let folder = NoteTree.normalizePath(folder)
        guard NoteTree.dirOf(path) != folder else { return }
        guard explorer.tree.allNotes.contains(where: { $0.path == path }) else { return }
        if case .remote = explorer.source {
            guard requireOnline(L("editor.online.move_notes")) else { return }
            guard can(NoteCapability.move) else {
                showToast(L("editor.role.cannot_move"), tone: .warning)
                return
            }
        }
        // note.move with the link preview (CONTRACT links §4); the plain
        // move when nothing links here or the rewrite is skipped.
        var file = NoteTree.baseName(path)
        // A taken name gets a number, and the links go to that one.
        if explorer.isLocal, let dir = explorer.localDirURL(folder) {
            file = FileOperations.uniqueURL(dir.appendingPathComponent(file)).lastPathComponent
        }
        moveNoteRewritingLinks(from: path, to: folder.isEmpty ? file : folder + "/" + file, verb: L("editor.verb.move")) { [weak self] in
            self?.plainMoveNote(path: path, toFolder: folder)
        }
    }

    func plainMoveNote(path: String, toFolder folder: String) {
        guard let entry = explorer.tree.allNotes.first(where: { $0.path == path }) else { return }
        switch explorer.source {
        case .local:
            guard let src = explorer.localURL(for: entry), let dest = explorer.localDirURL(folder) else { return }
            do {
                if selectedEntry?.relativePath == path { closePrimaryNoteForRemoval() }
                let moved = try FileOperations.move(src, into: dest)
                let rel = (folder.isEmpty ? "" : folder + "/") + moved.lastPathComponent
                explorer.rescanLocal(reveal: rel)
                showToast(L("editor.toast.moved", entry.name, folder.isEmpty ? "/" : folder + "/"))
            } catch {
                showToast(describe(error), tone: .error)
            }
        case .remote:
            guard requireOnline(L("editor.online.move_notes")) else { return }
            guard can(NoteCapability.move), let note = entry.note else {
                showToast(L("editor.role.cannot_move"), tone: .warning)
                return
            }
            let file = NoteTree.baseName(path)
            Task {
                do {
                    let updated = try await remoteVaultsStore.updateNoteMeta(noteID: note.id, path: folder.isEmpty ? file : folder + "/" + file)
                    explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
                    explorer.nav.reveal(noteID: updated.id)
                    showToast(L("editor.toast.moved", entry.name, folder.isEmpty ? "/" : folder + "/"))
                } catch {
                    showToast(describe(error), tone: .error)
                }
            }
        case .none:
            break
        }
    }
}

// MARK: - Editing page: tasks, host commands, rename

extension AppState {
    /// Toggle task `index` of the open note as one single-character
    /// ranged edit: through the mounted editor when there is one (its
    /// buffer, view and — server notes — CRDT stay one), else straight
    /// into the live replica (server) or the file (local).
    /// Toggle the reader's task `index` through the `task.toggle` planner
    /// (SPEC-OPS §7.2, §11): live paths apply one `lumi:op` transaction;
    /// a server note without a live session goes to the executor.
    func toggleTask(_ index: Int) { changeTaskStatus(index, .cycle) }

    /// A status change of the reader's task `index`: a click (`cycle`),
    /// the picker (`set`) — SPEC-PROJECTS §2.3.
    func changeTaskStatus(_ index: Int, _ change: TaskStatusChange) {
        if isEditing, let editor = activeEditor, editor.isEditable,
           let edits = MarkdownTasks.statusEdits(in: editor.buffer.text, index: index, change: change) {
            editor.applyOpEdits(edits)
            return
        }
        if selectedEntry != nil {
            guard let edits = MarkdownTasks.statusEdits(in: editor.currentText, index: index, change: change) else { return }
            editor.currentText = TextEdit.apply(edits, to: editor.currentText)
            if !isEditing { editor.save() }
            return
        }
        if let id = selectedRemoteNoteID {
            guard can(NoteCapability.edit) else {
                showToast(L("editor.role.read_only"), tone: .warning)
                return
            }
            guard let session = remoteVaultsStore.openSession, session.noteID == id, !session.isDestroyed, session.isEditable else {
                // No live session: the executor, on the text the reader shows.
                if case let .remote(vault) = explorer.source {
                    headlessToggleTask(vaultID: vault, noteID: id, text: openNoteText,
                                       epoch: remoteVaultsStore.openNoteSnapshot?.crdtEpoch, index: index, change: change)
                } else {
                    showToast(L("editor.not_connected"), tone: .warning)
                }
                return
            }
            guard let edits = MarkdownTasks.statusEdits(in: session.text, index: index, change: change) else { return }
            // Through the fan-out: every editor pane on the note sees it.
            fanout(for: session).applyExternal(edits, asOp: true)
        }
    }

    /// Apply an editable-table request from the reader / split preview
    /// (SPEC-KEYMAP §4.2 grid) as minimal ranged edits, through the same
    /// three paths as a task toggle. False → not applied (read-only, the
    /// table moved, not connected).
    @discardableResult
    func applyTableRequest(_ request: TableRequest) -> Bool {
        if isEditing, let editor = activeEditor, editor.isEditable {
            return editor.performTableRequest(request, undoGroup: nil) != nil
        }
        if selectedEntry != nil {
            guard let plan = TableOps.plan(request, in: editor.currentText) else { return false }
            editor.currentText = TextEdit.apply(plan.edits, to: editor.currentText)
            if !isEditing { editor.save() }
            return true
        }
        if let id = selectedRemoteNoteID {
            guard can(NoteCapability.edit) else {
                showToast(L("editor.role.read_only"), tone: .warning)
                return false
            }
            guard let session = remoteVaultsStore.openSession, session.noteID == id, !session.isDestroyed, session.isEditable else {
                showToast(L("editor.not_connected"), tone: .warning)
                return false
            }
            guard let plan = TableOps.plan(request, in: session.text) else { return false }
            fanout(for: session).applyExternal(plan.edits)
            return true
        }
        return false
    }

    /// Ex commands the editor hands to the app (`:preview`, `:preview
    /// split`, `:settings`, `\p`).
    func performHostCommand(_ command: String) {
        // `:settings [id|section]` (SPEC-SETTINGS §7.8).
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        if trimmed == "settings" || trimmed.hasPrefix("settings ") {
            openSettings(input: ":" + trimmed)
            return
        }
        if performPaneHostCommand(command.trimmingCharacters(in: .whitespaces)) { return }
        switch command.trimmingCharacters(in: .whitespaces) {
        case "preview split", "preview s":
            toggleSplitPreview()
        case "preview":
            setEditing(!isEditing)
        case "settings":
            showSettings = true
        case "live":
            setNoteViewMode(.live)
        case "source":
            setNoteViewMode(.source)
        case "task-toggle":
            changeTaskAtCaret(.toggle)
        case "task-status":
            pickTaskStatusAtCaret()
        case let c where c.hasPrefix("ai-"):
            performAIHost(c)
        default:
            showToast(L("editor.unknown_command", command), tone: .warning)
        }
    }

    /// `\p`, `:preview split`, the note bar button, the palette.
    func toggleSplitPreview() {
        // The split preview sits beside Source.
        if isNoteOpen, noteViewMode != .source {
            setNoteViewMode(.source)
            setSplitPreview(true)
            return
        }
        setSplitPreview(!splitPreviewShown)
    }

    var openFolderPath: String {
        guard let path = openNotePath else { return "" }
        return NoteTree.dirOf(NoteTree.normalizePath(path))
    }

    /// Note bar: rename the open note in place (title + file for local
    /// notes; the title for server notes, like `r` in the explorer).
    func renameOpenNote(to input: String) {
        renamingTitle = false
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != openNoteTitle else { return }
        if let entry = selectedEntry, let session {
            do {
                if editor.isDirty { editor.save() }
                let newURL = try FileOperations.rename(at: entry.url, to: name)
                let dir = NoteTree.dirOf(entry.relativePath)
                let rel = (dir.isEmpty ? "" : dir + "/") + newURL.lastPathComponent
                let ne = NoteEntry(url: newURL, relativePath: rel, updatedAt: Date())
                _ = session
                bookMemory.forget(entry.relativePath, inBook: openBook?.id ?? "")
                bindPrimaryLocal(path: rel, url: newURL)
                selectedNoteID = rel
                selectedEntry = ne
                explorer.rescanLocal(reveal: rel)
            } catch {
                showToast(describe(error), tone: .error)
            }
            return
        }
        if let id = selectedRemoteNoteID {
            guard requireOnline(L("editor.online.rename_notes")) else { return }
            guard can(NoteCapability.move) else {
                showToast(L("editor.role.cannot_rename"), tone: .warning)
                return
            }
            Task {
                do {
                    _ = try await remoteVaultsStore.updateNoteMeta(noteID: id, title: name)
                    explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
                } catch {
                    showToast(describe(error), tone: .error)
                }
            }
        }
    }
}
