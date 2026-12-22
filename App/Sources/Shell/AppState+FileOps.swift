import Foundation
import LumiKit

/// Explorer file operations (`a` create, `r` rename, `d` delete, `y`/`p`).
/// Local books act on the folder; server books go through REST metadata
/// calls only — bodies stay in the CRDT and are never seeded locally.
extension AppState {
    func beginCreate() {
        guard requireOnline(L("explorer.action.creating_notes")) else { return }
        guard can("note.create") else {
            showToast(L("explorer.toast.cant_create"), tone: .warning)
            return
        }
        // The folder rules may have changed on the server (§6.1).
        if case .remote = explorer.source { refreshBookSettings() }
        explorer.prompt = .init(kind: .create, text: "")
    }

    /// Palette "Novo quadro (kanban)…", `Space n k`, the explorer menu:
    /// the explorer opens with its create prompt in board mode.
    func beginCreateBoard() {
        guard requireOnline(L("explorer.action.creating_notes")) else { return }
        guard can("note.create") else {
            showToast(L("explorer.toast.cant_create"), tone: .warning)
            return
        }
        if !showFloatingExplorer { openFloatingExplorer() }
        explorer.prompt = .init(kind: .createBoard, text: "")
    }

    /// The leader tree's create commands (`Space n n`, `Space n k`):
    /// palette sequences and the editor's `:lumi nn|nk`.
    func runLeader(_ command: LeaderCommand) {
        switch command {
        case .newNote:
            if !showFloatingExplorer { openFloatingExplorer() }
            beginCreate()
        case .newBoard:
            beginCreateBoard()
        case .copyHeadingLink:
            copyHeadingLinkAtCaret()
        case .copyBlockLink:
            copyBlockLinkAtCaret()
        case .agenda:
            openDates(.agenda)
        case .calendar:
            openDates(.calendar)
        case .today, .newDaily:
            openDaily()
        case .goHome:
            showInicio()
        case .newFromTemplate:
            beginNewFromTemplate()
        case .insertTemplate:
            beginInsertTemplate()
        case .issueProps:
            // One meaning everywhere (SPEC-QUADRO-VIVO §11.1): the grid
            // opens / closes in place of the properties line.
            togglePropsGrid()
        case .comments:
            toggleComments()
        case .promoteTask:
            promoteTaskAtCaret()
        case .toggleTask:
            toggleTaskAtCaret()
        case .project, .projectBacklog, .projectPlan, .projectSprint, .projectRoadmap, .projectIssues, .projectReports,
             .projectSplit, .projectBacklogSplit, .projectSprintSplit, .projectRoadmapSplit, .projectIssuesSplit, .projectReportsSplit,
             .projectBoard, .projectTree, .projectCycle, .projectOverview, .projectBoardSplit, .projectListSplit, .projectTreeSplit,
             .projectCycleSplit, .projectOverviewSplit:
            runProjectLeader(command)
        case .projectNote:
            openProjectNoteSource()
        case .newProject, .newSprint, .newMilestone, .newEpic, .newIssue:
            openProjects(ProjectOpenRequest(create: command.projectCreate.flatMap(ProjectCreateKind.init(rawValue:))))
        case .aiAsk:
            openAIPanel(note: true)
        case .aiSummarize:
            aiSummarizeNote()
        case .aiCards:
            guard inAppAI.isOn else { aiNotConfigured(); return }
            aiCardsFromSelection()
        case .aiDocument:
            aiDocumentNote()
        case .aiCanvas:
            aiCanvasFromSelection()
        case .aiReview:
            aiReviewNote()
        case .navBack:
            navBack()
        case .navForward:
            navForward()
        case .hints:
            startHints()
        case .hintsSplit:
            startHints(openElsewhere: true)
        case .windowNew:
            openNewWindow()
        case .windowNote:
            openNoteInNewWindow()
        }
    }

    func beginRename() {
        guard let cur = explorer.nav.current else { return }
        if !explorer.isLocal {
            guard requireOnline(L("explorer.action.renaming_notes")) else { return }
            guard cur.kind == .note else {
                showToast(L("explorer.toast.rename_server_folder"), tone: .warning)
                return
            }
            guard can(NoteCapability.move) else {
                showToast(L("explorer.toast.cant_rename"), tone: .warning)
                return
            }
        }
        let prefill = cur.kind == .folder ? cur.name : (explorer.isLocal ? NoteTree.stem(cur.path) : cur.name)
        explorer.prompt = .init(kind: .rename(cur), text: prefill)
    }

    func beginDelete() {
        guard let cur = explorer.nav.current else { return }
        if !explorer.isLocal {
            guard requireOnline(L("explorer.action.deleting_notes")) else { return }
            guard cur.kind == .note else {
                showToast(L("explorer.toast.delete_folder"), tone: .warning)
                return
            }
            guard can("note.delete") else {
                showToast(L("explorer.toast.cant_delete"), tone: .warning)
                return
            }
        }
        explorer.pendingDelete = cur
    }

