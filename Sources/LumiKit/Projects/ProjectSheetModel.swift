import Foundation
import Observation

// The project sheet's state and behaviour (SPEC-PROJECTS §4; keys in
// SPEC-KEYMAP §4.3), independent of SwiftUI: the views draw it, the app
// routes keys into `handleKey`, and tests drive it over a
// `MemoryProjectBackend`. Every write is one op through the backend;
// after a write the project re-reads (`changed()`).

public enum ProjectViewKind: String, CaseIterable, Sendable, Identifiable {
    case home, backlog, sprint, roadmap, issues, reports

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .home: return L("projects.view.home")
        case .backlog: return L("projects.backlog")
        case .sprint: return L("projects.field.sprint")
        case .roadmap: return L("projects.view.roadmap")
        case .issues: return L("projects.view.issues")
        case .reports: return L("projects.view.reports")
        }
    }

    /// The `Space P` key.
    public var leaderKey: String {
        switch self {
        case .home: return "p"
        case .backlog: return "b"
        case .sprint: return "s"
        case .roadmap: return "r"
        case .issues: return "i"
        case .reports: return "g"
        }
    }

    /// `:projeto`, `:backlog`, … (with aliases).
    public static func fromEx(_ name: String) -> (ProjectViewKind, plan: Bool)? {
        switch name.lowercased() {
        case "projeto", "project": return (.home, false)
        case "backlog": return (.backlog, false)
        case "planejar", "plan": return (.backlog, true)
        case "sprint": return (.sprint, false)
        case "roadmap": return (.roadmap, false)
        case "issues": return (.issues, false)
        case "relatorios", "relatórios", "reports": return (.reports, false)
        default: return nil
        }
    }
}

/// One sprint's data for the views (sprint.status + frontmatter + cards).
public struct SprintData: Equatable, Sendable {
    public var path: String
    public var name: String
    public var status: SprintStatusRead
    public var capacity: Double?
    public var goal: String?
    public var cards: [PlanCard]
}

/// A toast the host shows (with "Desfazer" when the write left an undo
/// token: the host calls `undo(token:)`).
public struct ProjectFlash: Equatable, Sendable {
    public var text: String
    public var warn: Bool
    public var undo: String?

    public init(text: String, warn: Bool, undo: String? = nil) {
        self.text = text
        self.warn = warn
        self.undo = undo
    }
}

/// `dd` waiting for its inline y / n.
public struct ProjectConfirm: Equatable, Sendable {
    public var verb: ProjectVerb
    public var item: ProjectItem
    public var prompt: String { L("projects.confirm.archive", item.label) }
}

@Observable
@MainActor
public final class ProjectSheetModel {
    // MARK: Wiring

    @ObservationIgnored public let backend: any ProjectBackend
    /// Open a book path (`split` = in a vertical split).
    @ObservationIgnored public var onOpen: (String, Bool) -> Void = { _, _ in }
    @ObservationIgnored public var onFlash: (ProjectFlash) -> Void = { _ in }
    @ObservationIgnored public var onClose: () -> Void = {}
    /// The host's notes changed after a create (local rescans / server
    /// listing refresh).
    @ObservationIgnored public var onCreated: (String?) -> Void = { _ in }
    /// A create dialog closed: nil when cancelled, else what it created
    /// (a project's `project.md`). The dialog-only host closes on it.
    @ObservationIgnored public var onDialogClosed: (String?) -> Void = { _ in }

    // MARK: Sheet

    public var view: ProjectViewKind = .home
    public var projects: [ProjectSummary] = []
    public var path: String?
    public var status: ProjectStatus?
    public var loading = false
    public var error: String?
    /// Bumped after every write (views reload their reads).
    public private(set) var rev = 0
    public var creating: ProjectCreateKind?
    public var form = ProjectCreateForm()
    public var formErrors: [String: String] = [:]
    public var formServerError: String?
    public var busy = false
    /// The row under the keyboard in list views (home, backlog, sprint).
    public var cursor = 0
    /// A pending `g` (for `gg`, `gr`).
    @ObservationIgnored var pendingG = false
    /// A pending `]` / `[` (for `]v` / `[v`).
    @ObservationIgnored var pendingBracket: String?
    /// A pending `y` (for `yy`) and `d` (for `dd`).
    @ObservationIgnored var pendingY = false
    /// A vim count typed before a motion (`7j`). `1`–`6` with no count
    /// pending switch tabs, so counts start with `7`–`9` (or follow one).
    @ObservationIgnored public private(set) var count = 0

    /// The project shows inside a note pane (the Projeto note view):
    /// Esc / `q` belong to the shell, not to a "close".
    public var embedded = false
    /// +1 when the last tab switch went right, -1 left (the shared-axis
    /// slide direction).
    public var tabDirection = 1
    /// Bumped by `/`: the view focuses its filter field.
    public var filterFocusTick = 0
    /// Relatórios: the chart under the keyboard (`h`/`l`) and the data
    /// table toggle (`t`).
    public var reportChart = 0
    public var reportTable = false
    /// `yy`: copy a link to this path (the host formats it).
    @ObservationIgnored public var onCopyLink: (String) -> Void = { _ in }
    /// The tab changed (the host remembers it per pane).
    @ObservationIgnored public var onViewChange: (ProjectViewKind) -> Void = { _ in }

    /// The current sprint's burndown (the home's sparkline).
    public var homeBurndown: [SprintStatusRead.BurnPoint] = []

    // MARK: Backlog

    public var backlogCards: [PlanCard] = []
    public var backlogLanes: [String] = []
    public var backlogError: String?
    public var planning = false
    public var selected: Set<String> = []
    public var planTarget = ""
    public var planTargetData: SprintData?

    // MARK: Sprint

    public var sprintChosen = ""
    public var sprintData: SprintData?
    public var sprintError: String?
    public var closing = false
    public var carryNext = false
    public var carryTarget = ""

    // MARK: Roadmap

