import Foundation
import Testing
@testable import LumiKit

/// Wave N3 of SPEC-NAVEGACAO-PROJETOS on the Mac's view model: Ciclo (§6:
/// the ruler's cycles from `cycle.summary`, Backlog │ the viewed cycle,
/// the jumps, the picker, `L` / `H`, `C` `S` `X` with `carried`) and
/// Relatórios over `cycle.report` (§6.1.1).
@MainActor
@Suite("Projects v2 navigation N3 (Ciclo and Relatórios)")
struct P2NavN3Tests {
    static let scope = "Projetos/lumi-apple.md"
    static let active = "Ciclos/2026-12 sem 1.md"
    static let old = "Ciclos/2026-11 sem 4.md"
    static let next = "Ciclos/2026-12 sem 2.md"
    static let inCycle = "Issues/LUMI-13 S1 Um modelo por cliente.md"

    /// The p2book fixture plus a closed cycle before the active one and a
    /// planned one after it.
    static func model() async throws -> (P2ViewModel, MemoryProjectBackend) {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LumiUITests/Fixtures/p2book")
        let yaml = try String(contentsOf: dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        var texts: [String: String] = [:]
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "md" else { continue }
            texts[String(u.path.dropFirst(dir.path.count + 1))] = try? String(contentsOf: u, encoding: .utf8)
        }
        texts[old] = "---\nlumi: cycle\ntitle: 2026-11 sem 4\nstart: 2026-11-24\nend: 2026-11-30\nstatus: closed\n---\n"
        texts[next] = "---\nlumi: cycle\ntitle: 2026-12 sem 2\nstart: 2026-12-08\nend: 2026-12-14\n---\n"
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: scope, config: cfg)
        vm.onceStore = nil
        await vm.reload()
        return (vm, mem)
    }

    static func ciclo() async throws -> (P2ViewModel, MemoryProjectBackend) {
        let (vm, mem) = try await model()
        vm.setView(.cycle)
        await vm.loadCycles()
        return (vm, mem)
    }

    @Test("Ciclo is a body now: the summary orders the cycles and views the active one")
    func opens() async throws {
        let (vm, _) = try await Self.ciclo()
        #expect(!vm.soonBody)
        #expect(vm.cyc.cycles.map(\.path) == [Self.old, Self.active, Self.next])
        #expect(vm.cyc.viewed == Self.active)
        #expect(vm.columns.map(\.id) == [P2ViewModel.backlogColumn, P2ViewModel.cycleColumn])
        #expect(vm.columns[1].rows.contains { $0.path == Self.inCycle })
        #expect(vm.columns[0].rows.allSatisfy { ($0.cycle ?? "").isEmpty })
        // the report reads the project's points (§6.1.1)
        let r = try #require(vm.cyc.report)
        #expect(r.path == Self.active && r.capacity == 16 && r.burndown.count >= 2)
    }

    @Test("]c / [c step the viewed cycle; the edges refuse with a notice")
    func steps() async throws {
        let (vm, _) = try await Self.ciclo()
        vm.handleKey("]")
        vm.handleKey("c")
        #expect(vm.cyc.viewed == Self.next)
        let shake = vm.refusal.body
        vm.handleKey("]")
        vm.handleKey("c")
        #expect(vm.cyc.viewed == Self.next && vm.refusal.body == shake + 1)
        vm.handleKey("[")
        vm.handleKey("C")
        #expect(vm.cyc.viewed == Self.old, "[C moves six, clamped to the first")
    }

    @Test("c opens the picker; a query and Enter view that cycle; Esc closes")
    func picker() async throws {
        let (vm, _) = try await Self.ciclo()
        vm.handleKey("c")
        #expect(vm.cyc.picker != nil)
        #expect(vm.cyc.picker?.cursor == Self.active)
        for ch in "sem 4" { vm.handleKey(String(ch), text: String(ch)) }
        #expect(vm.cyc.picker?.cursor == Self.old)
        vm.handleKey("<CR>")
        #expect(vm.cyc.picker == nil && vm.cyc.viewed == Self.old)
        vm.handleKey("c")
        vm.handleKey("<Esc>")
        #expect(vm.cyc.picker == nil)
    }

    @Test("L plans the backlog issue into the viewed cycle; H returns it; the edges refuse")
    func plan() async throws {
        let (vm, mem) = try await Self.ciclo()
        let issue = try #require(vm.columns[0].rows.first?.path)
        vm.click(issue)
        #expect(vm.boardCol == 0)
        vm.handleKey("L")
        try await waitFor { mem.texts[issue]?.contains("cycle: \"Ciclos/2026-12 sem 1.md\"") == true }
        #expect(vm.columns[1].rows.contains { $0.path == issue })
        let shake = vm.refusal.body
        vm.handleKey("L")
        #expect(vm.refusal.body == shake + 1, "already in the cycle")
        vm.handleKey("H")
        try await waitFor { mem.texts[issue]?.contains("cycle:") == false }
        #expect(vm.columns[0].rows.contains { $0.path == issue })
    }

    @Test("L on a closed cycle refuses before any request")
    func planClosed() async throws {
        let (vm, mem) = try await Self.ciclo()
        vm.stepCycle(-1)
        #expect(vm.cyc.viewed == Self.old)
        let issue = try #require(vm.columns[0].rows.first?.path)
        vm.click(issue)
        let before = mem.texts[issue]
        let shake = vm.refusal.body
        vm.handleKey("L")
        #expect(vm.refusal.body == shake + 1 && mem.texts[issue] == before)
    }

    /// CRDT-adjacent write path: `cycle.close` moves the open issues and
    /// appends the closed cycle to their `carried` (SPEC-PROJECTS-V2).
    @Test("X asks where to carry; Enter on next moves the open issues and records carried")
    func closeCarries() async throws {
        let (vm, mem) = try await Self.ciclo()
        vm.handleKey("X")
        let p = try #require(vm.cyc.carry)
        #expect(p.cycle == Self.active && p.next == Self.next && p.cursor == 0)
        vm.handleKey("<CR>")
        try await waitFor { mem.texts[Self.active]?.contains("status: closed") == true }
        let t = try #require(mem.texts[Self.inCycle])
        // ref paths, never wikilinks (lumi writes no [[ ]])
        #expect(t.contains("cycle: \"Ciclos/2026-12 sem 2.md\""))
        #expect(t.contains("carried:\n  - \"Ciclos/2026-12 sem 1.md\""))
    }

    @Test("X then backlog clears the cycle and records carried")
    func closeToBacklog() async throws {
        let (vm, mem) = try await Self.ciclo()
        vm.handleKey("X")
        vm.handleKey("j")
        #expect(vm.cyc.carry?.cursor == 1)
        vm.handleKey("<CR>")
        try await waitFor { mem.texts[Self.active]?.contains("status: closed") == true }
        let t = try #require(mem.texts[Self.inCycle])
        #expect(!t.contains("cycle:") && t.contains("carried:"))
    }

    @Test("S starts a planned cycle; on the active one it refuses")
    func start() async throws {
        let (vm, mem) = try await Self.ciclo()
        let shake = vm.refusal.body
        vm.handleKey("S")
        #expect(vm.refusal.body == shake + 1)
        vm.stepCycle(1)
        vm.handleKey("S")
        try await waitFor { mem.texts[Self.next]?.contains("status: active") == true }
    }

    @Test("C creates the next cycle after the last dated one and views it")
    func create() async throws {
        let (vm, mem) = try await Self.ciclo()
        let before = mem.texts.count
        vm.handleKey("C")
        try await waitFor { mem.texts.count == before + 1 }
        let fresh = mem.texts.filter { $0.value.contains("lumi: cycle") && ![Self.old, Self.active, Self.next].contains($0.key) }
        let path = try #require(fresh.keys.first)
        // the numbers continue from the names; the dates follow the last cycle
        #expect(fresh[path]?.contains("2026-12 sem 3") == true)
        #expect(fresh[path]?.contains("start: 2026-12-15") == true && fresh[path]?.contains("end: 2026-12-21") == true)
        try await waitFor { vm.cyc.viewed == path }
    }

    @Test("a jump from another view opens Ciclo on that cycle")
    func jumpFromList() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.list)
        vm.handleKey("]")
        vm.handleKey("c")
        try await waitFor { vm.view == .cycle && vm.cyc.viewed == Self.next }
    }

    @Test("Relatórios: velocity from the summary, h / l step the charts, t reads a table")
    func reports() async throws {
        let (vm, _) = try await Self.model()
        vm.setView(.reports)
        await vm.loadCycles()
        #expect(vm.soonBody && vm.chart == .velocity)
        #expect(vm.velocity.bars.map(\.path) == [Self.old])
        let shake = vm.refusal.body
        vm.handleKey("h")
        #expect(vm.refusal.body == shake + 1)
        vm.handleKey("l")
        #expect(vm.chart == .burndown)
        vm.handleKey("t")
        #expect(vm.cyc.table)
    }

    func waitFor(_ cond: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if cond() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition never held")
    }
}
