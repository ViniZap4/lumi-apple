import Foundation

// System text services (Writing Tools, dictation, autocorrect, the
// press-and-hold accent menu, paste) hand the editor ONE range
// replacement. Writing Tools in particular replaces a whole paragraph
// (or several) even when it changed three words. Sent as is, that is a
// paragraph-sized delete + insert in Yjs: it breaks the "minimal ranged
// ops" rule (CRDT-CLIENT-PROTOCOL §3) and a peer typing inside that
// paragraph meanwhile ends up as an orphan fragment next to the rewrite.
//
// `lowerReplacement` turns such a replacement into the minimal disjoint
// edits that produce the same text: changed line runs first (Myers line
// diff, `diffEdits`), then changed word runs inside each of them (Myers
// over word / space / punctuation tokens), each trimmed to its own
// common prefix and suffix. Phase 3 vector V10: "a Writing Tools rewrite
// lowers to minimal ranged edits".

public extension RangedEdits {
    /// Replacements touching at most this many UTF-16 units (deleted +
    /// inserted) pass through untouched: typing, accents, autocorrect of
    /// one word. They are already minimal and sit on the typing path.
    static let systemEditLoweringThreshold = 64

    /// Line hunks larger than this (UTF-16 units, deleted + inserted) are
    /// not refined to words.
    static let maxWordSpan = 16_384

    /// Lowers one range replacement made by a system text service on
    /// `text` into minimal ranged edits. The result is **disjoint and in
    /// `text` coordinates** (apply right to left, or through
    /// `sortedDescending` as a sequential list) and reproduces exactly
    /// what applying `edit` would. Empty when the replacement changes
    /// nothing. Out-of-bounds edits come back unchanged (the caller's
    /// own bounds check refuses them).
    static func lowerReplacement(_ edit: TextEdit, in text: String,
                                 threshold: Int = systemEditLoweringThreshold,
                                 maxD: Int = 400) -> [TextEdit] {
        guard !edit.isNoOp else { return [] }
        guard edit.length + edit.replacementLength > threshold else { return [edit] }
        let ns = text as NSString
        guard edit.location >= 0, edit.length >= 0, edit.location + edit.length <= ns.length else { return [edit] }
        let old = ns.substring(with: edit.range)
        return minimalEdits(old, edit.replacement, maxD: maxD).map {
            TextEdit(from: $0.from + edit.location, to: $0.to + edit.location, insert: $0.insert)
        }
    }

    /// Minimal ranged edits turning `a` into `b`: line hunks
    /// (`diffEdits`), each refined to word hunks (`wordEdits`). Disjoint,
    /// in `a` coordinates.
    static func minimalEdits(_ a: String, _ b: String, maxD: Int = 400) -> [TextEdit] {
        let lines = diffEdits(a, b, maxD: maxD)
        guard !lines.isEmpty else { return [] }
        let x = Array(a.utf16)
        var out: [TextEdit] = []
        for h in lines {
            // A huge hunk (a pasted document) keeps its line-level edit:
            // the token diff is O((N+M)·D) and this runs on the main thread.
            guard (h.to - h.from) + h.insert.utf16.count <= maxWordSpan else {
                out.append(h)
                continue
            }
            let old = String(decoding: x[h.from..<h.to], as: UTF16.self)
            out += wordEdits(old, h.insert, offset: h.from, maxD: maxD)
        }
        return out
    }

    /// Word-level hunks of `a` → `b` (shifted by `offset`), each trimmed
    /// to its own prefix / suffix. Two hunks separated by an unchanged run
    /// no longer than either of them merge (semantic cleanup), so a fully
    /// rewritten sentence is one op, not one op per word with the spaces
    /// kept. Falls back to the single `diff` hunk past `maxD`.
    static func wordEdits(_ a: String, _ b: String, offset: Int = 0, maxD: Int = 400) -> [TextEdit] {
        guard let whole = diff(a, b, offset: offset) else { return [] }
        let x = Array(a.utf16)
        let y = Array(b.utf16)
        let ta = tokens(x)
        let tb = tokens(y)
        guard ta.count > 1 || tb.count > 1,
              let hunks = lineHunks(ta, tb, maxD: maxD), hunks.count > 1 else { return [whole] }
        // Token index → UTF-16 offset.
        var offA = [0]
        for t in ta { offA.append(offA[offA.count - 1] + t.count) }
        var offB = [0]
        for t in tb { offB.append(offB[offB.count - 1] + t.count) }
        // Hunks as UTF-16 ranges, merged across short unchanged gaps.
        var spans: [(a0: Int, a1: Int, b0: Int, b1: Int)] = hunks.map { (offA[$0.0], offA[$0.1], offB[$0.2], offB[$0.3]) }
        var merged: [(a0: Int, a1: Int, b0: Int, b1: Int)] = []
        for s in spans {
            if let last = merged.last {
                let gap = s.a0 - last.a1
                let before = max(last.a1 - last.a0, last.b1 - last.b0)
                let after = max(s.a1 - s.a0, s.b1 - s.b0)
                if gap <= before, gap <= after {
                    merged[merged.count - 1] = (last.a0, s.a1, last.b0, s.b1)
                    continue
                }
            }
            merged.append(s)
        }
        spans = merged
        var edits: [TextEdit] = []
        for s in spans {
            let sa = String(decoding: x[s.a0..<s.a1], as: UTF16.self)
            let sb = String(decoding: y[s.b0..<s.b1], as: UTF16.self)
            if let e = diff(sa, sb, offset: offset + s.a0) { edits.append(e) }
        }
        return edits.isEmpty ? [whole] : edits
    }

    /// Word runs (letters, marks, digits, `_`), whitespace runs, and
    /// every other unit alone; a surrogate pair is one token, so no token
    /// boundary ever splits it.
    internal static func tokens(_ s: [UInt16]) -> [ArraySlice<UInt16>] {
        enum Kind { case word, space, other }
        func kind(_ u: UInt16) -> Kind {
            guard let scalar = Unicode.Scalar(u) else { return .other }
            if scalar == "_" || CharacterSet.alphanumerics.contains(scalar) { return .word }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { return .space }
            return .other
        }
        var out: [ArraySlice<UInt16>] = []
        var i = 0
        while i < s.count {
            let u = s[i]
            if isHigh(u), i + 1 < s.count, isLow(s[i + 1]) {
                out.append(s[i..<(i + 2)])
                i += 2
                continue
            }
            let k = kind(u)
            var j = i + 1
            if k != .other {
                while j < s.count, !isHigh(s[j]), kind(s[j]) == k { j += 1 }
            }
            out.append(s[i..<j])
            i = j
        }
        return out
    }
}
