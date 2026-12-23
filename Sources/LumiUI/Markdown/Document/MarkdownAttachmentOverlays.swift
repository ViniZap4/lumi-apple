import SwiftUI
import LumiKit

#if canImport(AppKit)
import AppKit
typealias MarkdownPlatformView = NSView
#else
import UIKit
typealias MarkdownPlatformView = UIView
#endif

/// Attachment `(object, rect)` pairs laid out inside `rect` (text
/// container coordinates). Forces layout for that rect only, so cost is
/// proportional to what is on screen, not to the note length.
@MainActor
func markdownAttachments(in layoutManager: NSTextLayoutManager, rect: CGRect) -> [(MarkdownBlockAttachment, CGRect)] {
    guard let contentManager = layoutManager.textContentManager else { return [] }
    layoutManager.ensureLayout(for: rect)
    let start = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(0, rect.minY)))?.rangeInElement.location
        ?? layoutManager.documentRange.location
    var out: [(MarkdownBlockAttachment, CGRect)] = []
    layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
        let frame = fragment.layoutFragmentFrame
        if frame.minY > rect.maxY { return false }
        guard let paragraph = fragment.textElement as? NSTextParagraph else { return true }
        let text = paragraph.attributedString
        guard text.length > 0 else { return true }
        let base = fragment.rangeInElement.location
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length), options: []) { value, range, _ in
            guard let attachment = value as? MarkdownBlockAttachment,
                  let location = contentManager.location(base, offsetBy: range.location)
            else { return }
            let local = fragment.frameForTextAttachment(at: location)
            guard local.width > 0, local.height > 0 else { return }
            out.append((attachment, local.offsetBy(dx: frame.minX, dy: frame.minY)))
        }
        return true
    }
    return out
}

/// Mounts the real SwiftUI views (KaTeX, Mermaid, media) over the
/// rectangles reserved by `MarkdownBlockAttachment`s — only for
/// attachments within about a screen of the viewport. This is what makes
/// the read pane genuinely lazy: a note with 200 diagrams creates web
/// views for the handful you can see, not for all 200.
@MainActor
final class MarkdownAttachmentOverlays {
    #if canImport(AppKit)
    private typealias Host = NSHostingView<MarkdownAttachmentContent>
    #else
    private typealias Host = UIHostingController<MarkdownAttachmentContent>
    #endif

    private struct Mounted {
        var attachment: MarkdownBlockAttachment
        let host: Host
        var width: CGFloat
        /// Editable table grids: the table's index among the note's
        /// top-level tables.
        var tableAnchor: TableAnchor?
        var view: MarkdownPlatformView {
            #if canImport(AppKit)
            host
            #else
            host.view
            #endif
        }
    }

    weak var container: MarkdownPlatformView?
    weak var layoutManager: NSTextLayoutManager?
    /// Text-container origin in `container` coordinates.
    var containerOrigin: () -> CGPoint = { .zero }
    /// Visible rect in `container` coordinates.
    var visibleRect: () -> CGRect = { .zero }
    /// Called (coalesced, next run-loop turn) after attachment heights
    /// changed and layout was invalidated, so the host can re-run viewport
    /// layout and then `layout()` again.
    var relayout: () -> Void = {}

    var environment: MarkdownHostedEnvironment {
        didSet { environmentGeneration &+= 1 }
    }

    /// The host's view under the title (`MarkdownHeader.accessory`): a new
    /// value re-roots only the mounted accessory hosts, in place (their
    /// SwiftUI state stays).
    var accessory: AnyView? {
        didSet {
            for (_, entry) in mounted {
                guard case .accessory = entry.attachment.payload else { continue }
                update(entry.host, attachment: entry.attachment, width: entry.width, anchor: entry.tableAnchor)
            }
        }
    }

    private var mounted: [ObjectIdentifier: Mounted] = [:]
    /// Hint targets registered inside a mounted host (`lumiHint`), by
    /// attachment, in that host's own space (top-left origin).
    struct HostedHint {
        var rect: CGRect
        var action: @MainActor () -> Void
        var elsewhere: (@MainActor () -> Void)?
    }
    private var hostedHints: [ObjectIdentifier: [String: HostedHint]] = [:]
    /// The named space a hosted root measures its hint frames in.
    static let hostedHintSpace = "lumi.hosted-hints"
    private var environmentGeneration = 0
    private var mountedGeneration: [ObjectIdentifier: Int] = [:]
    private var invalidationScheduled = false
    /// Attachments whose laid-out slot no longer matches their height:
    /// their paragraphs are re-laid out on the next invalidation.
    private var stale = Set<ObjectIdentifier>()
    /// The height each attachment's slot was last re-laid out for.
    private var healed: [ObjectIdentifier: CGFloat] = [:]

