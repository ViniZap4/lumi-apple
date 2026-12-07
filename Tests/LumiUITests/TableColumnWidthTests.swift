#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-206: table columns are sized by content, not equal shares.
@Suite("Table column widths", .serialized)
@MainActor
struct TableColumnWidthTests {
    static let em: CGFloat = 16

    static func table(_ md: String) throws -> MarkdownTable {
        let doc = MarkdownParser.parse(md)
        for b in doc.blocks { if case let .table(t) = b { return t } }
        throw NSError(domain: "no table", code: 1)
    }

    static let issues = """
    | Chave | Título | Prioridade |
    |:--|:--|:--|
    | LUMI-214 | Explorer lento ao mover j/k em uma pasta com muitas notas, precisa de debounce e menos recomputação | alta |
    | LUMI-198 | Configurações do Mac quebradas em janelas estreitas, a barra lateral é cortada | média |
    """

    @Test("short columns keep their content width, the long title takes the rest")
    func contentSized() throws {
        let t = try Self.table(Self.issues)
        let w = TableLayout.columnWidths(for: t, available: 640, em: Self.em)
        #expect(w.count == 3)
        // Old behaviour: three equal columns of (640-2)/3 = 212.
        #expect(w[0] < 130, "key column \(w[0])")
        #expect(w[2] < 130, "priority column \(w[2])")
        #expect(w[1] > 320, "title column \(w[1])")
        #expect(abs(w.reduce(0, +) - 638) < 1)
        // The key never wraps: "LUMI-214" fits on one line.
        let key = ("LUMI-214" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 0.92 * Self.em)]).width
        #expect(w[0] > key)
    }

    @Test("everything fits: the widest column takes the surplus")
    func surplus() {
        let w = TableLayout.columnWidths(natural: [60, 200, 50], minimum: [60, 40, 50], available: 600, shortCap: 200)
        #expect(w[0] == 60 && w[2] == 50)
        #expect(w[1] == 490)
    }

    @Test("minimums that do not fit: the grid is wider than available, nothing wraps mid-word")
    func scrolls() {
        let w = TableLayout.columnWidths(natural: [100, 400, 400], minimum: [100, 150, 150], available: 300, shortCap: 120)
        #expect(w == [100, 150, 150])
        #expect(w.reduce(0, +) > 300)
    }

    @Test("a wide table shares the room by how much each long column wants")
    func shares() {
        let w = TableLayout.columnWidths(natural: [80, 300, 600], minimum: [80, 100, 100], available: 700, shortCap: 120)
        #expect(w[0] == 80)
        #expect(abs(w.reduce(0, +) - 700) < 0.5)
        #expect(w[2] > w[1])
    }
}
#endif
