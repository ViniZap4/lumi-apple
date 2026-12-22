import Foundation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// MARK: - View mode (Reading | Live | Source)

extension AppState {
    /// What the open note shows.
    var noteViewMode: NoteViewMode {
        guard isNoteOpen else { return .reading }
        // Board / Canvas notes (SPEC-PARTE2 §5a): Reading (default),
        // Edit (the interactive board / canvas) or Source.
        let kind = openNoteKind
        if kind != .markdown {
            if isEditing { return .source }
            return structuredEditing ? NoteViewMode.editView(for: kind, markdown: .live) : .reading
        }
        guard isEditing else { return .reading }
        // A pane remembers Live vs Source; new edits take the preference.
        if case let .note(_, view)? = noteLayout.content(noteLayout.mainLeaf), view.isEditing { return view }
        return preferences.editMode == .live ? .live : .source
    }

    /// Reading / Live / Source from the note bar, `:live`, `:source`,
    /// the palette. Picking Live or Source is remembered as the editing
    /// mode (web parity: `editMode`).
    func setNoteViewMode(_ mode: NoteViewMode) {
        switch mode {
        case .source where openNoteKind != .markdown:
            // Structured Source never changes the markdown edit mode.
            structuredEditing = false
            if !isEditing { setEditing(true) }
        case .board, .canvas:
            structuredEditing = true
            if isEditing { setEditing(false) }
        case .live, .source:
            let wanted: LumiPreferences.EditMode = mode == .live ? .live : .source
            if preferences.editMode != wanted {
                withMotion(.standard) { preferences.editMode = wanted }
            }
            if let path = openNotePath { noteLayout.setContent(.note(path: path, view: mode), for: noteLayout.mainLeaf) }
            // The split preview belongs to Source.
            if mode == .live, splitPreviewShown { setSplitPreview(false) }
            if !isEditing { setEditing(true) }
        default:
            structuredEditing = false
            setEditing(false)
        }
        syncLayoutContent()
    }

    /// Live Preview options for the editor (the reader's prose style).
    /// `statusBook`: a cross-book pane's book settings (its registry).
    func livePresentation(baseURL: URL?, vaultRoot: URL?, live: Bool? = nil, noteKey: String? = nil,
                          statusBook: BookDateSettings? = nil) -> EditorPresentation {
        guard live ?? (noteViewMode == .live) else { return .source }
        let family: MarkdownFontFamily
        switch preferences.readingFontFamily {
        case .system: family = .system
        case .serif: family = .serif
        case .monospace: family = .monospace
        }
        var options = LivePreviewOptions(scale: preferences.readingScale, fontFamily: family, baseURL: baseURL,
                                         vaultRoot: vaultRoot, readingWidth: preferences.readingWidth, hrStyle: preferences.hrStyle,
                                         noteKey: noteKey ?? openNotePath, statusBook: statusBook)
        // the comments section folds by the book's heading too (§10.1)
        options.commentsHeading = commentsHeading(openProjectBook)
        return .live(options)
    }

    /// Apply an open's edit intent to the primary pane's (just selected)
    /// note: markdown edits in the editor; a board / canvas opens in
    /// Reading or its interactive Edit view, never in Source
    /// (`NoteViewMode.openView`, SPEC-PARTE2 §5a).
    func applyOpenMode(edit: Bool) {
        let view = NoteViewMode.openView(for: openNoteKind, edit: edit, markdown: .live)
        structuredEditing = view.isStructuredEdit
        let editorOn = edit && !view.isStructuredEdit
        if selectedEntry != nil {
            editorMode = editorOn ? .edit : .view
        } else if selectedRemoteNoteID != nil {
            remoteEditorMode = editorOn && can(NoteCapability.edit) ? .edit : .view
        }
    }

