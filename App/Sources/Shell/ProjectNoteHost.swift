import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// Projects v2 (owner feedback 2026-12-03, SPEC-PROJECTS §4): a project
// opens like any note. `project.md` (`lumi: project`) reads as the
// Projeto view in whatever pane holds it — Reading is the project with
// its six tabs (Projeto · Backlog · Sprint · Roadmap · Issues ·
// Relatórios), Live / Source edit the markdown — so splits, links, the
// palette, `:e` and deep links all just work. The tab is remembered per
// pane (with the split layout). `Space P p/b/s/r/i/g` navigate to it.
// An issue note (`lumi: issue`) reads with an editable properties header.

extension AppState {
    /// A project note: `project.md` whose frontmatter says
    /// `lumi: project` (or whose frontmatter is not known yet).
    func isProjectNote(_ path: String) -> Bool {
        guard (path as NSString).lastPathComponent.lowercased() == "project.md" else { return false }
        guard let fm = tableFrontmatter(path: path) else { return true }
        return fm.pmString("lumi") == "project"
    }

    // MARK: Tabs per pane

    private var projectTabsKey: String { "lumi.projectTabs." + (openBook?.id ?? "") }

    /// The tab pane `leaf` shows (saved with the layout, per book).
    func projectTab(for leaf: PaneLeafID) -> ProjectViewKind {
        let saved = UserDefaults.standard.dictionary(forKey: projectTabsKey) as? [String: String]
        return saved?[String(leaf.raw)].flatMap(ProjectViewKind.init(rawValue:)) ?? .home
    }

    func rememberProjectTab(_ v: ProjectViewKind, for leaf: PaneLeafID) {
        var saved = UserDefaults.standard.dictionary(forKey: projectTabsKey) as? [String: String] ?? [:]
        saved[String(leaf.raw)] = v.rawValue
        UserDefaults.standard.set(saved, forKey: projectTabsKey)
    }

    // MARK: Navigate (Space P …, :projeto …)