    public var roadmap: Roadmap?
    public var roadItems: [RoadItem] = []
    public var zoom: RoadmapZoom = .weeks
    public var roadSelected: Int?
    /// Bumped by `t` (the view scrolls to today).
    public var scrollToTodayTick = 0
    @ObservationIgnored var pendingShift: (path: String, change: [String: String])?
    @ObservationIgnored var shiftTask: Task<Void, Never>?

    // MARK: Issues

    public var issues: [PMIssue] = []
    public var query = IssueQuery()
    public var sortColumn: IssueColumn = .key
    public var sortAscending = true
    public var groupBy: IssueGroupBy = .none
    public var issueRow = 0
    public var issueCol = 1
    /// The cell being edited (`e` / double-click) and its text.
    public var editing: (path: String, column: IssueColumn)?
    public var editText = ""

    // MARK: Verbs (x, dd, u, .)

    /// `dd` asked: the item waits for y / n.
    public var confirm: ProjectConfirm?
    @ObservationIgnored var pendingD = false
    /// Undo tokens of this view's writes, newest last (`u`).
    @ObservationIgnored public private(set) var undoStack: [String] = []
    @ObservationIgnored var lastVerb: ProjectVerb?
    @ObservationIgnored var workflowCache: (open: String, close: String)?

    // MARK: Reports

    public var reportSprint = ""
    public var reportData: SprintData?

    public init(backend: any ProjectBackend) {
        self.backend = backend
    }

    public var today: String { backend.today }
    public var readOnly: Bool { !backend.canWrite }
    public var current: ProjectSummary? { projects.first { $0.path == path } }
    public var dir: String { path.map(ProjectPaths.dir(of:)) ?? "" }
    public var backlogPath: String { ProjectPaths.join(dir, "backlog.md") }

    // MARK: Loading

    /// Loads the projects and picks `want`, else the first.
    public func start(want: String?, view: ProjectViewKind, plan: Bool = false, create: ProjectCreateKind? = nil) async {
        self.view = view
        planning = plan && view == .backlog
        loading = true
        error = nil
        do {
            projects = ProjectSummary.list(from: try await backend.runMulti("project.list", args: .emptyObj()))
            let pick = [want].compactMap { $0 }.first { w in projects.contains { $0.path == w } } ?? projects.first?.path
            await select(pick)
        } catch {
            self.error = ProjectError.message(error, fallback: L("projects.error.read_projects"))
        }
        loading = false
        if let create { beginCreate(create) } else if projects.isEmpty && !readOnly { beginCreate(.project) }
    }

    public func select(_ p: String?) async {
        path = p
        status = nil
        workflowCache = nil
        resetViewState()
        await reload()
        await loadView()
    }

    func resetViewState() {
        backlogCards = []
        sprintChosen = ""
        sprintData = nil
        roadmap = nil
        roadItems = []
        issues = []
        reportSprint = ""
        reportData = nil
        cursor = 0
        issueRow = 0
        selected = []
    }

    /// Re-reads project.status.
    public func reload() async {
        guard let p = path else { return }
        do {
            let st = ProjectStatus.from(try await backend.runMulti("project.status", args: .obj(["project": .str(ProjectPaths.dir(of: p)), "velocity": .int(6)])))
            guard path == p else { return }
            status = st
            error = nil
        } catch {
            self.error = ProjectError.message(error, fallback: L("projects.error.read_project"))
        }
    }

    /// After a write: re-read the status and the view.
    public func changed() async {
        rev += 1
        await reload()
        await loadView()
    }

    /// Switch the tab now (the read follows): keys stay in step.
    public func selectTab(_ v: ProjectViewKind, direction: Int? = nil) {
        guard v != view else { return }
        cursor = 0
        let all = ProjectViewKind.allCases
        tabDirection = direction ?? ((all.firstIndex(of: v) ?? 0) >= (all.firstIndex(of: view) ?? 0) ? 1 : -1)
        view = v
        editing = nil
        onViewChange(v)
        Task { await loadView() }
    }

    public func show(_ v: ProjectViewKind, plan: Bool = false) async {
        if v != view {
            cursor = 0
            let all = ProjectViewKind.allCases
            tabDirection = (all.firstIndex(of: v) ?? 0) >= (all.firstIndex(of: view) ?? 0) ? 1 : -1
            onViewChange(v)
        }
        view = v
        if v == .backlog, plan { planning = true }
        editing = nil
        await loadView()
    }

    public func loadView() async {
        guard path != nil else { return }
        switch view {
        case .home: await loadHome()
        case .backlog: await loadBacklog()
        case .sprint: await loadSprintView()
        case .roadmap: await loadRoadmap()
        case .issues: await loadIssues()
        case .reports: await loadReports()
        }
    }

    public func loadHome() async {
        guard let cur = status?.current, backend.exists(cur) else {
            homeBurndown = []
            return
        }
        homeBurndown = SprintStatusRead.from(try? await backend.runNote("sprint.status", path: cur, args: .emptyObj()))?.burndown ?? []
    }

    func listIssues(_ filter: JV = .emptyObj()) async throws -> [PMIssue] {
        filter.set("project", .str(dir))
        return PMIssue.list(from: try await backend.runMulti("issue.list", args: filter))
    }

    /// One sprint's data: sprint.status, its frontmatter and its cards.
    public func loadSprint(_ sp: String, issues known: [PMIssue]? = nil) async throws -> SprintData? {
        guard backend.exists(sp) else { return nil }
        let issues: [PMIssue]
        if let known { issues = known } else { issues = try await listIssues(.obj(["sprint": .str(sp)])) }
        guard let st = SprintStatusRead.from(try await backend.runNote("sprint.status", path: sp, args: .emptyObj())) else { return nil }
        let board = PMBoard.from(try? await backend.runNote("board.read", path: sp, args: .emptyObj()))
        let fm = await backend.frontmatter(sp)
        let cap = fm?.pmNumber("capacity")
        return SprintData(path: sp, name: fm?.pmString("name") ?? ProjectPaths.name(sp), status: st,
                          capacity: cap.flatMap { $0 > 0 ? $0 : nil }, goal: st.goal ?? fm?.pmString("goal"),
                          cards: board.map { PlanCards.make($0, path: sp, issues: issues) } ?? [])
    }

