import Testing
import Foundation
@testable import LumiKit

/// The project sheet's model over the demo book (SPEC-PROJECTS §4), with
/// the same planners the local books use.
@Suite("Project sheet model", .serialized)
@MainActor
struct ProjectSheetTests {
    static let today = "2026-12-03"
    static let P = "Projetos/Lumi App"

    func model() -> (ProjectSheetModel, MemoryProjectBackend) {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        return (ProjectSheetModel(backend: b), b)
    }

    @Test("home: project.status, current sprint, health, milestones, epics, recent issues")
    func home() async throws {
        let (m, _) = model()
        await m.start(want: nil, view: .home)
        #expect(m.projects.count == 1)
        #expect(m.path == "\(Self.P)/project.md")
        let st = try #require(m.status)
        #expect(st.key == "APP")
        #expect(st.current == "\(Self.P)/sprints/S2.md")
        #expect(st.health?.state == "behind")
        #expect(st.milestones.map(\.title) == ["Alpha", "Beta", "1.0"])
        #expect(st.epics.first?.progress.percent == 41)
        #expect(st.recentIssues.first?.key == "APP-10")
        #expect(st.velocity.map(\.name) == ["S-1", "S0", "S1"])
        #expect(st.velocityAverage == 8)
        #expect(m.homeBurndown.count == 21)
        #expect(m.creating == nil)
    }

    @Test("an empty book opens the Novo projeto dialog; creating one selects it")
    func createProject() async throws {
        let b = MemoryProjectBackend(texts: [:], today: Self.today)
        let m = ProjectSheetModel(backend: b)
        await m.start(want: nil, view: .home)
        #expect(m.creating == .project)
        m.form.name = "Site Novo"
        m.projectNameChanged(keyTouched: false, pathTouched: false)
        #expect(m.form.key == "SN")
        #expect(m.form.path == "Projetos/Site Novo")
        await m.submitCreate()
        #expect(m.creating == nil)
        #expect(m.path == "Projetos/Site Novo/project.md")
        #expect(b.texts["Projetos/Site Novo/backlog.md"] != nil)
        #expect(m.status?.key == "SN")
    }

    @Test("create flows: validation in pt-BR, then sprint / milestone / epic / issue")
    func createFlows() async throws {
        let (m, b) = model()
        await m.start(want: nil, view: .home)
        m.beginCreate(.issue)
        await m.submitCreate()
        #expect(m.formErrors["title"] == "Dê um título à issue.")
        m.form.title = "Exportar para PDF"
        m.form.est = "3"
        m.form.labels = "#ui, sync"
        m.form.epic = "Offline"
        await m.submitCreate()
        #expect(m.creating == nil)
        #expect(b.texts["\(Self.P)/notas/APP-11 Exportar para PDF.md"]?.contains("lumi: issue") == true)
        #expect(b.texts["\(Self.P)/backlog.md"]?.contains("APP-11 Exportar para PDF") == true)

        m.beginCreate(.milestone)
        m.form.name = "GA"
        m.form.due = "2027-02-01"
        await m.submitCreate()
        #expect(b.texts["\(Self.P)/milestones/GA.md"] != nil)

        m.beginCreate(.epic)
        m.form.name = "Busca"
        m.form.milestone = "GA"
        m.form.start = "2027-01-10"
        m.form.target = "2027-01-01"
        await m.submitCreate()
        #expect(m.formErrors["target"] == "O alvo vem depois do início.")
        m.form.target = "2027-01-20"
        await m.submitCreate()
        #expect(b.texts["\(Self.P)/epicos/Busca.md"]?.contains("GA") == true)

        m.beginCreate(.sprint)
        m.form.start = "2026-12-10"
        m.form.capacity = "20"
        m.form.goal = "Busca"
        await m.submitCreate()
        #expect(m.creating == nil)
        #expect(m.status?.sprints.count == 5)
    }