    /// Enter in the bottom prompt.
    func commitPrompt() {
        guard let prompt = explorer.prompt else { return }
        let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch prompt.kind {
        case .filter:
            explorer.nav.setFilter(prompt.text)
            explorer.prompt = nil
        case .create:
            explorer.prompt = nil
            guard !text.isEmpty else { return }
            Task { await create(text) }
        case .createBoard:
            explorer.prompt = nil
            guard !text.isEmpty else { return }
            guard !text.hasSuffix("/"), !text.lowercased().hasSuffix(".canvas") else {
                showToast(L("explorer.toast.board_name"), tone: .warning)
                return
            }
            Task { await create(text, board: true) }
        case let .rename(entry):
            explorer.prompt = nil
            guard !text.isEmpty else { return }
            Task { await rename(entry, to: text) }
        }
    }

    func cancelPrompt() {
        if case .filter = explorer.prompt?.kind { explorer.nav.setFilter("") }
        explorer.prompt = nil
    }

    // MARK: Create

    private func create(_ input: String, board: Bool = false) async {
        let dir = explorer.nav.dir
        let isFolder = !board && input.hasSuffix("/")
        let rel = NoteTree.normalizePath(dir.isEmpty ? input : dir + "/" + input)
        guard !rel.isEmpty else { return }
        // A folder rule (SPEC-TEMPLATES §3) names, fills or shapes the
        // note: note.create instead of the plain create.
        if !isFolder, await createByRule(rel: rel, board: board) { return }
        switch explorer.source {
        case .local:
            guard let target = explorer.localDirURL(isFolder ? rel : NoteTree.dirOf(rel)) else { return }
            do {
                if isFolder {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    explorer.rescanLocal()
                    explorer.nav.goTo(rel)
                    return
                }
                // `a name.canvas` creates a JSON Canvas (SPEC-PARTE2 §6).
                let url = board
                    ? try FileOperations.createBoard(in: target, title: NoteTree.baseName(rel))
                    : rel.lowercased().hasSuffix(".canvas")
                    ? try FileOperations.createCanvas(in: target, name: NoteTree.baseName(rel))
                    : try FileOperations.createNote(in: target, title: NoteTree.baseName(rel))
                let created = NoteTree.normalizePath((NoteTree.dirOf(rel).isEmpty ? "" : NoteTree.dirOf(rel) + "/") + url.lastPathComponent)
                explorer.rescanLocal(reveal: created)
                let entry = ExplorerEntry(kind: .note, key: NoteTree.noteKey(created), name: NoteTree.stem(created),
                                          path: created, count: 0, note: ExplorerNote(id: created, path: created, updatedAt: Date()))
                open(entry, edit: true)
            } catch {
                showToast(describe(error), tone: .error)
            }
        case .remote:
            if isFolder {
                showToast(L("explorer.toast.no_empty_folders", rel), tone: .warning)
                return
            }
            do {
                // `a name.canvas` → POST kind:"canvas" (id `<slug>.canvas`).
                let isCanvas = !board && rel.lowercased().hasSuffix(".canvas")
                let base = NoteTree.baseName(rel)
                let title = isCanvas ? String(base.dropLast(7)) : base
                // A board: `kanban-plugin: board` in the frontmatter (server
                // allow-list) and the default lanes as the body.
                var created = board
                    ? try await remoteVaultsStore.createNote(title: title, body: Kanban.newBoardBody(),
                                                             frontmatter: ["kanban-plugin": "board"])
                    : try await remoteVaultsStore.createNote(title: title, kind: isCanvas ? "canvas" : nil)
                let folder = NoteTree.dirOf(rel)
                if !folder.isEmpty {
                    let file = NoteTree.baseName(created.path.isEmpty ? created.id + ".md" : created.path)
                    created = try await remoteVaultsStore.updateNoteMeta(noteID: created.id, path: folder + "/" + file)
                }
                explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
                explorer.nav.reveal(noteID: created.id)
                if let entry = explorer.nav.current, entry.note?.id == created.id {
                    open(entry, edit: true)
                }
            } catch {
                showToast(describe(error), tone: .error)
            }
        case .none:
            break
        }
    }

    // MARK: Rename