    // MARK: Backlog

    public var plannableSprints: [SprintRow] {
        PlanCards.plannable(status?.sprints ?? [], current: status?.current, today: today)
    }

    public var pickedCards: [PlanCard] { backlogCards.filter { selected.contains($0.key) } }
    public var pickedEst: Double { PlanCards.sum(pickedCards) }
    /// The target sprint's current load (issue-aware sums first, P11).
    public var planTargetUsed: Double {
        status?.sprints.first { $0.path == planTarget }?.totalEst ?? planTargetData?.status.totalEst ?? 0
    }

    public func loadBacklog() async {
        let p = backlogPath
        guard backend.exists(p) else {
            backlogError = L("projects.msg.no_backlog")
            backlogCards = []
            return
        }
        do {
            let issues = try await listIssues()
            guard let board = PMBoard.from(try await backend.runNote("board.read", path: p, args: .emptyObj())) else { return }
            backlogCards = PlanCards.make(board, path: p, issues: issues)
            backlogLanes = board.lanes.map(\.title)
            backlogError = nil
            let keys = Set(backlogCards.map(\.key))
            selected = selected.filter { keys.contains($0) }
            cursor = min(cursor, max(0, backlogCards.count - 1))
        } catch {
            backlogError = ProjectError.message(error, fallback: L("projects.error.read_backlog"))
        }
        if planTarget.isEmpty || !plannableSprints.contains(where: { $0.path == planTarget }) {
            planTarget = plannableSprints.first?.path ?? ""
        }
        if planning { await loadPlanTarget() }
    }

    public func loadPlanTarget() async {
        guard !planTarget.isEmpty else {
            planTargetData = nil
            return
        }
        planTargetData = try? await loadSprint(planTarget, issues: [])
    }

    public func togglePlanning() async {
        planning.toggle()
        if !planning { selected = [] } else { await loadPlanTarget() }
    }

    public func togglePick(_ key: String) {
        guard planning, !readOnly else { return }
        if selected.contains(key) { selected.remove(key) } else { selected.insert(key) }
    }

    /// `sprint.plan` with the selected cards.
    public func planSelected() async {
        guard !busy, !planTarget.isEmpty, !selected.isEmpty else { return }
        busy = true
        defer { busy = false }
        let n = selected.count
        do {
            _ = try await backend.runMulti("sprint.plan", args: PlanCards.sprintPlanArgs(backlogCards, selected: selected, sprint: planTarget,
                                                                                          backlog: backlogPath))
            selected = []
            onFlash(ProjectFlash(text: L("projects.msg.planned", n, ProjectPaths.name(planTarget)), warn: false,
                                 undo: recordUndo()))
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.plan_sprint")), warn: true))
        }
    }

    // MARK: Sprint

    public var sprintRow: SprintRow? { status?.sprints.first { $0.path == sprintChosen } }
    public var sprintIsClosed: Bool { (sprintData?.status.status ?? sprintRow?.status) == "closed" }
    public var sprintHealth: SprintHealth? { status?.health?.sprint == sprintChosen ? status?.health : nil }
    public var sprintDoneEst: Double { sprintRow?.doneEst ?? sprintData?.status.doneEst ?? 0 }
    public var sprintTotalEst: Double { sprintRow?.totalEst ?? sprintData?.status.totalEst ?? 0 }
    public var carryOptions: [SprintRow] { (status?.sprints ?? []).filter { $0.path != sprintChosen && !$0.isClosed } }

    /// The sprint a view opens on: the current one, else the last open, else the last.
    var defaultSprint: String {
        let all = status?.sprints ?? []
        return status?.current ?? all.last(where: { !$0.isClosed })?.path ?? all.last?.path ?? ""
    }

    public func loadSprintView() async {
        let all = status?.sprints ?? []
        if sprintChosen.isEmpty || !all.contains(where: { $0.path == sprintChosen }) { sprintChosen = defaultSprint }
        guard !sprintChosen.isEmpty else {
            sprintData = nil
            return
        }
        do {
            sprintData = try await loadSprint(sprintChosen)
            sprintError = sprintData == nil ? L("projects.msg.sprint_not_found") : nil
        } catch {
            sprintError = ProjectError.message(error, fallback: L("projects.error.read_sprint"))
        }
        if carryTarget.isEmpty || !carryOptions.contains(where: { $0.path == carryTarget }) { carryTarget = carryOptions.first?.path ?? "" }
        cursor = min(cursor, max(0, (sprintData?.cards.count ?? 1) - 1))
    }

    public func chooseSprint(_ p: String) async {
        sprintChosen = p
        cursor = 0
        await loadSprintView()
    }

    /// `sprint.close`, carrying unfinished cards to the backlog or the next sprint.
    public func closeSprint() async {
        guard !busy, !sprintChosen.isEmpty else { return }
        let args = JV.obj(["sprint": .str(sprintChosen), "carry": .str(carryNext ? "next" : "backlog")])
        if carryNext {
            guard !carryTarget.isEmpty else {
                onFlash(ProjectFlash(text: L("projects.msg.pick_next_sprint"), warn: true))
                return
            }
            args.set("next", .str(carryTarget))
        } else {
            args.set("backlog", .str(backlogPath))
        }
        busy = true
        defer { busy = false }
        do {
            let r = try await backend.runMulti("sprint.close", args: args)
            _ = recordUndo()
            let carried = r?.pmInt("carried") ?? 0
            if r?.pmBool("already_closed") == true {
                onFlash(ProjectFlash(text: L("projects.msg.sprint_already_closed"), warn: false))
            } else {
                let to = carryNext ? ProjectPaths.name(r?.pmString("to") ?? carryTarget) : L("projects.msg.the_backlog")
                onFlash(ProjectFlash(text: L("projects.msg.sprint_closed", carried, to), warn: false))
            }
            closing = false
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.close_sprint")), warn: true))
        }
    }