    @Test("backlog: cards joined with issues, plan mode selects and runs sprint.plan")
    func backlogPlan() async throws {
        let (m, b) = model()
        await m.start(want: nil, view: .backlog, plan: true)
        #expect(m.backlogLanes == ["Ideias", "Pronto", "Refinar"])
        #expect(m.backlogCards.count == 6)
        #expect(m.backlogCards[0].title == "APP-9 Exportar PDF")
        #expect(m.backlogCards[0].est == 5)
        #expect(m.backlogCards[2].title == "Tema de alto contraste")
        #expect(m.planning)
        #expect(m.planTarget == "\(Self.P)/sprints/S2.md")
        #expect(m.planTargetData?.capacity == 18)
        // x selects the card under the cursor; j moves.
        #expect(m.handleKey("x"))
        m.handleKey("j"); m.handleKey("j"); m.handleKey("j")
        #expect(m.handleKey("Space") == false) // the leader
        m.handleKey("x")
        #expect(m.selected.count == 2)
        #expect(m.pickedEst == 8)
        #expect(m.planTargetUsed == 23)
        await m.planSelected()
        #expect(m.selected.isEmpty)
        let s2 = try #require(b.texts["\(Self.P)/sprints/S2.md"])
        #expect(s2.contains("APP-9 Exportar PDF"))
        #expect(s2.contains("APP-7 Busca por tags"))
        #expect(!(b.texts["\(Self.P)/backlog.md"] ?? "").contains("APP-9"))
        #expect(m.backlogCards.count == 4)
    }

    @Test("sprint: data, health, close carrying to the backlog")
    func sprintClose() async throws {
        let (m, b) = model()
        await m.start(want: nil, view: .sprint)
        #expect(m.sprintChosen == "\(Self.P)/sprints/S2.md")
        let d = try #require(m.sprintData)
        #expect(d.capacity == 18)
        #expect(d.goal == "Perfil e modo offline")
        #expect(d.cards.count == 7)
        #expect(m.sprintHealth?.state == "behind")
        #expect(m.sprintTotalEst == 23)
        m.closing = true
        #expect(m.handleKey("Escape"))
        #expect(!m.closing)
        m.closing = true
        await m.closeSprint()
        #expect(!m.closing)
        #expect(b.texts["\(Self.P)/sprints/S2.md"]?.contains("status: closed") == true)
        #expect(b.texts["\(Self.P)/backlog.md"]?.contains("APP-5 Notificações") == true)
        #expect(m.status?.current == nil)
    }

    @Test("roadmap: bands, items, h/l shifts dates through note.meta.set")
    func roadmap() async throws {
        let (m, b) = model()
        await m.start(want: nil, view: .roadmap)
        #expect(m.roadBands.map(\.name) == ["S-1", "S0", "S1", "S2"])
        #expect(m.roadItems.map(\.title) == ["Alpha", "Beta", "1.0", "Autenticação", "Offline"])
        #expect(m.roadScale.zoom == .weeks)
        m.handleKey("j"); m.handleKey("j") // Beta
        #expect(m.roadSelected == 1)
        m.shiftRoadItem(1, days: 2, delay: .seconds(60))
        m.shiftRoadItem(1, days: 1, delay: .seconds(60))
        #expect(m.roadItems[1].start == PMDate.day("2026-12-16"))
        await m.commitShift()
        #expect(b.texts["\(Self.P)/milestones/Beta.md"]?.contains("due: 2026-12-16") == true)
        // An epic edge never crosses the other.
        let auth = try #require(m.roadItems.firstIndex { $0.title == "Autenticação" })
        m.shiftRoadItem(auth, mode: .end, days: -400, delay: .seconds(60))
        await m.commitShift()
        let text = try #require(b.texts["\(Self.P)/epicos/Autenticação.md"])
        #expect(text.contains("target: 2026-11-05"))
        m.handleKey("m")
        #expect(m.zoom == .months)
    }

    @Test("issues: filter, sort, group, inline issue.set (status moves the card; sprint moves it)")
    func issues() async throws {
        let (m, b) = model()
        await m.start(want: nil, view: .issues)
        #expect(m.issues.count == 10)
        #expect(m.issueRows.count == 8) // open only
        m.query.state = .all
        m.groupBy = .sprint
        #expect(m.issueGroups.map(\.label) == ["S1", "S2", "Backlog"])
        m.sort(by: .est, ascending: false)
        #expect(m.issueRows.first?.key == "APP-6" || m.issueGroups.first?.issues.first?.key == "APP-1")
        m.groupBy = .none
        m.sort(by: .key, ascending: true)
        // Edit APP-5's status with the keyboard: row 4, column status.
        m.issueRow = 4
        m.issueCol = 2
        m.handleKey("e")
        #expect(m.editing?.column == .status)
        m.editText = "Revisão"
        await m.commitEdit()
        #expect(b.texts["\(Self.P)/notas/APP-5 Notificações.md"]?.contains("status: Revisão") == true)
        let s2 = try #require(b.texts["\(Self.P)/sprints/S2.md"])
        let rev = try #require(s2.range(of: "## Revisão"))
        #expect(s2[rev.upperBound...].contains("APP-5 Notificações"))
        // Sprint → backlog.
        await m.setIssue("\(Self.P)/notas/APP-4 Avatar.md", field: "sprint", raw: "")
        #expect(b.texts["\(Self.P)/backlog.md"]?.contains("APP-4 Avatar") == true)
        // Bad est.
        var flashes: [ProjectFlash] = []
        m.onFlash = { flashes.append($0) }
        await m.setIssue("\(Self.P)/notas/APP-4 Avatar.md", field: "est", raw: "muito")
        #expect(flashes.last == ProjectFlash(text: "Estimativa deve ser um número.", warn: true))
        // Epic by path.
        await m.setIssue("\(Self.P)/notas/APP-9 Exportar PDF.md", field: "epic", raw: "\(Self.P)/epicos/Offline.md")
        #expect(b.texts["\(Self.P)/notas/APP-9 Exportar PDF.md"]?.contains("Offline") == true)
    }