    /// Open a note of the current book by book-relative path. False when
    /// there is no such note.
    @discardableResult
    func openNote(atPath path: String, edit: Bool? = nil) -> Bool {
        unsentList = nil
        // The note replaces the agenda / calendar the primary pane showed
        // (not the book reopening its last note under a restored one).
        if paneSurfaces[primaryLeaf] != nil {
            if let until = dates.keepPrimaryUntil, until > Date() {
                dates.keepPrimaryUntil = nil
            } else {
                closeDates(primaryLeaf)
            }
        }
        let wantsEdit = edit ?? isEditing
        // Boards and canvases always open in Reading (SPEC-PARTE2 §5a).
        let changed = path != openNotePath
        if changed { structuredEditing = false }
        switch explorer.source {
        case let .local(root):
            let url = root.appendingPathComponent(path)
            guard (try? LumiOpenURL.localNoteURL(path, in: root)) != nil, session != nil else { return false }
            LumiSignposts.untilNextFrame("note.open")
            if selectedRemoteNoteID != nil { selectedRemoteNoteID = nil }
            let entry = NoteEntry(url: url, relativePath: path, updatedAt: Date())
            bindPrimaryLocal(path: path, url: url)
            selectedNoteID = path
            selectedEntry = entry
            editorMode = wantsEdit ? .edit : .view
        case let .remote(vaultID):
            guard let row = remoteVaultsStore.notes.first(where: { $0.path == path || $0.id == path }) else { return false }
            openRemoteNote(id: row.id, vaultID: vaultID, edit: wantsEdit)
        case .none:
            return false
        }
        // Boards and canvases open in Reading unless asked for Edit (a
        // carried-over editing state is markdown's, never their Source).
        if openNoteKind != .markdown, changed || edit != nil { applyOpenMode(edit: edit ?? false) }
        keymap.reset()
        hideInicio()
        syncLayoutContent()
        return true
    }

    func openRemoteNote(id: String, vaultID: UUID, edit: Bool) {
        if selectedRemoteNoteID != nil, selectedRemoteNoteID != id {
            remoteVaultsStore.closeOpenNote()
            remoteEditor.reset()
        }
        remoteEditorMode = edit && can(NoteCapability.edit) ? .edit : .view
        selectedRemoteNoteID = id
        let store = remoteVaultsStore
        Task { await store.loadOpenNote(vaultID: vaultID, noteID: id) }
        // The snapshot has no frontmatter: learn `kanban-plugin` once.
        Task { await store.learnFrontmatter(noteID: id) }
    }
}

// MARK: - Pane tree (layout per book)

extension AppState {
    /// The split preview beside the note (a preview leaf in the tree).
    var splitPreviewShown: Bool { noteLayout.preview(of: noteLayout.mainLeaf) != nil }

    func setSplitPreview(_ on: Bool) {
        guard on != splitPreviewShown else { return }
        withMotion(.standard) {
            noteLayout.setPreview(on, ratio: preferences.splitPreviewRatio)
        }
        // The last choice seeds books that have no layout yet.
        preferences.splitPreview = on
        persistLayout()
    }

    /// The note's share of the source + preview split.
    var splitRatio: Double {
        get { noteLayout.previewRatio() ?? preferences.splitPreviewRatio }
        set {
            noteLayout.setRatio(newValue, for: noteLayout.mainLeaf)
            preferences.splitPreviewRatio = newValue
            persistLayout()
        }
    }

    var splitRatioBinding: Binding<Double> {
        Binding(get: { self.splitRatio }, set: { self.splitRatio = $0 })
    }

    /// Load the book's layout (or start one from the last choices).
    func restoreLayout(for book: Book?) {
        guard let book else {
            noteLayout = PaneTree()
            return
        }
        secondaryFocus = nil
        paneHistory = [:]
        paneVim = [:]
        paneEditors = [:]
        paneReaders = [:]
        // "Ao abrir um livro" (HOME.md): only "Última nota, no mesmo
        // estado" brings the saved splits back; the navigation modes start
        // from a calm single pane.
        // Cross-book panes (SPEC-PARTE2 §3.1) stay while their book is on
        // this device; the primary is always this book's own pane.
        if bookOpenTarget.restoresLayout,
           let saved = layoutStore.layout(forBook: book.id)?.restored(home: book.id, canOpen: { [books] in books.book($0) != nil }) {
            noteLayout = saved
            // Its calendar / agenda panes and their cursors come back too.
            restoreCalendarPanes(leaves: saved.leaves, book: book.id)
        } else {
            paneSurfaces = [:]
            paneCalendarCursors = [:]
            dates.cursorOwner = nil
            dates.isOpen = false
            var t = PaneTree()
            if preferences.splitPreview { t.setPreview(true, ratio: preferences.splitPreviewRatio) }
            noteLayout = t
        }
    }

