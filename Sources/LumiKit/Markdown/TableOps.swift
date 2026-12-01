import Foundation

// GFM pipe tables as editable source: parse a table out of markdown
// text into a model that keeps every cell's UTF-16 span, and plan table
// operations (navigation, rows, columns, alignment, sorting, formatting,
// cell edits) as **minimal multi-hunk ranged edits** — never a whole
// rewrite (CRDT-CLIENT-PROTOCOL §3.2, lumi-ops/1 planner shape
// `plan(text, args) → {edits, inverse, result}`). Keys: SPEC-KEYMAP §4.2.
//
// Scope: top-level tables only. A table nested in a list or blockquote
// (any leading indentation on the header, or a `>` prefix) is not found,
// so callers fall back to plain source editing instead of risking a
// corrupt rewrite.
//
// Cells split on unescaped `|` exactly like cmark-gfm (a pipe inside a
// code span splits too unless written `\|`); escapes are kept verbatim.
// Text typed into a cell has its bare pipes escaped.

/// A cell of a source table.
public struct TableCellSource: Sendable, Hashable {
    /// Trimmed raw markdown of the cell (escapes kept).
    public var text: String
    /// UTF-16 range of `text` in the document. An empty cell is a
    /// zero-length range where typing goes (after one padding space).
    public var range: NSRange
    /// The whole slot between the two pipes (padding included).
    public var slot: NSRange
}

/// One line of a source table.
public struct TableSourceLine: Sendable, Hashable {
    /// The line without its newline.
    public var range: NSRange
    public var text: String
    public var cells: [TableCellSource]
}

/// A grid position: row 0 is the header, rows 1… are the body rows (the
/// delimiter row is not a grid row).
public struct TablePosition: Sendable, Hashable {
    public var row: Int
    public var col: Int
    public init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }
}

/// A GFM table as it sits in the source.
public struct TableModel: Sendable, Hashable {
    public var header: TableSourceLine
    public var delimiter: TableSourceLine
    public var body: [TableSourceLine]
    public var alignments: [MarkdownTableAlignment]

    /// From the header's first character to the last row's end (no
    /// trailing newline).
    public var range: NSRange {
        let end = (body.last ?? delimiter).range
        return NSRange(location: header.range.location, length: end.location + end.length - header.range.location)
    }

    public var columnCount: Int { header.cells.count }
    /// Grid rows: header + body.
    public var rowCount: Int { 1 + body.count }
    public var lines: [TableSourceLine] { [header, delimiter] + body }

    /// Grid row `r` (0 = header).
    public func line(row r: Int) -> TableSourceLine? {
        if r == 0 { return header }
        return r - 1 < body.count && r >= 1 ? body[r - 1] : nil
    }

    public func cell(_ p: TablePosition) -> TableCellSource? {
        guard let l = line(row: p.row), p.col >= 0, p.col < l.cells.count else { return nil }
        return l.cells[p.col]
    }

    /// Raw cell texts per grid row, padded / cut to `columnCount`.
    public var grid: [[String]] {
        ([header] + body).map { l in (0..<columnCount).map { $0 < l.cells.count ? l.cells[$0].text : "" } }
    }

    /// The grid position holding UTF-16 `offset` (the delimiter row
    /// counts as the header), or nil outside the table.
    public func position(at offset: Int) -> TablePosition? {
        let all = lines
        guard let li = all.firstIndex(where: { offset >= $0.range.location && offset <= $0.range.location + $0.range.length }) else {
            return nil
        }
        let row = li <= 1 ? 0 : li - 1
        let l = all[li]
        var col = 0
        for (i, c) in l.cells.enumerated() where offset >= c.slot.location { col = i }
        return TablePosition(row: row, col: min(col, max(0, columnCount - 1)))
    }
}

/// Where a host's table lives: by UTF-16 offset of any character in it
/// (editor), or by its index among the document's top-level tables
/// (reader, whose text offsets may differ from the editor's).
public enum TableAnchor: Sendable, Hashable {
    case offset(Int)
    case ordinal(Int)
}

