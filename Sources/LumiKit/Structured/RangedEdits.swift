import Foundation

// Minimal ranged text edits for structured note views (kanban board,
// canvas) — port of web-client `lib/text-diff.ts`.
//
// Structured views never write a whole text: they compute the smallest
// differing range against the CURRENT replica text and apply it as
// delete + insert in one transaction (CRDT-CLIENT-PROTOCOL §3.2).
// Offsets are UTF-16 code units, which is what `Y.Text` indexes.
//
// Coordinates: unlike the editor's *sequential* `TextEdit` lists, a
// planner's edits are **disjoint and all in the coordinates of the text
// they were planned against**. `RangedEdits.apply` / `LiveText.apply`
// take them in that form and apply them right to left.

public extension TextEdit {
    /// `[from, to)` replaced by `insert` (the web's `{from, to, insert}`).
    init(from: Int, to: Int, insert: String) {
        self.init(location: from, length: to - from, replacement: insert)
    }

    /// Start of the replaced range (web `from`).
    var from: Int { location }
    /// End of the replaced range (web `to`).
    var to: Int { location + length }
    /// Inserted text (web `insert`).
    var insert: String { replacement }
}

public enum RangedEdits {
    @inline(__always) static func isHigh(_ c: UInt16) -> Bool { c >= 0xD800 && c <= 0xDBFF }
    @inline(__always) static func isLow(_ c: UInt16) -> Bool { c >= 0xDC00 && c <= 0xDFFF }

    /// The single smallest edit turning `a` into `b` (common prefix /
    /// suffix), or nil when they are equal. Never splits a surrogate pair.
    /// `offset` shifts the result, for diffing a slice of a larger text.
    public static func diff(_ a: String, _ b: String, offset: Int = 0) -> TextEdit? {
        if a == b { return nil }
        let x = Array(a.utf16)
        let y = Array(b.utf16)
        if x == y { return nil }
        let maxLen = min(x.count, y.count)
        var p = 0
        while p < maxLen, x[p] == y[p] { p += 1 }
        var s = 0
        let maxS = maxLen - p
        while s < maxS, x[x.count - 1 - s] == y[y.count - 1 - s] { s += 1 }
        if p > 0, isHigh(x[p - 1]) { p -= 1 }
        if s > 0, isLow(x[x.count - s]) { s -= 1 }
        let insert = String(decoding: y[p..<(y.count - s)], as: UTF16.self)
        return TextEdit(from: offset + p, to: offset + x.count - s, insert: insert)
    }

    /// Edits sorted right to left so earlier offsets stay valid while
    /// applying. Applied in this order they form a valid *sequential* list.
    public static func sortedDescending(_ edits: [TextEdit]) -> [TextEdit] {
        edits.sorted { l, r in l.from != r.from ? l.from > r.from : l.to > r.to }
    }

    /// False when edits overlap (a planner bug).
    public static func isDisjoint(_ edits: [TextEdit]) -> Bool {
        let asc = edits.sorted { l, r in l.from != r.from ? l.from < r.from : l.to < r.to }
        for i in asc.indices.dropFirst() where asc[i].from < asc[i - 1].to { return false }
        return true
    }

    /// Apply disjoint edits (all in original coordinates) to a string.
    /// Overlapping edits are refused (returns `text` unchanged).
    public static func apply(_ edits: [TextEdit], to text: String) -> String {
        guard isDisjoint(edits) else { return text }
        let ns = NSMutableString(string: text)
        for e in sortedDescending(edits) {
            guard e.from >= 0, e.from <= e.to, e.to <= ns.length else { continue }
            ns.replaceCharacters(in: NSRange(location: e.from, length: e.to - e.from), with: e.insert)
        }
        return ns as String
    }

    /// Total UTF-16 units touched (deleted + inserted): a minimality metric.
    public static func cost(_ edits: [TextEdit]) -> Int {
        edits.reduce(0) { $0 + ($1.to - $1.from) + $1.insert.utf16.count }
    }

