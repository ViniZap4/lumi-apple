#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// SPEC-NAVEGACAO-PROJETOS N3, offscreen (no window shown, nothing takes
/// focus), Reduce Motion on: Ciclo (ruler, Backlog │ cycle, capacity and
/// burndown), the cycle picker, the carry prompt and Relatórios.
@Suite("Projects v2 N3 Ciclo and Relatórios (offscreen)", .serialized)
@MainActor
struct P2CycleRenderTests {
    static func model() async throws -> P2ViewModel {
        var texts = P2ProjectRenderTests.texts()
        texts["Ciclos/2026-11 sem 4.md"] = "---\nlumi: cycle\ntitle: 2026-11 sem 4\nstart: 2026-11-24\nend: 2026-11-30\nstatus: closed\n---\n"
        texts["Ciclos/2026-12 sem 2.md"] = "---\nlumi: cycle\ntitle: 2026-12 sem 2\nstart: 2026-12-08\nend: 2026-12-14\n---\n"
        let yaml = try String(contentsOf: P2ProjectRenderTests.dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/lumi-apple.md", config: cfg)
        vm.onceStore = nil
        await vm.reload()
        return vm
    }

    @Test("Ciclo: ruler, two columns, the picker and the carry prompt; Relatórios charts and table")
    func ciclo() async throws {
        let vm = try await Self.model()
        let bag = HintTargetsRenderTests.Bag()
        let h = P2RoadmapRenderTests.host(vm, bag: bag)
        let win = P2RoadmapRenderTests.window(h)
        _ = win
        vm.setView(.cycle)
        await vm.loadCycles()
        #expect(vm.columns.count == 2 && vm.cyc.report != nil)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n3-ciclo")
        let id = ObjectIdentifier(vm).hashValue
        #expect(bag.actions["p2.\(id).cycles"] != nil, "f reaches the picker")
        vm.handleKey("c")
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n3-picker")
        vm.handleKey("<Esc>")
        vm.handleKey("X")
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n3-carry")
        vm.handleKey("<Esc>")
        vm.setView(.reports)
        await vm.loadCycles()
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n3-reports-velocity")
        vm.handleKey("l")
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n3-reports-burndown")
        vm.handleKey("t")
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n3-reports-table")
    }
}
#endif