/// A table operation (SPEC-KEYMAP §4.2 command names in comments).
public enum TableOp: Sendable, Hashable {
    public enum Vertical: Sendable, Hashable { case above, below }
    public enum Horizontal: Sendable, Hashable { case left, right }
    public enum Direction: Sendable, Hashable { case up, down, left, right }
    public enum Move: Sendable, Hashable { case next, previous, down, up }

    /// Replace one cell's inline markdown (no re-alignment: typing).
    case setCell(TablePosition, String)
    /// `table.format` (the cursor stays in that cell).
    case format(TablePosition)
    /// Tab / Shift-Tab / Enter (and grid arrows): move + re-align, Tab on
    /// the last cell and Enter on the last row append a row.
    case navigate(from: TablePosition, Move)
    case addRow(at: Int, Vertical)          // table.row.add
    case deleteRow(Int)                     // table.row.delete
    case duplicateRow(Int)                  // table.row.duplicate
    case moveRow(Int, Direction)            // table.row.move (up / down)
    case addColumn(at: Int, Horizontal)     // table.col.add
    case deleteColumn(Int)                  // table.col.delete
    case moveColumn(Int, Direction)         // table.col.move (left / right)
    case align(column: Int, MarkdownTableAlignment)  // table.align
    case sort(column: Int, descending: Bool)         // table.sort
}

/// Operation + where it applies, as a host hands it around. `expected`
/// guards a reader request against a document that moved on (header
/// texts must still match).
public struct TableRequest: Sendable, Hashable {
    public var anchor: TableAnchor
    public var expectedHeader: [String]?
    public var op: TableOp
    public init(anchor: TableAnchor, expectedHeader: [String]? = nil, op: TableOp) {
        self.anchor = anchor
        self.expectedHeader = expectedHeader
        self.op = op
    }
}

/// A planned table change.
public struct TablePlan: Sendable, Equatable {
    /// Disjoint edits in the coordinates of the planned text, sorted
    /// right to left: valid as a sequential list too.
    public var edits: [TextEdit]
    /// Sequential edits that undo `edits` on the resulting text.
    public var inverse: [TextEdit]
    /// The cell the operation leaves the cursor in.
    public var cursor: TablePosition
    /// UTF-16 offset of that cell's text start in the resulting text.
    public var caret: Int
}

public enum TableOps {
    // MARK: - Finding tables

    /// Every top-level table in `text`, in document order.
    public static func tables(in text: String) -> [TableModel] {
        let src = Source(text)
        var out: [TableModel] = []
        var i = 0
        while i < src.lines.count {
            if let (t, next) = parseTable(src, at: i) {
                out.append(t)
                i = next
            } else {
                i += 1
            }
        }
        return out
    }

    /// The top-level table containing UTF-16 `offset`.
    public static func table(in text: String, containing offset: Int) -> TableModel? {
        let src = Source(text)
        guard let li = src.lineIndex(at: offset) else { return nil }
        // A table starts at most at `li` and ends at or after it; walk up
        // over table-looking lines to the header candidate.
        var start = li
        while start > 0, !src.isBlank(start - 1), src.hasPipe(start - 1) { start -= 1 }
        var i = start
        while i <= li {
            if let (t, next) = parseTable(src, at: i) {
                if next > li { return t }
                i = next
            } else {
                i += 1
            }
        }
        return nil
    }

    public static func table(in text: String, anchor: TableAnchor) -> TableModel? {
        switch anchor {
        case let .offset(o): return table(in: text, containing: o)
        case let .ordinal(n):
            let all = tables(in: text)
            return n >= 0 && n < all.count ? all[n] : nil
        }
    }

    /// Plan `request` against `text`: nil when the table is gone, the
    /// header no longer matches, or the op is a no-op.
    public static func plan(_ request: TableRequest, in text: String) -> TablePlan? {
        guard let t = table(in: text, anchor: request.anchor) else { return nil }
        if let expected = request.expectedHeader, expected != t.grid[0] { return nil }
        return plan(request.op, table: t, in: text)
    }

    // MARK: - Planning

