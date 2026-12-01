import Foundation
import Testing
@testable import LumiKit

@Suite("Table ops planner")
struct TableOpsTests {
    /// Apply a plan; also checks the planner contract: disjoint edits in
    /// original coordinates = the same sequential list, and the inverse
    /// restores the text.
    private func run(_ text: String, _ op: TableOp, at offset: Int? = nil, file: String = #fileID, line: Int = #line) -> (String, TablePlan)? {
        let anchor = offset ?? (text as NSString).range(of: "|").location
        guard let t = TableOps.table(in: text, containing: anchor),
              let plan = TableOps.plan(op, table: t, in: text) else { return nil }
        let sequential = TextEdit.apply(plan.edits, to: text)
        #expect(RangedEdits.isDisjoint(plan.edits))
        #expect(RangedEdits.apply(plan.edits, to: text) == sequential)
        #expect(TextEdit.apply(plan.inverse, to: sequential) == text)
        return (sequential, plan)
    }

    private let simple = """
    # Title

    | Name | Qty |
    |---|--:|
    | maçã | 10 |
    | banana | 2 |

    after
    """

    // MARK: Parsing

    @Test func parsesCellsAndAlignment() throws {
        let t = try #require(TableOps.tables(in: simple).first)
        #expect(t.columnCount == 2)
        #expect(t.rowCount == 3)
        #expect(t.grid == [["Name", "Qty"], ["maçã", "10"], ["banana", "2"]])
        #expect(t.alignments == [.none, .right])
        let ns = simple as NSString
        #expect(ns.substring(with: t.body[1].cells[0].range) == "banana")
        #expect(ns.substring(with: t.range).hasPrefix("| Name"))
        #expect(ns.substring(with: t.range).hasSuffix("| 2 |"))
    }

    @Test func escapedPipesAndCodeSpans() throws {
        let text = "| a | b |\n| - | - |\n| x \\| y | `c\\|d` |\n"
        let t = try #require(TableOps.tables(in: text).first)
        #expect(t.grid[1] == ["x \\| y", "`c\\|d`"])
        // A bare pipe inside a code span splits, like cmark-gfm.
        let t2 = try #require(TableOps.tables(in: "| a | b |\n|---|---|\n| `x|y` |\n").first)
        #expect(t2.body[0].cells.map(\.text) == ["`x", "y`"])
    }

    @Test func noPipesAtEdgesAndShortRows() throws {
        let text = "a | b | c\n--|:-:|--\n1 | 2\n"
        let t = try #require(TableOps.tables(in: text).first)
        #expect(t.columnCount == 3)
        #expect(t.alignments == [.none, .center, .none])
        #expect(t.grid[1] == ["1", "2", ""])
    }

    @Test func skipsNestedAndFencedTables() {
        #expect(TableOps.tables(in: "- item\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n").isEmpty)
        #expect(TableOps.tables(in: "> | a | b |\n> |---|---|\n").isEmpty)
        #expect(TableOps.tables(in: "- item\n| a | b |\n|---|---|\n").isEmpty)
        #expect(TableOps.tables(in: "```\n| a | b |\n|---|---|\n```\n").isEmpty)
        #expect(TableOps.tables(in: "    | a | b |\n    |---|---|\n").isEmpty)
        // Header and delimiter must agree on the cell count.
        #expect(TableOps.tables(in: "| a | b |\n|---|\n").isEmpty)
    }

    @Test func positionsAndAnchors() throws {
        let ns = simple as NSString
        let banana = ns.range(of: "banana").location
        let t = try #require(TableOps.table(in: simple, containing: banana + 2))
        #expect(t.position(at: banana + 2) == TablePosition(row: 2, col: 0))
        #expect(t.position(at: ns.range(of: "--:").location) == TablePosition(row: 0, col: 1))
        #expect(TableOps.table(in: simple, containing: ns.range(of: "after").location) == nil)
        #expect(TableOps.table(in: simple, anchor: .ordinal(0)) == t)
        #expect(TableOps.table(in: simple, anchor: .ordinal(1)) == nil)
    }

    @Test func requestRefusesAMovedHeader() {
        let req = TableRequest(anchor: .ordinal(0), expectedHeader: ["Name", "Other"], op: .format(.init(row: 0, col: 0)))
        #expect(TableOps.plan(req, in: simple) == nil)
        let ok = TableRequest(anchor: .ordinal(0), expectedHeader: ["Name", "Qty"], op: .format(.init(row: 0, col: 0)))
        #expect(TableOps.plan(ok, in: simple) != nil)
    }