    @Test("reports: velocity, burndown and burn-up of the current sprint")
    func reports() async throws {
        let (m, _) = model()
        await m.start(want: nil, view: .reports)
        let d = try #require(m.reportData)
        #expect(d.name == "S2")
        let up = ProjectSheetModel.burnUp(d)
        #expect(up.count == d.status.burndown.count)
        let todayPoint = try #require(up.first { $0.date == Self.today })
        #expect(todayPoint.scope >= todayPoint.done)
    }

    @Test("ceremonies: templates, Daily (per assignee, blocked) and the review")
    func ceremonies() async throws {
        let (m, b) = model()
        var opened: [String] = []
        m.onOpen = { p, _ in opened.append(p) }
        await m.start(want: nil, view: .home)
        await m.createTemplates()
        #expect(b.texts["Modelos/Projeto/Daily.md"] != nil)
        #expect(b.texts["Modelos/Projeto/Revisão.md"] != nil)
        await m.openDaily()
        let daily = try #require(b.texts["\(Self.P)/Daily/\(Self.today).md"])
        #expect(daily.contains("# Daily 03/12/2026 · Lumi App"))
        #expect(daily.contains("## @ana"))
        #expect(daily.contains("- [!] [APP-6 Modo offline](<../notas/APP-6 Modo offline.md>)"))
        #expect(opened.last == "\(Self.P)/Daily/\(Self.today).md")
        await m.openReview("\(Self.P)/sprints/S1.md")
        let review = try #require(b.texts["\(Self.P)/Revisões/S1 Revisão.md"])
        #expect(review.contains("- [x] [APP-1 Login](<../notas/APP-1 Login.md>) · 3"))
        #expect(review.contains("Total entregue: 5"))
    }