    public static func plan(_ op: TableOp, table t: TableModel, in text: String) -> TablePlan? {
        let n = t.columnCount
        guard n > 0 else { return nil }
        var g = Logical(t)
        var cursor = TablePosition(row: 0, col: 0)
        switch op {
        case let .setCell(p, value):
            guard p.row >= 0, p.row < t.rowCount, p.col >= 0, p.col < n else { return nil }
            let escaped = escapeCell(value)
            if let line = t.line(row: p.row), p.col < line.cells.count {
                let cell = line.cells[p.col]
                guard let e = RangedEdits.diff(cell.text, escaped, offset: cell.range.location) else { return nil }
                return finish([e], text: text, cursor: p, tableStart: t.range.location)
            }
            // A short row: the missing cells are added (re-rendered row).
            g.rows[p.row].cells[p.col] = escaped
            cursor = p
            return render(g, from: t, in: text, cursor: cursor, formatAll: false, onlyRows: [p.row], allowEmpty: false)
        case let .format(p):
            cursor = TablePosition(row: clampRow(p.row, t), col: clampCol(p.col, t))
        case let .navigate(from, move):
            let r = clampRow(from.row, t), c = clampCol(from.col, t)
            switch move {
            case .next:
                if c < n - 1 { cursor = .init(row: r, col: c + 1) }
                else if r < t.rowCount - 1 { cursor = .init(row: r + 1, col: 0) }
                else { g.insertRow(at: g.rows.count); cursor = .init(row: r + 1, col: 0) }
            case .previous:
                if c > 0 { cursor = .init(row: r, col: c - 1) }
                else if r > 0 { cursor = .init(row: r - 1, col: n - 1) }
                else { cursor = .init(row: 0, col: 0) }
            case .down:
                if r < t.rowCount - 1 { cursor = .init(row: r + 1, col: c) }
                else { g.insertRow(at: g.rows.count); cursor = .init(row: r + 1, col: c) }
            case .up:
                cursor = .init(row: max(0, r - 1), col: c)
            }
        case let .addRow(at, where_):
            let r = clampRow(at, t)
            // Above the header still means "the first body row".
            let index = r == 0 ? 1 : (where_ == .above ? r : r + 1)
            g.insertRow(at: index)
            cursor = .init(row: index, col: 0)
        case let .deleteRow(r):
            guard r >= 1, r < t.rowCount else { return nil }
            g.rows.remove(at: r)
            cursor = .init(row: min(r, g.rows.count - 1), col: 0)
        case let .duplicateRow(r):
            guard r >= 1, r < t.rowCount else { return nil }
            var copy = g.rows[r]
            copy.source = nil
            g.rows.insert(copy, at: r + 1)
            cursor = .init(row: r + 1, col: 0)
        case let .moveRow(r, dir):
            guard r >= 1, r < t.rowCount else { return nil }
            let to: Int
            switch dir {
            case .up: to = r - 1
            case .down: to = r + 1
            default: return nil
            }
            guard to >= 1, to < t.rowCount else { return nil }
            g.rows.swapAt(r, to)
            cursor = .init(row: to, col: 0)
        case let .addColumn(at, side):
            let c = clampCol(at, t)
            let index = side == .left ? c : c + 1
            g.insertColumn(at: index)
            cursor = .init(row: 0, col: index)
        case let .deleteColumn(c):
            guard n > 1, c >= 0, c < n else { return nil }
            g.removeColumn(c)
            cursor = .init(row: 0, col: min(c, n - 2))
        case let .moveColumn(c, dir):
            guard c >= 0, c < n else { return nil }
            let to: Int
            switch dir {
            case .left: to = c - 1
            case .right: to = c + 1
            default: return nil
            }
            guard to >= 0, to < n else { return nil }
            g.swapColumns(c, to)
            cursor = .init(row: 0, col: to)
        case let .align(c, a):
            guard c >= 0, c < n, c < t.delimiter.cells.count else { return nil }
            // Only that column's delimiter cell changes (keymap §4.2).
            let cell = t.delimiter.cells[c]
            let width = max(3, cell.text.utf16.count)
            let new = delimiterCell(a, width: width)
            guard let e = RangedEdits.diff(cell.text, new, offset: cell.range.location) else { return nil }
            return finish([e], text: text, cursor: .init(row: 0, col: c), tableStart: t.range.location)
        case let .sort(c, descending):
            guard c >= 0, c < n, t.body.count > 1 else { return nil }
            g.sortBody(column: c, descending: descending)
            cursor = .init(row: 0, col: c)
        }
        var allowEmpty = false
        if case .navigate = op { allowEmpty = true }
        return render(g, from: t, in: text, cursor: cursor, formatAll: true, onlyRows: nil, allowEmpty: allowEmpty)
    }

