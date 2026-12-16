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
}
