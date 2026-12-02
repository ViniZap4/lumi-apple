import Foundation

// edits.go: byte-offset edits inside the planners, UTF-16 on the wire.

/// Replaces `text[from:to)` (byte offsets) with `insert`.
public struct OpEdit: Equatable, Sendable {
    public var from: Int
    public var to: Int
    public var insert: GS
    public init(_ from: Int, _ to: Int, _ insert: GS) {
        self.from = from
        self.to = to
        self.insert = insert
    }
}

/// An edit in UTF-16 code units, as vectors, the executor and Yjs use.
public struct WireEdit: Equatable, Hashable, Sendable, Codable {
    public var from: Int
    public var to: Int
    public var insert: String
    public init(from: Int, to: Int, insert: String) {
        self.from = from
        self.to = to
        self.insert = insert
    }

    public var jv: JV { .obj(["from": .int(from), "to": .int(to), "insert": .str(insert)]) }

    /// The editor's `TextEdit` (`[from, to)` replaced by `insert`).
    public var textEdit: TextEdit { TextEdit(location: from, length: to - from, replacement: insert) }
}

public struct OpsEditError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }
}

public enum OpsEdits {
    /// Length of s in UTF-16 code units.
    public static func utf16Len(_ s: GS) -> Int {
        var n = 0
        var i = 0
        while i < s.count {
            let (r, w) = GoStr.decodeRune(s, i)
            n += (r >= 0x10000) ? 2 : 1
            i += w
        }
        return n
    }

    /// UTF-16 offset → byte offset; nil when it splits a pair or is out of range.
    public static func byteOffset(_ text: GS, _ u: Int) -> Int? {
        if u < 0 { return nil }
        var n = 0
        var i = 0
        while i < text.count {
            if n == u { return i }
            let (r, w) = GoStr.decodeRune(text, i)
            n += r >= 0x10000 ? 2 : 1
            if n > u { return nil }
            i += w
        }
        return n == u ? text.count : nil
    }

    public static func toWire(_ text: GS, _ edits: [OpEdit]) -> [WireEdit] {
        var out: [WireEdit] = []
        var pos = 0, unit = 0
        func adv(_ b: Int) -> Int {
            if b < pos { pos = 0; unit = 0 }
            unit += utf16Len(text.s(pos, b))
            pos = b
            return unit
        }
        for e in edits {
            let f = adv(e.from)
            let t = adv(e.to)
            out.append(WireEdit(from: f, to: t, insert: e.insert.str))
        }
        return out
    }

    public static func fromWire(_ text: GS, _ edits: [WireEdit]) throws -> [OpEdit] {
        try edits.map { e in
            guard let f = byteOffset(text, e.from), let t = byteOffset(text, e.to), f <= t else {
                throw OpsEditError(message: "edit [\(e.from),\(e.to)) is out of range or splits a surrogate pair")
            }
            return OpEdit(f, t, GS(e.insert))
        }
    }

    static func boundary(_ s: GS, _ i: Int) -> Bool {
        i == 0 || i == s.count || GoStr.runeStart(s.b[i])
    }

    /// Sort ascending, drop no-ops, fuse touching edits; disjoint and on
    /// rune boundaries or an error.
    public static func normalize(_ text: GS, _ edits: [OpEdit]) throws -> [OpEdit] {
        var es: [OpEdit] = []
        for e in edits {
            if e.from == e.to && e.insert.isEmpty { continue }
            if e.from < 0 || e.to > text.count || e.from > e.to {
                throw OpsEditError(message: "edit [\(e.from),\(e.to)) out of range")
            }
            if !boundary(text, e.from) || !boundary(text, e.to) {
                throw OpsEditError(message: "edit [\(e.from),\(e.to)) splits a character")
            }
            es.append(e)
        }
        // stable sort
        es = es.enumerated().sorted { l, r in
            if l.element.from != r.element.from { return l.element.from < r.element.from }
            if l.element.to != r.element.to { return l.element.to < r.element.to }
            return l.offset < r.offset
        }.map(\.element)
        var out: [OpEdit] = []
        for e in es {
            if let last = out.last {
                if e.from < last.to { throw OpsEditError(message: "overlapping edits") }
                if e.from == last.to {
                    out[out.count - 1].to = e.to
                    out[out.count - 1].insert += e.insert
                    continue
                }
            }
            out.append(e)
        }
        return out
    }

