import Foundation
import Testing
@testable import LumiKit

/// Typed properties in the floating issue panel (SPEC-PROPRIEDADES §9):
/// `Enter` / `e` open the row's editor, `a` the key box, `d d` unsets;
/// built-ins write through `issue.set`, other keys through `note.meta.set`.
@MainActor
@Suite("Props: the issue panel's typed properties")
struct PanelPropsTests {
    static let issue = """
    ---
    lumi: issue
    key: LUMI-271
    title: O painel é a nota
    type: task
    status: doing
    priority: p1
    assignee: vinizap
    projects: ["[[Projetos/mac]]"]
    cliente: Acme
    ---
    Corpo.
    """

    static func open() async throws -> (P2ViewModel, MemoryProjectBackend) {
        let cfg = P2Config.parseYAML(P2PanelKeysTests.yaml)
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
            "Issues/LUMI-271.md": issue,
        ], today: "2026-12-08")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        await vm.reload()
        vm.setView(.board)
        vm.click("Issues/LUMI-271.md")
        vm.openPanel()
        for _ in 0..<100 where vm.panelMeta == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        return (vm, mem)
    }

    static func waitText(_ mem: MemoryProjectBackend, _ f: (String) -> Bool) async throws {
        for _ in 0..<200 where !f(mem.texts["Issues/LUMI-271.md"] ?? "") { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test("the panel lists the note's own keys, typed, after the built-ins")
    func rows() async throws {
        let (vm, _) = try await Self.open()
        let user = try #require(vm.panelPropRows.first { $0.key == "cliente" })
        #expect(!user.builtin && user.desc.type == .text)
        #expect(vm.panelGridRows.last?.key == "cliente")
        #expect(vm.panelPropRows.first?.key == "status")
    }

    @Test("Enter edits, a adds, d d removes on a property row")
    func keys() async throws {
        let (vm, mem) = try await Self.open()
        // the line, then Enter opens the grid on its first row (§11.1)
        #expect(vm.panelCurrentRow == .props)
        vm.handleKey("<CR>")
        #expect(vm.panelPropsOpen && vm.panelCurrentRow == .field(0))
        #expect(vm.resolve("<CR>")?.command == "prop.edit")
        vm.handleKey("<CR>")
        #expect(vm.propEdit == .edit("status"))
        vm.endPropEdit()
        vm.handleKey("a")
        #expect(vm.propEdit == .add)
        vm.propAddKey("lumi_x")
        #expect(vm.propEdit == .add)   // refused: lumi's namespace
        vm.propAddKey("cliente")
        #expect(vm.propEdit == .edit("cliente"))
        // a user key writes through note.meta.set
        vm.writePanelProp(vm.panelPropRow("cliente"), .text("Beta"))
        try await Self.waitText(mem) { $0.contains("cliente: Beta") }
        #expect(mem.texts["Issues/LUMI-271.md"]?.contains("cliente: Beta") == true)
        // d d on priority (a built-in that can be unset)
        vm.handleKey("g"); vm.handleKey("g")
        for _ in 0..<5 where vm.panelPropUnderCursor?.key != "priority" { vm.handleKey("j") }
        #expect(vm.panelPropUnderCursor?.key == "priority")
        vm.handleKey("d")
        vm.handleKey("d")
        try await Self.waitText(mem) { !$0.contains("priority:") }
        #expect(mem.texts["Issues/LUMI-271.md"]?.contains("priority:") == false)
    }

    @Test("a new key with a date name gets the date editor; a typed date writes YYYY-MM-DD")
    func newDateKey() async throws {
        let (vm, mem) = try await Self.open()
        let row = vm.panelPropRow("scheduled")
        #expect(row.desc.type == .date && !row.builtin)
        let v = try #require(Props.parseDateInput("amanhã", today: "2026-12-08"))
        vm.writePanelProp(row, .text(v))
        try await Self.waitText(mem) { $0.contains("scheduled: 2026-12-09") }
        #expect(mem.texts["Issues/LUMI-271.md"]?.contains("scheduled: 2026-12-09") == true)
    }
}
