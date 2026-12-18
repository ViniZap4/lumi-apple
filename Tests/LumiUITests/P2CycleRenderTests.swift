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

    /// A book with `n` weekly cycles around the fixture's active one
    /// (2026-12 sem 1, holding three issues): closed before it, planned
    /// after; the closed ones carry delivered points so the ticks vary.
    static func model(cycles n: Int) async throws -> P2ViewModel {
        var texts = P2ProjectRenderTests.texts().filter { !$0.key.hasPrefix("Ciclos/") }
        let before = n == 2 ? 0 : (n * 5) / 6, cal = Calendar(identifier: .gregorian)
        let f = DateFormatter()
        f.calendar = cal; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        let start = f.date(from: "2026-12-01")!
        for k in 0..<n {
            let s = cal.date(byAdding: .day, value: 7 * (k - before), to: start)!
            let e = cal.date(byAdding: .day, value: 6, to: s)!
            let active = k == before
            let title = active ? "2026-12 sem 1" : "Sprint \(k + 1)"
            let status = active ? "active" : (k < before ? "closed" : "planned")
            texts["Ciclos/\(title).md"] = "---\nlumi: cycle\ntitle: \(title)\nstart: \(f.string(from: s))\nend: \(f.string(from: e))\nstatus: \(status)\ncapacity: 16\ngoal: Meta do ciclo \(k + 1)\n---\n"
            if k < before {
                // delivered points: a done issue closed inside the closed
                // cycle (without closed_at it would not count, and every
                // closed tick would read "under"); every fourth one misses
                let pts = [3, 8, 5, 13, 2, 8][k % 6]
                let closed = k % 4 == 3 ? "" : "closed_at: \(f.string(from: s))T12:00:00-03:00\n"
                texts["Issues/LUMI-\(500 + k) Feito \(k).md"] = "---\nlumi: issue\nkey: LUMI-\(500 + k)\ntitle: Feito \(k)\nstatus: done\n\(closed)est: \(pts)\nprojects: [\"[[lumi-apple]]\"]\ncycle: \"[[\(title)]]\"\n---\n"
            }
        }
        let yaml = try String(contentsOf: P2ProjectRenderTests.dir.appendingPathComponent(".lumi/book.yaml"), encoding: .utf8)
        let cfg = P2Config.parseYAML(yaml)
        let mem = MemoryProjectBackend(texts: texts, today: "2026-12-06")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/lumi-apple.md", config: cfg)
        vm.onceStore = nil
        await vm.reload()
        return vm
    }

    @Test("the ruler on its track for 2, 5 and 30 cycles (prototype ruler.js): labels in their slots, ticks, the viewed one washed",
          arguments: [2, 5, 30])
    func ruler(cycles n: Int) async throws {
        let vm = try await Self.model(cycles: n)
        let bag = HintTargetsRenderTests.Bag()
        let h = P2RoadmapRenderTests.host(vm, bag: bag, width: 1180)
        let win = P2RoadmapRenderTests.window(h)
        _ = win
        vm.setView(.cycle)
        await vm.loadCycles()
        #expect(vm.cyc.cycles.count == n)
        #expect(vm.viewedCycle?.state == "active")
        // the labelled window: every cycle up to five, else five
        let w = ProjNavCycles.window(n: n, viewed: vm.viewedIndex, labels: 5)
        #expect(w.map { $0.last - $0.first + 1 } == min(n, 5))
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "n3-ruler-\(n)")
    }
}
#endif