    @Test("sheet keys: 1–6 switch views, q closes, n opens Nova issue, Esc closes the dialog first")
    func keys() async throws {
        let (m, _) = model()
        var closed = false
        m.onClose = { closed = true }
        await m.start(want: nil, view: .home)
        m.handleKey("5")
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.view == .issues)
        m.handleKey("a")
        #expect(m.creating == .issue)
        #expect(m.handleKey("j") == false) // typing goes to the field
        m.handleKey("Escape")
        #expect(m.creating == nil)
        #expect(!closed)
        m.handleKey("q")
        #expect(closed)
        #expect(ProjectViewKind.fromEx("relatórios")?.0 == .reports)
        #expect(ProjectViewKind.fromEx("sprint")?.0 == .sprint)
    }

    @Test("sprint: L moves the card one lane over through issue.move (status follows)")
    func sprintCardMove() async throws {
        let (m, b) = model()
        await m.start(want: nil, view: .sprint)
        let d = try #require(m.sprintData)
        let i = try #require(d.cards.firstIndex { $0.issue != nil && $0.lane == d.status.lanes.first?.title })
        let card = d.cards[i]
        m.cursor = i
        #expect(m.handleKey("L"))
        try await Task.sleep(for: .milliseconds(150))
        let next = d.status.lanes[1].title
        let text = try #require(b.texts[card.issue!.path])
        #expect(text.contains("status: \(next)"))
        let sprint = try #require(b.texts[m.sprintChosen])
        let lane = try #require(sprint.range(of: "## \(next)"))
        #expect(sprint[lane.upperBound...].contains(card.issue!.key ?? "@@"))
    }

    @Test("note view keys: ]v/[v cycle tabs, counts move, yy copies, gr groups, Esc/q fall through when embedded")
    func embeddedKeys() async throws {
        let (m, _) = model()
        m.embedded = true
        var copied: [String] = []
        var tabs: [ProjectViewKind] = []
        m.onCopyLink = { copied.append($0) }
        m.onViewChange = { tabs.append($0) }
        await m.start(want: nil, view: .home)
        #expect(m.handleKey("]"))
        #expect(m.handleKey("v"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.view == .backlog)
        #expect(m.tabDirection == 1)
        m.handleKey("["); m.handleKey("v"); m.handleKey("["); m.handleKey("v")
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.view == .reports) // wraps
        #expect(m.tabDirection == -1)
        m.handleKey("5")
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.view == .issues)
        #expect(tabs.last == .issues)
        // 7 starts a count; 1–6 after it extend it.
        m.handleKey("7"); m.handleKey("j")
        #expect(m.issueRow == 7)
        m.handleKey("g"); m.handleKey("g")
        #expect(m.issueRow == 0)
        m.issueCol = IssueColumn.allCases.firstIndex(of: .sprint)!
        m.handleKey("g"); m.handleKey("r")
        #expect(m.groupBy == .sprint)
        m.handleKey("g"); m.handleKey("r")
        #expect(m.groupBy == IssueGroupBy.none)
        m.handleKey("y"); m.handleKey("y")
        #expect(copied == [m.issueRows[0].path])
        let tick = m.filterFocusTick
        #expect(m.handleKey("/"))
        #expect(m.filterFocusTick == tick + 1)
        // The shell keeps Esc, q, :, ?, Space.
        #expect(m.handleKey("Escape") == false)
        #expect(m.handleKey("q") == false)
        #expect(m.handleKey(":") == false)
        #expect(m.handleKey("?") == false)
        #expect(m.handleKey("Space") == false)
    }
}

@Suite("Project math")
struct ProjectMathTests {
    @Test func dates() {
        #expect(PMDate.day("1970-01-01") == 0)
        #expect(PMDate.iso(PMDate.day("2026-12-03")!) == "2026-12-03")
        #expect(PMDate.day("2026-02-30") == nil)
        #expect(PMDate.add("2026-12-31", 1) == "2027-01-01")
        #expect(PMDate.weekday(PMDate.day("2026-12-07")!) == 1) // a Monday
        #expect(PMDate.short("2026-12-03") == "3 dez")
    }

    @Test func roadmapScale() {
        let s = RoadmapScale.make(from: "2026-11-05", to: "2027-01-17", today: "2026-12-03", zoom: .weeks)
        #expect(PMDate.weekday(s.from) == 1)
        #expect(s.ticks.allSatisfy { PMDate.weekday($0.day) == 1 })
        let mo = RoadmapScale.make(from: "2026-11-05", to: "2027-01-17", today: "2026-12-03", zoom: .months)
        #expect(PMDate.iso(mo.from) == "2026-10-01")
        #expect(PMDate.iso(mo.to) == "2027-02-28")
        #expect(mo.ticks.first?.label == "out")
        #expect(mo.ticks.contains { $0.label == "jan 2027" })
    }

    @Test func dragChange() {
        let e = RoadItem(kind: .epic, path: "e.md", title: "E", start: 10, end: 20, state: "aberto", percent: 0, hasStart: true, hasEnd: true)
        #expect(RoadmapModel.change(e, .move, days: 2) == ["start": PMDate.iso(12), "target": PMDate.iso(22)])
        #expect(RoadmapModel.change(e, .start, days: 50) == ["start": PMDate.iso(20)])
        #expect(RoadmapModel.change(e, .end, days: -3) == ["target": PMDate.iso(17)])
        let only = RoadItem(kind: .epic, path: "e.md", title: "E", start: 10, end: 10, state: "aberto", percent: 0, hasStart: false, hasEnd: true)
        #expect(RoadmapModel.change(only, .move, days: 1) == ["target": PMDate.iso(11)])
        let ms = RoadItem(kind: .milestone, path: "m.md", title: "M", start: 5, end: 5, state: "aberto", percent: 0, hasStart: true, hasEnd: true)
        #expect(RoadmapModel.change(ms, .move, days: -1) == ["due": PMDate.iso(4)])
    }

