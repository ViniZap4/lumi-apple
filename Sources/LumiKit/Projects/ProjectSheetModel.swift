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
        case .home: return "Projeto"
        case .backlog: return "Backlog"
        case .sprint: return "Sprint"
        case .roadmap: return "Roadmap"
        case .issues: return "Issues"
        case .reports: return "Relatórios"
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

/// A toast the host shows.
public struct ProjectFlash: Equatable, Sendable {
    public var text: String
    public var warn: Bool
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
    /// A pending `g` (for `gg`).
    @ObservationIgnored var pendingG = false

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
            self.error = ProjectError.message(error, fallback: "Não foi possível ler os projetos.")
        }
        loading = false
        if let create { beginCreate(create) } else if projects.isEmpty && !readOnly { beginCreate(.project) }
    }

    public func select(_ p: String?) async {
        path = p
        status = nil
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
            self.error = ProjectError.message(error, fallback: "Não foi possível ler o projeto.")
        }
    }

    /// After a write: re-read the status and the view.
    public func changed() async {
        rev += 1
        await reload()
        await loadView()
    }

    public func show(_ v: ProjectViewKind, plan: Bool = false) async {
        if v != view { cursor = 0 }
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
            backlogError = "Este projeto não tem backlog.md."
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
            backlogError = ProjectError.message(error, fallback: "Não foi possível ler o backlog.")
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
            onFlash(ProjectFlash(text: "\(PMFormat.plural(n, "cartão planejado", "cartões planejados")) para \(ProjectPaths.name(planTarget)).", warn: false))
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: "Não foi possível planejar o sprint."), warn: true))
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
            sprintError = sprintData == nil ? "Sprint não encontrado neste livro." : nil
        } catch {
            sprintError = ProjectError.message(error, fallback: "Não foi possível ler o sprint.")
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
                onFlash(ProjectFlash(text: "Escolha o próximo sprint.", warn: true))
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
            let carried = r?.pmInt("carried") ?? 0
            if r?.pmBool("already_closed") == true {
                onFlash(ProjectFlash(text: "Este sprint já estava fechado.", warn: false))
            } else {
                let to = carryNext ? ProjectPaths.name(r?.pmString("to") ?? carryTarget) : "o backlog"
                onFlash(ProjectFlash(text: "Sprint fechado · \(PMFormat.plural(carried, "cartão levado", "cartões levados")) para \(to).", warn: false))
            }
            closing = false
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: "Não foi possível fechar o sprint."), warn: true))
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
            self.error = ProjectError.message(error, fallback: "Não foi possível ler o roadmap.")
        }
    }

    /// Shift the selected item's dates (h/l, H/L) or apply a drag; the
    /// write goes out after `delay` of quiet (one write per burst).
    public func shiftRoadItem(_ index: Int, mode: RoadmapModel.DragMode = .move, days: Int, delay: Duration = .milliseconds(600)) {
        guard !readOnly, roadItems.indices.contains(index) else { return }
        let it = roadItems[index]
        let ch = RoadmapModel.change(it, mode, days: days)
        guard !ch.isEmpty else {
            if it.start == nil { onFlash(ProjectFlash(text: "Sem data: defina uma no marco ou épico.", warn: true)) }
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
            let what = p.change.keys.sorted().map { k in "\(k == "due" ? "prazo" : k == "start" ? "início" : "alvo") \(PMDate.short(p.change[k]))" }
            onFlash(ProjectFlash(text: "\(ProjectPaths.name(p.path)): " + what.joined(separator: ", "), warn: false))
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: "Não foi possível mudar as datas."), warn: true))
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
            self.error = ProjectError.message(error, fallback: "Não foi possível ler as issues.")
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
            await changed()
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: "Não foi possível salvar."), warn: true))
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
            onFlash(ProjectFlash(text: "Seu papel neste livro não permite criar.", warn: true))
            return
        }
        if k != .project, path == nil {
            onFlash(ProjectFlash(text: "Crie um projeto primeiro.", warn: true))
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
            var created = r?.pmString("path") ?? r?.pmString("project")
            if kind == .issue, let k = r?.pmString("key") { created = "\(k) · \(created ?? "")" }
            creating = nil
            onCreated(created)
            if kind == .project, let pm = r?.pmString("project") {
                projects = ProjectSummary.list(from: try await backend.runMulti("project.list", args: .emptyObj()))
                await select(pm)
            } else {
                await changed()
            }
            onFlash(ProjectFlash(text: "Criado: " + (created ?? kind.title), warn: false))
            return created
        } catch {
            formServerError = ProjectError.message(error, fallback: "Não foi possível criar.")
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
            onFlash(ProjectFlash(text: n == 0 ? "Os modelos de projeto já existem em \(ProjectCeremonies.templateDir)."
                                 : "\(PMFormat.plural(n, "modelo criado", "modelos criados")) em \(ProjectCeremonies.templateDir).", warn: false))
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: "Não foi possível criar os modelos."), warn: true))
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
            onFlash(ProjectFlash(text: "Nenhum sprint neste projeto.", warn: true))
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
            onFlash(ProjectFlash(text: "Seu papel neste livro não permite criar.", warn: true))
            return
        }
        do {
            _ = try await backend.runMulti("note.create", args: .obj(["path": .str(p), "text": .str(text)]))
            onCreated(p)
            onOpen(p, false)
        } catch {
            onFlash(ProjectFlash(text: ProjectError.message(error, fallback: "Não foi possível criar a nota."), warn: true))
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

    /// Keys of the sheet (SPEC-KEYMAP §4.3). `key` is the character or a
    /// name (`Escape`, `Enter`, `Up`, `Down`, `Left`, `Right`, `Space`).
    /// `command` = ⌘ held (open in a split). True when handled.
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
        let g = pendingG
        pendingG = false
        switch key {
        case "Escape", "q":
            if view == .sprint, closing { closing = false; return true }
            if view == .backlog, planning, key == "Escape" { Task { await togglePlanning() }; return true }
            if view == .roadmap, key == "Escape", roadSelected != nil { roadSelected = nil; return true }
            onClose()
            return true
        case "1", "2", "3", "4", "5", "6":
            let v = ProjectViewKind.allCases[Int(key)! - 1]
            Task { await show(v) }
            return true
        default: break
        }
        switch view {
        case .roadmap: return roadmapKey(key, shift: shift, g: g, command: command)
        case .issues: return issuesKey(key, g: g, command: command)
        default: return listKey(key, g: g, command: command)
        }
    }

    func listKey(_ key: String, g: Bool, command: Bool) -> Bool {
        let rows = listRowPaths
        switch key {
        case "j", "Down": move(1, count: rows.count, &cursor)
        case "k", "Up": move(-1, count: rows.count, &cursor)
        case "g":
            if g { cursor = 0 } else { pendingG = true }
        case "G": cursor = max(0, rows.count - 1)
        case "Enter", "v":
            guard rows.indices.contains(cursor) else { return true }
            if let p = rows[cursor] { onOpen(p, key == "v" || command) }
            else if view == .backlog { onOpen(backlogPath, key == "v" || command) }
            else if view == .sprint, !sprintChosen.isEmpty { onOpen(sprintChosen, key == "v" || command) }
        case "x", "Space":
            guard view == .backlog, planning, backlogCards.indices.contains(cursor) else { return false }
            togglePick(backlogCards[cursor].key)
        case "n":
            beginCreate(.issue)
        case "P":
            guard view == .backlog, planning else { return false }
            Task { await planSelected() }
        default: return false
        }
        return true
    }

    func roadmapKey(_ key: String, shift: Bool, g: Bool, command: Bool) -> Bool {
        let n = roadItems.count
        switch key {
        case "j", "Down":
            var i = roadSelected ?? -1
            move(1, count: n, &i)
            roadSelected = n > 0 ? i : nil
        case "k", "Up":
            var i = roadSelected ?? n
            move(-1, count: n, &i)
            roadSelected = n > 0 ? i : nil
        case "g":
            if g { roadSelected = n > 0 ? 0 : nil } else { pendingG = true }
        case "G": roadSelected = n > 0 ? n - 1 : nil
        case "h", "Left": if let i = roadSelected { shiftRoadItem(i, days: shift ? -7 : -1) }
        case "l", "Right": if let i = roadSelected { shiftRoadItem(i, days: shift ? 7 : 1) }
        case "H": if let i = roadSelected { shiftRoadItem(i, days: -7) }
        case "L": if let i = roadSelected { shiftRoadItem(i, days: 7) }
        case "w": zoom = .weeks
        case "m": zoom = .months
        case "t": scrollToTodayTick += 1
        case "Enter", "v":
            if let i = roadSelected, roadItems.indices.contains(i) { onOpen(roadItems[i].path, key == "v" || command) }
        default: return false
        }
        return true
    }

    func issuesKey(_ key: String, g: Bool, command: Bool) -> Bool {
        let rows = issueRows
        let cols = IssueColumn.allCases
        switch key {
        case "j", "Down": move(1, count: rows.count, &issueRow)
        case "k", "Up": move(-1, count: rows.count, &issueRow)
        case "g":
            if g { issueRow = 0 } else { pendingG = true }
        case "G": issueRow = max(0, rows.count - 1)
        case "h", "Left": move(-1, count: cols.count, &issueCol)
        case "l", "Right": move(1, count: cols.count, &issueCol)
        case "e":
            if rows.indices.contains(issueRow) { beginEdit(rows[issueRow], cols[issueCol]) }
        case "s": sort(by: cols[issueCol], ascending: true)
        case "S": sort(by: cols[issueCol], ascending: false)
        case "n": beginCreate(.issue)
        case "Enter", "v":
            if rows.indices.contains(issueRow) { onOpen(rows[issueRow].path, key == "v" || command) }
        default: return false
        }
        return true
    }
}
