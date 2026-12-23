#if canImport(AppKit)
import AppKit
import SwiftUI
import LumiKit

/// Live Preview block widgets on macOS: the reader's own views (table,
/// code block, math, diagram, image — `MarkdownAttachmentContent`) laid
/// over the space a collapsed source block reserves, mounted only near
/// the viewport. A click on a widget puts the cursor into its source,
/// which reveals it (web: clicking a rendered table drops the cursor in).
@MainActor
final class LiveWidgetOverlays {
    weak var textView: NSTextView?
    var environment: MarkdownHostedEnvironment
    /// Measured natural height for a payload.
    var onHeight: (MarkdownBlockAttachment.Payload, CGFloat) -> Void = { _, _ in }
    /// The widget at this source location was clicked.
    var onActivate: (Int) -> Void = { _ in }
    /// The host can write the note: media widgets offer the size /
    /// alignment toolbar and the resize handle.
    var canEdit: () -> Bool = { false }
    /// A media widget's toolbar or resize handle changed its embed (the
    /// source line starts at this location). One call per gesture.
    var onMediaChange: (Int, MediaEmbedChange) -> Void = { _, _ in }

    private struct Mounted {
        var payload: MarkdownBlockAttachment.Payload
        let view: LiveWidgetHostView
        var width: CGFloat
    }
    private var mounted: [Mounted] = []
    private var scheduled = false

    init(environment: MarkdownHostedEnvironment) {
        self.environment = environment
    }

    var mountedCount: Int { mounted.count }
    /// Mounted widget views, top to bottom (tests).
    var mountedViews: [LiveWidgetHostView] { mounted.map(\.view) }

