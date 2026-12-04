import Foundation

/// An accepted AI proposal on a SERVER note, as a `note.edit` op for the
/// executor (SPEC-AI §7, CRDT-CLIENT-PROTOCOL §14.4–14.5).
///
/// Why not the live socket: a session never yields `ai:*` — the server
/// derives the origin from the credential, so text sent over the note's
/// WebSocket is recorded as the person's own edit. The accepted hunks go
/// to `POST /api/vaults/:vault/ops` with the Mac's `lpk_` instead: the
/// server records `ai:mac`, makes a changeset ("Desfazer alteração da
/// IA") and broadcasts the result to the open editor like any peer's
/// update.
///
/// `note.edit` addresses text by content (`old_text`, `occurrence`), so
/// every hunk carries enough surrounding text to be unique in the note:
/// a concurrent edit elsewhere cannot move it, and a concurrent edit of
/// that very context answers `409 stale_address` (nothing is guessed).
/// The server trims each replacement back to the minimal ranged edit.
public enum AIAcceptWire {
    /// `note.edit` takes at most 50 spans.
    public static let maxSpans = 50
    /// Context grows on both sides up to this many UTF-16 units looking
    /// for a unique `old_text`; past it `occurrence` pins the span.
    static let maxContext = 256

    /// One `note.edit` span.
    public struct Span: Sendable, Equatable {
        public var oldText: String
        public var newText: String
        /// 1-based, only when `oldText` is not unique in the note.
        public var occurrence: Int?
    }

    /// The spans for sequential `edits` on `text`; nil when they cannot
    /// be expressed (no change, an empty note, edits that overlap).
    public static func spans(text: String, edits: [TextEdit]) -> [Span]? {
        guard var flat = original(edits.filter { !$0.isNoOp }) else { return nil }
        let ns = text as NSString
        guard !flat.isEmpty, flat.allSatisfy({ $0.location >= 0 && $0.location + $0.length <= ns.length }) else { return nil }
        // Too many hunks: fuse the closest neighbours (the text between
        // them rides along unchanged).
        while flat.count > maxSpans {
            var best = 0, gap = Int.max
            for i in 0..<(flat.count - 1) {
                let g = flat[i + 1].location - (flat[i].location + flat[i].length)
                if g < gap { gap = g; best = i }
            }
            let a = flat[best], b = flat[best + 1]
            let between = ns.substring(with: NSRange(location: a.location + a.length, length: b.location - a.location - a.length))
            flat[best] = TextEdit(location: a.location, length: b.location + b.length - a.location,
                                  replacement: a.replacement + between + b.replacement)
            flat.remove(at: best + 1)
        }
        var out: [Span] = []
        for e in flat {
            guard let s = span(ns, e) else { return nil }
            out.append(s)
        }
        return out
    }

    /// `note.edit` args: `{"edits": [{old_text, new_text, occurrence?}]}`.
    public static func noteEditArgs(text: String, edits: [TextEdit]) -> JV? {
        guard let spans = spans(text: text, edits: edits) else { return nil }
        let list: [JV] = spans.map { s in
            let o = JV.emptyObj()
            o.set("old_text", .str(s.oldText))
            o.set("new_text", .str(s.newText))
            if let n = s.occurrence { o.set("occurrence", .int(n)) }
            return o
        }
        let args = JV.emptyObj()
        args.set("edits", .arr(list))
        return args
    }

    /// Sequential edits → edits in the ORIGINAL text's coordinates,
    /// ascending and disjoint; nil when one edit lands inside text an
    /// earlier one inserted, or two overlap.
    static func original(_ edits: [TextEdit]) -> [TextEdit]? {
        var applied: [TextEdit] = []
        var out: [TextEdit] = []
        for e in edits {
            var start = e.location, end = e.location + e.length
            for p in applied.reversed() {
                guard let s = back(start, through: p), let t = back(end, through: p) else { return nil }
                start = s
                end = t
            }
            applied.append(e)
            out.append(TextEdit(location: start, length: end - start, replacement: e.replacement))
        }
        out.sort { $0.location < $1.location }
        for i in out.indices.dropFirst() {
            let prev = out[i - 1]
            if out[i].location < prev.location + prev.length { return nil }
            // Two inserts at one gap have no defined order.
            if out[i].location == prev.location, out[i].length == 0 || prev.length == 0 { return nil }
        }
        return out
    }

    /// A position after `p` back to before it (nil inside its insert).
    private static func back(_ pos: Int, through p: TextEdit) -> Int? {
        if pos <= p.location { return pos }
        if pos >= p.location + p.replacementLength { return pos - p.delta }
        return nil
    }

    private static func span(_ ns: NSString, _ e: TextEdit) -> Span? {
        guard ns.length > 0 else { return nil }
        var k = 0
        while true {
            var lo = max(0, e.location - k), hi = min(ns.length, e.location + e.length + k)
            // Whole characters only (never half a surrogate pair).
            if lo > 0, lo < ns.length { lo = min(lo, ns.rangeOfComposedCharacterSequence(at: lo).location) }
            if hi < ns.length, hi > 0 { hi = NSMaxRange(ns.rangeOfComposedCharacterSequence(at: hi - 1)) }
            if hi > lo {
                let old = ns.substring(with: NSRange(location: lo, length: hi - lo))
                let new = ns.substring(with: NSRange(location: lo, length: e.location - lo)) + e.replacement
                    + ns.substring(with: NSRange(location: e.location + e.length, length: hi - e.location - e.length))
                let hits = occurrences(of: old, in: ns, upTo: lo)
                if hits.total == 1 || k >= maxContext || (lo == 0 && hi == ns.length) {
                    return Span(oldText: old, newText: new, occurrence: hits.total == 1 ? nil : hits.index)
                }
            }
            k = k == 0 ? 8 : k * 2
        }
    }

    /// How many times `needle` occurs in `ns` (overlapping, like the
    /// planner's scan) and the 1-based index of the hit at `at`.
    static func occurrences(of needle: String, in ns: NSString, upTo at: Int) -> (total: Int, index: Int) {
        var total = 0, index = 0
        var from = 0
        while from < ns.length {
            let r = ns.range(of: needle, options: [.literal], range: NSRange(location: from, length: ns.length - from))
            if r.location == NSNotFound { break }
            total += 1
            if r.location == at { index = total }
            from = r.location + 1
        }
        return (total, index)
    }
}
