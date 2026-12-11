import Foundation
import Testing
@testable import LumiKit

/// LUMI-271: the panel is the note. One scroll, one list of rows in
/// document order: properties → the body's tasks → daqui vai para →
/// comments; `x` / `c` / `r` act on the row under the cursor, `e` / `i`
/// open the editor, nothing needs an edit mode.
@MainActor
@Suite("Projects v2 panel: the panel is the note (LUMI-271)")
struct P2PanelKeysTests {
    static let yaml = """
    projects:
      model: 2
    issues:
      prefix: LUMI
      seq: 300
    issue_statuses:
      - id: todo
        name: A fazer
        category: todo
        default: true
        step: 0
      - id: doing
        name: Fazendo
        category: active
        step: 1
        to: [review]
      - id: review
        name: Revisão
        category: active
        step: 2
      - id: done
        name: Feito
        category: done
        step: 3
    """

    static let issue = """
    ---
    lumi: issue
    key: LUMI-271
    title: O painel é a nota
    type: task
    status: doing
    priority: p1
    assignee: vinizap
    labels: [painel]
    projects: ["[[Projetos/mac]]"]
    ---
    Texto de abertura.

    - [x] cabeçalho compacto
    - [/] corpo interativo 📅 2026-12-12
      - [ ] tarefa aninhada 📅 2026-12-01 🔁 every week
    - [-] cancelada

    Parágrafo final.

    ## Comentários

    > [!comment] @vinizap · 2026-12-07 21:02 ^c1
    > Primeiro.

    > [!comment] @ana (agente) · 2026-12-07 21:20 · re ^c1 ^c2
    > Resposta.
    """