    func setNeedsLayout() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.layout()
        }
    }

    func removeAll() {
        for m in mounted { m.view.removeFromSuperview() }
        mounted.removeAll()
    }

    /// Mount / place widgets for the fragments around the viewport.
    func layout() {
        guard let tv = textView, let tlm = tv.textLayoutManager, let tcm = tlm.textContentManager,
              let storage = tv.textStorage else { return }
        let visible = tv.visibleRect.height > 0 ? tv.visibleRect : tv.bounds
        let band = visible.insetBy(dx: 0, dy: -visible.height)
        let origin = tv.textContainerOrigin
        let padding = tv.textContainer?.lineFragmentPadding ?? 5
        let width = max(1, (tv.textContainer?.size.width ?? tv.bounds.width) - 2 * padding)
        var found: [(payload: MarkdownBlockAttachment.Payload, frame: CGRect, location: Int)] = []
        let top = CGPoint(x: 0, y: max(0, band.minY - origin.y))
        let start = tlm.textLayoutFragment(for: top)?.rangeInElement.location ?? tlm.documentRange.location
        tlm.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let f = fragment.layoutFragmentFrame
            if f.minY + origin.y > band.maxY { return false }
            let loc = tcm.offset(from: tcm.documentRange.location, to: fragment.rangeInElement.location)
            guard loc < storage.length,
                  let box = storage.attribute(.lumiLiveWidget, at: loc, effectiveRange: nil) as? LiveWidgetBox,
                  let ps = storage.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle
            else { return true }
            let y = f.minY + ps.paragraphSpacingBefore + 0.5
            let frame = CGRect(x: origin.x + padding, y: origin.y + y, width: width, height: box.height).integral
            found.append((box.payload, frame, loc))
            return true
        }

        var keep: [Mounted] = []
        var pool = mounted
        let host = environment.tableHost
        for item in found {
            // Same payload, or — for an editable table — the same table
            // whose text just changed (a cell typed into, a peer's edit):
            // the grid view, and the field in it, stay mounted.
            let index = pool.firstIndex(where: { $0.payload == item.payload })
                ?? (isTable(item.payload) && host != nil
                    ? pool.firstIndex(where: { isTable($0.payload) && $0.view.sourceLocation == item.location }) : nil)
            if let i = index {
                var m = pool.remove(at: i)
                let moved = m.view.sourceLocation != item.location
                if moved { host?.remap(.offset(m.view.sourceLocation), to: .offset(item.location)) }
                if m.width != item.frame.width || m.payload != item.payload || (moved && isTable(item.payload)) {
                    m.width = item.frame.width
                    m.payload = item.payload
                    m.view.host.rootView = content(item.payload, width: item.frame.width, location: item.location)
                }
                if m.view.frame != item.frame { m.view.frame = item.frame }
                m.view.sourceLocation = item.location
                m.view.interactive = isTable(item.payload) && host?.canEdit() == true
                // Re-measure synchronously: the hosted view's geometry
                // callback is not guaranteed after a width change.
                let natural = m.view.host.fittingSize.height
                if natural > 1, abs(natural - item.frame.height) > 0.5 { onHeight(item.payload, ceil(natural)) }
                keep.append(m)
            } else {
                let hosting = NSHostingView(rootView: content(item.payload, width: item.frame.width, location: item.location))
                hosting.sizingOptions = []
                let view = LiveWidgetHostView(host: hosting)
                view.frame = item.frame
                view.sourceLocation = item.location
                view.interactive = isTable(item.payload) && host?.canEdit() == true
                view.onActivate = { [weak self] loc in self?.onActivate(loc) }
                if case let .media(ref) = item.payload {
                    view.media = ref.display
                    view.takesClicks = { [weak self] in self?.environment.remoteMedia?.isWaiting(ref) ?? false }
                    view.theme = environment.style.theme
                    view.canEdit = { [weak self] in self?.canEdit() ?? false }
                    view.onMediaChange = { [weak self] loc, change in self?.onMediaChange(loc, change) }
                }
                tv.addSubview(view)
                // An edit re-mounts the widget under the pointer: keep its
                // toolbar up (no mouseEntered fires for a new area).
                if view.media != nil, let window = tv.window,
                   item.frame.contains(tv.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                    view.showChrome()
                }
                let natural = hosting.fittingSize.height
                if natural > 1, abs(natural - item.frame.height) > 0.5 { onHeight(item.payload, ceil(natural)) }
                keep.append(Mounted(payload: item.payload, view: view, width: item.frame.width))
            }
        }
        for m in pool { m.view.removeFromSuperview() }
        mounted = keep
    }

    private func isTable(_ payload: MarkdownBlockAttachment.Payload) -> Bool {
        if case .table = payload { return true }
        return false
    }

    private func content(_ payload: MarkdownBlockAttachment.Payload, width: CGFloat, location: Int) -> MarkdownAttachmentContent {
        MarkdownAttachmentContent(payload: payload, width: width, environment: environment,
                                  tableAnchor: isTable(payload) ? .offset(location) : nil) { [weak self] h in
            guard h > 1, h.isFinite else { return }
            DispatchQueue.main.async { self?.onHeight(payload, ceil(h)) }
        }
    }
}

/// Wraps a hosted widget: it is not interactive itself (no copy button,
/// no text selection), a click moves the cursor into its source.
///
/// Media widgets (`media != nil`) of a writable note also get, on hover,
/// a floating toolbar (align left / centre / right, size S/M/L/100%/
/// original) and a corner drag handle that resizes in 10 pt steps and
/// shows the width while dragging. Each gesture reports one
/// `MediaEmbedChange`; the bridge turns it into one minimal ranged edit
/// of the parameter field.
final class LiveWidgetHostView: NSView {
    let host: NSHostingView<MarkdownAttachmentContent>
    var sourceLocation = 0
    var onActivate: (Int) -> Void = { _ in }

    var media: MediaDisplay?
    var theme: ThemeTokens = .fallback
    var canEdit: () -> Bool = { false }
    var onMediaChange: (Int, MediaEmbedChange) -> Void = { _, _ in }