    /// `r`: a note whose file path changes goes through `note.move` with
    /// the link preview (CONTRACT links §4); a local folder takes the links
    /// along; title-only renames keep the plain path.
    private func rename(_ entry: ExplorerEntry, to input: String) async {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = NoteTree.dirOf(entry.path)
        if entry.kind == .folder, explorer.isLocal {
            let to = NoteTree.normalizePath(dir.isEmpty ? name : dir + "/" + name)
            if !name.isEmpty, !to.isEmpty { await moveLocalFolder(from: entry.path, to: to) }
            return
        }
        guard entry.kind == .note, !name.isEmpty else { await plainRename(entry, to: input); return }
        var target: String?
        var title: String?
        var then: (@MainActor () async -> Void)?
        switch explorer.source {
        case .local:
            let lower = entry.path.lowercased()
            let file: String
            if lower.hasSuffix(".canvas") {
                file = FileOperations.canvasFileName(name)
            } else if lower.hasSuffix(".md") {
                file = FileOperations.slugify(name) + ".md"
                title = name
            } else {
                file = name
            }
            target = (dir.isEmpty ? "" : dir + "/") + file
        case .remote:
            if NoteKind.isCanvasPath(entry.path) {
                let rel = NoteTree.normalizePath(dir.isEmpty ? name : dir + "/" + name)
                let folder = NoteTree.dirOf(rel)
                target = (folder.isEmpty ? "" : folder + "/") + FileOperations.canvasFileName(NoteTree.baseName(rel))
            } else if name.contains("/"), let note = entry.note {
                let rel = NoteTree.normalizePath(dir.isEmpty ? name : dir + "/" + name)
                target = (NoteTree.dirOf(rel).isEmpty ? "" : NoteTree.dirOf(rel) + "/") + NoteTree.baseName(entry.path)
                let title = NoteTree.stem(rel)
                then = { [weak self] in
                    guard let self, title != note.title else { return }
                    _ = try? await self.remoteVaultsStore.updateNoteMeta(noteID: note.id, title: title)
                    self.explorer.updateRemote(notes: self.remoteVaultsStore.notes, loading: false)
                }
            }
        case .none:
            break
        }
        guard let target, NoteTree.normalizePath(target) != NoteTree.normalizePath(entry.path) else {
            await plainRename(entry, to: input)
            return
        }
        let verb = NoteTree.dirOf(target) == dir ? L("links.move.rename") : L("links.move.move")
        moveNoteRewritingLinks(from: entry.path, to: target, verb: verb, title: title, then: then) { [weak self] in
            await self?.plainRename(entry, to: input)
        }
    }

    private func plainRename(_ entry: ExplorerEntry, to input: String) async {
        switch explorer.source {
        case .local:
            guard let url = explorer.localURL(for: entry) else { return }
            do {
                let newURL = try FileOperations.rename(at: url, to: input)
                let dir = NoteTree.dirOf(entry.path)
                let newRel = (dir.isEmpty ? "" : dir + "/") + newURL.lastPathComponent
                if selectedEntry?.relativePath == entry.path { closePrimaryNoteForRemoval() }
                explorer.rescanLocal(reveal: newRel)
                pruneDeletedPanes()
            } catch {
                showToast(describe(error), tone: .error)
            }
        case .remote:
            if entry.kind == .folder {
                await renameRemoteFolder(entry, to: input)
                return
            }
            guard let note = entry.note else { return }
            // `r` renames the title; a `/` in the input also moves the
            // note (relative to its folder), like yazi.
            let dir = NoteTree.dirOf(entry.path)
            var path: String?
            var title: String? = input
            if NoteKind.isCanvasPath(entry.path) {
                // A canvas has no title to PATCH: rename = move to
                // `<name>.canvas` (the kind never changes).
                let rel = NoteTree.normalizePath(dir.isEmpty ? input : dir + "/" + input)
                let folder = NoteTree.dirOf(rel)
                path = (folder.isEmpty ? "" : folder + "/") + FileOperations.canvasFileName(NoteTree.baseName(rel))
                title = nil
            } else if input.contains("/") {
                let rel = NoteTree.normalizePath(dir.isEmpty ? input : dir + "/" + input)
                title = NoteTree.stem(rel)
                path = (NoteTree.dirOf(rel).isEmpty ? "" : NoteTree.dirOf(rel) + "/") + NoteTree.baseName(entry.path)
            }
            do {
                let updated = try await remoteVaultsStore.updateNoteMeta(noteID: note.id, title: title, path: path)
                explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
                explorer.nav.reveal(noteID: updated.id)
            } catch {
                showToast(describe(error), tone: .error)
            }
        case .none:
            break
        }
    }

    /// A bound book's folder rename / move (`r`, a `/` moves it relative
    /// to its parent): the server's atomic `folders/rename` (notes and
    /// restricted-folder rules together, E5), per-note moves on older
    /// servers. A refusal says why (`folder_declassify`, `folder_denied`).
    private func renameRemoteFolder(_ entry: ExplorerEntry, to input: String) async {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard requireOnline(L("editor.online.move_notes")) else { return }
        guard can(NoteCapability.move) else {
            showToast(L("editor.role.cannot_move"), tone: .warning)
            return
        }
        let parent = NoteTree.dirOf(entry.path)
        let target = NoteTree.normalizePath(parent.isEmpty ? name : parent + "/" + name)
        guard !target.isEmpty, target != entry.path else { return }
        do {
            try await remoteVaultsStore.renameFolder(from: entry.path, to: target)
            explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
            explorer.nav.goTo(NoteTree.dirOf(target), select: NoteTree.folderKey(target))
            pruneDeletedPanes()
        } catch {
            explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
            showToast(RestrictedFolders.renameMessage(for: error) ?? describe(error), tone: .error)
        }
    }