    /// Open the book's project at a tab in the focused pane (`split`: in a
    /// vertical split). Several projects and nothing to go by → a picker.
    func navigateToProject(view: ProjectViewKind, plan: Bool = false, split: Bool = false) {
        // A v2 book has no sheet: v1's tabs map to its views (D1: planning
        // lives in Ciclo; SPEC-NAVEGACAO-PROJETOS §2).
        if projectsModel == 2 {
            let v2: [ProjectViewKind: String] = [.backlog: "cycle", .sprint: "cycle", .roadmap: "roadmap", .issues: "list", .reports: "reports"]
            return navigateToProjectV2(ProjectOpen(view: v2[view], split: split, plan: false, pick: false, overview: false))
        }
        guard openBook != nil else {
            showToast(L("projects.toast.open_book"), tone: .warning)
            return
        }
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        // Already on screen: switch its tab.
        if !split, let m = projectPanes[focusedLeaf], m.path != nil {
            m.selectTab(view)
            if plan, view == .backlog, !m.planning { m.run { await $0.togglePlanning() } }
            return
        }
        let contextual = openNotePath.flatMap { projectFolderPath(for: $0) } ?? lastProjectPath[openBook?.id ?? ""]
        if let p = contextual, noteExists(p) {
            openProjectNote(p, view: view, plan: plan, split: split)
            return
        }
        let backend = AppProjectBackend(app: self, source: explorer.source)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let list = ProjectSummary.list(from: try? await backend.runMulti("project.list", args: .emptyObj()))
            switch list.count {
            case 0:
                self.openProjectCreate(.project)
            case 1:
                self.openProjectNote(list[0].path, view: view, plan: plan, split: split)
            default:
                self.projectPicker = ProjectPickerRequest(projects: list, view: view, plan: plan, split: split)
            }
        }
    }

    /// The project folder that holds a note: the deepest ancestor with a
    /// project.md.
    func projectFolderPath(for notePath: String, leaf: PaneLeafID? = nil) -> String? {
        ProjectPaths.project(holding: notePath, in: projectNotePaths(leaf))
    }

    /// The note paths of pane `leaf`'s book (a cross-book pane: its own
    /// list; nil / the open book's panes: the explorer's).
    func projectNotePaths(_ leaf: PaneLeafID?) -> Set<String> {
        if isCrossBook(leaf) { return Set(linkNotes(for: leaf).map { $0.path.isEmpty ? $0.id : $0.path }) }
        return Set(explorer.tree.allNotes.map(\.path))
    }

    /// The key a project's issues are indexed under: its path in the
    /// open book, book + path for a cross-book pane's board.
    func projectIssueKey(_ project: String, leaf: PaneLeafID?) -> String {
        paneBookID(leaf).map { CrossBookKey.make(book: $0, path: project) } ?? project
    }

    /// Open a board's project in the board's pane book (`g p`, the bar).
    func openBoardProject(_ project: String, leaf: PaneLeafID) {
        guard isCrossBook(leaf) else { return openProjectNote(project, view: .home) }
        openNoteIn(project, where: .current, from: leaf, sameBook: true)
    }

    func openProjectNote(_ path: String, view: ProjectViewKind, plan: Bool = false, split: Bool = false) {
        projectPicker = nil
        if let id = openBook?.id { lastProjectPath[id] = path }
        pendingProjectTab = PendingProjectTab(path: path, view: view, plan: plan)
        if split, isNoteOpen {
            splitPane(.vertical, note: path, view: .reading, target: focusedLeaf)
        } else {
            openNoteIn(path, where: .current, from: focusedLeaf)
        }
        // The project is the Reading view of its note.
        if panePath(focusedLeaf) == path, paneView(focusedLeaf) != .reading { setPaneView(focusedLeaf, .reading) }
        if let m = projectPanes[focusedLeaf], m.path == path {
            m.selectTab(view)
            pendingProjectTab = nil
        }
    }

    /// `Space n p/s/m/e/i`: the dialog of the project pane in focus, else
    /// the small dialog over the shell.
    func openProjectCreate(_ kind: ProjectCreateKind) {
        if case .remote = explorer.source, !requireOnline(L("projects.online.edit_project")) { return }
        if let m = projectPanes[focusedLeaf], m.path != nil {
            m.beginCreate(kind)
            return
        }
        let m = ProjectSheetModel(backend: AppProjectBackend(app: self, source: explorer.source))
        m.onClose = { [weak self] in self?.closeProjects() }
        m.onFlash = { [weak self] f in self?.showToast(f.text, tone: f.warn ? .warning : .success) }
        m.onCreated = { [weak self] _ in
            guard let self else { return }
            if case .local = self.explorer.source { self.explorer.rescanLocal() }
        }
        m.onDialogClosed = { [weak self] created in
            guard let self else { return }
            self.closeProjects()
            // A new project opens in the pane.
            if let p = created, p.hasSuffix("project.md") {
                DispatchQueue.main.async { self.openProjectNote(p, view: .home) }
            }
        }
        withMotion(.standard) { projectSheet = m }
        let want = openNotePath.flatMap { projectFolderPath(for: $0) } ?? lastProjectPath[openBook?.id ?? ""]
        Task { @MainActor in await m.start(want: want, view: .home, create: kind) }
    }

    /// The key a project view gets from a shell stroke.
    static func projectKeyName(_ k: StructuredKey) -> String? {
        if k.ctrl {
            switch k.key.lowercased() {
            case "d": return "C-d"
            case "u": return "C-u"
            default: return nil
            }
        }
        if k.alt { return nil }
        switch k.key {
        case "ArrowDown": return "Down"
        case "ArrowUp": return "Up"
        case "ArrowLeft": return "Left"
        case "ArrowRight": return "Right"
        case " ": return "Space"
        case "Tab", "Backspace": return nil
        default: return k.key
        }
    }
}

/// `Space P …` opened while the pane is still loading the note.
struct PendingProjectTab: Equatable {
    var path: String
    var view: ProjectViewKind
    var plan: Bool
}