    private var toolbar: NSHostingView<MediaEmbedToolbar>?
    private let handle = MediaResizeHandle()
    private let ghost = MediaResizeGhost()
    private var tracking: NSTrackingArea?
    private var dragWidth: Double?
    /// Natural height of the hosted content, measured when the chrome
    /// shows (the row can still hold its estimate then).
    private var contentHeight: CGFloat?

    static let handleSize: CGFloat = 12

    init(host: NSHostingView<MarkdownAttachmentContent>) {
        self.host = host
        super.init(frame: .zero)
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not coded") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        host.frame = bounds
        placeChrome()
    }

    /// The media's box inside the full-width row (same rule as `MediaBox`).
    /// Vertically it is the hosted content's natural height, which the
    /// hosting view centres while the row still has its estimated height.
    var mediaBox: CGRect {
        guard let media else { return bounds }
        let b = media.box(available: Double(bounds.width))
        let natural = contentHeight ?? 0
        let h = natural > 1 ? min(bounds.height, natural) : bounds.height
        return CGRect(x: b.x, y: (bounds.height - h) / 2, width: b.width, height: h)
    }

    var isEditingChromeVisible: Bool { toolbar != nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard media != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { showChrome() }

    override func mouseExited(with event: NSEvent) {
        if dragWidth == nil { hideChrome() }
    }

    /// Shows the toolbar and the handle (hover; also used by tests).
    func showChrome() {
        guard let media, canEdit(), toolbar == nil else { return }
        contentHeight = NSHostingController(rootView: host.rootView)
            .sizeThatFits(in: CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        let bar = NSHostingView(rootView: MediaEmbedToolbar(display: media, theme: theme) { [weak self] change in
            guard let self else { return }
            self.onMediaChange(self.sourceLocation, change)
        })
        bar.sizingOptions = [.intrinsicContentSize]
        addSubview(bar)
        toolbar = bar
        handle.theme = theme
        addSubview(handle)
        placeChrome()
    }

    func hideChrome() {
        toolbar?.removeFromSuperview()
        toolbar = nil
        handle.removeFromSuperview()
        ghost.removeFromSuperview()
    }

    private func placeChrome() {
        let box = mediaBox
        if let toolbar {
            let size = toolbar.fittingSize
            let x = min(max(0, box.maxX - size.width - 6), max(0, bounds.width - size.width))
            toolbar.frame = CGRect(x: x, y: box.minY + 6, width: size.width, height: size.height)
        }
        let s = Self.handleSize
        handle.frame = CGRect(x: box.maxX - s - 3, y: box.maxY - s - 3, width: s, height: s)
    }

    /// An editable table grid: clicks reach the cells (SwiftUI); a click
    /// on no cell still opens the source.
    var interactive = false
    /// A remote item that waits: its buttons take the click, and nothing is
    /// loaded by a click beside them.
    var takesClicks: () -> Bool = { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        if let toolbar {
            let local = convert(point, from: superview)
            if toolbar.frame.contains(local) { return toolbar.hitTest(convert(local, to: toolbar.superview)) ?? self }
        }
        if interactive || takesClicks(), let hit = super.hitTest(point), hit !== self { return hit }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if handle.superview != nil, handle.frame.insetBy(dx: -4, dy: -4).contains(p) {
            dragWidth = Double(mediaBox.width)
            return
        }
        onActivate(sourceLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragWidth != nil, let media else { return }
        let p = convert(event.locationInWindow, from: nil)
        let w = Self.dragWidth(to: Double(p.x), display: media, available: Double(bounds.width))
        dragWidth = w
        let x: Double
        switch media.align ?? .center {
        case .left: x = 0
        case .center: x = (Double(bounds.width) - w) / 2
        case .right: x = Double(bounds.width) - w
        }
        if ghost.superview == nil { addSubview(ghost) }
        ghost.theme = theme
        ghost.label = "\(Int(w)) px"
        ghost.frame = CGRect(x: x, y: 0, width: w, height: Double(bounds.height))
        ghost.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let w = dragWidth, let media else { return }
        dragWidth = nil
        ghost.removeFromSuperview()
        let size = MediaEmbedPlanner.resized(media.size, toWidth: w, available: Double(bounds.width))
        onMediaChange(sourceLocation, .size(size))
        let p = convert(event.locationInWindow, from: nil)
        if !bounds.contains(p) { hideChrome() }
    }

    /// Width for a drag that ends at `x`: the handle sits on the box's
    /// trailing edge, so a centred box grows on both sides. Snapped to
    /// 10 pt and kept inside the measure.
    static func dragWidth(to x: Double, display: MediaDisplay, available: Double) -> Double {
        let raw: Double
        switch display.align ?? .center {
        case .left: raw = x
        case .center: raw = 2 * (x - available / 2)
        case .right: raw = available - x
        }
        if case let .px(w) = MediaEmbedPlanner.resized(nil, toWidth: raw, available: available).width { return Double(w) }
        return raw
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
        if handle.superview != nil { addCursorRect(handle.frame, cursor: .resizeLeftRight) }
    }
}

/// Floating toolbar over a media widget: alignment, then size presets.
struct MediaEmbedToolbar: View {
    let display: MediaDisplay
    let theme: ThemeTokens
    let onChange: (MediaEmbedChange) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MediaAlign.allCases, id: \.self) { align in
                button(symbol: Self.symbol(align), label: Self.label(align), on: (display.align ?? .center) == align && display.align != nil) {
                    onChange(.align(align))
                }
            }
            Rectangle().fill(theme.border).frame(width: 1, height: 14).padding(.horizontal, 3)
            ForEach(Array(MediaEmbedChange.presets.enumerated()), id: \.offset) { _, preset in
                button(text: preset.id == "orig" ? "1:1" : preset.label,
                       label: preset.id == "orig" ? L("editor.media.size_original") : L("editor.media.size", preset.label),
                       on: display.size == preset.size) {
                    onChange(.size(preset.size))
                }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .fixedSize()
    }

    static func symbol(_ a: MediaAlign) -> String {
        switch a {
        case .left: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .right: return "text.alignright"
        }
    }

    static func label(_ a: MediaAlign) -> String {
        switch a {
        case .left: return L("editor.media.align_left")
        case .center: return L("editor.media.align_center")
        case .right: return L("editor.media.align_right")
        }
    }

    private func button(symbol: String? = nil, text: String? = nil, label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol { Image(systemName: symbol) } else { Text(text ?? "") }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(on ? theme.accent : theme.text)
            .frame(minWidth: 22, minHeight: 20)
            .padding(.horizontal, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? theme.accent.opacity(0.16) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Corner grip of a media widget.
final class MediaResizeHandle: NSView {
    var theme: ThemeTokens = .fallback

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
        NSColor(theme.overlayBackground).setFill()
        path.fill()
        NSColor(theme.accent).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Outline + width label shown while a resize drag is in progress.
final class MediaResizeGhost: NSView {
    var theme: ThemeTokens = .fallback
    var label = ""

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        NSColor(theme.accent).withAlphaComponent(0.08).setFill()
        path.fill()
        NSColor(theme.accent).setStroke()
        path.lineWidth = 1.5
        path.setLineDash([5, 4], count: 2, phase: 0)
        path.stroke()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor(theme.text),
        ]
        let text = NSAttributedString(string: label, attributes: attrs)
        let size = text.size()
        let pill = CGRect(x: bounds.midX - size.width / 2 - 6, y: bounds.maxY - size.height - 14, width: size.width + 12, height: size.height + 6)
        NSColor(theme.overlayBackground).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
        text.draw(at: CGPoint(x: pill.minX + 6, y: pill.minY + 3))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