    /// Minimal ranged edits turning `a` into `b`: one edit per changed run
    /// of lines (Myers line diff), each trimmed to its own common prefix /
    /// suffix — port of web `diffEdits`. Unchanged lines between two
    /// changes are never rewritten, so a peer's concurrent edit there is
    /// not displaced: with the single prefix/suffix hunk, moving two
    /// distant canvas nodes deleted and re-inserted every node between
    /// them and a concurrent edit of one survived as an orphan fragment
    /// (invalid JSON). Disjoint, in `a` coordinates. Falls back to `diff`
    /// when the line diff exceeds `maxD`.
    public static func diffEdits(_ a: String, _ b: String, maxD: Int = 400) -> [TextEdit] {
        guard let whole = diff(a, b) else { return [] }
        let x = Array(a.utf16)
        let y = Array(b.utf16)
        // Whole lines around the changed span.
        var lineStart = 0
        if whole.from > 0 {
            var i = whole.from - 1
            while i >= 0, x[i] != 0x0A { i -= 1 }
            lineStart = i + 1
        }
        let tailA = x.count - whole.to
        var lineEndA = x.count
        if let nl = x[whole.to...].firstIndex(of: 0x0A) { lineEndA = nl + 1 }
        let suffix = x.count - lineEndA
        if suffix > tailA { return [whole] }
        let midA = Array(x[lineStart..<lineEndA])
        let midB = Array(y[lineStart..<(y.count - suffix)])
        let la = splitLines(midA)
        let lb = splitLines(midB)
        if la.count < 3, lb.count < 3 { return [whole] }
        guard let hunks = lineHunks(la, lb, maxD: maxD), hunks.count > 1 else { return [whole] }
        var offA = [0]
        for l in la { offA.append(offA[offA.count - 1] + l.count) }
        var offB = [0]
        for l in lb { offB.append(offB[offB.count - 1] + l.count) }
        var edits: [TextEdit] = []
        for (a0, a1, b0, b1) in hunks {
            let sa = String(decoding: midA[offA[a0]..<offA[a1]], as: UTF16.self)
            let sb = String(decoding: midB[offB[b0]..<offB[b1]], as: UTF16.self)
            if let e = diff(sa, sb, offset: lineStart + offA[a0]) { edits.append(e) }
        }
        return edits
    }

    private static func splitLines(_ s: [UInt16]) -> [ArraySlice<UInt16>] {
        var out: [ArraySlice<UInt16>] = []
        var start = 0
        for i in s.indices where s[i] == 0x0A {
            out.append(s[start...i])
            start = i + 1
        }
        if start < s.count { out.append(s[start...]) }
        return out
    }

    /// Hunks of lines (or any token slices, see `wordEdits`)
    /// `[aFrom, aTo) → [bFrom, bTo)` by Myers' O(ND) diff, or
    /// nil when the edit distance exceeds `maxD`.
    static func lineHunks(_ a: [ArraySlice<UInt16>], _ b: [ArraySlice<UInt16>], maxD: Int) -> [(Int, Int, Int, Int)]? {
        let n = a.count, m = b.count
        let maxDist = min(n + m, maxD)
        let off = maxDist + 1
        var v = [Int](repeating: 0, count: 2 * maxDist + 3)
        var trace: [[Int]] = []
        var found = -1
        outer: for d in 0...maxDist {
            trace.append(v)
            var k = -d
            while k <= d {
                var x = (k == -d || (k != d && v[off + k - 1] < v[off + k + 1])) ? v[off + k + 1] : v[off + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[off + k] = x
                if x >= n, y >= m {
                    found = d
                    break outer
                }
                k += 2
            }
        }
        guard found >= 0 else { return nil }
        var keep: [(Int, Int)] = []
        var x = n, y = m
        var d = found
        while d >= 0 {
            let vd = trace[d]
            let k = x - y
            let prevK = (k == -d || (k != d && vd[off + k - 1] < vd[off + k + 1])) ? k + 1 : k - 1
            let px = vd[off + prevK]
            let py = px - prevK
            while x > px, y > py, x > 0, y > 0 {
                x -= 1
                y -= 1
                keep.append((x, y))
            }
            x = px
            y = py
            d -= 1
        }
        keep.reverse()
        var hunks: [(Int, Int, Int, Int)] = []
        var ax = 0, by = 0
        for (kx, ky) in keep + [(n, m)] {
            if kx > ax || ky > by { hunks.append((ax, kx, by, ky)) }
            ax = kx + 1
            by = ky + 1
        }
        return hunks
    }
}