    init(environment: MarkdownHostedEnvironment) {
        self.environment = environment
    }

    var mountedCount: Int { mounted.count }

    private var layoutScheduled = false

    /// Request a `layout()` on the next run-loop turn (coalesced). Used
    /// from inside the text view's own layout pass, where forcing TextKit
    /// layout re-entrantly could recurse.
    func setNeedsLayout() {
        guard !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in self?.runScheduledLayout() }
    }

    private func runScheduledLayout() {
        guard layoutScheduled else { return }
        layoutScheduled = false
        layout()
    }

    /// Run the deferred layout / invalidation passes now. The app gets
    /// them on the next main-queue turn; a test running on the main
    /// queue never yields one, so it drives them through this.
    func flushPending() {
        for _ in 0..<8 where layoutScheduled || invalidationScheduled {
            runScheduledLayout()
            runScheduledInvalidation()
        }
    }

    /// Position / mount / unmount hosted views for the current viewport.
    func layout() {
        guard let container, let layoutManager else { return }
        let visible = visibleRect()
        guard visible.height > 0 else { return }
        let origin = containerOrigin()
        // Mount a screen above and below so views exist before they
        // scroll in; keep (but don't reposition) views up to three
        // screens away so scrolling back and forth doesn't thrash web
        // views; drop anything beyond.
        let mountRect = visible.insetBy(dx: 0, dy: -visible.height)
        let keepRect = visible.insetBy(dx: 0, dy: -3 * visible.height)
        let containerRect = mountRect.offsetBy(dx: -origin.x, dy: -origin.y)

        var seen = Set<ObjectIdentifier>()
        let ordinals = environment.tableHost != nil ? tableOrdinals() : [:]
        let placed = markdownAttachments(in: layoutManager, rect: containerRect)
        let placedKeys = Set(placed.map { ObjectIdentifier($0.0) })
        for (attachment, rect) in placed {
            var key = ObjectIdentifier(attachment)
            seen.insert(key)
            let anchor = ordinals[key].map { TableAnchor.ordinal($0) }
            // An edited table is a new attachment: hand it the old grid
            // host (same table index), so the field being typed in stays.
            if mounted[key] == nil, let anchor,
               let old = mounted.first(where: { !placedKeys.contains($0.key) && $0.value.tableAnchor == anchor })?.key,
               var entry = mounted.removeValue(forKey: old) {
                mountedGeneration.removeValue(forKey: old)
                entry.attachment = attachment
                entry.width = -1
                mounted[key] = entry
                mountedGeneration[key] = -1
            }
            key = ObjectIdentifier(attachment)
            let frame = CGRect(
                x: rect.minX + origin.x,
                y: rect.minY + origin.y,
                width: rect.width,
                height: attachment.height(at: rect.width)
            ).integral
            if var entry = mounted[key] {
                if entry.width != frame.width || mountedGeneration[key] != environmentGeneration || entry.tableAnchor != anchor {
                    entry.width = frame.width
                    entry.tableAnchor = anchor
                    update(entry.host, attachment: attachment, width: frame.width, anchor: anchor)
                    mounted[key] = entry
                    mountedGeneration[key] = environmentGeneration
                    // A new width (pane resize, split preview) wraps the
                    // content differently: measure now, not a frame late.
                    if record(height: measure(entry.host, width: frame.width), for: attachment, width: frame.width) {
                        stale.insert(key)
                    }
                }
                if entry.view.frame != frame { entry.view.frame = frame }
            } else {
                let host = makeHost(attachment: attachment, width: frame.width, anchor: anchor)
                let entry = Mounted(attachment: attachment, host: host, width: frame.width, tableAnchor: anchor)
                mounted[key] = entry
                mountedGeneration[key] = environmentGeneration
                entry.view.frame = frame
                container.addSubview(entry.view)
                // Synchronous first measurement: SwiftUI lays the root out
                // right here, so content with a known size lands at its
                // real height on the very first pass.
                if record(height: measure(host, width: frame.width), for: attachment, width: frame.width) {
                    entry.view.frame.size.height = attachment.height(at: frame.width)
                    stale.insert(key)
                }
            }
            // The slot TextKit laid out must be the height the view is
            // drawn at. It is not when the height was learned elsewhere:
            // measured while this block sat outside the viewport (its
            // fragment kept the estimate), or by another view sharing the
            // attachment (split preview, another pane, fragment cache) —
            // either way the next block would sit under the view.
            // Once per (attachment, height): a slot TextKit will not
            // match must not turn into an invalidation loop.
            let want = attachment.height(at: rect.width)
            if abs(rect.height - want) > 0.5, healed[key] != want {
                healed[key] = want
                stale.insert(key)
            }
        }

        for (key, entry) in mounted where !seen.contains(key) {
            // Not in the mount band: either scrolled far away or removed
            // from the document. Anything still inside the keep band but
            // unseen is a removed attachment (a live one would have been
            // enumerated), so it goes too.
            if !entry.view.frame.intersects(keepRect) || entry.view.frame.intersects(mountRect) {
                unmount(key)
            }
        }
        if !stale.isEmpty { scheduleInvalidation() }
    }

    /// Mounted hosted views with their frames (container coordinates):
    /// hint mode labels the code blocks' copy buttons from these.
    var mountedViews: [(attachment: MarkdownBlockAttachment, frame: CGRect)] {
        mounted.values.map { ($0.attachment, $0.view.frame) }
    }

    /// Hint targets registered inside mounted hosts, in container
    /// coordinates (both the host and the text view are flipped).
    func hostedHintTargets() -> [(id: String, rect: CGRect, action: @MainActor () -> Void, elsewhere: (@MainActor () -> Void)?)] {
        var out: [(id: String, rect: CGRect, action: @MainActor () -> Void, elsewhere: (@MainActor () -> Void)?)] = []
        for (key, hints) in hostedHints {
            guard let entry = mounted[key] else { continue }
            let origin = entry.view.frame.origin
            for (id, h) in hints.sorted(by: { $0.key < $1.key }) {
                out.append((id, h.rect.offsetBy(dx: origin.x, dy: origin.y), h.action, h.elsewhere))
            }
        }
        return out
    }

    /// A registrar for one host's `lumiHint`s (the accessory, and what
    /// waits for a press in a media block).
    private func hintRegistrar(for attachment: MarkdownBlockAttachment) -> LumiHintRegistrar {
        let key = ObjectIdentifier(attachment)
        return LumiHintRegistrar(space: Self.hostedHintSpace, set: { [weak self] id, frame, action, elsewhere in
            self?.hostedHints[key, default: [:]][id] = HostedHint(rect: frame, action: action, elsewhere: elsewhere)
        }, remove: { [weak self] id in
            self?.hostedHints[key]?.removeValue(forKey: id)
        })
    }

    /// Drop hosts whose attachment is no longer in the document.
    func retain(only live: Set<ObjectIdentifier>) {
        let editing = environment.tableHost?.active?.anchor
        for key in mounted.keys where !live.contains(key) {
            // The grid being typed in moves to its table's new attachment
            // on the next layout instead of being torn down.
            if let editing, mounted[key]?.tableAnchor == editing { continue }
            unmount(key)
        }
    }

    func removeAll() {
        for key in Array(mounted.keys) { unmount(key) }
    }

    private func unmount(_ key: ObjectIdentifier) {
        guard let entry = mounted.removeValue(forKey: key) else { return }
        mountedGeneration.removeValue(forKey: key)
        healed.removeValue(forKey: key)
        hostedHints.removeValue(forKey: key)
        entry.view.removeFromSuperview()
    }

    // MARK: Heights

    /// Returns true if the attachment's height changed.
    @discardableResult
    private func record(height: CGFloat, for attachment: MarkdownBlockAttachment, width: CGFloat) -> Bool {
        guard height > 1, height.isFinite else { return false }
        let rounded = ceil(height)
        MarkdownAttachmentHeightCache.store(rounded, for: attachment.payload, width: width, scale: environment.style.scale)
        // Per width: the same attachment may sit in another view (split
        // preview, another pane) at another width.
        return attachment.setHeight(rounded, at: width)
    }

    private func reported(height: CGFloat, for attachment: MarkdownBlockAttachment, width: CGFloat) {
        // A late report from a root laid out at a width this view has
        // since left must not set the current width's slot.
        guard let entry = mounted[ObjectIdentifier(attachment)], entry.width == width else { return }
        if record(height: height, for: attachment, width: width) {
            stale.insert(ObjectIdentifier(attachment))
            scheduleInvalidation()
        }
    }

    /// Coalesce every height change in this turn into one layout
    /// invalidation on the next turn. Deferred because reports arrive
    /// from inside SwiftUI's layout of the hosted view; touching TextKit
    /// layout re-entrantly from there is how the old renderer looped.
    private func scheduleInvalidation() {
        guard !invalidationScheduled else { return }
        invalidationScheduled = true
        DispatchQueue.main.async { [weak self] in self?.runScheduledInvalidation() }
    }

    private func runScheduledInvalidation() {
        guard invalidationScheduled else { return }
        invalidationScheduled = false
        let stale = self.stale
        self.stale.removeAll()
        guard let layoutManager else { return }
        // The changed attachments' own paragraphs, wherever they are: a
        // table measured in the mount band (a screen below the viewport)
        // is outside `viewportRange`, and invalidating only the viewport
        // left its fragment at the estimate, so the heading and table
        // after it were drawn over its last rows once it scrolled in
        // (owner report 2026-12-03, "Comece aqui").
        for range in ranges(of: stale, in: layoutManager) {
            layoutManager.invalidateLayout(for: range)
        }
        if let viewport = layoutManager.textViewportLayoutController.viewportRange {
            layoutManager.invalidateLayout(for: viewport)
        }
        relayout()
    }

    /// Text ranges of the attachments in `keys` (document order).
    private func ranges(of keys: Set<ObjectIdentifier>, in layoutManager: NSTextLayoutManager) -> [NSTextRange] {
        guard !keys.isEmpty, let content = layoutManager.textContentManager as? NSTextContentStorage,
              let storage = content.textStorage, storage.length > 0 else { return [] }
        var out: [NSTextRange] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
            guard let a = value as? MarkdownBlockAttachment, keys.contains(ObjectIdentifier(a)),
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let r = NSTextRange(location: start, end: end) else { return }
            out.append(r)
        }
        return out
    }

    // MARK: Hosting

    /// Index of every top-level table attachment among the note's
    /// top-level tables (document order) — the reader's `TableAnchor`.
    private func tableOrdinals() -> [ObjectIdentifier: Int] {
        guard let storage = (layoutManager?.textContentManager as? NSTextContentStorage)?.textStorage else { return [:] }
        var out: [ObjectIdentifier: Int] = [:]
        var n = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            guard let a = value as? MarkdownBlockAttachment, case .table = a.payload, a.topLevel else { return }
            out[ObjectIdentifier(a)] = n
            n += 1
        }
        return out
    }

    private func rootView(attachment: MarkdownBlockAttachment, width: CGFloat, anchor: TableAnchor?) -> MarkdownAttachmentContent {
        MarkdownAttachmentContent(
            payload: attachment.payload,
            width: width,
            environment: environment,
            tableAnchor: anchor,
            accessory: { if case .accessory = attachment.payload { return accessory } else { return nil } }(),
            hints: {
                switch attachment.payload {
                case .accessory, .media: return hintRegistrar(for: attachment)
                default: return nil
                }
            }(),
            onHeight: { [weak self, weak attachment] height in
                guard let self, let attachment else { return }
                self.reported(height: height, for: attachment, width: width)
            }
        )
    }

    private func makeHost(attachment: MarkdownBlockAttachment, width: CGFloat, anchor: TableAnchor?) -> Host {
        #if canImport(AppKit)
        let host = NSHostingView(rootView: rootView(attachment: attachment, width: width, anchor: anchor))
        host.sizingOptions = []
        host.setAccessibilityLabel(attachment.spokenText)
        return host
        #else
        let host = UIHostingController(rootView: rootView(attachment: attachment, width: width, anchor: anchor))
        host.sizingOptions = []
        host.view.backgroundColor = .clear
        host.view.accessibilityLabel = attachment.spokenText
        return host
        #endif
    }

    private func update(_ host: Host, attachment: MarkdownBlockAttachment, width: CGFloat, anchor: TableAnchor?) {
        host.rootView = rootView(attachment: attachment, width: width, anchor: anchor)
    }

    private func measure(_ host: Host, width: CGFloat) -> CGFloat {
        #if canImport(AppKit)
        // The host runs with no sizing options (its frame is ours), which
        // makes `fittingSize` zero: measure the natural height once with
        // the intrinsic size on, then hand the frame back.
        host.sizingOptions = [.intrinsicContentSize]
        let h = host.fittingSize.height
        host.sizingOptions = []
        return h
        #else
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        #endif
    }
}

/// Horizontal text inset that centres a `readingWidth` column, matching
/// the old `.frame(maxWidth: readingWidth).padding(.horizontal, 48)`.
func markdownHorizontalInset(viewWidth: CGFloat, readingWidth: CGFloat) -> CGFloat {
    // Phone 16, narrow pane / iPad portrait 28, wide 48 (space pass).
    let gutter: CGFloat = viewWidth < 520 ? 16 : viewWidth < 900 ? 28 : 48
    let column = min(viewWidth, max(readingWidth, 2 * gutter + 1))
    return max(gutter, (viewWidth - column) / 2 + gutter)
}