    private static func clampRow(_ r: Int, _ t: TableModel) -> Int { min(max(0, r), t.rowCount - 1) }
    private static func clampCol(_ c: Int, _ t: TableModel) -> Int { min(max(0, c), t.columnCount - 1) }

    // MARK: - Logical table

    struct Row {
        var cells: [String]
        /// Cells past the header's count: kept verbatim (GFM ignores
        /// them; a formatter must not drop text).
        var extra: [String]
        /// Source line index in `TableModel.lines` (nil: new row).
        var source: Int?
    }

    struct Logical {
        var alignments: [MarkdownTableAlignment]
        /// rows[0] is the header.
        var rows: [Row]
        var delimiterExtra: [String]

        init(_ t: TableModel) {
            let n = t.columnCount
            alignments = (0..<n).map { $0 < t.alignments.count ? t.alignments[$0] : .none }
            func row(_ l: TableSourceLine, source: Int) -> Row {
                let texts = l.cells.map(\.text)
                return Row(cells: (0..<n).map { $0 < texts.count ? texts[$0] : "" },
                           extra: texts.count > n ? Array(texts[n...]) : [], source: source)
            }
            rows = [row(t.header, source: 0)] + t.body.enumerated().map { row($1, source: $0 + 2) }
            delimiterExtra = t.delimiter.cells.count > n ? t.delimiter.cells[n...].map(\.text) : []
        }

        var columnCount: Int { alignments.count }

        mutating func insertRow(at i: Int) {
            rows.insert(Row(cells: Array(repeating: "", count: columnCount), extra: [], source: nil), at: i)
        }

        mutating func insertColumn(at i: Int) {
            alignments.insert(.none, at: i)
            for r in rows.indices { rows[r].cells.insert("", at: i) }
        }

        mutating func removeColumn(_ i: Int) {
            alignments.remove(at: i)
            for r in rows.indices { rows[r].cells.remove(at: i) }
        }

        mutating func swapColumns(_ a: Int, _ b: Int) {
            alignments.swapAt(a, b)
            for r in rows.indices { rows[r].cells.swapAt(a, b) }
        }

        mutating func sortBody(column c: Int, descending: Bool) {
            let body = Array(rows.dropFirst())
            let sorted = body.enumerated().sorted { l, r in
                let o = TableOps.compareCells(l.element.cells[c], r.element.cells[c], descending: descending)
                return o == .orderedSame ? l.offset < r.offset : o == .orderedAscending
            }.map(\.element)
            rows = [rows[0]] + sorted
        }
    }

    // MARK: - Rendering + minimal hunks

    /// Canonical lines for `g` (`| cell | cell |`, every column padded to
    /// its display width, at least 3; padding always trails the text so
    /// alignment only ever touches the delimiter row).
    static func canonicalLines(_ g: Logical) -> (header: String, delimiter: String, body: [String]) {
        let n = g.columnCount
        var widths = Array(repeating: 3, count: n)
        for r in g.rows { for c in 0..<n { widths[c] = max(widths[c], displayWidth(r.cells[c])) } }
        func line(_ r: Row) -> String {
            var parts = (0..<n).map { c in r.cells[c] + String(repeating: " ", count: widths[c] - displayWidth(r.cells[c])) }
            parts += r.extra
            return "| " + parts.joined(separator: " | ") + " |"
        }
        let delim = "| " + ((0..<n).map { delimiterCell(g.alignments[$0], width: widths[$0]) } + g.delimiterExtra)
            .joined(separator: " | ") + " |"
        return (line(g.rows[0]), delim, g.rows.dropFirst().map(line))
    }

