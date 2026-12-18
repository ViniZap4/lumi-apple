import Foundation
import Testing
@testable import LumiKit

/// v0.4.8 crash (P2FlowBoard.step): leaving the Quadro emptied the
/// columns but kept the steps, and the board's last render indexed a
/// column that was gone. Steps must never name a missing column.
@MainActor
@Suite("Projects v2 Quadro — steps follow columns")
struct P2BoardStepsSyncTests {
    func valid(_ vm: P2ViewModel) -> Bool {
        vm.steps.allSatisfy { $0.stages.allSatisfy { vm.columns.indices.contains($0) } }
    }

    @Test("every view switch keeps each step's stages inside the columns")
    func viewSwitches() async throws {
        let vm = try await P2BoardNavTests.board()
        #expect(!vm.steps.isEmpty)
        #expect(valid(vm))
        for v in [P2ViewID.list, .board, .tree, .board, .cycle, .board, .roadmap, .reports] {
            vm.setView(v)
            #expect(valid(vm), "after switching to \(v)")
        }
        vm.setView(.list)
        #expect(vm.steps.isEmpty, "no columns, no steps")
    }

    /// Crash 2026-12-18: the board resolves a step's stages by value.
    @Test("a step resolves only the stages the columns still hold, each with its column")
    func resolved() {
        let a = P2Column(id: "review", label: "Revisão", category: "active", rows: [], collapsed: false)
        let b = P2Column(id: "rejected", label: "Reprovado", category: "active", rows: [], collapsed: false)
        let step = P2FlowStep(id: "review", stages: [0, 1])
        #expect(step.resolved(in: [a, b]).map(\.column.id) == ["review", "rejected"])
        // the columns shrank under a step built for two: no trap, one stage
        #expect(step.resolved(in: [a]).map(\.index) == [0])
        #expect(step.resolved(in: []).isEmpty)
    }

}
