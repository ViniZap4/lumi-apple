import Foundation

// Projects v2 order (SPEC-PROJECTS-V2 §5, §13): one fractional-index
// `rank` string per issue for the whole book. Port of lumi-spec
// `go/ops/rank.go` (between, keys, order); held to
// `vectors/projects2/rank.json` by P2VectorTests. The respacing of
// `issue.rerank` is not ported here (the executor and the TUI run it).

public enum P2Rank {
    static let digits: [UInt8] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    static let base = 62
    public static let maxLen = 64
    /// A rank over this length is respaced by `issue.rerank`.
    public static let windowLen = 12
    /// A rank over this length flags the book `rerank_suggested`.
    public static let suggestLen = 24

    static func idx(_ c: UInt8) -> Int { digits.firstIndex(of: c) ?? -1 }

    /// 1..64 characters of `0-9A-Za-z`, never ending in `0`.
    public static func isValid(_ s: String) -> Bool {
        let b = Array(s.utf8)
        guard (1...maxLen).contains(b.count), b.last != UInt8(ascii: "0") else { return false }
        return b.allSatisfy { idx($0) >= 0 }
    }

    /// Bytewise string comparison (Go's `<` on strings).
    public static func less(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

    /// The rank of an issue placed strictly between `a` and `b` (empty =
    /// open end). `key` jitters the pick; nil when no rank fits
    /// (`rank full`: run `issue.rerank`).
    public static func between(_ a: String, _ b: String, key: String) -> String? {
        if (!a.isEmpty && !isValid(a)) || (!b.isEmpty && !isValid(b)) { return nil }
        if !a.isEmpty, !b.isEmpty, !less(a, b) { return nil }
        let ab = Array(a.utf8), bb = Array(b.utf8)
        let jit = Int(Ops.fnv1a32(GS(key)) & 0x7fff_ffff)
        var out: [UInt8] = []
        var bound = !b.isEmpty
        for i in 0...maxLen {
            var da = -1, db = base
            if i < ab.count { da = idx(ab[i]) }
            if bound {
                if i < bb.count { db = idx(bb[i]) } else { return nil }
            }
            let lo = max(da + 1, 1)
            let hi = db - 1
            if lo <= hi {
                let w = hi - lo + 1
                let q = w / 4
                let width = w - 2 * q
                out.append(digits[lo + q + jit % width])
                return String(decoding: out, as: UTF8.self)
            }
            let x = max(da, 0)
            out.append(digits[x])
            if x < db { bound = false }
        }
        return nil
    }

    // MARK: keys and order

    /// `PREFIX-n` → (prefix, digits of n without leading zeros).
    public static func splitKey(_ key: String) -> (prefix: String, n: String, ok: Bool) {
        guard let dash = key.lastIndex(of: "-") else { return (key, "0", false) }
        let tail = key[key.index(after: dash)...]
        guard !tail.isEmpty, tail.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return (key, "0", false) }
        var n = String(tail.drop { $0 == "0" })
        if n.isEmpty { n = "0" }
        return (String(key[..<dash]), n, true)
    }

    static func cmp(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        return less(a, b) ? -1 : 1
    }

    /// The prefix bytewise, then n numerically (LUMI-41 < LUMI-100), then
    /// the whole key bytewise.
    public static func compareKeys(_ a: String, _ b: String) -> Int {
        let (pa, na, _) = splitKey(a), (pb, nb, _) = splitKey(b)
        let c = cmp(pa, pb)
        if c != 0 { return c }
        if na.utf8.count != nb.utf8.count { return na.utf8.count < nb.utf8.count ? -1 : 1 }
        let c2 = cmp(na, nb)
        if c2 != 0 { return c2 }
        return cmp(a, b)
    }

    /// The global order: ranked issues by rank (bytewise), then key, then
    /// path; an issue with no valid rank sorts after every ranked one.
    public static func order(_ a: (path: String, key: String, rank: String), _ b: (path: String, key: String, rank: String)) -> Bool {
        let ra = isValid(a.rank) ? a.rank : "", rb = isValid(b.rank) ? b.rank : ""
        if ra.isEmpty != rb.isEmpty { return !ra.isEmpty }
        if ra != rb { return less(ra, rb) }
        let c = compareKeys(a.key, b.key)
        if c != 0 { return c < 0 }
        return less(a.path, b.path)
    }
}