    static func delimiterCell(_ a: MarkdownTableAlignment, width w: Int) -> String {
        switch a {
        case .none: return String(repeating: "-", count: w)
        case .left: return ":" + String(repeating: "-", count: w - 1)
        case .right: return String(repeating: "-", count: w - 1) + ":"
        case .center: return ":" + String(repeating: "-", count: w - 2) + ":"
        }
    }

    /// Lay `g` back over `t`: kept lines are diffed token by token in
    /// place, moved / new rows become line inserts, gone rows line
    /// deletes. `formatAll` false re-renders only `onlyRows`.
    private static func render(_ g: Logical, from t: TableModel, in text: String, cursor: TablePosition,
                               formatAll: Bool, onlyRows: Set<Int>?, allowEmpty: Bool) -> TablePlan? {
        let ns = text as NSString
        let old = t.lines
        let canon = canonicalLines(g)
        // New lines with the old line they came from.
        var news: [(text: String, source: Int?)] = []
        news.append((canon.header, 0))
        news.append((canon.delimiter, 1))
        for (i, r) in g.rows.dropFirst().enumerated() { news.append((canon.body[i], r.source)) }
        if !formatAll, let only = onlyRows {
            // Untouched rows keep their text.
            for (i, item) in news.enumerated() {
                let gridRow = i == 0 ? 0 : i - 1
                if i == 1 || !only.contains(gridRow), let s = item.source { news[i].text = old[s].text }
            }
        }
        // Kept = longest increasing run of sources (stable under moves).
        let keptNew = Set(longestIncreasing(news.enumerated().compactMap { i, x in x.source.map { (i, $0) } }))
        let keptOld = Set(keptNew.compactMap { news[$0].source })

        var raw: [TextEdit] = []
        var lastKeptOld = 0
        var pendingInsert = ""
        func flush() {
            guard !pendingInsert.isEmpty else { return }
            let l = old[lastKeptOld].range
            raw.append(TextEdit(location: l.location + l.length, length: 0, replacement: pendingInsert))
            pendingInsert = ""
        }
        for (i, item) in news.enumerated() {
            if keptNew.contains(i), let s = item.source {
                flush()
                lastKeptOld = s
                raw += lineEdits(old[s].text, item.text, at: old[s].range.location)
            } else {
                pendingInsert += "\n" + item.text
            }
        }
        flush()
        for (i, l) in old.enumerated() where !keptOld.contains(i) {
            let end = l.range.location + l.range.length
            if end < ns.length, ns.character(at: end) == 0x0A {
                raw.append(TextEdit(location: l.range.location, length: l.range.length + 1, replacement: ""))
            } else {
                let prevEnd = old[i - 1].range.location + old[i - 1].range.length
                raw.append(TextEdit(location: prevEnd, length: end - prevEnd, replacement: ""))
            }
        }
        return finish(raw, text: text, cursor: cursor, tableStart: t.range.location, allowEmpty: allowEmpty)
    }

    /// Sort, merge touching edits, compute inverse + caret.
    private static func finish(_ edits: [TextEdit], text: String, cursor: TablePosition, tableStart: Int,
                               allowEmpty: Bool = false) -> TablePlan? {
        let asc = merge(edits)
        guard !asc.isEmpty || allowEmpty else { return nil }
        let desc = Array(asc.reversed())
        let ns = text as NSString
        let inverse = asc.map { e in
            TextEdit(location: e.location, length: e.replacementLength, replacement: ns.substring(with: e.range))
        }
        // Inverse, applied sequentially left to right, restores `text`:
        // each edit left of the next keeps that one's offset valid.
        let result = RangedEdits.apply(desc, to: text)
        var offset = tableStart
        if let nt = table(in: result, containing: tableStart), let c = nt.cell(cursor) { offset = c.range.location }
        return TablePlan(edits: desc, inverse: inverse, cursor: cursor, caret: offset)
    }

    /// Ascending, with touching / overlapping edits fused (an insert at
    /// a deletion's start, a line insert right after a line's own hunk).
    static func merge(_ edits: [TextEdit]) -> [TextEdit] {
        let sorted = edits.filter { !$0.isNoOp }.sorted { l, r in
            l.location != r.location ? l.location < r.location : l.length < r.length
        }
        var out: [TextEdit] = []
        for e in sorted {
            if var last = out.last, e.location <= last.location + last.length {
                let end = max(last.location + last.length, e.location + e.length)
                last.replacement += e.replacement
                last.length = end - last.location
                out[out.count - 1] = last
            } else {
                out.append(e)
            }
        }
        return out
    }