    @Test func charts() {
        let pts = [("a", 10.0), ("b", 8), ("c", 8), ("d", 2)].map { SprintStatusRead.BurnPoint(date: $0.0, remaining: $0.1) }
        #expect(PMCharts.ideal(pts) == [10, 6.67, 3.33, 0])
        #expect(PMCharts.capacity(used: 19, of: 18).state == .over)
        #expect(PMCharts.capacity(used: 17, of: 18).state == .near)
        #expect(PMCharts.capacity(used: 5, of: nil).state == .none)
        #expect(PMCharts.ticks(23) == [0, 10, 20, 30] || PMCharts.ticks(23) == [0, 5, 10, 15, 20, 25])
        let up = PMCharts.burnUp([SprintStatusRead.BurnPoint(date: "2026-12-01", remaining: 5), .init(date: "2026-12-02", remaining: 4)],
                                 cards: [(3, nil), (2, "2026-12-02"), (1, nil)])
        #expect(up.map(\.scope) == [4, 6])
        #expect(up.map(\.done) == [0, 2])
    }

    @Test func cardsAndTitles() {
        let issues = [PMIssue(path: "P/notas/APP-1 Login.md", key: "APP-1", title: "Login", est: 3)]
        #expect(PlanCards.issueOf(card: "[APP-1 Login](<notas/APP-1 Login.md>) ^b1", board: "P/backlog.md", issues: issues)?.key == "APP-1")
        #expect(PlanCards.issueOf(card: "[[APP-1 Login]] x", board: "P/sprints/S1.md", issues: issues)?.key == "APP-1")
        #expect(PlanCards.issueOf(card: "[x](../notas/APP-1%20Login.md)", board: "P/sprints/S1.md", issues: issues)?.key == "APP-1")
        #expect(PlanCards.title("Tema [est:: 2] ➕ 2026-12-01 @{2026-12-05} ^abc") == "Tema")
        #expect(PlanCards.title("[[a/b|Rótulo]] e [link](x.md)") == "Rótulo e link")
    }

    @Test func plannable() {
        let s = [SprintRow(path: "a", status: "closed", start: "2026-11-01"), SprintRow(path: "b", status: "active", start: "2026-12-20"),
                 SprintRow(path: "c", status: "active", start: "2026-12-10"), SprintRow(path: "d", status: "active", start: "2026-11-01", current: true)]
        #expect(PlanCards.plannable(s, current: "d", today: "2026-12-03").map(\.path) == ["d", "c", "b"])
    }

    @Test func issuesTable() {
        let xs = [PMIssue(path: "a", key: "APP-10", title: "b", status: "Feito", done: true, est: 2, assignee: "ana"),
                  PMIssue(path: "b", key: "APP-2", title: "a", est: 5),
                  PMIssue(path: "c", key: "APP-3", title: "c", status: "A fazer", est: 1, assignee: "bruno", labels: ["ui"])]
        #expect(IssuesTable.sort(xs, by: .key, ascending: true).map(\.key) == ["APP-2", "APP-3", "APP-10"])
        #expect(IssuesTable.sort(xs, by: .assignee, ascending: false).map(\.key) == ["APP-3", "APP-10", "APP-2"]) // empty last
        var q = IssueQuery()
        #expect(IssuesTable.filter(xs, q).count == 2)
        q.state = .all
        q.label = "ui"
        #expect(IssuesTable.filter(xs, q).map(\.key) == ["APP-3"])
        let g = IssuesTable.group(xs, by: .assignee)
        #expect(g.map(\.label) == ["@ana", "@bruno", "Sem responsável"])
        #expect(IssuesTable.editValue("est", "2,5") == .value(.num(2.5)))
        #expect(IssuesTable.editValue("due", "amanhã") == .error("Data no formato AAAA-MM-DD."))
        #expect(IssuesTable.editValue("assignee", "@ana") == .value(.str("ana")))
        #expect(IssuesTable.editValue("labels", "#a, b") == .value(.strs(["a", "b"])))
        #expect(IssuesTable.editValue("status", " ") == .value(.null))
    }

    @Test func forms() {
        #expect(ProjectForms.suggestKey("Lumi App") == "LA")
        #expect(ProjectForms.suggestKey("Site") == "SITE")
        #expect(ProjectForms.suggestKey("Ação") == "ACAO")
        var f = ProjectCreateForm()
        f.key = "app"
        #expect(ProjectForms.validate(.project, f)["key"] != nil)
        f.est = "x"
        #expect(ProjectForms.validate(.issue, f)["est"] == "Estimativa é um número.")
        f = ProjectCreateForm()
        f.title = "T"
        f.est = "3"
        f.assignee = "@ana"
        f.labels = "a, #b"
        let a = ProjectForms.args(.issue, f, project: "P")
        #expect(a["est"]?.n == 3)
        #expect(a["assignee"]?.s.str == "ana")
        #expect(a["labels"]?.arr.map(\.s.str) == ["a", "b"])
        #expect(a["due"] == nil)
    }

