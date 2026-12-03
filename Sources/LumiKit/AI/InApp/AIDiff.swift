import Foundation

/// One changed stretch of an AI proposal: `old` (UTF-16 range in the
/// original text) becomes `replacement`.
public struct AIDiffHunk: Sendable, Equatable, Identifiable {
    public let id: Int
    /// UTF-16 range in the original text.
    public let oldRange: NSRange
    public let oldText: String
    public let replacement: String

    public init(id: Int, oldRange: NSRange, oldText: String, replacement: String) {
        self.id = id
        self.oldRange = oldRange
        self.oldText = oldText
        self.replacement = replacement
    }
}

/// A piece of the rendered proposal (the inline diff).
public enum AIDiffSegment: Sendable, Equatable {
    case same(String)
    case removed(String, hunk: Int)
    case added(String, hunk: Int)
}

/// Word-level diff between the original text and the proposal. Hunks are
/// what `s` / `X` accept or reject one at a time (SPEC-KEYMAP AI
/// proposal); accepting is always a minimal ranged edit, never a
/// replace-all (CRDT protocol §3).
public enum AIDiff {
    /// Above this many token pairs the LCS is skipped and the change is
    /// one hunk (common prefix and suffix still trimmed).
    static let maxCells = 3_000_000

    /// Tokens: runs of letters/digits, runs of whitespace, or single
    /// other characters.
    static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var kind = -1
        for ch in s {
            let k = ch.isLetter || ch.isNumber ? 0 : (ch.isWhitespace ? 1 : 2)
            if k == kind, k != 2 {
                cur.append(ch)
            } else {
                if !cur.isEmpty { out.append(cur) }
                cur = String(ch)
                kind = k
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    public static func hunks(old: String, new: String) -> [AIDiffHunk] {
        let a = tokens(old)
        let b = tokens(new)
        var ops: [(keep: Bool, a: Range<Int>, b: Range<Int>)] = []
        // Common prefix / suffix.
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var s = 0
        while s < a.count - p, s < b.count - p, a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
        let am = Array(a[p..<(a.count - s)])
        let bm = Array(b[p..<(b.count - s)])
        if am.isEmpty && bm.isEmpty { return [] }
        if am.count * bm.count > maxCells || am.isEmpty || bm.isEmpty {
            ops.append((false, p..<(a.count - s), p..<(b.count - s)))
        } else {
            ops = lcsOps(am, bm).map { ($0.keep, ($0.a.lowerBound + p)..<($0.a.upperBound + p), ($0.b.lowerBound + p)..<($0.b.upperBound + p)) }
        }
        // Merge changes separated only by a single whitespace token, so a
        // rewritten phrase is one hunk, not one per word.
        var clean: [(keep: Bool, a: Range<Int>, b: Range<Int>)] = []
        for (k, op0) in ops.enumerated() {
            var op = op0
            let between = k > 0 && k < ops.count - 1 && !ops[k - 1].keep && !ops[k + 1].keep
            if op.keep, between, op.a.count == 1, a[op.a.lowerBound].allSatisfy(\.isWhitespace) {
                op.keep = false
            }
            if let last = clean.last, !last.keep, !op.keep {
                clean[clean.count - 1] = (false, last.a.lowerBound..<op.a.upperBound, last.b.lowerBound..<op.b.upperBound)
            } else {
                clean.append(op)
            }
        }
        // Token offsets → UTF-16 offsets in `old`.
        var aOff = [0]
        for t in a { aOff.append(aOff.last! + t.utf16.count) }
        var out: [AIDiffHunk] = []
        for op in clean where !op.keep {
            let oldText = a[op.a].joined()
            let rep = b[op.b].joined()
            if oldText == rep { continue }
            // A folded trailing space that is identical on both sides is
            // left out of the hunk.
            var o = oldText, r = rep, start = aOff[op.a.lowerBound]
            while let lo = o.last, let lr = r.last, lo == lr, lo.isWhitespace { o.removeLast(); r.removeLast() }
            while let fo = o.first, let fr = r.first, fo == fr, fo.isWhitespace {
                o.removeFirst(); r.removeFirst(); start += String(fo).utf16.count
            }
            out.append(AIDiffHunk(id: out.count, oldRange: NSRange(location: start, length: o.utf16.count), oldText: o, replacement: r))
        }
        return out
    }

    /// Myers-free LCS (DP) over two token arrays → keep/change runs.
    private static func lcsOps(_ a: [String], _ b: [String]) -> [(keep: Bool, a: Range<Int>, b: Range<Int>)] {
        let n = a.count, m = b.count
        var dp = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var out: [(keep: Bool, a: Range<Int>, b: Range<Int>)] = []
        func push(_ keep: Bool, _ ai: Int, _ bj: Int, _ da: Int, _ db: Int) {
            if let last = out.last, last.keep == keep, last.a.upperBound == ai, last.b.upperBound == bj {
                out[out.count - 1] = (keep, last.a.lowerBound..<(ai + da), last.b.lowerBound..<(bj + db))
            } else {
                out.append((keep, ai..<(ai + da), bj..<(bj + db)))
            }
        }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                push(true, i, j, 1, 1); i += 1; j += 1
            } else if j < m, i == n || dp[i][j + 1] >= dp[i + 1][j] {
                push(false, i, j, 0, 1); j += 1
            } else {
                push(false, i, j, 1, 0); i += 1
            }
        }
        return out
    }

    /// The segments to draw: unchanged text, removed text, added text.
    public static func segments(old: String, hunks: [AIDiffHunk]) -> [AIDiffSegment] {
        let ns = old as NSString
        var out: [AIDiffSegment] = []
        var pos = 0
        for h in hunks.sorted(by: { $0.oldRange.location < $1.oldRange.location }) {
            if h.oldRange.location > pos {
                out.append(.same(ns.substring(with: NSRange(location: pos, length: h.oldRange.location - pos))))
            }
            if !h.oldText.isEmpty { out.append(.removed(h.oldText, hunk: h.id)) }
            if !h.replacement.isEmpty { out.append(.added(h.replacement, hunk: h.id)) }
            pos = NSMaxRange(h.oldRange)
        }
        if pos < ns.length { out.append(.same(ns.substring(from: pos))) }
        return out
    }

    /// Sequential edits (UTF-16, relative to `base`) for the chosen hunks:
    /// right to left, so each edit's coordinates stay valid.
    public static func edits(_ hunks: [AIDiffHunk], base: Int = 0) -> [TextEdit] {
        hunks.sorted { $0.oldRange.location > $1.oldRange.location }.map {
            TextEdit(location: base + $0.oldRange.location, length: $0.oldRange.length, replacement: $0.replacement)
        }
    }
}