    /// Token-level hunks turning line `a` into `b` (tokens: `|`, runs of
    /// blanks, runs of other text with `\x` escapes kept whole), each
    /// trimmed to its own changed span.
    static func lineEdits(_ a: String, _ b: String, at base: Int) -> [TextEdit] {
        if a == b { return [] }
        let x = Array(a.utf16), y = Array(b.utf16)
        let ta = tokens(x), tb = tokens(y)
        guard let hunks = RangedEdits.lineHunks(ta, tb, maxD: 400) else {
            return RangedEdits.diff(a, b, offset: base).map { [$0] } ?? []
        }
        var out: [TextEdit] = []
        for (a0, a1, b0, b1) in hunks {
            let sa = a0 < ta.count ? ta[a0].startIndex : x.count
            let ea = a1 > a0 ? ta[a1 - 1].endIndex : sa
            let sb = b0 < tb.count ? tb[b0].startIndex : y.count
            let eb = b1 > b0 ? tb[b1 - 1].endIndex : sb
            let strA = String(decoding: x[sa..<ea], as: UTF16.self)
            let strB = String(decoding: y[sb..<eb], as: UTF16.self)
            if let e = RangedEdits.diff(strA, strB, offset: base + sa) { out.append(e) }
        }
        return out
    }

    private static func tokens(_ u: [UInt16]) -> [ArraySlice<UInt16>] {
        var out: [ArraySlice<UInt16>] = []
        var i = 0
        while i < u.count {
            let s = i
            if u[i] == 0x7C {
                i += 1
            } else if u[i] == 0x20 || u[i] == 0x09 {
                while i < u.count, u[i] == 0x20 || u[i] == 0x09 { i += 1 }
            } else {
                while i < u.count, u[i] != 0x7C, u[i] != 0x20, u[i] != 0x09 {
                    i += (u[i] == 0x5C && i + 1 < u.count) ? 2 : 1
                }
            }
            out.append(u[s..<i])
        }
        return out
    }

    /// Indices (first elements) of a longest subsequence whose second
    /// elements strictly increase. O(n log n).
    static func longestIncreasing(_ pairs: [(Int, Int)]) -> [Int] {
        var tails: [Int] = []     // indices into pairs
        var prev = Array(repeating: -1, count: pairs.count)
        for (k, p) in pairs.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if pairs[tails[mid]].1 < p.1 { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { prev[k] = tails[lo - 1] }
            if lo == tails.count { tails.append(k) } else { tails[lo] = k }
        }
        var out: [Int] = []
        var k = tails.last ?? -1
        while k >= 0 {
            out.append(pairs[k].0)
            k = prev[k]
        }
        return out.reversed()
    }

    // MARK: - Cells

    /// Text typed into a cell → cell markdown: one line, bare pipes
    /// escaped (existing `\|` kept), outer blanks trimmed.
    public static func escapeCell(_ value: String) -> String {
        var out = ""
        var escaping = false
        for ch in value {
            if ch == "\n" || ch == "\r" || ch == "\r\n" {
                out.append(" ")
                escaping = false
                continue
            }
            if escaping {
                out.append(ch)
                escaping = false
            } else if ch == "\\" {
                out.append(ch)
                escaping = true
            } else if ch == "|" {
                out += "\\|"
            } else {
                out.append(ch)
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Terminal columns a string occupies: East Asian wide / fullwidth
    /// characters and emoji count two, combining marks zero.
    public static func displayWidth(_ s: String) -> Int {
        var w = 0
        for ch in s {
            guard let first = ch.unicodeScalars.first else { continue }
            if ch.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation })
                || (ch.unicodeScalars.count > 1 && ch.unicodeScalars.contains { $0.value == 0xFE0F }) {
                w += 2
            } else if isWide(first.value) {
                w += 2
            } else if first.properties.generalCategory == .nonspacingMark || first.properties.generalCategory == .enclosingMark
                        || first.value == 0x200B {
                continue
            } else {
                w += 1
            }
        }
        return w
    }

    private static func isWide(_ v: UInt32) -> Bool {
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x2FFFD, 0x30000...0x3FFFD:
            return true
        default:
            return false
        }
    }