    /// Mirror the open note and its view into the main leaf.
    func syncLayoutContent() {
        let content: PaneContent = openNotePath.map { .note(path: $0, view: noteViewMode) } ?? .empty
        let main = noteLayout.mainLeaf
        if let path = openNotePath { recordNav(main, path: path, view: noteViewMode) }
        if let path = openNotePath, let book = openBook {
            if savesLayout { bookMemory.noteOpened(path, inBook: book.id) }
            recordInicioRecent(path: path, book: book)
        }
        guard noteLayout.content(main) != content else { return }
        noteLayout.setContent(content, for: main)
        persistLayout()
    }

    func persistLayout() {
        guard let id = openBook?.id else { return }
        // Only the primary window saves the per-book layout (SPEC-NAVEGACAO §5).
        if savesLayout { layoutStore.save(noteLayout, forBook: id) }
        // Cross-book panes' books follow the layout (lists load / drop).
        syncCrossBookPanes()
    }

    /// Layout pane commands: `⌃w q/c o = v s f F Enter < > + - z`.
    func performLayout(_ command: PaneCommand) {
        switch command {
        case .close:
            closeFocusedPane()
        case .only:
            onlyPane()
        case .equalize:
            withMotion(.standard) { noteLayout.equalize() }
            preferences.splitPreviewRatio = 0.5
            persistLayout()
        case let .split(axis):
            splitPane(axis)
        case let .follow(target):
            followLinkInFocusedPane(target)
        case let .resize(axis, steps):
            resizeFocusedPane(axis, steps: steps)
        case .zoom:
            toggleZoom()
        case .newWindow:
            openNewWindow()
        case .noteInNewWindow:
            openNoteInNewWindow()
        case .panelToggle:
            togglePanelFromKey()
        case let .panelDock(side):
            dockPanel(side)
        default:
            break
        }
    }
}

// MARK: - Motion (SPEC-PARTE2 §1)

/// Shell motion kinds, mapped onto the named springs of
/// DESIGN-LANGUAGE §6.1 (`LumiSpring`).
enum Motion {
    case fast, standard, slow, travel, settle

    var spring: LumiSpring {
        switch self {
        case .fast: return .snappy
        case .standard: return .gentle
        case .slow: return .soft
        case .travel: return .glide
        case .settle: return .bouncy
        }
    }

    /// System Reduce Motion.
    @MainActor static var systemReduceMotion: Bool {
        #if canImport(AppKit)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
}

extension AppState {
    /// The motion policy: "Movimento" + the animate toggle + the system.
    var motionPolicy: LumiMotion {
        LumiMotion.resolve(setting: preferences.motionLevel, systemReduceMotion: Motion.systemReduceMotion,
                           animationsOn: preferences.contentAnimations)
    }

    /// Motion is on (anything but "reduzido").
    var motionEnabled: Bool { motionPolicy.allowed }

    /// The animation for `kind`, or nil (instant) under Reduce Motion.
    func animation(_ kind: Motion = .standard) -> Animation? {
        motionPolicy.animation(kind.spring)
    }

    /// A transition that degrades to `.identity` under Reduce Motion.
    func transition(_ t: AnyTransition) -> AnyTransition {
        motionPolicy.transition(t)
    }