    // MARK: Delete

    func confirmDelete() {
        guard let entry = explorer.pendingDelete else { return }
        explorer.pendingDelete = nil
        switch explorer.source {
        case .local:
            guard let url = explorer.localURL(for: entry) else { return }
            do {
                if let open = selectedEntry?.relativePath,
                   open == entry.path || open.hasPrefix(entry.path + "/") {
                    closePrimaryNoteForRemoval()
                }
                try FileOperations.delete(at: url)
                if entry.kind == .folder { followFolderMove(from: entry.path, to: nil) }
                explorer.rescanLocal()
                pruneDeletedPanes()
                if let book = openBook { bookMemory.forget(entry.path, inBook: book.id); inicioRecents.forget(path: entry.path, book: book.id) }
                showToast(L("explorer.toast.trashed", entry.name))
            } catch {
                showToast(describe(error), tone: .error)
            }
        case .remote:
            guard let note = entry.note else { return }
            Task {
                do {
                    if selectedRemoteNoteID == note.id { closePrimaryNoteForRemoval() }
                    try await remoteVaultsStore.deleteNote(noteID: note.id)
                    explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
                    pruneDeletedPanes()
                    if let book = openBook { bookMemory.forget(entry.path, inBook: book.id); inicioRecents.forget(path: entry.path, book: book.id) }
                    showToast(L("explorer.toast.deleted", entry.name))
                } catch {
                    showToast(describe(error), tone: .error)
                }
            }
        case .none:
            break
        }
    }

    // MARK: Paste

    func paste() {
        guard requireOnline(L("explorer.action.duplicating_notes")) else { return }
        guard let yanked = explorer.yanked, let note = yanked.note else {
            showToast(L("explorer.toast.nothing_yanked"))
            return
        }
        let dir = explorer.nav.dir
        switch explorer.source {
        case .local:
            guard let src = explorer.localURL(for: yanked), let destDir = explorer.localDirURL(dir) else { return }
            do {
                var copy = try FileOperations.duplicateNote(at: src)
                if copy.deletingLastPathComponent().standardizedFileURL != destDir.standardizedFileURL {
                    copy = try FileOperations.move(copy, into: destDir)
                }
                let rel = (dir.isEmpty ? "" : dir + "/") + copy.lastPathComponent
                explorer.rescanLocal(reveal: rel)
            } catch {
                showToast(describe(error), tone: .error)
            }
        case .remote:
            guard can("note.create") else {
                showToast(L("explorer.toast.cant_create"), tone: .warning)
                return
            }
            Task {
                do {
                    let body = try await remoteVaultsStore.noteBody(noteID: note.id)
                    // A board's marker lives in the frontmatter and a canvas is
                    // its own kind: the copy keeps both (noteBody learned the
                    // frontmatter).
                    let isCanvas = NoteKind.isCanvasPath(note.path)
                    let format = remoteVaultsStore.kanbanFormats[note.id].flatMap { $0.isEmpty ? nil : $0 }
                    var created = try await remoteVaultsStore.createNote(
                        title: yanked.name + " copy", body: body, kind: isCanvas ? "canvas" : nil,
                        frontmatter: format.map { ["kanban-plugin": $0] })
                    if !dir.isEmpty {
                        let file = NoteTree.baseName(created.path.isEmpty ? created.id + ".md" : created.path)
                        created = try await remoteVaultsStore.updateNoteMeta(noteID: created.id, path: dir + "/" + file)
                    }
                    explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
                    explorer.nav.reveal(noteID: created.id)
                } catch {
                    showToast(describe(error), tone: .error)
                }
            }
        case .none:
            break
        }
    }

    func describe(_ error: Error) -> String {
        if let e = error as? FileOperations.Error { return e.errorDescription ?? "\(e)" }
        if let text = RestrictedFolders.message(for: error) { return text }
        if let e = error as? LumiAPIError {
            switch e {
            case .unauthorized: return L("shell.error.session_expired")
            case .network(let m): return L("shell.error.network", m)
            case .server(_, let code, let detail): return detail ?? code
            case .invalidResponse(let s): return L("shell.error.unexpected", s)
            case .accountLocked(let s): return LumiAPIError.accountLockedMessage(retryAfter: s)
            case .decoding(let m): return L("shell.error.decoding", m)
            }
        }
        return error.localizedDescription
    }
}
