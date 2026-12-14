import Foundation
import LumiKit

// Moving around a v2 project from the shell (SPEC-NAVEGACAO-PROJETOS §2,
// §5): `Space P …` follows the book's projects model, opening the project
// already shown is a view change, and the pane's history entry holds the
// project's view state (a view change updates it, a restore re-applies it).

extension AppState {
    /// The focused pane's book projects model (`Space P …` resolves by it).
    var projectsModel: Int {
        let book = projectBook(for: focusedLeaf) ?? openProjectBook
        return isModel2(book) ? 2 : 1
    }

    /// `Space P …`: the v2 tree on a model-2 book, the v1 sheet otherwise.
    func runProjectLeader(_ command: LeaderCommand) {
        guard let o = command.projectOpen(model: projectsModel) else { return }
        if dates.isOpen, paneSurface(focusedLeaf) != nil, !o.split { closeDates(focusedLeaf) }
        guard projectsModel == 2 else {
            navigateToProject(view: o.view.flatMap(ProjectViewKind.init(rawValue:)) ?? .home, plan: o.plan, split: o.split)
            return
        }
        navigateToProjectV2(o)
    }

    /// `Space v s`: the project note's source (`project.note`, §8).
    func openProjectNoteSource() {
        guard p2Models[focusedLeaf] != nil else { return }
        setPaneView(focusedLeaf, .source)
    }

    /// Open a v2 project (or the overview) at a view. The project already
    /// in the focused pane only changes its view (filter, cursor and the
    /// panel stay, §5); a new one is a navigation.
    func navigateToProjectV2(_ o: ProjectOpen) {
        guard openBook != nil else {
            showToast(L("projects.toast.open_book"), tone: .warning)
            return
        }
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        let view = o.view.flatMap(P2ViewID.init(rawValue:))
        if !o.split, !o.pick, let vm = p2Models[focusedLeaf], vm.isOverview == o.overview {
            if let view { vm.setView(view) }
            return
        }
        let found = v2Projects()
        if o.overview {
            guard let ov = found.overview else {
                showToast(L("projects2.toast.no_overview"), tone: .warning)
                return
            }
            openProjectV2(ov, view: view, split: o.split)
            return
        }
        let last = lastProjectPath[openBook?.id ?? ""].flatMap { p in found.projects.contains(p) ? p : nil }
        if !o.pick, let p = p2Models[focusedLeaf]?.scope ?? last {
            openProjectV2(p, view: view, split: o.split)
            return
        }
        switch found.projects.count {
        case 0:
            showToast(L("projects2.toast.no_projects"), tone: .warning)
        case 1 where !o.pick:
            openProjectV2(found.projects[0], view: view, split: o.split)
        default:
            let list = found.projects.map { ProjectSummary(path: $0, title: tableFrontmatter(path: $0, in: openProjectBook)?.pmString("title") ?? NoteTree.stem($0)) }
            projectPicker = ProjectPickerRequest(projects: list, view: .home, plan: false, split: o.split, p2View: view ?? .board)
        }
    }

    /// The book's v2 project notes under its projects folder, and the
    /// overview (`scope: all`; else `Projetos.md`).
    func v2Projects() -> (projects: [String], overview: String?) {
        let book = openProjectBook
        let folder = settings(of: book).projects2.folder("project")
        var projects: [String] = []
        var overview: String?
        for n in explorer.tree.allNotes where n.path.hasPrefix(folder + "/") || n.path == folder + ".md" {
            guard isProjectV2Note(n.path, in: book) else { continue }
            if tableFrontmatter(path: n.path, in: book)?.pmString("scope") == "all" {
                overview = overview ?? n.path
            } else {
                projects.append(n.path)
            }
        }
        return (projects.sorted(), overview ?? (noteExists(folder + ".md") ? folder + ".md" : nil))
    }

    /// Open project note `path` in the focused pane (or a vertical split)
    /// at `view` (nil: the remembered one).
    func openProjectV2(_ path: String, view: P2ViewID?, split: Bool) {
        projectPicker = nil
        if let id = openBook?.id { lastProjectPath[id] = path }
        pendingP2View = view.map { (path, $0) }
        if split, isNoteOpen {
            splitPane(.vertical, note: path, view: .reading, target: focusedLeaf)
        } else {
            openNoteIn(path, where: .current, from: focusedLeaf)
        }
        if panePath(focusedLeaf) == path, paneView(focusedLeaf) != .reading { setPaneView(focusedLeaf, .reading) }
    }

    // MARK: history (§5)

    /// The project pane's view state into its current history entry.
    func p2StateChanged(_ leaf: PaneLeafID) {
        guard let vm = p2Models[leaf], var h = paneHistory[leaf], h.current?.target == vm.scope else { return }
        let state = vm.navState
        guard h.current?.project != state else { return }
        h.setProject(state)
        paneHistory[leaf] = h
    }

    /// What a project pane mounting on `path` restores: its history
    /// entry's state (a back / forward, a remount), else nil.
    func p2EntryState(_ leaf: PaneLeafID, path: String) -> ProjectNavState? {
        guard let cur = paneHistory[leaf]?.current, cur.target == path else { return nil }
        return cur.project
    }
}
