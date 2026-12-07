import Foundation

/// Scroll sync between the source editor and the split preview (web
/// `lib/scroll-sync.ts`). The preview's top-level blocks know the source
/// line they start at; measuring their offsets gives a monotonic table
/// line → y, and both directions interpolate linearly inside a block so
/// a long paragraph or code block scrolls the other side smoothly.
public enum ScrollSync {
    public struct Anchor: Equatable, Sendable {
        /// 0-based source line (fractional for the end sentinel).
        public var line: Double
        /// Offset of the block's top in the preview document.
        public var top: Double

        public init(line: Double, top: Double) {
            self.line = line
            self.top = top
        }
    }

    /// Sort, drop non-monotonic anchors, add a start and an end sentinel.
    public static func normalize(_ raw: [Anchor], totalLines: Int, contentHeight: Double) -> [Anchor] {
        let sorted = raw.sorted { $0.line != $1.line ? $0.line < $1.line : $0.top < $1.top }
        var out = [Anchor(line: 0, top: 0)]
        for a in sorted {
            guard let last = out.last else { continue }
            if a.line < last.line || a.top < last.top { continue }
            if a.line == last.line {
                out[out.count - 1].top = max(last.top, a.top)
                continue
            }
            out.append(a)
        }
        let last = out[out.count - 1]
        let endLine = max(Double(totalLines), last.line + 1)
        out.append(Anchor(line: endLine, top: max(contentHeight, last.top)))
        return out
    }

    private static func segment(_ anchors: [Anchor], _ key: (Anchor) -> Double, _ v: Double) -> Int {
        var lo = 0
        var hi = anchors.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if key(anchors[mid]) <= v { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Source line (fractional) → preview offset.
    public static func offset(forLine line: Double, anchors: [Anchor]) -> Double {
        guard let first = anchors.first else { return 0 }
        if line <= first.line { return first.top }
        let i = segment(anchors, { $0.line }, line)
        let a = anchors[i]
        guard i + 1 < anchors.count else { return a.top }
        let b = anchors[i + 1]
        let span = b.line - a.line
        let f = (line - a.line) / (span == 0 ? 1 : span)
        return a.top + f * (b.top - a.top)
    }

    /// Preview offset → source line (fractional).
    public static func line(forOffset top: Double, anchors: [Anchor]) -> Double {
        guard let first = anchors.first else { return 0 }
        if top <= first.top { return first.line }
        let i = segment(anchors, { $0.top }, top)
        let a = anchors[i]
        guard i + 1 < anchors.count else { return a.line }
        let b = anchors[i + 1]
        let span = b.top - a.top
        let f = (top - a.top) / (span == 0 ? 1 : span)
        return a.line + f * (b.line - a.line)
    }

    /// Which pane drives: only the side the user last touched (wheel,
    /// click, key) propagates, so a programmatic scroll of the follower
    /// never echoes back.
    public enum Side: Sendable { case source, preview }

    /// Split preview re-render delay after the last keystroke.
    public static let previewDebounce: Duration = .milliseconds(120)

    /// Divider ratio bounds (editor share of the width).
    public static let ratioRange: ClosedRange<Double> = 0.25...0.75

    public static func clampRatio(_ r: Double) -> Double {
        guard r.isFinite else { return 0.5 }
        return min(ratioRange.upperBound, max(ratioRange.lowerBound, r))
    }
}

/// Hint mode (Vimium style): prefix-free home-row labels for every
/// visible clickable thing (web `lib/hints.ts`).
public enum HintLabels {
    /// SPEC-NAVEGACAO §3.4: home row first, no navigation / hand keys.
    public static let alphabet = Array("sadfjklewcmpgh")
    /// 14 + 13 · 14: the most targets one overlay labels.
    public static let maxTargets = 196

    /// `n` prefix-free labels, as short as possible (SPEC-NAVEGACAO §3.4):
    /// up to `k` targets get single letters; beyond that the last `p`
    /// letters become two-letter prefixes, `p = ceil((n - k) / (k - 1))`,
    /// and the first `k - p` letters stay single labels. Vectors:
    /// `spec/vectors/hints/labels.json`. More than `maxTargets` is
    /// truncated (the caller drops the farthest targets first).
    public static func make(_ n: Int, alphabet: [Character] = alphabet) -> [String] {
        let k = alphabet.count
        guard n > 0, k > 1 else { return [] }
        let n = min(n, k + (k - 1) * k)
        if n <= k { return alphabet.prefix(n).map { String($0) } }
        let p = (n - k + k - 2) / (k - 1)
        var out = alphabet.prefix(k - p).map { String($0) }
        for prefix in alphabet.suffix(p) {
            for second in alphabet {
                if out.count == n { return out }
                out.append(String(prefix) + String(second))
            }
        }
        return out
    }

    /// Labels still matching `typed`; `hit` when one equals it.
    public static func filter(_ labels: [String], typed: String) -> (live: [Int], hit: Int?) {
        var live: [Int] = []
        var hit: Int?
        for (i, l) in labels.enumerated() {
            if l.hasPrefix(typed) { live.append(i) }
            if l == typed { hit = i }
        }
        return (live, hit)
    }
}

/// The typing half of hint mode: letters narrow the labels until one
/// matches exactly (that target is activated), anything else cancels.
public struct HintPicker: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// Labels still match: keep the overlay up.
        case pending
        /// Nothing matches or the key was not a letter: close.
        case cancelled
        /// The label of target `index` is complete.
        case hit(Int)
    }

    public let labels: [String]
    public private(set) var typed = ""

    public init(labels: [String]) { self.labels = labels }

    public var live: [Int] { HintLabels.filter(labels, typed: typed).live }

    /// A typed key (`nil` = not a single letter).
    public mutating func type(_ letter: String?) -> Outcome {
        guard let c = letter?.lowercased(), c.count == 1, c.first?.isLetter == true else { return .cancelled }
        typed += c
        let (live, hit) = HintLabels.filter(labels, typed: typed)
        if let hit { return .hit(hit) }
        return live.isEmpty ? .cancelled : .pending
    }

    /// Backspace: false when nothing was typed (the overlay closes).
    public mutating func backspace() -> Bool {
        if typed.isEmpty { return false }
        typed.removeLast()
        return true
    }
}
