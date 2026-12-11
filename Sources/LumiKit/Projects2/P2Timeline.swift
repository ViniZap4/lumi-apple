import Foundation

// The panel's activity timeline and in-place body edit (SPEC-QUADRO-VIVO
// §11, LUMI-291 / LUMI-245). Pure: the view draws the events; the model
// turns an edited body into one minimal `note.edit` replacement.

/// One event on the panel's timeline, in order.
public enum P2TimelineEvent: Equatable, Sendable {
    /// "… N antes": older stops the trail display folds (§5.2).
    case before(Int)
    /// The first shown stop of a trail that starts here ("começou em").
    case start(String)
    /// A recorded hop into `to` (`ret`: a return); `at` only on the last
    /// hop (the trail's one instant, book-floating "YYYY-MM-DD HH:MM").
    case hop(to: String, ret: Bool, at: String?)
    /// A comment thread (root + replies), by its root id.
    case thread(String)
}

public enum P2Timeline {
    /// Trail hops first (path order; they carry no instant), then the
    /// threads in document order, with the last hop placed by its instant
    /// among the threads when the trail has one.
    public static func events(trail: QVTrailView?, lastAt: String?, threads: [QVCommentThread], comments: [QVComment]) -> [P2TimelineEvent] {
        var hops: [P2TimelineEvent] = []
        if let v = trail, !v.shown.isEmpty {
            if v.before > 0 { hops.append(.before(v.before)) } else { hops.append(.start(v.shown[0])) }
            for i in v.shown.indices.dropFirst() {
                let ret = v.returnHops.indices.contains(i - 1) && v.returnHops[i - 1]
                hops.append(.hop(to: v.shown[i], ret: ret, at: i == v.shown.count - 1 ? lastAt : nil))
            }
            if v.before > 0 {
                // the first shown stop of a folded trail is a hop too
                hops.insert(.hop(to: v.shown[0], ret: false, at: v.shown.count == 1 ? lastAt : nil), at: 1)
            }
        }
        let byID = Dictionary(comments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = hops
        var last: P2TimelineEvent?
        if let l = hops.last, case let .hop(_, _, at?) = l, !at.isEmpty {
            last = l
            out.removeLast()
        }
        for t in threads {
            if let l = last, case let .hop(_, _, at?) = l, let root = byID[t.root], root.at > at {
                out.append(l)
                last = nil
            }
            out.append(.thread(t.root))
        }
        if let l = last { out.append(l) }
        return out
    }

    /// The trail's instant (RFC 3339) as a floating minute in `tz`.
    public static func floating(_ rfc3339: String?, tz: TimeZone = .current) -> String? {
        guard let s = rfc3339, let d = QVTime.parseRFC3339(s) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }
}

/// The panel body's in-place editor (LUMI-245): what is editable and the
/// one minimal replacement a save sends.
public enum P2BodyEdit {
    /// The editable part of a note body: everything before the comments
    /// section (comment callouts are written by `comment.*` only).
    public static func editable(_ body: String, comments: [QVComment]) -> String {
        let lines = body.components(separatedBy: "\n")
        var cut = lines.count
        if let first = comments.map(\.line).min() { cut = min(cut, first - 1) }
        // the comments heading just above the first comment
        var i = min(cut, lines.count) - 1
        while i >= 0, lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i -= 1 }
        if i >= 0, cut < lines.count, isCommentsHeading(lines[i]) { cut = i }
        if comments.isEmpty, let h = lines.lastIndex(where: isCommentsHeading) { cut = h }
        var text = lines.prefix(max(0, cut)).joined(separator: "\n")
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    static func isCommentsHeading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("#") else { return false }
        let name = t.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return name == "comentarios" || name == "comments"
    }

    /// One `note.edit` replacement turning `old` (the editable text, found
    /// in `full`) into `new`: the changed span widened only until it is
    /// non-empty and occurs once in `full`. nil = nothing changed.
    public static func replacement(old: String, new: String, full: String) -> (old: String, new: String)? {
        guard old != new else { return nil }
        let a = Array(old.utf16), b = Array(new.utf16)
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var s = 0
        while s < a.count - p, s < b.count - p, a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
        var lo = p, hi = a.count - s           // old span [lo, hi)
        var nlo = p, nhi = b.count - s         // new span
        // keep whole UTF-16 pairs: never split a surrogate
        func isLow(_ u: UInt16) -> Bool { (0xDC00...0xDFFF).contains(u) }
        func str(_ u: ArraySlice<UInt16>) -> String { String(decoding: Array(u), as: UTF16.self) }
        while true {
            while lo > 0, lo < a.count, isLow(a[lo]) { lo -= 1; nlo -= 1 }
            while hi < a.count, isLow(a[hi]) { hi += 1; nhi += 1 }
            let o = str(a[lo..<hi])
            if !o.isEmpty, occurrences(o, in: full) == 1 { return (o, str(b[nlo..<nhi])) }
            if lo == 0, hi == a.count {
                return o.isEmpty ? nil : (o, str(b[nlo..<nhi]))
            }
            // widen one character each side (prefer the line's context)
            if lo > 0 { lo -= 1; nlo -= 1 }
            if hi < a.count { hi += 1; nhi += 1 }
        }
    }

    static func occurrences(_ needle: String, in hay: String) -> Int {
        var n = 0
        var r = hay.startIndex..<hay.endIndex
        while let f = hay.range(of: needle, range: r) {
            n += 1
            if n > 1 { return n }
            r = hay.index(after: f.lowerBound)..<hay.endIndex
        }
        return n
    }
}