    // MARK: Roadmap

    public var roadBands: [RoadBand] { roadmap.map(RoadmapModel.bands) ?? [] }

    public var roadScale: RoadmapScale {
        RoadmapScale.make(from: roadmap?.from, to: roadmap?.to, today: roadmap?.today.isEmpty == false ? roadmap!.today : today, zoom: zoom)
    }

    public func loadRoadmap() async {
        do {
            roadmap = Roadmap.from(try await backend.runMulti("roadmap.read", args: .obj(["project": .str(dir)])))
            roadItems = roadmap.map(RoadmapModel.items) ?? []
            if let s = roadSelected, s >= roadItems.count { roadSelected = roadItems.isEmpty ? nil : roadItems.count - 1 }
        } catch {
            self.error = ProjectError.message(error, fallback: L("projects.error.read_roadmap"))
        }
    }

    /// Shift the selected item's dates (h/l, H/L) or apply a drag; the
    /// write goes out after `delay` of quiet (one write per burst).
    public func shiftRoadItem(_ index: Int, mode: RoadmapModel.DragMode = .move, days: Int, delay: Duration = .milliseconds(600)) {
        guard !readOnly, roadItems.indices.contains(index) else { return }
        let it = roadItems[index]
        let ch = RoadmapModel.change(it, mode, days: days)
        guard !ch.isEmpty else {
            if it.start == nil { onFlash(ProjectFlash(text: L("projects.msg.no_date"), warn: true)) }
            return
        }
        roadItems[index] = RoadmapModel.applying(ch, to: it)
        var merged = pendingShift?.path == it.path ? pendingShift!.change : [:]
        if pendingShift != nil, pendingShift?.path != it.path { flushShift() }
        for (k, v) in ch { merged[k] = v }
        pendingShift = (it.path, merged)
        shiftTask?.cancel()
        shiftTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.commitShift()
        }
    }

    func flushShift() {
        shiftTask?.cancel()
        Task { await commitShift() }
    }

    /// Writes the pending date change (`note.meta.set`).
    public func commitShift() async {
        guard let p = pendingShift else { return }
        pendingShift = nil
        let set = JV.emptyObj()
        for k in p.change.keys.sorted() { set.set(GS(k), .str(p.change[k]!)) }
        do {
            _ = try await backend.runNote("note.meta.set", path: p.path, args: .obj(["set": set]))
            let what = p.change.keys.sorted().map { k in "\(k == "due" ? L("projects.date.due") : k == "start" ? L("projects.date.start") : L("projects.date.target")) \(PMDate.short(p.change[k]))" }
            onFlash(ProjectFlash(text: "\(ProjectPaths.name(p.path)): " + what.joined(separator: ", "), warn: false, undo: recordUndo()))
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.change_dates")), warn: true))
            await loadRoadmap()
        }
    }

    // MARK: Issues

    public var shownIssues: [PMIssue] {
        IssuesTable.sort(IssuesTable.filter(issues, query), by: sortColumn, ascending: sortAscending)
    }

    public var issueGroups: [IssueGroup] { IssuesTable.group(shownIssues, by: groupBy) }

    /// The rows in display order (groups flattened).
    public var issueRows: [PMIssue] { issueGroups.flatMap(\.issues) }

    public func loadIssues() async {
        do {
            issues = try await listIssues()
            issueRow = min(issueRow, max(0, issueRows.count - 1))
        } catch {
            self.error = ProjectError.message(error, fallback: L("projects.error.read_issues"))
        }
    }

    public func sort(by c: IssueColumn, ascending: Bool? = nil) {
        if let ascending {
            sortColumn = c
            sortAscending = ascending
        } else if sortColumn == c {
            sortAscending.toggle()
        } else {
            sortColumn = c
            sortAscending = true
        }
    }

    public func beginEdit(_ issue: PMIssue, _ c: IssueColumn) {
        guard !readOnly, c.field != nil else { return }
        editing = (issue.path, c)
        switch c {
        case .assignee: editText = issue.assignee ?? ""
        case .est: editText = PMFormat.est(issue.est)
        case .sprint: editText = issue.sprint ?? ""
        case .epic: editText = issue.epic ?? ""
        case .milestone: editText = issue.milestone ?? ""
        default: editText = IssuesTable.cell(issue, c)
        }
    }

    public func cancelEdit() { editing = nil }

    /// `issue.set` with the edited cell's value (optimistic).
    public func commitEdit() async {
        guard let (path, col) = editing, let field = col.field else { return }
        editing = nil
        await setIssue(path, field: field, raw: editText)
    }

    /// One `issue.set` (raw nil = unset).
    public func setIssue(_ path: String, field: String, raw: String?) async {
        let value: JV
        switch IssuesTable.editValue(field, raw) {
        case let .error(m):
            onFlash(ProjectFlash(text: m, warn: true))
            return
        case let .value(v): value = v
        }
        if let i = issues.firstIndex(where: { $0.path == path }) {
            let old = issues[i]
            let patched = IssuesTable.patch(old, field: field, value: value)
            if patched == old && field != "status" && field != "sprint" { return }
            issues[i] = patched
        }
        do {
            _ = try await backend.runMulti("issue.set", args: .obj(["issue": .str(path), "field": .str(field), "value": value]))
            _ = recordUndo()
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.save")), warn: true))
            await loadIssues()
        }
    }

    // MARK: Reports

    public func loadReports() async {
        if reportSprint.isEmpty || !(status?.sprints ?? []).contains(where: { $0.path == reportSprint }) { reportSprint = defaultSprint }
        guard !reportSprint.isEmpty else {
            reportData = nil
            return
        }
        reportData = try? await loadSprint(reportSprint)
    }

    public func chooseReportSprint(_ p: String) async {
        reportSprint = p
        await loadReports()
    }

    /// The burn-up of a sprint's data. Scope uses the estimates
    /// `sprint.status` reads (card tokens, else 1), so scope − remaining
    /// stays on one basis.
    public static func burnUp(_ d: SprintData) -> [PMCharts.BurnUp] {
        PMCharts.burnUp(d.status.burndown, cards: d.cards.map { ($0.card.est ?? 1, $0.created) })
    }

    // MARK: Create

    public func beginCreate(_ k: ProjectCreateKind) {
        guard !readOnly else {
            onFlash(ProjectFlash(text: L("projects.msg.cannot_create"), warn: true))
            return
        }
        if k != .project, path == nil {
            onFlash(ProjectFlash(text: L("projects.msg.create_project_first"), warn: true))
            creating = .project
        } else {
            creating = k
        }
        form = ProjectCreateForm()
        formErrors = [:]
        formServerError = nil
    }

    public func cancelCreate() {
        creating = nil
        formErrors = [:]
        formServerError = nil
        onDialogClosed(nil)
    }

    /// Project name typed: suggest the key and folder (until touched).
    public func projectNameChanged(keyTouched: Bool, pathTouched: Bool) {
        if !keyTouched { form.key = ProjectForms.suggestKey(form.name) }
        if !pathTouched { form.path = ProjectForms.suggestPath(form.name) }
    }

    /// Validate, then run the create op. Returns the created path.
    @discardableResult
    public func submitCreate() async -> String? {
        guard let kind = creating, !busy else { return nil }
        formErrors = ProjectForms.validate(kind, form)
        formServerError = nil
        guard formErrors.isEmpty else { return nil }
        busy = true
        defer { busy = false }
        do {
            let r = try await backend.runMulti(kind.op, args: ProjectForms.args(kind, form, project: dir))
            _ = recordUndo()
            var created = r?.pmString("path") ?? r?.pmString("project")
            if kind == .issue, let k = r?.pmString("key") { created = "\(k) · \(created ?? "")" }
            creating = nil
            onCreated(created)
            var closedWith = created
            if kind == .project, let pm = r?.pmString("project") {
                projects = ProjectSummary.list(from: try await backend.runMulti("project.list", args: .emptyObj()))
                await select(pm)
                closedWith = pm
            } else {
                await changed()
            }
            onFlash(ProjectFlash(text: "Criado: " + (created ?? kind.title), warn: false))
            onDialogClosed(closedWith)
            return created
        } catch {
            formServerError = ProjectError.message(error, fallback: L("projects.error.create"))
            return nil
        }
    }

    // MARK: Ceremonies

    /// "Criar modelos de projeto": the missing default templates.
    public func createTemplates() async {
        var n = 0
        do {
            for t in ProjectCeremonies.defaultTemplates where !backend.exists(t.path) {
                _ = try await backend.runMulti("note.create", args: .obj(["path": .str(t.path), "text": .str(t.text)]))
                n += 1
            }
            onCreated(nil)
            onFlash(ProjectFlash(text: n == 0 ? L("projects.msg.templates_exist", ProjectCeremonies.templateDir)
                                 : L("projects.msg.templates_created", n, ProjectCeremonies.templateDir), warn: false))
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.create_templates")), warn: true))
        }
    }

    func templateText(_ name: String, _ fallback: String) async -> String {
        let p = "\(ProjectCeremonies.templateDir)/\(name).md"
        guard backend.exists(p), let b = await backend.body(p), !b.isEmpty else { return fallback }
        return b
    }

    /// "Daily": opens (creating when missing) today's Daily of the project.
    public func openDaily() async {
        let p = ProjectPaths.join(dir, "Daily/\(today).md")
        if backend.exists(p) {
            onOpen(p, false)
            return
        }
        var block = "_Nenhum sprint em andamento._"
        if let cur = status?.current {
            do {
                let issues = try await listIssues(.obj(["sprint": .str(cur)]))
                let sp = try? await loadSprint(cur, issues: issues)
                var blocked = Set<String>()
                for c in sp?.cards ?? [] {
                    if let i = c.issue, c.card.statusSymbol == "!" || c.card.statusSymbol == "?" || c.card.modifier == "!" || c.card.modifier == "?" {
                        blocked.insert(i.path)
                    }
                }
                block = ProjectCeremonies.dailyBlock(note: p, issues: issues, today: today, blocked: blocked, wiki: backend.wikiLinks)
            } catch {}
        }
        let tpl = await templateText("Daily", ProjectCeremonies.daily)
        let text = ProjectCeremonies.fill(ProjectCeremonies.render(tpl, title: today, date: today, project: current?.title ?? dir,
                                                                   sprint: status?.current.map { ProjectPaths.name($0) } ?? "—"),
                                          marker: "lumi:daily", block: block)
        await createAndOpen(p, text)
    }

    /// "Revisão/Retro": creates (or opens) the review note of a sprint.
    public func openReview(_ sprint: String? = nil) async {
        guard let sp = sprint ?? status?.current ?? status?.sprints.last(where: { $0.isClosed })?.path ?? status?.sprints.last?.path else {
            onFlash(ProjectFlash(text: L("projects.msg.no_sprint"), warn: true))
            return
        }
        let name = ProjectPaths.name(sp)
        let p = ProjectPaths.join(dir, "Revisões/\(name) Revisão.md")
        if backend.exists(p) {
            onOpen(p, false)
            return
        }
        let issues = (try? await listIssues(.obj(["sprint": .str(sp)]))) ?? []
        let tpl = await templateText("Revisão", ProjectCeremonies.review)
        let text = ProjectCeremonies.fill(ProjectCeremonies.render(tpl, title: "\(name) Revisão", date: today, project: current?.title ?? dir, sprint: name),
                                          marker: "lumi:sprint-done", block: ProjectCeremonies.doneBlock(note: p, issues: issues, wiki: backend.wikiLinks))
        await createAndOpen(p, text)
    }

    func createAndOpen(_ p: String, _ text: String) async {
        guard !readOnly else {
            onFlash(ProjectFlash(text: L("projects.msg.cannot_create"), warn: true))
            return
        }
        do {
            _ = try await backend.runMulti("note.create", args: .obj(["path": .str(p), "text": .str(text)]))
            onCreated(p)
            onOpen(p, false)
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.create_note")), warn: true))
        }
    }

    /// Quick actions on the home that open another view in a mode.
    public func quickPlan() async {
        planning = true
        await show(.backlog)
    }

    public func quickClose() async {
        await show(.sprint)
        closing = true
    }

    // MARK: Verbs

    /// The undo token of the write that just ran (pushed for `u`).
    @discardableResult
    func recordUndo() -> String? {
        guard let t = backend.undoToken() else { return nil }
        undoStack.append(t)
        if undoStack.count > 50 { undoStack.removeFirst() }
        return t
    }

    /// The item under the cursor of the current tab.
    public var currentItem: ProjectItem? {
        func issue(_ i: PMIssue) -> ProjectItem { ProjectItem(kind: .issue, path: i.path, done: i.done, label: i.key ?? i.title) }
        switch view {
        case .home:
            let rows = status?.recentIssues ?? []
            return rows.indices.contains(cursor) ? issue(rows[cursor]) : nil
        case .backlog, .sprint:
            let rows = listCards
            guard rows.indices.contains(cursor) else { return nil }
            let c = rows[cursor]
            if let i = c.issue { return issue(i) }
            let board = view == .backlog ? backlogPath : sprintChosen
            return ProjectItem(kind: .card, board: board, addr: c.addr, done: c.done, label: c.title)
        case .roadmap:
            guard let i = roadSelected, roadItems.indices.contains(i) else { return nil }
            let r = roadItems[i]
            let done = ["concluído", "concluido", "concluída", "done", "closed", "fechado", "arquivado"].contains(r.state.lowercased())
            return ProjectItem(kind: r.kind == .milestone ? .milestone : .epic, path: r.path, done: done, label: r.title)
        case .issues:
            let rows = issueRows
            return rows.indices.contains(issueRow) ? issue(rows[issueRow]) : nil
        case .reports:
            return nil
        }
    }

    /// The project's workflow (first lane opens, last closes).
    func workflow() async -> (open: String, close: String) {
        if let w = workflowCache { return w }
        var fm: JV?
        if let p = path { fm = await backend.frontmatter(p) }
        let w = ProjectVerbs.workflow(fm)
        workflowCache = w
        return w
    }

    /// `x` / `dd` on the item under the cursor (`dd` asks y / n first).
    public func verb(_ v: ProjectVerb) {
        guard !readOnly else {
            onFlash(ProjectFlash(text: L("projects.msg.cannot_edit"), warn: true))
            return
        }
        guard let it = currentItem else { return }
        if v == .archive {
            confirm = ProjectConfirm(verb: v, item: it)
            return
        }
        Task { await runVerb(v, it) }
    }

    /// One op for a verb (one changeset, "Desfazer").
    public func runVerb(_ v: ProjectVerb, _ it: ProjectItem) async {
        guard let call = ProjectVerbs.plan(v, it, workflow: await workflow()) else {
            onFlash(ProjectFlash(text: L("projects.msg.nothing_to_do"), warn: false))
            return
        }
        do {
            _ = try await backend.batch([call])
            lastVerb = v
            let undo = recordUndo()
            await changed()
            onFlash(ProjectFlash(text: ProjectVerbs.done(v, it), warn: false, undo: undo))
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.op_failed")), warn: true))
        }
    }

    /// `u`: revert the last project change.
    public func undo() async {
        guard let t = undoStack.popLast() else {
            onFlash(ProjectFlash(text: L("projects.msg.nothing_to_undo"), warn: false))
            return
        }
        await undo(token: t)
    }

    /// "Desfazer" on a toast, or `u`.
    public func undo(token: String) async {
        undoStack.removeAll { $0 == token }
        do {
            try await backend.revertWrite(token)
            onFlash(ProjectFlash(text: L("projects.msg.undone"), warn: false))
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.undo")), warn: true))
        }
        await changed()
    }

    // MARK: Keys

    /// The rows of the list views, for j/k and Enter (paths to open).
    public var listRowPaths: [String?] {
        switch view {
        case .home: return (status?.recentIssues ?? []).map(\.path)
        case .backlog: return backlogCards.map { $0.issue?.path }
        case .sprint: return (sprintData?.cards ?? []).map { $0.issue?.path }
        case .roadmap: return roadItems.map(\.path)
        case .issues: return issueRows.map(\.path)
        case .reports: return []
        }
    }

    func move(_ d: Int, count: Int, _ v: inout Int) {
        guard count > 0 else { return }
        v = max(0, min(count - 1, v + d))
    }

    /// The next / previous tab (`]v` / `[v`), wrapping.
    public func cycleView(_ d: Int) {
        let all = ProjectViewKind.allCases
        let i = all.firstIndex(of: view) ?? 0
        selectTab(all[(i + d + all.count) % all.count], direction: d)
    }

    /// The path under the keyboard in the current tab, if any.
    public var focusedPath: String? {
        switch view {
        case .roadmap: return roadSelected.flatMap { roadItems.indices.contains($0) ? roadItems[$0].path : nil }
        case .issues: return issueRows.indices.contains(issueRow) ? issueRows[issueRow].path : nil
        case .reports: return reportSprint.isEmpty ? nil : reportSprint
        default:
            let rows = listRowPaths
            return rows.indices.contains(cursor) ? rows[cursor] : nil
        }
    }

    /// The keys each tab answers (the legend line and `?`).
    public var keyLegend: [(keys: String, label: String)] {
        func k(_ s: String) -> String { L("projects.key." + s) }
        var out: [(String, String)] = [("1–6 ]v [v", k("tabs")), ("j k", k("move")), ("↩", k("open")), ("o", k("beside"))]
        switch view {
        case .home: out += [("x", k("complete")), ("dd", k("archive")), ("a", k("new_issue")), ("u", k("undo"))]
        case .backlog:
            out += planning ? [("V x", k("mark")), ("p", k("plan_in_sprint")), ("P", k("in_next")), ("Esc", k("leave"))]
                : [("V", k("plan")), ("H L", k("move_lane")), ("x", k("complete")), ("dd", k("archive")), ("a", k("new_issue")), ("u", k("undo"))]
        case .sprint: out += [("H L", k("move_lane")), ("x", k("complete")), ("dd", k("archive")), ("a", k("new_issue")), (".", k("repeat")), ("u", k("undo"))]
        case .roadmap: out += [("h l", k("day")), ("H L", k("end")), ("+ -", k("zoom")), ("t", k("today")), ("x", k("complete")), ("u", k("undo"))]
        case .issues: out = [("1–6 ]v [v", k("tabs")), ("j k h l", k("cell")), ("↩ e", k("edit")), ("o", k("open_beside")), ("x", k("complete")),
                              ("dd", k("archive")), ("s S", k("sort")), ("gr", k("group")), ("/", k("filter")), ("u", k("undo"))]
        case .reports: out += [("h l", k("chart")), ("t", k("table"))]
        }
        return out
    }

    /// Keys of the project view (SPEC-KEYMAP §4.3). `key` is the
    /// character or a name (`Escape`, `Enter`, `Up`, `Down`, `Left`,
    /// `Right`, `Space`, `C-d`, `C-u`). `command` = ⌘ held (open in a
    /// split). True when handled; unhandled keys fall through to the
    /// shell (leader, `:`, `?`, `f` hints, `-`).
    @discardableResult
    public func handleKey(_ key: String, command: Bool = false, shift: Bool = false) -> Bool {
        if creating != nil {
            if key == "Escape" {
                cancelCreate()
                return true
            }
            return false
        }
        if editing != nil {
            switch key {
            case "Escape": cancelEdit()
            case "Enter": Task { await commitEdit() }
            default: return false
            }
            return true
        }
        if let c = confirm {
            confirm = nil
            if key == "y" || key == "Y" || key == "Enter" { Task { await runVerb(c.verb, c.item) } }
            return true
        }
        let g = pendingG
        pendingG = false
        let y = pendingY
        pendingY = false
        let d = pendingD
        pendingD = false
        if let b = pendingBracket {
            pendingBracket = nil
            if key == "v" {
                cycleView(b == "]" ? 1 : -1)
                return true
            }
        }
        switch key {
        case "]", "[":
            pendingBracket = key
            return true
        case "Escape", "q":
            count = 0
            if view == .sprint, closing { closing = false; return true }
            if view == .backlog, planning, key == "Escape" { Task { await togglePlanning() }; return true }
            if view == .roadmap, key == "Escape", roadSelected != nil { roadSelected = nil; return true }
            if embedded { return false }
            onClose()
            return true
        // E12: a `where` binds only the last pattern of a case list, so
        // the tab digits are one guarded pattern.
        case _ where count == 0 && ["1", "2", "3", "4", "5", "6"].contains(key):
            selectTab(ProjectViewKind.allCases[Int(key)! - 1])
            return true
        case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
            if count == 0, key == "0" { return false }
            count = min(9_999, count * 10 + Int(key)!)
            return true
        case "y":
            if y {
                if let p = focusedPath ?? path { onCopyLink(p) }
            } else {
                pendingY = true
            }
            return true
        case "/":
            guard view == .issues else { return false }
            filterFocusTick += 1
            return true
        case "u":
            count = 0
            Task { await undo() }
            return true
        case ".":
            count = 0
            guard let v = lastVerb else {
                onFlash(ProjectFlash(text: L("projects.msg.nothing_to_repeat"), warn: false))
                return true
            }
            verb(v)
            return true
        case "d" where view != .reports:
            count = 0
            if d { verb(.archive) } else { pendingD = true }
            return true
        case "x" where !(view == .backlog && planning) && view != .reports:
            count = 0
            verb(.toggle)
            return true
        default: break
        }
        let n = max(1, count)
        count = 0
        switch view {
        case .roadmap: return roadmapKey(key, shift: shift, g: g, command: command, n: n)
        case .issues: return issuesKey(key, g: g, command: command, n: n)
        case .reports: return reportsKey(key, g: g, command: command, n: n)
        default: return listKey(key, g: g, command: command, n: n)
        }
    }

    func listKey(_ key: String, g: Bool, command: Bool, n: Int = 1) -> Bool {
        let rows = listRowPaths
        switch key {
        case "j", "Down": move(n, count: rows.count, &cursor)
        case "k", "Up": move(-n, count: rows.count, &cursor)
        case "C-d": move(10, count: rows.count, &cursor)
        case "C-u": move(-10, count: rows.count, &cursor)
        case "g":
            if g { cursor = 0 } else { pendingG = true }
        case "G": cursor = max(0, rows.count - 1)
        case "Enter", "o", "v":
            let split = key == "o" || key == "v" || command
            guard rows.indices.contains(cursor) else { return true }
            if let p = rows[cursor] { onOpen(p, split) }
            else if view == .backlog { onOpen(backlogPath, split) }
            else if view == .sprint, !sprintChosen.isEmpty { onOpen(sprintChosen, split) }
        // Space stays the leader (palette) everywhere; x / V pick.
        case "x" where view == .backlog && planning:
            guard view == .backlog, planning, backlogCards.indices.contains(cursor) else { return false }
            togglePick(backlogCards[cursor].key)
        case "V":
            guard view == .backlog else { return false }
            if planning, backlogCards.indices.contains(cursor) {
                togglePick(backlogCards[cursor].key)
            } else {
                Task { await togglePlanning() }
            }
        case "a":
            beginCreate(.issue)
        case "H", "L":
            // board.card.move: the card (and its issue's status) one lane over.
            guard view == .backlog || view == .sprint else { return false }
            moveCardLane(key == "L" ? n : -n)
        case "p", "P":
            guard view == .backlog, planning else { return false }
            if key == "P", let next = nextSprint { planTarget = next }
            Task { await planSelected() }
        default: return false
        }
        return true
    }

    /// The cards of the list tab (backlog / sprint).
    var listCards: [PlanCard] {
        switch view {
        case .backlog: return backlogCards
        case .sprint: return sprintData?.cards ?? []
        default: return []
        }
    }

    /// `H` / `L` on a backlog / sprint card: issue.move to the lane n over
    /// (status follows; one changeset, one undo).
    func moveCardLane(_ n: Int) {
        let cards = listCards
        guard cards.indices.contains(cursor), !readOnly else { return }
        let c = cards[cursor]
        let board = view == .backlog ? backlogPath : sprintChosen
        let lanes = view == .backlog ? backlogLanes : (sprintData?.status.lanes.map(\.title) ?? [])
        guard let i = lanes.firstIndex(of: c.lane) else { return }
        let j = max(0, min(lanes.count - 1, i + n))
        guard j != i else { return }
        let args = JV.obj(["to_lane": .str(GS(lanes[j]))])
        if let issue = c.issue {
            args.set("issue", .str(GS(issue.path)))
        } else {
            args.set("card", c.addr)
            args.set("from", .str(GS(board)))
        }
        Task {
            do {
                _ = try await backend.runMulti("issue.move", args: args)
                let undo = recordUndo()
                await changed()
                onFlash(ProjectFlash(text: "\(c.title) → \(lanes[j])", warn: false, undo: undo))
            } catch {
                onFlash(ProjectFlash(text: ProjectError.message(error, fallback: L("projects.error.move_card")), warn: true))
            }
        }
    }

    /// The sprint after the target (or the current one): `P` plans into it.
    var nextSprint: String? {
        let open = (status?.sprints ?? []).filter { !$0.isClosed }.map(\.path)
        let from = planTarget.isEmpty ? status?.current : planTarget
        guard let from, let i = open.firstIndex(of: from), i + 1 < open.count else { return open.first { $0 != from } }
        return open[i + 1]
    }

    func roadmapKey(_ key: String, shift: Bool, g: Bool, command: Bool, n: Int = 1) -> Bool {
        let rows = roadItems.count
        /// `h`/`l` step: a day, a week in the weeks zoom... per the keymap:
        /// a day in Semanas (one column = a day), a week in Meses.
        let step = 1
        switch key {
        case "j", "Down", "J":
            var i = roadSelected ?? -1
            move(n, count: rows, &i)
            roadSelected = rows > 0 ? i : nil
        case "k", "Up", "K":
            var i = roadSelected ?? rows
            move(-n, count: rows, &i)
            roadSelected = rows > 0 ? i : nil
        case "g":
            if g { roadSelected = rows > 0 ? 0 : nil } else { pendingG = true }
        case "G": roadSelected = rows > 0 ? rows - 1 : nil
        case "h", "Left": if let i = roadSelected { shiftRoadItem(i, days: -(shift ? 7 : step) * n) }
        case "l", "Right": if let i = roadSelected { shiftRoadItem(i, days: (shift ? 7 : step) * n) }
        case "H": if let i = roadSelected { shiftRoadItem(i, mode: .end, days: -step * n) }
        case "L": if let i = roadSelected { shiftRoadItem(i, mode: .end, days: step * n) }
        case "+", "=": zoom = .weeks
        case "-", "_": zoom = .months
        case "w": zoom = .weeks
        case "m": zoom = .months
        case "t": scrollToTodayTick += 1
        case "Enter", "o", "v":
            if let i = roadSelected, roadItems.indices.contains(i) { onOpen(roadItems[i].path, key != "Enter" || command) }
        default: return false
        }
        return true
    }

    func issuesKey(_ key: String, g: Bool, command: Bool, n: Int = 1) -> Bool {
        let rows = issueRows
        let cols = IssueColumn.allCases
        switch key {
        case "j", "Down": move(n, count: rows.count, &issueRow)
        case "k", "Up": move(-n, count: rows.count, &issueRow)
        case "C-d": move(10, count: rows.count, &issueRow)
        case "C-u": move(-10, count: rows.count, &issueRow)
        case "g":
            if g { issueRow = 0 } else { pendingG = true }
        case "r" where g:
            // `gr`: group by the column under the cursor (again: ungroup).
            let by = IssueGroupBy.of(cols[issueCol])
            groupBy = groupBy == by ? .none : by
        case "G": issueRow = max(0, rows.count - 1)
        case "h", "Left": move(-n, count: cols.count, &issueCol)
        case "l", "Right": move(n, count: cols.count, &issueCol)
        case "e":
            if rows.indices.contains(issueRow) { beginEdit(rows[issueRow], cols[issueCol]) }
        case "s": sort(by: cols[issueCol], ascending: true)
        case "S": sort(by: cols[issueCol], ascending: false)
        case "a": beginCreate(.issue)
        case "Enter":
            // The keymap: ↩ edits the cell (the key column has no field: open).
            guard rows.indices.contains(issueRow) else { return true }
            if cols[issueCol].field != nil { beginEdit(rows[issueRow], cols[issueCol]) } else { onOpen(rows[issueRow].path, command) }
        case "o", "v":
            if rows.indices.contains(issueRow) { onOpen(rows[issueRow].path, true) }
        default: return false
        }
        return true
    }

    func reportsKey(_ key: String, g: Bool, command: Bool, n: Int = 1) -> Bool {
        switch key {
        case "h", "Left": reportChart = max(0, reportChart - n)
        case "l", "Right": reportChart = min(Self.reportCharts - 1, reportChart + n)
        case "t": reportTable.toggle()
        case "j", "k":
            // Next / previous sprint.
            let sprints = (status?.sprints ?? []).map(\.path)
            guard let i = sprints.firstIndex(of: reportSprint) else { return true }
            let j = max(0, min(sprints.count - 1, i + (key == "j" ? n : -n)))
            if j != i { Task { await chooseReportSprint(sprints[j]) } }
        case "Enter", "o":
            if !reportSprint.isEmpty { onOpen(reportSprint, key == "o" || command) }
        default: return false
        }
        return true
    }

    /// Burndown, burn-up, velocity.
    public static let reportCharts = 3
}
