import Foundation
import Testing
@testable import LumiKit

/// One status bar (owner 2026-12-18): the project view hands its keys to
/// the shell's legend instead of drawing a second hint row.
@MainActor
@Suite("Projects v2: the view's keys go to the one status bar")
struct P2LegendTests {
    @Test("Quadro: the view's own keys, then ? keys")
    func board() async throws {
        let vm = try await P2BoardNavTests.board()
        let keys = vm.legendItems.map(\.keys)
        #expect(keys.first == "h l")
        #expect(keys.contains("/"))
        #expect(keys.last == "?")
    }

    @Test("merged: context keys first, global keys after, no key twice")
    func merged() {
        let ctx = [LegendItem("h l", "coluna"), LegendItem("?", "teclas")]
        let global = [LegendItem("-", "explorador"), LegendItem("?", "ajuda"), LegendItem("f", "dicas")]
        let m = CommandLegend.merged(context: ctx, global: global)
        #expect(m.map(\.keys) == ["h l", "?", "-", "f"])
        #expect(m[1].label == "teclas")
    }
}