    @Test func ceremonies() {
        #expect(ProjectCeremonies.formatDate("2026-12-03", "DD/MM/YYYY") == "03/12/2026")
        #expect(ProjectCeremonies.formatDate("2026-12-03", "D [de] MMMM") == "3 de dezembro")
        #expect(ProjectCeremonies.render("{{sprint}} {{date}} {{x}}", date: "2026-12-03", project: "P", sprint: "S2") == "S2 2026-12-03 {{x}}")
        #expect(ProjectCeremonies.fill("a\n<!-- m -->\nb", marker: "m", block: "X") == "a\nX\nb")
        #expect(ProjectCeremonies.fill("a\n\n", marker: "m", block: "X") == "a\n\nX\n")
        #expect(ProjectCeremonies.rel(from: "P/Daily/x.md", to: "P/notas/APP-1 L.md") == "../notas/APP-1 L.md")
    }

    @Test func tableView() throws {
        let fm = try JV.parse(#"{"lumi-view":"table","columns":["title","status","bad col","status"],"folder":"/P/notas/"}"#)
        #expect(TableViewDef.isTable(fm))
        let d = TableViewDef.from(fm, notePath: "Tabela.md")
        #expect(d.columns == ["title", "status"])
        #expect(d.folder == "P/notas")
        #expect(d.sources(["P/notas/a.md", "P/notas/sub/b.md", "P/x.md", "P/notas/c.canvas", "Tabela.md"], selfPath: "Tabela.md") == ["P/notas/a.md", "P/notas/sub/b.md"])
        let def0 = TableViewDef.from(try JV.parse(#"{"lumi-view":"table","folder":"../x"}"#), notePath: "A/B/t.md")
        #expect(def0.folder == "A/B")
        #expect(def0.columns == TableViewDef.defaultColumns)
        #expect(TableViewDef.cell(.str("[Beta](../m/Beta.md)")) == "Beta")
        #expect(TableViewDef.cell(.str("[[a/Beta|B]]")) == "B")
        #expect(TableViewDef.cell(.str("[[a/Beta]]")) == "Beta")
        #expect(TableViewDef.cell(.strs(["x", "y"])) == "x, y")
        let r = TableViewRow.make(path: "P/notas/APP-1 L.md", frontmatter: try JV.parse(#"{"est":3}"#), columns: ["title", "est", "updated_at"], updatedAt: "2026-12-01T10:00:00Z")
        #expect(r.cells == ["title": "APP-1 L", "est": "3", "updated_at": "2026-12-01"])
    }
}

@Suite("Project keys (SPEC-KEYMAP §3.1)")
struct ProjectLeaderTests {
    @Test func leaderTree() {
        #expect(LeaderCommand.forPaletteQuery("Pp")?.projectView?.view == "home")
        #expect(LeaderCommand.forPaletteQuery("Pl")?.projectView?.plan == true)
        #expect(LeaderCommand.forPaletteQuery("Pg")?.projectView?.view == "reports")
        #expect(LeaderCommand.forPaletteQuery("pp") == nil) // Space p stays the split preview
        for (q, k) in [("np", "project"), ("ns", "sprint"), ("nm", "milestone"), ("ne", "epic"), ("ni", "issue")] {
            #expect(LeaderCommand.forPaletteQuery(q)?.projectCreate == k)
            #expect(LeaderCommand.forPaletteQuery(q)?.needsCreate == true)
        }
        #expect(LeaderCommand.project.readOnly)
        for v in ProjectViewKind.allCases {
            #expect(LeaderCommand(rawValue: "P" + v.leaderKey)?.projectView?.view == v.rawValue)
        }
    }

    @Test func editorMaps() {
        let lhs = Set(VimState.defaultLeaderMaps.map(\.lhs))
        for k in ["Pp", "Pb", "Pl", "Ps", "Pr", "Pi", "Pg", "np", "ns", "nm", "ne", "ni"] {
            #expect(lhs.contains("<Space>" + k))
        }
        #expect(VimState.projectMaps.first?.rhs == ":lumi Pp<CR>")
    }

}