/// Several projects, nothing to go by: pick one.
struct ProjectPickerRequest {
    var projects: [ProjectSummary]
    var view: ProjectViewKind
    var plan: Bool
    var split: Bool
    /// A v2 book: the project view to open (nil: the v1 sheet's `view`).
    var p2View: P2ViewID? = nil
}

/// Wraps a pane's reader: a project note reads as the Projeto view; an
/// issue note gets its properties header above the body.
struct ProjectViewGate<Content: View>: View {
    let leaf: PaneLeafID
    let path: String
    let revision: Int
    @ViewBuilder var content: Content

    @Environment(AppState.self) private var appState

    var body: some View {
        // The pane's own book (a cross-book pane, SPEC-PARTE2 §3.1).
        if let book = appState.projectBook(for: leaf), appState.isProjectV2Note(path, in: book) {
            P2ProjectPane(leaf: leaf, path: path, revision: revision)
                .id("p2:\(book.id ?? "")#\(path)")
        } else if let book = appState.projectBook(for: leaf), appState.isProjectNote(path, in: book) {
            ProjectPane(leaf: leaf, path: path, revision: revision)
                .id("\(book.id ?? "")#\(path)")
        } else {
            IssueHeaderGate(leaf: leaf, path: path, revision: revision) { content }
        }
    }
}

/// The Projeto note view of one pane.
struct ProjectPane: View {
    let leaf: PaneLeafID
    let path: String
    let revision: Int

    @Environment(AppState.self) private var appState
    @State private var model: ProjectSheetModel?
    private var owner: String { "project:" + path }

    var body: some View {
        Group {
            if let model {
                ProjectSheetView(model: model)
            } else {
                NoteSkeleton()
            }
        }
        .onAppear(perform: mount)
        .onDisappear {
            appState.structuredKeySinks.set(nil, for: leaf, owner: owner)
            if appState.projectPanes[leaf] === model { appState.projectPanes[leaf] = nil }
        }
        .task(id: revision) {
            // The markdown changed (another pane, a collaborator): re-read.
            guard let model, model.path != nil, revision > 0 else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await model.reload()
        }
        .onChange(of: appState.focusedLeaf) { _, _ in register() }
    }

    private func mount() {
        if let model {
            appState.projectPanes[leaf] = model
            register()
            return
        }
        // The pane's book: a cross-book pane's project reads and writes
        // its own book (its folder, or its account's executor).
        let book = appState.projectBook(for: leaf) ?? appState.openProjectBook
        let m = ProjectSheetModel(backend: AppProjectBackend(app: appState, book: book))
        m.embedded = true
        let leaf = self.leaf
        m.onOpen = { [weak appState] p, split in
            appState?.openNoteIn(p, where: split ? .vsplit : .current, from: leaf, sameBook: true)
        }
        m.onFlash = { [weak appState, weak m] f in
            guard let appState else { return }
            if let token = f.undo, let m {
                appState.showToast(f.text, tone: .success, action: ShellToast.Action(title: L("projects.toast.undo")) { [weak m] in
                    Task { @MainActor in await m?.undo(token: token) }
                })
            } else {
                appState.showToast(f.text, tone: f.warn ? .warning : .success)
            }
            if !f.warn { appState.projectIssuesChanged() }
        }
        m.onCreated = { [weak appState] _ in
            guard let appState else { return }
            if case .local = book.source { appState.localNotesAdded(in: book) }
        }
        m.onCopyLink = { [weak appState] p in appState?.copyProjectLink(p) }
        m.onViewChange = { [weak appState] v in appState?.rememberProjectTab(v, for: leaf) }
        var view = appState.projectTab(for: leaf)
        var plan = false
        if let pending = appState.pendingProjectTab, pending.path == path {
            view = pending.view
            plan = pending.plan
            appState.pendingProjectTab = nil
        }
        model = m
        appState.projectPanes[leaf] = m
        register()
        // The tab takes the keyboard at once (no editor keeps it).
        if appState.focusedLeaf == leaf { DispatchQueue.main.async { appState.resignTextResponder() } }
        let path = self.path
        Task { @MainActor in
            await m.start(want: path, view: view, plan: plan)
            if !book.isForeign, let id = appState.openBook?.id { appState.lastProjectPath[id] = path }
        }
    }