    static func open() async throws -> P2ViewModel {
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
            "Issues/LUMI-271.md": issue,
        ], today: "2026-12-08")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        vm.commentAuthor = "vinizap"
        await vm.reload()
        vm.setView(.board)
        vm.click("Issues/LUMI-271.md")
        vm.openPanel()
        for _ in 0..<100 where vm.panelInfo.tasks.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        return vm
    }

    @Test("the body is prose and task rows in order; comments and their heading leave it; tokens become chips")
    func body() async throws {
        let vm = try await Self.open()
        let info = vm.panelInfo
        #expect(info.tasks.count == 4)
        #expect(info.segments.first == .prose("Texto de abertura."))
        #expect(info.segments.filter { if case .task = $0 { return true }; return false }.count == 4)
        if case let .prose(last)? = info.segments.last { #expect(last == "Parágrafo final.") } else { Issue.record("no final prose") }
        let all = info.segments.map { if case let .prose(p) = $0 { return p }; return "" }.joined()
        #expect(!all.contains("[!comment]") && !all.contains("Comentários"))
        let nested = info.tasks[2]
        #expect(nested.text == "tarefa aninhada" && nested.depth == 1)
        #expect(nested.chips.map(\.field) == ["due", "recurrence"])
        #expect(nested.late && nested.chips[0].late)
        #expect(!info.tasks.contains { $0.text.contains("📅") || $0.text.contains("🔁") })
        #expect(info.tasks[1].due == "2026-12-12" && !info.tasks[1].late)
    }

    @Test("j walks properties → tasks → flow → comments; the row kinds scope x and c")
    func rowOrder() async throws {
        let vm = try await Self.open()
        let rows = vm.panelRows
        let kinds = rows.map(\.kind)
        // properties first (primary ones only until z a), then 4 tasks, the flow target, the comments
        let fields = vm.panelFields.count
        #expect(fields == 5)   // status, type, priority, assignee, projects
        #expect(Array(kinds.prefix(fields)) == Array(repeating: "field", count: fields))
        #expect(Array(kinds.dropFirst(fields).prefix(4)) == ["task", "task", "task", "task"])
        #expect(rows.contains(.flow("review")))
        #expect(rows.suffix(2) == [.comment("c1"), .comment("c2")])
        #expect(kinds.firstIndex(of: "flow")! < kinds.firstIndex(of: "comment")!)
        // j from the last property lands on the first task (no body mode)
        for _ in 0..<fields { #expect(vm.handleKey("j")) }
        #expect(vm.panelCurrentRow == .task(0) && !vm.panelInBody)
        #expect(vm.resolve("x")?.command == "task.cycle")
        #expect(vm.resolve("c")?.command == "comment.new")
        // J jumps to the first task, K back to the first property
        vm.handleKey("K")
        #expect(vm.panelCurrentRow == .field(0))
        #expect(vm.resolve("c")?.command == "issue.cycle")
        vm.handleKey("J")
        #expect(vm.panelCurrentRow == .task(0))
        // to the flow row: x / Enter move there
        vm.handleKey("j"); vm.handleKey("j"); vm.handleKey("j"); vm.handleKey("j")
        #expect(vm.panelCurrentRow == .flow("review"))
        #expect(vm.resolve("x")?.command == "panel.flow.go")
        #expect(vm.resolve("<CR>")?.command == "panel.flow.go")
        vm.handleKey("G")
        #expect(vm.panelCurrentRow == .comment("c2"))
        #expect(vm.resolve("r")?.command == "comment.reply")
        #expect(vm.resolve("x")?.command == "comment.resolve.toggle")
        #expect(vm.resolve("e")?.command == "project.item.edit")
        #expect(vm.resolve("i")?.command == "project.item.edit")
    }

    @Test("z a shows the secondary properties and keeps the cursor row")
    func props() async throws {
        let vm = try await Self.open()
        #expect(vm.panelHiddenFields == 1)   // labels
        vm.handleKey("J")
        #expect(vm.panelCurrentRow == .task(0))
        vm.handleKey("z")
        vm.handleKey("a")
        #expect(vm.panelPropsExpanded && vm.panelFields.count == 6 && vm.panelHiddenFields == 0)
        #expect(vm.panelCurrentRow == .task(0))
        #expect(vm.panelFields.map(\.key) == ["status", "type", "priority", "assignee", "projects", "labels"])
    }

    @Test("Space v p in the panel (always the top line) folds / unfolds its properties like z a")
    func spaceVP() async throws {
        let vm = try await Self.open()
        vm.handleKey("J")
        #expect(vm.panelFocused)
        #expect(!vm.panelPropsExpanded)
        vm.handleKey("<Space>")
        vm.handleKey("v")
        vm.handleKey("p")
        #expect(vm.panelPropsExpanded)
        #expect(vm.panelCurrentRow == .task(0))
        vm.handleKey("<Space>")
        vm.handleKey("v")
        vm.handleKey("p")
        #expect(!vm.panelPropsExpanded)
    }

    @Test("x on a body task cycles it on the note; the panel reloads")
    func taskToggle() async throws {
        let vm = try await Self.open()
        let mem = try #require(vm.backend as? MemoryProjectBackend)
        vm.handleKey("J")
        vm.handleKey("j")   // the doing task
        #expect(vm.panelCurrentRow == .task(1))
        let before = try #require(mem.texts["Issues/LUMI-271.md"])
        #expect(vm.handleKey("x"))
        for _ in 0..<100 where mem.texts["Issues/LUMI-271.md"] == before { try await Task.sleep(nanoseconds: 10_000_000) }
        let after = try #require(mem.texts["Issues/LUMI-271.md"])
        #expect(after.contains("- [x] corpo interativo"), Comment(rawValue: after))
    }

    @Test("J/K stay the board's card moves while the board has focus; the hint layer follows the focus")
    func boardKeepsJK() async throws {
        let vm = try await Self.open()
        #expect(vm.resolve("J")?.command == "panel.body")
        #expect(vm.hintLayer == .panel)
        vm.panelFocusedForTest(false)
        #expect(vm.resolve("J")?.command == "board.card.move")
        #expect(vm.hintLayer == .window)
        vm.closePanel()
        #expect(vm.hintLayer == .window)
    }
}

extension P2ViewModel {
    func panelFocusedForTest(_ v: Bool) { panelFocused = v }
}