    /// Apply disjoint edits (original coordinates).
    public static func apply(_ text: GS, _ edits: [OpEdit]) -> GS {
        let es = edits.enumerated().sorted { l, r in
            l.element.from != r.element.from ? l.element.from > r.element.from : l.offset < r.offset
        }.map(\.element)
        var t = text.b
        for e in es {
            t.replaceSubrange(e.from..<e.to, with: e.insert.b)
        }
        return GS(bytes: t)
    }

    public static func applyWire(_ text: GS, _ edits: [WireEdit]) throws -> GS {
        let es = try fromWire(text, edits)
        _ = try normalize(text, es)
        return apply(text, es)
    }

    /// Swift-String convenience: apply UTF-16 edits.
    public static func applyWire(_ text: String, _ edits: [WireEdit]) throws -> String {
        try applyWire(GS(text), edits).str
    }

    /// Inverse of normalized edits, in the coordinates of the new text.
    public static func inverse(_ text: GS, _ edits: [OpEdit]) -> [OpEdit] {
        var out: [OpEdit] = []
        var delta = 0
        for e in edits {
            let from = e.from + delta
            out.append(OpEdit(from, from + e.insert.count, text.s(e.from, e.to)))
            delta += e.insert.count - (e.to - e.from)
        }
        return out
    }

    public static func editCost(_ text: GS, _ edits: [OpEdit]) -> Int {
        edits.reduce(0) { $0 + utf16Len(text.s($1.from, $1.to)) + utf16Len($1.insert) }
    }

    // MARK: minimal diffs

    @inline(__always) static func isHigh(_ c: UInt16) -> Bool { c >= 0xD800 && c <= 0xDBFF }
    @inline(__always) static func isLow(_ c: UInt16) -> Bool { c >= 0xDC00 && c <= 0xDFFF }

    /// The single smallest edit turning a into b (common prefix/suffix in
    /// UTF-16 units, never splitting a pair), shifted by `offset` bytes.
    /// Go's byte fast path is fuzzed equal to the exact algorithm, so the
    /// port runs the exact algorithm on a margin-trimmed middle.
    public static func diffRange(_ a: GS, _ b: GS, _ offset: Int) -> OpEdit? {
        if a == b { return nil }
        // Fast path (edits.go): strip a common byte prefix/suffix of whole
        // runes keeping one rune of margin each side.
        let n = Swift.min(a.count, b.count)
        var pb = 0
        while pb < n && a.b[pb] == b.b[pb] { pb += 1 }
        var k = pb
        while k > 0 && !boundary(a, k) { k -= 1 }
        if k > 0 {
            k -= 1
            while k > 0 && !boundary(a, k) { k -= 1 }
        }
        var sb = 0
        while sb < n - pb && a.b[a.count - 1 - sb] == b.b[b.count - 1 - sb] { sb += 1 }
        var m = sb
        while m > 0 && !GoStr.runeStart(a.b[a.count - m]) { m -= 1 }
        if m > 0 {
            m -= 1
            while m > 0 && !GoStr.runeStart(a.b[a.count - m]) { m -= 1 }
        }
        if k == 0 && m == 0 { return diffRangeExact(a, b, offset) }
        return diffRangeExact(a.s(k, a.count - m), b.s(k, b.count - m), offset + k)
    }

    static func diffRangeExact(_ a: GS, _ b: GS, _ offset: Int) -> OpEdit? {
        if a == b { return nil }
        let ua = Array(a.str.utf16)
        let ub = Array(b.str.utf16)
        let mx = Swift.min(ua.count, ub.count)
        var p = 0
        while p < mx && ua[p] == ub[p] { p += 1 }
        var s = 0
        let maxS = mx - p
        while s < maxS && ua[ua.count - 1 - s] == ub[ub.count - 1 - s] { s += 1 }
        if p > 0 && isHigh(ua[p - 1]) { p -= 1 }
        if s > 0 && isLow(ua[ua.count - s]) { s -= 1 }
        let pb = String(decoding: ua[..<p], as: UTF16.self).utf8.count
        let sa = String(decoding: ua[(ua.count - s)...], as: UTF16.self).utf8.count
        let sbb = String(decoding: ub[(ub.count - s)...], as: UTF16.self).utf8.count
        return OpEdit(offset + pb, offset + a.count - sa, b.s(pb, b.count - sbb))
    }

    static func splitKeep(_ s: GS) -> [GS] {
        var out: [GS] = []
        var start = 0
        for i in 0..<s.count where s.b[i] == 0x0A {
            out.append(s.s(start, i + 1))
            start = i + 1
        }
        if start < s.count { out.append(s.from(start)) }
        return out
    }