    func withMotion(_ kind: Motion = .standard, _ body: () -> Void) {
        if let a = animation(kind) { withAnimation(a, body) } else { body() }
    }
}

// MARK: - lumi:// (SPEC-PARTE2 §8)

extension AppState {
    /// Open a `lumi://open` link: validate, select the book, open the
    /// note, bring the window forward. Anything unknown is a toast —
    /// accounts, servers and books are never added from a link.
    func handleOpenURL(_ url: URL) {
        // `lumi://settings[/<id>]` (SPEC-SETTINGS §7.8) never opens a book.
        if url.scheme?.lowercased() == "lumi", url.host == "settings" {
            handleSettingsURL(url)
            return
        }
        // `lumi://device?code=` (SPEC-ENTERPRISE §11.7) opens the approval
        // sheet prefilled; it never approves, adds accounts or opens books.
        if DeviceApprovalLink.isDeviceLink(url) {
            handleDeviceURL(url)
            return
        }
        // A deep link opens its exact target, whatever "Ao abrir o lumi"
        // and "Ao abrir um livro" say (HOME.md).
        launchedByLink = true
        let request: LumiOpenURL.Request
        let target: LumiOpenURL.Target
        do {
            request = try LumiOpenURL.parse(url)
            // `file=` / `dir=` always ask before reading anything.
            if request.needsConfirmation {
                confirmLooseURL(request)
                return
            }
            let known = Set(accounts.accounts.map(\.key))
            let signedIn = Set(known.filter { accounts.state($0).isSignedIn })
            target = try LumiOpenURL.resolve(request, books: books.books, knownAccounts: known, signedIn: signedIn)
        } catch {
            showToast(L("links.lumi.error", (error as? LumiOpenURL.Failure)?.description ?? L("links.lumi.invalid")), tone: .error)
            return
        }
        #if canImport(AppKit)
        NSApp.activate()
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        #endif
        Task { @MainActor in
            hideInicio()
            if openBook?.id != target.book.id {
                bookOpenOverride = .lastNote
                await selectBook(target.book, markOpened: true, explore: false)
                bookOpenOverride = nil
            }
            guard let note = target.note else {
                if isNoteOpen { closeNote() }
                return
            }
            switch target.book.kind {
            case .local:
                guard let root = session?.rootURL else {
                    showToast(L("links.lumi.folder_unavailable"), tone: .error)
                    return
                }
                do {
                    _ = try LumiOpenURL.localNoteURL(note, in: root)
                } catch {
                    showToast(L("links.lumi.error", (error as? LumiOpenURL.Failure)?.description ?? L("links.lumi.invalid")), tone: .error)
                    return
                }
                if !openNote(atPath: note, edit: false) { showToast(L("links.lumi.note_not_found"), tone: .error) }
            case .bound:
                guard let vault = target.book.vaultUUID else { return }
                if remoteVaultsStore.notes.contains(where: { $0.id == note }) {
                    openRemoteNote(id: note, vaultID: vault, edit: false)
                    syncLayoutContent()
                } else if !openNote(atPath: note, edit: false) {
                    showToast(L("links.lumi.note_not_found_in", target.book.name), tone: .error)
                }
            }
        }
    }
}

// MARK: - Note view registry

/// How the note area renders a note.
enum NoteRoute: Equatable {
    case reader
    case editor(live: Bool)
    /// A view registered through `NoteViewHooks` (Board, Canvas, …).
    case custom(NoteViewMode)
}

extension AppState {
    /// Views per note kind. Markdown: Reading | Live | Source. Kanban and
    /// canvas register here in the next batch (Board, Canvas); until
    /// then they open with markdown's views.
    @MainActor static var noteViews: NoteViewRegistry<NoteRoute> = {
        var r = NoteViewRegistry<NoteRoute>()
        r.register(.markdown, views: NoteKind.markdown.views) { view in
            switch view {
            case .live: return .editor(live: true)
            case .source: return .editor(live: false)
            default: return .reader
            }
        }
        return r
    }()

    var openNoteKind: NoteKind {
        guard let path = openNotePath else { return .markdown }
        if selectedEntry != nil {
            // Local: the editor holds the body; the flag is in the frontmatter.
            if editor.isKanban { return .kanban }
            return NoteKind.resolve(path: path, frontmatterText: editor.frontmatter.unknownLines.joined(separator: "\n"),
                                    text: editor.currentText)
        }
        let row = selectedRemoteNoteID.flatMap { id in remoteVaultsStore.notes.first { $0.id == id } }
        return NoteKind.resolve(path: path, kind: row?.kind,
                                frontmatterText: row.flatMap { remoteVaultsStore.frontmatterHint(noteID: $0.id) },
                                text: openNoteText)
    }

    /// Kind of the note a pane shows: local frontmatter (pooled buffer),
    /// the server's `kind` and `/content` frontmatter, else the text.
    func noteKind(path: String, text: String, leaf: PaneLeafID? = nil) -> NoteKind {
        if let doc = localDocs.peek(paneDocKey(path, leaf: leaf)), doc.isKanban { return .kanban }
        // A cross-book pane reads its own book's row (SPEC-PARTE2 §3.1).
        let src = paneSource(leaf)
        let store = src?.remoteStore
        let row = src?.row(path)
        return NoteKind.resolve(path: path, kind: row?.kind,
                                frontmatterText: row.flatMap { store?.frontmatterHint(noteID: $0.id) },
                                text: text)
    }

    /// Views the note bar offers for the open note.
    var openNoteViews: [NoteViewMode] { Self.noteViews.views(for: openNoteKind) }

    /// Route for the open note's current view.
    var noteRoute: NoteRoute {
        Self.noteViews.resolve(openNoteKind, noteViewMode)?.route ?? .reader
    }
}