    // MARK: - Sorting

    private static let ptBR = Locale(identifier: "pt_BR")

    /// Sort order of two cells (keymap §4.2): empties last in both
    /// orders, numbers numerically when both parse, else pt-BR collation
    /// (case- and accent-insensitive, digit runs numeric).
    static func compareCells(_ a: String, _ b: String, descending: Bool) -> ComparisonResult {
        let ea = a.trimmingCharacters(in: .whitespaces).isEmpty
        let eb = b.trimmingCharacters(in: .whitespaces).isEmpty
        if ea || eb { return ea == eb ? .orderedSame : (ea ? .orderedDescending : .orderedAscending) }
        var o: ComparisonResult
        if let x = number(a), let y = number(b) {
            o = x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
        } else {
            o = a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric], range: nil, locale: ptBR)
        }
        if descending {
            switch o {
            case .orderedAscending: o = .orderedDescending
            case .orderedDescending: o = .orderedAscending
            case .orderedSame: break
            }
        }
        return o
    }

    private static let ptThousands = try! NSRegularExpression(pattern: "^[+-]?\\d{1,3}(\\.\\d{3})+(,\\d+)?$")
    private static let enThousands = try! NSRegularExpression(pattern: "^[+-]?\\d{1,3}(,\\d{3})+(\\.\\d+)?$")
    private static let ptDecimal = try! NSRegularExpression(pattern: "^[+-]?\\d+(,\\d+)?$")
    private static let plainDecimal = try! NSRegularExpression(pattern: "^[+-]?\\d*\\.\\d+$|^[+-]?\\d+$")

    /// A cell as a number: `1.234,5` (pt-BR) and `1,234.5` both work;
    /// `1.234` reads as pt-BR thousands, `3.14` / `3,14` as decimals.
    static func number(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let r = NSRange(location: 0, length: (s as NSString).length)
        func hit(_ re: NSRegularExpression) -> Bool { re.firstMatch(in: s, range: r) != nil }
        if hit(ptThousands) { return Double(s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")) }
        if hit(enThousands) { return Double(s.replacingOccurrences(of: ",", with: "")) }
        if hit(ptDecimal) { return Double(s.replacingOccurrences(of: ",", with: ".")) }
        if hit(plainDecimal) { return Double(s) }
        return nil
    }

    // MARK: - Source scanning

    struct Source {
        let ns: NSString
        let u: [UInt16]
        /// (start, end) per line, end excludes the newline.
        let lines: [(Int, Int)]
        let code: [Bool]

        init(_ text: String) {
            ns = text as NSString
            u = Array(text.utf16)
            var ls: [(Int, Int)] = []
            var s = 0
            for i in u.indices where u[i] == 0x0A {
                ls.append((s, i))
                s = i + 1
            }
            ls.append((s, u.count))
            lines = ls
            let units = u
            code = MarkdownTasks.codeLines(ls.map { String(decoding: units[$0.0..<$0.1], as: UTF16.self) })
        }

        func slice(_ i: Int) -> ArraySlice<UInt16> { u[lines[i].0..<lines[i].1] }
        func text(_ i: Int) -> String { String(decoding: slice(i), as: UTF16.self) }
        func isBlank(_ i: Int) -> Bool { slice(i).allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D } }
        func hasPipe(_ i: Int) -> Bool { slice(i).contains(0x7C) }

        func lineIndex(at offset: Int) -> Int? {
            guard offset >= 0, offset <= u.count else { return nil }
            var lo = 0, hi = lines.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lines[mid].0 <= offset { lo = mid } else { hi = mid - 1 }
            }
            return lo
        }

        /// The line opens a list item or a quote, or is indented: a table
        /// right after it may belong to that container.
        func isContainerLine(_ i: Int) -> Bool {
            let s = slice(i)
            guard let f = s.first else { return false }
            if f == 0x20 || f == 0x09 || f == 0x3E { return true }
            let str = text(i)
            return str.range(of: "^(?:[-*+]|\\d{1,9}[.)])(?:[ \\t]|$)", options: .regularExpression) != nil
        }
    }

    private static func parseTable(_ src: Source, at i: Int) -> (TableModel, Int)? {
        guard i + 1 < src.lines.count, !src.code[i], !src.code[i + 1] else { return nil }
        let head = src.slice(i)
        // Top level only: no indentation, no quote, not right under a
        // list item / quote line (laziness would nest it).
        guard let f = head.first, f != 0x20, f != 0x09, f != 0x3E, src.hasPipe(i) else { return nil }
        if i > 0, !src.isBlank(i - 1), src.isContainerLine(i - 1) { return nil }
        guard isDelimiterRow(src.slice(i + 1)) else { return nil }
        let header = line(src, i)
        let delimiter = line(src, i + 1)
        guard !header.cells.isEmpty, header.cells.count == delimiter.cells.count else { return nil }
        var body: [TableSourceLine] = []
        var k = i + 2
        while k < src.lines.count, !src.code[k], !src.isBlank(k), src.hasPipe(k) {
            let s = src.slice(k)
            if s.first == 0x3E { break }
            body.append(line(src, k))
            k += 1
        }
        let alignments: [MarkdownTableAlignment] = delimiter.cells.map { c in
            let l = c.text.hasPrefix(":"), r = c.text.hasSuffix(":")
            return l && r ? .center : (l ? .left : (r ? .right : .none))
        }
        return (TableModel(header: header, delimiter: delimiter, body: body, alignments: alignments), k)
    }

    static func isDelimiterRow(_ s: ArraySlice<UInt16>) -> Bool {
        var cells = 0
        var sawDash = false
        var inCell = false
        var pipes = 0
        for c in s {
            switch c {
            case 0x7C:
                pipes += 1
                if inCell { cells += 1; inCell = false }
            case 0x2D: sawDash = true; inCell = true
            case 0x3A: inCell = true
            case 0x20, 0x09, 0x0D: continue
            default: return false
            }
        }
        if inCell { cells += 1 }
        return sawDash && cells > 0 && (pipes > 0 || cells > 1)
    }

    /// Split line `i` into cells on unescaped pipes.
    private static func line(_ src: Source, _ i: Int) -> TableSourceLine {
        let (start, end) = src.lines[i]
        let u = src.u
        var pipes: [Int] = []
        var k = start
        while k < end {
            if u[k] == 0x5C { k += 2; continue }
            if u[k] == 0x7C { pipes.append(k) }
            k += 1
        }
        func isBlank(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0D }
        var firstNon = start
        while firstNon < end, isBlank(u[firstNon]) { firstNon += 1 }
        var lastNon = end - 1
        while lastNon >= start, isBlank(u[lastNon]) { lastNon -= 1 }
        let leading = pipes.first == firstNon
        let trailing = pipes.last == lastNon && !(leading && pipes.count == 1)
        var bounds: [(Int, Int)] = []   // slot [s, e)
        var prev = leading ? pipes[0] + 1 : start
        for p in pipes.dropFirst(leading ? 1 : 0) {
            bounds.append((prev, p))
            prev = p + 1
        }
        if !trailing { bounds.append((prev, end)) }
        var cells: [TableCellSource] = []
        for (s, e) in bounds {
            var a = s, b = e
            while a < b, isBlank(u[a]) { a += 1 }
            while b > a, isBlank(u[b - 1]) { b -= 1 }
            let text = String(decoding: u[a..<b], as: UTF16.self)
            let range: NSRange
            if a == b {
                // Empty: type after one padding space when there is one.
                let at = (e > s && u[s] == 0x20) ? s + 1 : s
                range = NSRange(location: at, length: 0)
            } else {
                range = NSRange(location: a, length: b - a)
            }
            cells.append(TableCellSource(text: text, range: range, slot: NSRange(location: s, length: e - s)))
        }
        return TableSourceLine(range: NSRange(location: start, length: end - start), text: src.text(i), cells: cells)
    }
}
