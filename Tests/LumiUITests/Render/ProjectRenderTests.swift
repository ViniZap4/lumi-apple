#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of the project sheet (SPEC-PROJECTS §4) over the
/// demo book: every view, dark and light. PNGs only with LUMI_RENDER_DIR
/// (`mac-pm-<view>-<scheme>.png`); nothing opens a window.
@Suite("Project sheet renders (offscreen)", .serialized)
@MainActor
struct ProjectRenderTests {
    static let today = "2026-12-03"
    static let size = NSSize(width: 1280, height: 800)

    func model(_ view: ProjectViewKind, plan: Bool = false) async -> (ProjectSheetModel, MemoryProjectBackend) {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        let m = ProjectSheetModel(backend: b)
        await m.start(want: nil, view: view, plan: plan)
        return (m, b)
    }

    func shoot(_ m: ProjectSheetModel, _ name: String, theme: LumiTheme) throws {
        let v = ProjectSheetView(model: m).lumiMotion(.reduced)
        let h = StructuredRenderTests.host(v, theme: theme, size: Self.size)
        StructuredRenderTests.settle(h, 0.6)
        try StructuredRenderTests.png(h, "mac-pm-\(name)-\(theme.tokens.isDark ? "dark" : "light")")
    }


    @Test("Projeto", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func home(theme: LumiTheme) async throws {
        let (m, _) = await model(.home)
        #expect(m.status != nil)
        try shoot(m, "project", theme: theme)
    }

    @Test("Backlog em planejamento", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func backlogPlan(theme: LumiTheme) async throws {
        let (m, _) = await model(.backlog, plan: true)
        m.togglePick(m.backlogCards[0].key)
        m.togglePick(m.backlogCards[3].key)
        m.cursor = 3
        try shoot(m, "backlog-plan", theme: theme)
    }

    @Test("Sprint", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func sprint(theme: LumiTheme) async throws {
        let (m, _) = await model(.sprint)
        #expect(m.sprintData != nil)
        try shoot(m, "sprint", theme: theme)
        m.closing = true
        try shoot(m, "sprint-close", theme: theme)
    }

    @Test("Roadmap", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func roadmap(theme: LumiTheme) async throws {
        let (m, _) = await model(.roadmap)
        m.roadSelected = 3
        try shoot(m, "roadmap", theme: theme)
        m.zoom = .months
        try shoot(m, "roadmap-months", theme: theme)
    }

    @Test("Issues agrupadas por sprint", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func issues(theme: LumiTheme) async throws {
        let (m, _) = await model(.issues)
        m.query.state = .all
        m.groupBy = .sprint
        m.issueRow = 0
        m.issueCol = 1
        try shoot(m, "issues-grouped", theme: theme)
        m.groupBy = .none
        m.query.state = .open
        m.issueRow = 2
        m.issueCol = 2
        m.beginEdit(m.issueRows[2], .status)
        try shoot(m, "issues-edit", theme: theme)
    }

    @Test("Relatórios", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func reports(theme: LumiTheme) async throws {
        let (m, _) = await model(.reports)
        #expect(m.reportData != nil)
        try shoot(m, "reports", theme: theme)
    }

    @Test("Nova issue", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func createIssue(theme: LumiTheme) async throws {
        let (m, _) = await model(.issues)
        m.beginCreate(.issue)
        m.form.title = "Exportar para PDF"
        m.form.est = "3"
        try shoot(m, "create-issue", theme: theme)
        m.cancelCreate()
        m.beginCreate(.project)
        m.form.name = "Site Novo"
        m.projectNameChanged(keyTouched: false, pathTouched: false)
        try shoot(m, "create-project", theme: theme)
    }

    @Test("Visão de tabela (lumi-view: table)", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func table(theme: LumiTheme) async throws {
        let files = ProjectDemoBook.files(today: Self.today)
        let fm = Ops.readFrontmatter(GS(files["Tabela de issues.md"]!))
        let def = TableViewDef.from(fm, notePath: "Tabela de issues.md")
        let tm = TableNoteModel(def: def)
        tm.rows = def.sources(Array(files.keys), selfPath: "Tabela de issues.md").map { p in
            TableViewRow.make(path: p, frontmatter: Ops.readFrontmatter(GS(files[p]!)), columns: def.columns, updatedAt: "2026-12-02")
        }
        tm.loading = false
        tm.sort("est")
        tm.cursor = 1
        #expect(tm.rows.count == 10)
        let h = StructuredRenderTests.host(TableNoteView(model: tm, title: "Tabela de issues").lumiMotion(.reduced), theme: theme,
                                           size: NSSize(width: 1000, height: 560))
        StructuredRenderTests.settle(h, 0.4)
        try StructuredRenderTests.png(h, "mac-pm-table-view-\(theme.tokens.isDark ? "dark" : "light")")
    }
}
#endif

/// Projects v2 (2026-12-03): the project as a note view with tabs, the
/// project board bar over a sprint board and the issue note header.
@Suite("Projects v2 renders (offscreen)", .serialized)
@MainActor
struct ProjectV2RenderTests {
    static let size = NSSize(width: 1180, height: 760)

    func shoot<V: View>(_ v: V, _ name: String, theme: LumiTheme, size: NSSize = size) throws {
        let h = StructuredRenderTests.host(v.lumiMotion(.reduced), theme: theme, size: size)
        StructuredRenderTests.settle(h, 0.6)
        try StructuredRenderTests.png(h, "mac-\(name)-\(theme.tokens.isDark ? "dark" : "light")")
    }

    @Test("project tabs (Projeto, Sprint, Issues) as a note view", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func tabs(theme: LumiTheme) async throws {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: ProjectRenderTests.today), today: ProjectRenderTests.today)
        let m = ProjectSheetModel(backend: b)
        m.embedded = true
        await m.start(want: nil, view: .home)
        try shoot(ProjectSheetView(model: m), "project-tabs-home", theme: theme)
        await m.show(.sprint)
        m.cursor = 2
        try shoot(ProjectSheetView(model: m), "project-tabs-sprint", theme: theme)
        await m.show(.issues)
        m.issueRow = 1
        try shoot(ProjectSheetView(model: m), "project-tabs-issues", theme: theme)
    }

    @Test("project board with its bar", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func board(theme: LumiTheme) throws {
        let files = ProjectDemoBook.files(today: ProjectRenderTests.today)
        let path = try #require(files.keys.sorted().first { $0.hasSuffix("/sprints/S2.md") })
        let text = try #require(files[path])
        let project = try #require(files.keys.first { $0.hasSuffix("project.md") })
        let v = VStack(spacing: 0) {
            ProjectBoardBar(project: project, board: path) {}
            StructuredNoteView(kind: .kanban, title: "S2", body: text, source: .local(MemoryLiveText(text)), embedded: true, canEdit: true)
        }
        try shoot(v, "project-board", theme: theme)
    }

    @Test("issue note header", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func issueHeader(theme: LumiTheme) throws {
        let fm = try JV.parse(#"{"lumi":"issue","title":"Modo offline","status":"Fazendo","assignee":"ana","est":5,"priority":"alta","start":"2026-12-01","due":"2026-12-10","labels":["sync","mobile"],"epic":"[Offline](../epicos/Offline.md)","sprint":"[[S2]]"}"#)
        let fields = IssueField.from(fm)
        #expect(fields.first { $0.key == "epic" }?.value == "Offline")
        #expect(fields.first { $0.key == "assignee" }?.value == "@ana")
        let body = MarkdownView(MarkdownParser.parse("# APP-6 Modo offline\n\nGuardar as notas abertas para editar sem rede.\n\n## Critérios\n\n- [ ] abrir sem rede\n- [ ] juntar ao voltar\n"))
        let v = VStack(spacing: 0) {
            IssuePropertiesHeader(path: "Lumi App/notas/APP-6 Modo offline.md", issueKey: "APP-6", fields: fields) { _, _ in }
            ScrollView { body.padding(28).frame(maxWidth: 860, alignment: .leading) }
        }
        try shoot(v, "issue-header", theme: theme, size: NSSize(width: 1000, height: 560))
    }
}