    private func register() {
        guard let model else { return }
        appState.structuredKeySinks.set({ k in
            guard !k.meta || k.key == "Enter", let name = AppState.projectKeyName(k) else { return false }
            return model.handleKey(name, command: k.meta, shift: k.shift)
        }, for: leaf, owner: owner)
    }
}

extension AppState {
    /// `yy` in a project view: a link to the row's note (the book's link
    /// style), on the pasteboard.
    func copyProjectLink(_ path: String) {
        let name = NoteTree.stem(path)
        let link = preferences.linkFormat == .wiki ? "[[\(name)]]" : "[\(name)](<\(path)>)"
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        #endif
        showToast(L("projects.toast.link_copied", name), tone: .success)
    }
}

/// The project picker over the shell (several projects in the book).
struct ProjectPickerOverlay: View {
    let request: ProjectPickerRequest
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var cursor = 0
    @FocusState private var focused: Bool

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 2) {
            Text(L("projects.open_project_view", request.p2View.map { L("projects2.view." + $0.rawValue) } ?? request.view.label))
                .font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink3)
                .padding(.horizontal, 10).padding(.bottom, 4)
            ForEach(Array(request.projects.enumerated()), id: \.offset) { i, p in
                Button { pick(i) } label: {
                    HStack {
                        Text(p.label).font(.system(size: LumiType.sm, weight: i == cursor ? .semibold : .regular))
                        Spacer()
                        Text(ProjectPaths.dir(of: p.path)).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(i == cursor ? ramp.surface3 : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(width: 380)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
        .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 20, y: 6)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in
            switch press.key {
            case .escape: appState.projectPicker = nil
            case .return: pick(cursor)
            case .downArrow: cursor = min(request.projects.count - 1, cursor + 1)
            case .upArrow: cursor = max(0, cursor - 1)
            default:
                switch press.characters {
                case "j": cursor = min(request.projects.count - 1, cursor + 1)
                case "k": cursor = max(0, cursor - 1)
                case "q": appState.projectPicker = nil
                default: return .ignored
                }
            }
            return .handled
        }
    }

    private func pick(_ i: Int) {
        guard request.projects.indices.contains(i) else { return }
        if let v = request.p2View { return appState.openProjectV2(request.projects[i].path, view: v, split: request.split) }
        appState.openProjectNote(request.projects[i].path, view: request.view, plan: request.plan, split: request.split)
    }
}

// MARK: - Project boards (backlog, sprints): every card is an issue note

extension AppState {
    /// The project of a board when it is one of its boards (backlog.md,
    /// sprints/*.md), else nil.
    /// In pane `leaf`'s book (a cross-book board: its own project).
    func projectOfBoard(_ path: String, leaf: PaneLeafID? = nil) -> String? {
        ProjectPaths.boardProject(path, in: projectNotePaths(leaf))
    }

    /// The first link of a card's text (markdown or wiki) → a book path.
    func cardIssuePath(_ cardText: String, leaf: PaneLeafID) -> String? {
        let first = cardText.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? cardText
        var href: String?
        var wiki = false
        if let r = first.range(of: #"\[\[([^\]|#]+)"#, options: .regularExpression) {
            href = String(first[r].dropFirst(2))
            wiki = true
        } else if let r = first.range(of: #"\]\(<?([^)>]+)>?\)"#, options: .regularExpression) {
            href = String(first[r]).replacingOccurrences(of: "](", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "<>)"))
        }
        guard let href, case let .note(n) = classifyLink(href, from: leaf, wiki: wiki) else { return nil }
        let path = n.path.isEmpty ? n.id : n.path
        let file = (path as NSString).lastPathComponent
        return file.range(of: #"^[A-Z][A-Z0-9]{1,9}-\d+( .*)?\.md$"#, options: .regularExpression) != nil ? path : nil
    }

