import Foundation
import Testing
@testable import LumiKit

/// LUMI-166: the backlog column folds back like on the web (strip or
/// header click toggles), and a `/` filter still opens it on matches.
/// LUMI-221: h/l return to each column's last focused card (by path) over
/// several columns, after a reorder and after a card changes column.
@MainActor
@Suite("Projects v2 Quadro — backlog toggle and per-column memory")
struct P2BoardCollapseMemoryTests {
    static func board() async throws -> P2ViewModel { try await P2BoardNavTests.board() }

    func backlogIndex(_ vm: P2ViewModel) -> Int? {
        vm.columns.firstIndex { $0.category == P2Category.backlog && !$0.rows.isEmpty }
    }

    /// h/l until the board sits on column `c`.
    func go(_ vm: P2ViewModel, to c: Int) {
        for _ in 0..<(vm.columns.count * 2) where vm.boardCol != c {
            _ = vm.handleKey(vm.boardCol < c ? "l" : "h")
        }
    }

    @Test("a click toggles the backlog: open, then folded again; the cursor leaves the folded column")
    func toggle() async throws {
        let vm = try await Self.board()
        let b = try #require(backlogIndex(vm))
        #expect(vm.columns[b].collapsed)
        #expect(vm.columns[b].collapsible)
        vm.toggleBacklogColumn()
        #expect(!vm.columns[b].collapsed, "the strip opens the column")
        vm.click(vm.columns[b].rows[0].path)
        #expect(vm.boardCol == b)
        vm.toggleBacklogColumn()
        #expect(vm.columns[b].collapsed, "the header folds it back (web parity)")
        let p = try #require(vm.cursorPath)
        let at = try #require(vm.locate(p))
        #expect(!vm.columns[at.col].collapsed, "the cursor is not left on a hidden card")
        #expect(vm.boardCol == at.col)
        vm.toggleBacklogColumn()
        #expect(!vm.columns[b].collapsed)
        // Only backlog columns fold.
        #expect(vm.columns.filter(\.collapsible).allSatisfy { $0.category == P2Category.backlog })
    }

    @Test("while a / filter matches, the backlog stays open whatever the toggle says")
    func filterKeepsOpen() async throws {
        let vm = try await Self.board()
        let b = try #require(backlogIndex(vm))
        let title = vm.columns[b].rows[0].title
        vm.query = title
        vm.rebuild()
        let fb = try #require(vm.columns.firstIndex { $0.category == P2Category.backlog })
        #expect(!vm.columns[fb].collapsed)
        vm.toggleBacklogColumn()
        #expect(!vm.columns[fb].collapsed)
        vm.toggleBacklogColumn()
        #expect(!vm.columns[fb].collapsed, "matches stay reachable (LUMI-166)")
        vm.query = ""
        vm.rebuild()
        #expect(vm.columns[fb].collapsed, "the toggle's own state comes back after the filter")
    }

    @Test("every column returns to its last focused card across several columns")
    func severalColumns() async throws {
        let vm = try await Self.board()
        vm.toggleBacklogColumn()
        let multi = vm.columns.indices.filter { vm.columns[$0].rows.count >= 2 }
        #expect(multi.count >= 2, "fixture needs two columns with two cards")
        // Focus the last card of each column (the 2nd, 3rd... not the index).
        var want: [String: String] = [:]
        for c in multi {
            go(vm, to: c)
            #expect(vm.boardCol == c)
            _ = vm.handleKey("G")
            want[vm.columns[c].id] = vm.cursorPath
        }
        // Walk the board back and forth: each column lands on its card.
        for c in multi.reversed() + multi {
            go(vm, to: c)
            #expect(vm.cursorPath == want[vm.columns[c].id], "column \(vm.columns[c].id)")
        }
    }

    @Test("memory follows the card after a reorder (J/K) and after a status move (H/L)")
    func afterMoves() async throws {
        let vm = try await Self.board()
        let multi = vm.columns.indices.filter { vm.columns[$0].rows.count >= 2 && !vm.columns[$0].collapsed }
        let a = try #require(multi.first), z = try #require(multi.last)
        #expect(a != z)
        // Reorder: focus a's 2nd card, move it up one place.
        go(vm, to: a)
        let picked = vm.columns[a].rows[1].path
        vm.click(picked)
        await vm.write([vm.call("issue.move", [("issue", .str(GS(picked))), ("before", .str(GS(vm.columns[a].rows[0].path)))])], "")
        let ai = try #require(vm.columns.firstIndex { $0.id == vm.columns[a].id })
        #expect(vm.columns[ai].rows.firstIndex { $0.path == picked } == 0, "reordered to the top")
        go(vm, to: z)
        go(vm, to: ai)
        #expect(vm.cursorPath == picked, "back on the same card at its new index")
        // Status move: the card goes to z's status; the cursor follows it.
        let zid = vm.columns[z].id
        let row = try #require(vm.row(picked))
        await vm.write(vm.moveStatusCalls([row], status: zid), "", select: picked)
        let zi = try #require(vm.columns.firstIndex { $0.id == zid })
        #expect(vm.boardCol == zi)
        go(vm, to: ai)
        #expect(vm.cursorPath != picked)
        go(vm, to: zi)
        #expect(vm.cursorPath == picked, "z's last focused card is the one that moved in")
    }
}
