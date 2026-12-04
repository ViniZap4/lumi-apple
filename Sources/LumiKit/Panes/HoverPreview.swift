import Foundation

// Hover link preview (SPEC-PARTE2 §4). Port of the web's
// `hover-preview.ts`: the timing (`HoverIntent`) and the excerpt the card
// renders. The card itself renders the excerpt through the shared prose
// renderer — never raw.

public enum HoverPreview {
    /// A link must be hovered this long before the card shows.
    public static let delay: TimeInterval = 0.35
    /// Leaving the link and the card hides it after this grace (so the
    /// pointer can travel from the link onto the card; DESIGN 1202: 300 ms).
    public static let hideGrace: TimeInterval = 0.30
    /// The card's largest size (DESIGN 1202: max 420×360).
    public static let cardSize = CGSize(width: 420, height: 360)
    /// Gap between the link and the card.
    public static let cardGap: CGFloat = 6

    /// Where the card goes for a link at `anchor` in a container of
    /// `container` size (top-left origin): below the link, or above when
    /// it does not fit; kept 8 pt inside the container.
    public static func place(anchor: CGRect, size: CGSize, container: CGSize) -> CGRect {
        let x = min(max(8, anchor.minX - 12), max(8, container.width - size.width - 8))
        let below = anchor.maxY + cardGap
        let y = below + size.height <= container.height - 8 ? below : max(8, anchor.minY - size.height - cardGap)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The "safe corridor" from a link to its card: the triangle from the
    /// pointer's exit point to the card's near edge, plus the gap band
    /// between them. A pointer inside it is travelling to the card, so
    /// leaving the link there must not close the card.
    public static func inCorridor(_ p: CGPoint, link: CGRect, card: CGRect, from exit: CGPoint? = nil) -> Bool {
        if link.insetBy(dx: -2, dy: -2).contains(p) || card.contains(p) { return true }
        let cardBelow = card.minY >= link.midY
        let nearY = cardBelow ? card.minY : card.maxY
        // The gap band between link and card, as wide as both.
        let lo = min(link.minX, card.minX), hi = max(link.maxX, card.maxX)
        let bandTop = cardBelow ? link.maxY : nearY
        let bandBottom = cardBelow ? nearY : link.minY
        if p.x >= lo, p.x <= hi, p.y >= bandTop - 1, p.y <= bandBottom + 1 { return true }
        // Safe triangle: apex at the exit point, base on the card's edge.
        let apex = exit ?? CGPoint(x: link.midX, y: cardBelow ? link.maxY : link.minY)
        return pointInTriangle(p, apex, CGPoint(x: card.minX, y: nearY), CGPoint(x: card.maxX, y: nearY))
    }

    static func pointInTriangle(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
        func sign(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> CGFloat {
            (p1.x - p3.x) * (p2.y - p3.y) - (p2.x - p3.x) * (p1.y - p3.y)
        }
        let d1 = sign(p, a, b), d2 = sign(p, b, c), d3 = sign(p, c, a)
        let neg = d1 < 0 || d2 < 0 || d3 < 0
        let pos = d1 > 0 || d2 > 0 || d3 > 0
        return !(neg && pos)
    }
    public static let excerptLines = 40

    /// Strip a leading YAML frontmatter block.
    public static func stripFrontmatter(_ src: String) -> String {
        guard src.hasPrefix("---\n") || src.hasPrefix("---\r\n") else { return src }
        let lines = src.split(separator: "\n", omittingEmptySubsequences: false)
        var offset = lines[0].count + 1
        for line in lines.dropFirst() {
            let t = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            offset += line.count + 1
            if t == "---" || t == "..." {
                let idx = src.index(src.startIndex, offsetBy: min(offset, src.count))
                return String(src[idx...])
            }
        }
        return src
    }

    /// The first `lines` lines of a note body (frontmatter dropped,
    /// leading blank lines skipped). A fence left open at the cut is
    /// closed so the rest of the card does not turn into code.
    public static func excerpt(_ body: String, lines: Int = excerptLines) -> (text: String, truncated: Bool) {
        cut(trimmedBody(body), lines: lines)
    }

    /// Lines a heading / block card keeps (the whole note, short of a
    /// pathological one; always past the target).
    public static let anchoredLines = 1_500

    /// A `[[nota#Título]]` / `[[nota#^id]]` card (DESIGN 1202): the WHOLE
    /// note (frontmatter dropped, leading blank lines skipped), and the
    /// line of the heading / block in that text — the card scrolls there
    /// and flashes it. `line` is nil when the target is missing (the card
    /// shows the note from the top).
    public static func anchored(_ body: String, subpath: String) -> (text: String, line: Int?, truncated: Bool) {
        let text = trimmedBody(body)
        let line = Transclusion.anchorLine(in: text, subpath: subpath)
        let c = cut(text, lines: max(anchoredLines, (line ?? 0) + 80))
        return (c.text, line, c.truncated)
    }

    /// Frontmatter dropped, leading blank lines skipped.
    static func trimmedBody(_ body: String) -> String {
        var text = stripFrontmatter(body)
        while let first = text.firstIndex(of: "\n"), text[..<first].allSatisfy({ $0.isWhitespace }) {
            text = String(text[text.index(after: first)...])
        }
        return text
    }

    /// The first `lines` lines; a fence left open at the cut is closed.
    static func cut(_ text: String, lines: Int) -> (text: String, truncated: Bool) {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false)
        let truncated = all.count > lines
        var cut = all.prefix(lines).map(String.init)
        var fence: String?
        for l in cut {
            let trimmed = l.drop { $0 == " " }
            guard l.count - trimmed.count <= 3 else { continue }
            let marker: String
            if trimmed.hasPrefix("```") {
                marker = String(trimmed.prefix { $0 == "`" })
            } else if trimmed.hasPrefix("~~~") {
                marker = String(trimmed.prefix { $0 == "~" })
            } else { continue }
            if let f = fence {
                if marker.first == f.first, marker.count >= f.count { fence = nil }
            } else {
                fence = marker
            }
        }
        if let fence { cut.append(fence) }
        var out = cut.joined(separator: "\n")
        while out.last?.isWhitespace == true { out.removeLast() }
        return (out, truncated)
    }

    /// Relative "updated" label (`just now`, `5 min ago`, `3 days ago`,
    /// then the date).
    public static func updatedLabel(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let s = max(0, Int((now.timeIntervalSince(date)).rounded()))
        if s < 45 { return L("links.updated.just_now") }
        let m = Int((Double(s) / 60).rounded())
        if m < 60 { return L("links.updated.minutes", m) }
        let h = Int((Double(m) / 60).rounded())
        if h < 24 { return L("links.updated.hours", h) }
        let d = Int((Double(h) / 24).rounded())
        if d < 14 { return L("links.updated.days", d) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

/// Injectable one-shot timers (tests drive them by hand).
@MainActor
public protocol HoverTimers {
    func schedule(_ seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> AnyObject
    func cancel(_ handle: AnyObject)
}

@MainActor
public final class MainQueueHoverTimers: HoverTimers {
    private final class Handle {
        var cancelled = false
    }

    public init() {}

    public func schedule(_ seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> AnyObject {
        let h = Handle()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            if !h.cancelled { fire() }
        }
        return h
    }

    public func cancel(_ handle: AnyObject) {
        (handle as? Handle)?.cancelled = true
    }
}

/// Hover timing: show after `delay` on one link, keep while the pointer
/// is on the link OR the card, hide after `grace` once it left both.
/// While the pointer is on the card, link events from the text under it
/// (its tracking areas still see the moves) are ignored.
@MainActor
public final class HoverIntent<Target> {
    private var showTimer: AnyObject?
    private var hideTimer: AnyObject?
    private var pendingKey: String?
    /// Key of the target whose card is showing.
    public private(set) var shownKey: String?
    /// The pointer is over the card.
    public private(set) var pointerOnCard = false

    private let onShow: (Target) -> Void
    private let onHide: () -> Void
    private let timers: HoverTimers
    private let delay: TimeInterval
    private let grace: TimeInterval

    public init(timers: HoverTimers = MainQueueHoverTimers(), delay: TimeInterval = HoverPreview.delay,
                grace: TimeInterval = HoverPreview.hideGrace,
                onShow: @escaping (Target) -> Void, onHide: @escaping () -> Void) {
        self.timers = timers
        self.delay = delay
        self.grace = grace
        self.onShow = onShow
        self.onHide = onHide
    }

    /// The pointer entered a link.
    public func enter(_ target: Target, key: String) {
        // The text under the card still reports its links: not ours.
        if pointerOnCard, shownKey != nil { return }
        clearHide()
        if key == shownKey || key == pendingKey { return }
        clearShow()
        pendingKey = key
        showTimer = timers.schedule(delay) { [weak self] in
            guard let self else { return }
            self.showTimer = nil
            self.pendingKey = nil
            self.shownKey = key
            self.onShow(target)
        }
    }

    /// The pointer left the link (or the card).
    public func leave() {
        clearShow()
        pendingKey = nil
        guard !pointerOnCard, shownKey != nil, hideTimer == nil else { return }
        hideTimer = timers.schedule(grace) { [weak self] in
            self?.hideTimer = nil
            self?.hide()
        }
    }

    /// The pointer is over the card: keep it.
    public func hold() { cardEnter() }

    /// The pointer entered the card.
    public func cardEnter() {
        pointerOnCard = true
        clearHide()
        clearShow()
        pendingKey = nil
    }

    /// The pointer left the card: the grace starts.
    public func cardLeave() {
        pointerOnCard = false
        leave()
    }

    /// Shown without hovering (`K`): no delay.
    public func showNow(_ target: Target, key: String) {
        cancel()
        shownKey = key
        onShow(target)
    }

    public func hide() {
        cancel()
        pointerOnCard = false
        if shownKey != nil {
            shownKey = nil
            onHide()
        }
    }

    /// Drop pending timers; the card state is unchanged.
    public func cancel() {
        clearShow()
        clearHide()
        pendingKey = nil
    }

    private func clearShow() {
        if let t = showTimer { timers.cancel(t) }
        showTimer = nil
    }

    private func clearHide() {
        if let t = hideTimer { timers.cancel(t) }
        hideTimer = nil
    }
}