    /// The hooks a project board's kanban model gets — in the board's
    /// pane book (a cross-book board: its own project, issues, executor or
    /// folder, SPEC-PARTE2 §3.1).
    func kanbanProjectHooks(boardPath: String, leaf: PaneLeafID) -> KanbanProjectHooks? {
        guard let project = projectOfBoard(boardPath, leaf: leaf), let book = projectBook(for: leaf) else { return nil }
        let key = projectIssueKey(project, leaf: leaf)
        return KanbanProjectHooks(
            move: { [weak self] text, lane, index in
                guard let self, let issue = self.cardIssuePath(text, leaf: leaf) else { return false }
                let backend = AppProjectBackend(app: self, book: book)
                Task { @MainActor [weak self] in
                    do {
                        _ = try await backend.runMulti("issue.move", args: .obj(["issue": .str(GS(issue)), "board": .str(GS(boardPath)),
                                                                                 "to_lane": .str(GS(lane)), "to_index": .int(index)]))
                        self?.offerProjectUndo(L("projects.toast.moved_to", lane), token: backend.undoToken(), book: book)
                        self?.loadProjectIssues(key, soon: true)
                        for m in self?.projectPanes.values ?? [:].values { await m.changed() }
                    } catch {
                        self?.showToast(ProjectError.message(error, fallback: L("projects.error.move_issue")), tone: .warning)
                    }
                }
                return true
            },
            openIssue: { [weak self] text in
                guard let self, let issue = self.cardIssuePath(text, leaf: leaf) else { return false }
                // The card morphs into the issue note's header.
                self.issueMorphPath = issue
                self.openNoteIn(issue, where: .current, from: leaf, sameBook: true)
                return true
            },
            add: { [weak self] title, lane, index, failed in
                guard let self else { return false }
                let backend = AppProjectBackend(app: self, book: book)
                let args = JV.obj(["project": .str(GS(ProjectPaths.dir(of: project))), "title": .str(GS(title)),
                                   "board": .str(GS(boardPath)), "lane": .str(GS(lane)), "index": .int(index)])
                let queued: UnsentOp?
                do {
                    queued = try self.unsentIssue(title, args: args, in: book)
                    if let queued { try self.unsent.add(queued) }
                } catch {
                    self.showToast(ProjectError.message(error, fallback: L("sync.unsent.not_kept")), tone: .warning)
                    Task { @MainActor in failed() }
                    return true
                }
                Task { @MainActor [weak self] in
                    if let queued, let center = self?.unsent {
                        switch await center.submit(queued) {
                        case let .sent(result, changeset):
                            await self?.refreshListing(of: book, vaultID: queued.vaultID)
                            self?.offerProjectUndo(L("projects.toast.issue_created", result?.pmString("key") ?? title), token: changeset, book: book)
                            self?.loadProjectIssues(key, soon: true)
                        case .waiting: self?.showToast(L("projects2.unsent.waiting"), tone: .warning)
                        case let .notWritten(why): self?.showToast(why, tone: .warning)
                        case let .refused(why): self?.showToast(L("projects2.unsent.refused", why), tone: .warning)
                        case .gone: break
                        }
                        return
                    }
                    do {
                        let r = try await backend.runMulti("issue.create", args: args)
                        self?.localNotesAdded(in: book)
                        self?.offerProjectUndo(L("projects.toast.issue_created", r?.pmString("key") ?? title), token: backend.undoToken(), book: book)
                        self?.loadProjectIssues(key, soon: true)
                    } catch {
                        failed()
                        self?.showToast(ProjectError.message(error, fallback: L("projects.error.create_issue")), tone: .warning)
                    }
                }
                return true
            },
            boardPath: boardPath,
            issues: { [weak self] in self?.projectIssues(key) ?? [:] },
            openIssueSplit: { [weak self] text in
                guard let self, let issue = self.cardIssuePath(text, leaf: leaf) else { return false }
                self.openNoteIn(issue, where: .vsplit, from: leaf, sameBook: true)
                return true
            },
            promote: { [weak self] calls in self?.promoteBoardCards(calls, board: boardPath, leaf: leaf) }
        )
    }
}