    // MARK: Format

    @Test func formatAlignsAndIsIdempotent() throws {
        let (out, _) = try #require(run(simple, .format(.init(row: 0, col: 0))))
        #expect(out.contains("""
        | Name   | Qty |
        | ------ | --: |
        | maçã   | 10  |
        | banana | 2   |
        """))
        #expect(out.hasPrefix("# Title\n\n"))
        #expect(out.hasSuffix("\n\nafter"))
        // Already formatted: nothing to do.
        #expect(run(out, .format(.init(row: 0, col: 0))) == nil)
    }

    @Test func formatIsMinimalPerLine() throws {
        let text = "| a   | b |\n| --- | --- |\n| xx  | y |\n| zzzz | w |\n"
        let (out, plan) = try #require(run(text, .format(.init(row: 0, col: 0))))
        #expect(out == "| a    | b   |\n| ---- | --- |\n| xx   | y   |\n| zzzz | w   |\n")
        // Only padding changes: every hunk inserts or removes blanks /
        // dashes, never rewrites a cell's text.
        for e in plan.edits {
            let removed = (text as NSString).substring(with: e.range)
            #expect(removed.allSatisfy { $0 == " " || $0 == "-" })
            #expect(e.replacement.allSatisfy { $0 == " " || $0 == "-" })
        }
    }

    @Test func displayWidthCountsWideAsTwo() throws {
        #expect(TableOps.displayWidth("abc") == 3)
        #expect(TableOps.displayWidth("日本") == 4)
        #expect(TableOps.displayWidth("👍") == 2)
        #expect(TableOps.displayWidth("é") == 1)
        #expect(TableOps.displayWidth("e\u{301}") == 1)
        let (out, _) = try #require(run("| 日本 | a |\n|---|---|\n| x | b |\n", .format(.init(row: 0, col: 0))))
        #expect(out == "| 日本 | a   |\n| ---- | --- |\n| x    | b   |\n")
    }

    @Test func formatKeepsEscapesAndExtraCells() throws {
        let (out, _) = try #require(run("| a | b |\n|---|---|\n| x \\| y | 2 | extra |\n", .format(.init(row: 0, col: 0))))
        #expect(out == "| a      | b   |\n| ------ | --- |\n| x \\| y | 2   | extra |\n")
    }

    @Test func formatAddsMissingPipesAndCells() throws {
        let (out, _) = try #require(run("a | b\n--|--\n1 |\n", .format(.init(row: 0, col: 0))))
        #expect(out == "| a   | b   |\n| --- | --- |\n| 1   |     |\n")
    }

    @Test func formatAtEndOfDocumentWithoutNewline() throws {
        let (out, _) = try #require(run("| a | b |\n|-|-|\n| 1 | 2 |", .format(.init(row: 0, col: 0))))
        #expect(out == "| a   | b   |\n| --- | --- |\n| 1   | 2   |")
    }

    // MARK: Navigation

    private let formatted = "| a   | b   |\n| --- | --- |\n| 1   | 2   |\n"

    @Test func tabMovesToTheNextCellWithoutEdits() throws {
        let one = (formatted as NSString).range(of: "1").location
        let (out, plan) = try #require(run(formatted, .navigate(from: .init(row: 1, col: 0), .next), at: one))
        #expect(out == formatted)
        #expect(plan.edits.isEmpty)
        #expect(plan.cursor == TablePosition(row: 1, col: 1))
        #expect(plan.caret == (formatted as NSString).range(of: "2").location)
    }

    @Test func tabWrapsToTheNextRowAndAppendsAtTheEnd() throws {
        let (_, wrap) = try #require(run(formatted, .navigate(from: .init(row: 0, col: 1), .next)))
        #expect(wrap.cursor == TablePosition(row: 1, col: 0))
        let (out, plan) = try #require(run(formatted, .navigate(from: .init(row: 1, col: 1), .next)))
        #expect(out == formatted + "|     |     |\n".replacingOccurrences(of: "|     |     |", with: "|     |     |"))
        #expect(plan.cursor == TablePosition(row: 2, col: 0))
        // The caret lands inside the new row's first cell.
        let ns = out as NSString
        let lastLine = ns.range(of: "|     |     |")
        #expect(plan.caret == lastLine.location + 2)
        // One insertion hunk at the end of the last row.
        #expect(plan.edits.count == 1)
        #expect(plan.edits[0].length == 0)
    }

    @Test func shiftTabAndEnter() throws {
        let (_, back) = try #require(run(formatted, .navigate(from: .init(row: 1, col: 0), .previous)))
        #expect(back.cursor == TablePosition(row: 0, col: 1))
        let (_, first) = try #require(run(formatted, .navigate(from: .init(row: 0, col: 0), .previous)))
        #expect(first.cursor == TablePosition(row: 0, col: 0))
        let (_, down) = try #require(run(formatted, .navigate(from: .init(row: 0, col: 1), .down)))
        #expect(down.cursor == TablePosition(row: 1, col: 1))
        let (out, append) = try #require(run(formatted, .navigate(from: .init(row: 1, col: 1), .down)))
        #expect(append.cursor == TablePosition(row: 2, col: 1))
        #expect(out.hasSuffix("| 1   | 2   |\n|     |     |\n"))
    }

    @Test func navigationRealignsInTheSameEdit() throws {
        let text = "| a | b |\n|---|---|\n| long cell | 2 |\n"
        let (out, plan) = try #require(run(text, .navigate(from: .init(row: 1, col: 0), .next)))
        #expect(out == "| a         | b   |\n| --------- | --- |\n| long cell | 2   |\n")
        #expect(plan.caret == (out as NSString).range(of: "2").location)
    }

    // MARK: Cells

    @Test func setCellIsOneMinimalEdit() throws {
        let one = (formatted as NSString).range(of: "1").location
        let (out, plan) = try #require(run(formatted, .setCell(.init(row: 1, col: 0), "12"), at: one))
        #expect(out == "| a   | b   |\n| --- | --- |\n| 12   | 2   |\n")
        #expect(plan.edits == [TextEdit(location: one + 1, length: 0, replacement: "2")])
    }

    @Test func setCellEscapesPipesAndTrims() throws {
        let (out, _) = try #require(run(formatted, .setCell(.init(row: 1, col: 1), " a|b \\| c ")))
        #expect(out.contains("| a\\|b \\| c   |"))
        #expect(TableOps.escapeCell("x\ny") == "x y")
        #expect(TableOps.escapeCell("a\\|b") == "a\\|b")
        // Trailing blank while typing: no edit.
        #expect(run(formatted, .setCell(.init(row: 1, col: 0), "1 ")) == nil)
    }

    @Test func setCellInEmptyAndMissingCells() throws {
        let empty = "| a | b |\n|---|---|\n|   |   |\n"
        let (out, _) = try #require(run(empty, .setCell(.init(row: 1, col: 1), "z")))
        #expect(out == "| a | b |\n|---|---|\n|   | z  |\n")
        let short = "| a | b |\n|---|---|\n| 1 |\n"
        let (out2, _) = try #require(run(short, .setCell(.init(row: 1, col: 1), "z")))
        #expect(out2.hasSuffix("| 1   | z   |\n"))
        #expect(out2.hasPrefix("| a | b |\n|---|---|\n"))
    }

    // MARK: Rows

    @Test func addRows() throws {
        let (below, p1) = try #require(run(formatted, .addRow(at: 1, .below)))
        #expect(below == formatted + "|     |     |\n")
        #expect(p1.cursor == TablePosition(row: 2, col: 0))
        let (above, p2) = try #require(run(formatted, .addRow(at: 1, .above)))
        #expect(above == "| a   | b   |\n| --- | --- |\n|     |     |\n| 1   | 2   |\n")
        #expect(p2.cursor == TablePosition(row: 1, col: 0))
        // On the header both mean "the new first body row".
        let (onHeader, _) = try #require(run(formatted, .addRow(at: 0, .above)))
        #expect(onHeader == above)
    }

    private let three = "| k   | v   |\n| --- | --- |\n| 1   | x   |\n| 2   | y   |\n| 3   | z   |\n"

    @Test func deleteRows() throws {
        let (out, plan) = try #require(run(three, .deleteRow(2)))
        #expect(out == "| k   | v   |\n| --- | --- |\n| 1   | x   |\n| 3   | z   |\n")
        #expect(plan.edits.count == 1)
        #expect(run(three, .deleteRow(0)) == nil)
        let (last, _) = try #require(run("| k | v |\n|---|---|\n| 1 | x |", .deleteRow(1)))
        #expect(last == "| k   | v   |\n| --- | --- |")
    }

    @Test func duplicateAndMoveRows() throws {
        let (dup, d) = try #require(run(three, .duplicateRow(1)))
        #expect(dup == "| k   | v   |\n| --- | --- |\n| 1   | x   |\n| 1   | x   |\n| 2   | y   |\n| 3   | z   |\n")
        #expect(d.cursor.row == 2)
        let (down, m) = try #require(run(three, .moveRow(1, .down)))
        #expect(down == "| k   | v   |\n| --- | --- |\n| 2   | y   |\n| 1   | x   |\n| 3   | z   |\n")
        #expect(m.cursor.row == 2)
        #expect(run(three, .moveRow(1, .up)) == nil)
        #expect(run(three, .moveRow(3, .down)) == nil)
        #expect(run(three, .moveRow(0, .down)) == nil)
        // A move touches only the moved line (delete + insert).
        #expect(m.edits.count == 2)
    }

    // MARK: Columns

    @Test func addDeleteMoveColumns() throws {
        let (right, r) = try #require(run(formatted, .addColumn(at: 0, .right)))
        #expect(right == "| a   |     | b   |\n| --- | --- | --- |\n| 1   |     | 2   |\n")
        #expect(r.cursor == TablePosition(row: 0, col: 1))
        let (left, _) = try #require(run(formatted, .addColumn(at: 0, .left)))
        #expect(left == "|     | a   | b   |\n| --- | --- | --- |\n|     | 1   | 2   |\n")
        let (del, _) = try #require(run(formatted, .deleteColumn(0)))
        #expect(del == "| b   |\n| --- |\n| 2   |\n")
        #expect(run("| a |\n|---|\n| 1 |\n", .deleteColumn(0)) == nil)
        let (moved, mv) = try #require(run("| a | b |\n|:--|--:|\n| 1 | 2 |\n", .moveColumn(0, .right)))
        #expect(moved == "| b   | a   |\n| --: | :-- |\n| 2   | 1   |\n")
        #expect(mv.cursor.col == 1)
        #expect(run(formatted, .moveColumn(1, .right)) == nil)
    }

    @Test func columnInsertIsAPerLineInsert() throws {
        let (_, plan) = try #require(run(formatted, .addColumn(at: 0, .right)))
        // One pure insertion per line, nothing else rewritten.
        #expect(plan.edits.count == 3)
        #expect(plan.edits.allSatisfy { $0.length == 0 })
    }

    // MARK: Alignment

    @Test func alignRewritesOnlyTheDelimiterCell() throws {
        let (c, plan) = try #require(run(formatted, .align(column: 1, .center)))
        #expect(c == "| a   | b   |\n| --- | :-: |\n| 1   | 2   |\n")
        #expect(plan.edits.count == 1)
        let ns = formatted as NSString
        let delimCell = NSRange(location: ns.range(of: "| --- | ---").location + 8, length: 3)
        #expect(NSIntersectionRange(plan.edits[0].range, delimCell).length == plan.edits[0].length)
        let (r, _) = try #require(run(c, .align(column: 1, .right)))
        #expect(r.contains("| --- | --: |"))
        let (l, _) = try #require(run(r, .align(column: 1, .left)))
        #expect(l.contains("| --- | :-- |"))
        let (n, _) = try #require(run(l, .align(column: 1, .none)))
        #expect(n == formatted)
        #expect(run(formatted, .align(column: 0, .none)) == nil)
    }

    // MARK: Sorting

    @Test func sortsNumbersNumericallyEmptiesLast() throws {
        let text = "| n |\n|---|\n| 10 |\n|  |\n| 9 |\n| 1.234,5 |\n| 1,234.25 |\n| -3 |\n"
        let (asc, _) = try #require(run(text, .sort(column: 0, descending: false)))
        let t = try #require(TableOps.tables(in: asc).first)
        #expect(t.grid.dropFirst().map { $0[0] } == ["-3", "9", "10", "1,234.25", "1.234,5", ""])
        let (desc, _) = try #require(run(text, .sort(column: 0, descending: true)))
        let td = try #require(TableOps.tables(in: desc).first)
        #expect(td.grid.dropFirst().map { $0[0] } == ["1.234,5", "1,234.25", "10", "9", "-3", ""])
    }

    @Test func sortsTextWithPtBRCollationStably() throws {
        let text = "| nome | i |\n|---|---|\n| Óculos | 1 |\n| abacate | 2 |\n| item 10 | 3 |\n| item 2 | 4 |\n| Abacate | 5 |\n| zebra | 6 |\n"
        let (out, plan) = try #require(run(text, .sort(column: 0, descending: false)))
        let t = try #require(TableOps.tables(in: out).first)
        #expect(t.grid.dropFirst().map { $0[1] } == ["2", "5", "4", "3", "1", "6"])
        #expect(plan.cursor.col == 0)
        // Already sorted: format only, rows stay.
        let (again, _) = try #require(run(out, .sort(column: 0, descending: false)) ?? (out, plan))
        #expect(again == out)
    }

    @Test func numberParsing() {
        #expect(TableOps.number("1.234,5") == 1234.5)
        #expect(TableOps.number("1,234.5") == 1234.5)
        #expect(TableOps.number("3,14") == 3.14)
        #expect(TableOps.number("3.14") == 3.14)
        #expect(TableOps.number("1.500") == 1500)
        #expect(TableOps.number("abc") == nil)
        #expect(TableOps.number("12a") == nil)
    }

    // MARK: Hunk engine

    @Test func longestIncreasingKeepsOrder() {
        #expect(TableOps.longestIncreasing([(0, 0), (1, 1), (2, 3), (3, 2), (4, 4)]).count == 4)
    }

    @Test func peerEditsBetweenHunksSurvive() throws {
        // Re-aligning column 2 must not rewrite column 1's text, so a
        // peer's concurrent edit there survives the merge.
        let text = "| aaa | b |\n|---|---|\n| x | yyyyyy |\n"
        let (_, plan) = try #require(run(text, .format(.init(row: 0, col: 0))))
        let ns = text as NSString
        let x = ns.range(of: "| x").location + 2
        #expect(!plan.edits.contains { NSLocationInRange(x, $0.range) })
    }
    // MARK: Property check

    @Test func randomOpsKeepTheContract() throws {
        var rng = SplitMix(seed: 42)
        let words = ["a", "bb", "日本", "x \\| y", "`c`", "10", "1.234,5", "", "👍", "maçã"]
        for _ in 0..<300 {
            let cols = Int(rng.next() % 4) + 1
            let rows = Int(rng.next() % 4)
            func row() -> String {
                "|" + (0..<cols).map { _ in " " + words[Int(rng.next() % UInt64(words.count))] + String(repeating: " ", count: Int(rng.next() % 3)) }
                    .joined(separator: "|") + "|"
            }
            var lines = [row(), "|" + Array(repeating: "---", count: cols).joined(separator: "|") + "|"]
            for _ in 0..<rows { lines.append(row()) }
            let text = "intro\n\n" + lines.joined(separator: "\n") + (rng.next() % 2 == 0 ? "\n\ntail" : "")
            let t = try #require(TableOps.tables(in: text).first)
            let r = Int(rng.next() % UInt64(t.rowCount)), c = Int(rng.next() % UInt64(cols))
            let ops: [TableOp] = [
                .format(.init(row: r, col: c)), .navigate(from: .init(row: r, col: c), .next),
                .navigate(from: .init(row: r, col: c), .previous), .navigate(from: .init(row: r, col: c), .down),
                .addRow(at: r, .above), .addRow(at: r, .below), .deleteRow(r), .duplicateRow(r),
                .moveRow(r, .up), .moveRow(r, .down), .addColumn(at: c, .left), .addColumn(at: c, .right),
                .deleteColumn(c), .moveColumn(c, .left), .moveColumn(c, .right), .align(column: c, .center),
                .sort(column: c, descending: rng.next() % 2 == 0), .setCell(.init(row: r, col: c), "new|cell"),
            ]
            let op = ops[Int(rng.next() % UInt64(ops.count))]
            guard let plan = TableOps.plan(op, table: t, in: text) else { continue }
            let out = TextEdit.apply(plan.edits, to: text)
            #expect(RangedEdits.isDisjoint(plan.edits))
            #expect(RangedEdits.apply(plan.edits, to: text) == out)
            #expect(TextEdit.apply(plan.inverse, to: out) == text)
            #expect(out.hasPrefix("intro\n\n|"))
            let nt = try #require(TableOps.tables(in: out).first, "\(op) broke the table:\n\(out)")
            #expect(nt.cell(plan.cursor) != nil)
            // Nothing outside the table moves.
            #expect(plan.edits.allSatisfy { $0.location >= t.range.location && $0.location + $0.length <= t.range.location + t.range.length + 1 })
        }
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