    struct Hunk { var a0, a1, b0, b1: Int }

    /// Myers' O(ND) line diff (text-diff.ts lineHunks, same tie-breaks),
    /// nil when the distance exceeds maxD.
    static func lineHunks(_ a: [GS], _ b: [GS], _ maxD: Int) -> [Hunk]? {
        let n = a.count, m = b.count
        let mx = Swift.min(n + m, maxD)
        let off = mx + 1
        var v = [Int](repeating: 0, count: 2 * mx + 3)
        var trace: [[Int]] = []
        var found = -1
        outer: for d in 0...mx {
            trace.append(v)
            var k = -d
            while k <= d {
                var x = (k == -d || (k != d && v[off + k - 1] < v[off + k + 1])) ? v[off + k + 1] : v[off + k - 1] + 1
                var y = x - k
                while x < n && y < m && a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[off + k] = x
                if x >= n && y >= m {
                    found = d
                    break outer
                }
                k += 2
            }
        }
        if found < 0 { return nil }
        var keep: [(Int, Int)] = []
        var x = n, y = m
        var d = found
        while d >= 0 {
            let vd = trace[d]
            let k = x - y
            let prevK = (k == -d || (k != d && vd[off + k - 1] < vd[off + k + 1])) ? k + 1 : k - 1
            let px = vd[off + prevK]
            let py = px - prevK
            while x > px && y > py && x > 0 && y > 0 {
                x -= 1
                y -= 1
                keep.append((x, y))
            }
            x = px
            y = py
            d -= 1
        }
        keep.reverse()
        keep.append((n, m))
        var hunks: [Hunk] = []
        var ax = 0, by = 0
        for (kx, ky) in keep {
            if kx > ax || ky > by { hunks.append(Hunk(a0: ax, a1: kx, b0: by, b1: ky)) }
            ax = kx + 1
            by = ky + 1
        }
        return hunks
    }

    /// Multi-hunk minimal diff (CRDT protocol §13.1; text-diff.ts diffEdits).
    public static func diffEdits(_ a: GS, _ b: GS) -> [OpEdit] {
        let maxD = 400
        guard let whole = diffRange(a, b, 0) else { return [] }
        var lineStart = 0
        if whole.from > 0 { lineStart = GoStr.lastIndexByte(a, 0x0A, before: whole.from) + 1 }
        let tailA = a.count - whole.to
        var lineEndA = a.count
        let nl = GoStr.indexByte(a, 0x0A, from: whole.to)
        if nl >= 0 { lineEndA = nl + 1 }
        let suffix = a.count - lineEndA
        if suffix > tailA { return [whole] }
        let midA = a.s(lineStart, lineEndA)
        let midB = b.s(lineStart, b.count - suffix)
        let la = splitKeep(midA), lb = splitKeep(midB)
        if la.count < 3 && lb.count < 3 { return [whole] }
        guard let hs = lineHunks(la, lb, maxD), hs.count > 1 else { return [whole] }
        var offA = [0]
        for l in la { offA.append(offA[offA.count - 1] + l.count) }
        var offB = [0]
        for l in lb { offB.append(offB[offB.count - 1] + l.count) }
        var out: [OpEdit] = []
        for h in hs {
            if let e = diffRange(midA.s(offA[h.a0], offA[h.a1]), midB.s(offB[h.b0], offB[h.b1]), lineStart + offA[h.a0]) {
                out.append(e)
            }
        }
        return out
    }

    /// MergeConcurrent (merge.go): how Yjs merges two concurrent edit sets
    /// planned on one base (deletions unioned, same-gap inserts A then B).
    public static func mergeConcurrent(_ base: GS, _ a: [WireEdit], _ b: [WireEdit]) throws -> GS {
        let ea = try normalize(base, try fromWire(base, a))
        let eb = try normalize(base, try fromWire(base, b))
        var deleted = [Bool](repeating: false, count: base.count)
        var insA: [Int: GS] = [:]
        var insB: [Int: GS] = [:]
        for e in ea {
            for i in e.from..<e.to { deleted[i] = true }
            if !e.insert.isEmpty { insA[e.from, default: GS()] += e.insert }
        }
        for e in eb {
            for i in e.from..<e.to { deleted[i] = true }
            if !e.insert.isEmpty { insB[e.from, default: GS()] += e.insert }
        }
        var out = GS()
        for g in 0...base.count {
            if let x = insA[g] { out += x }
            if let x = insB[g] { out += x }
            if g < base.count && !deleted[g] { out.append(byte: base.b[g]) }
        }
        return out
    }
}
