#if canImport(AppKit)
import AppKit
import SwiftUI
import LumiKit

/// The read-mode document surface on macOS: one TextKit 2 `NSTextView`
/// rendering the whole note as a single attributed string.
///
/// Versus the old SwiftUI `LazyVStack` of per-block views this gives:
/// - selection (and ⌘C) across paragraphs, headings and lists;
/// - viewport-only layout: TextKit 2 lays out what's visible, attachment
///   views are mounted only near the viewport;
/// - no SwiftUI ↔ AppKit height feedback: text is measured by TextKit
///   itself; hosted attachment views report a fixed-width natural height
///   that cannot depend on the frame they're given;
/// - VoiceOver reads the note as one text area in document order.
final class MarkdownDocumentNSTextView: NSTextView {
    /// Reading column width; the text container is centred inside it.
    var readingWidth: CGFloat = 720 {
        didSet { if oldValue != readingWidth { updateInsets() } }
    }
    var onLayout: (() -> Void)?
    var onHoverLink: ((MarkdownLinkHit?) -> Void)?
    /// The user touched the pane (wheel, click): split-preview leader.
    var onInteraction: (() -> Void)?
    /// Click on a link run (tasks, callouts, anchors) resolved here so
    /// attachment characters (checkboxes) work like text links.
    var onInternalLink: ((URL, Int) -> Bool)?
    /// The pane became first responder (click, ⌃l, hint): the split
    /// preview tells its host it has keyboard focus.
    var onFocus: (() -> Void)?
    /// Back-reference for keyboard reading (`MarkdownReading`).
    weak var owner: MarkdownDocumentController?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }

    /// Host policy for taking the keyboard on mount (`MarkdownScrollViewSink`).
    var shouldAutoFocus: (@MainActor () -> Bool)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, shouldAutoFocus != nil else { return }
        // Next turn: the host decides at the moment of the grab (the user
        // may have moved on while the pane was mounting).
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, let allows = self.shouldAutoFocus, allows(),
                  window.firstResponder !== self else { return }
            window.makeFirstResponder(self)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onInteraction?()
        super.scrollWheel(with: event)
    }

    /// The first click into an inactive window selects / follows a link
    /// too (click-to-focus, SPEC-PARTE2 §3).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Right-click on a task marker: the status picker.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let hit = linkHit(at: point), let url = hit.value as? URL, url.scheme == "lumi-task",
           let owner, let storage = textStorage, let task = owner.drawnTask(url, at: hit.range.location),
           let apply = owner.interaction.onTaskStatus {
            let src = storage.attribute(.lumiSourceText, at: hit.range.location, effectiveRange: nil) as? String ?? "[ ]"
            let m = TaskStatusText.marker(atStartOf: src) ?? .init(symbol: " ")
            let set = owner.style?.statusSet ?? OpsLive.activeStatuses
            return TaskStatusMenu.make(symbol: m.symbol, modifier: m.modifier, set: set) { change in apply(task, change) }
        }
        return super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        onInteraction?()
        owner?.tableHost.end()
        if event.clickCount == 1 { owner?.doubleClick?.click?() }
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, let hit = linkHit(at: point), let url = hit.value as? URL,
           url.scheme?.hasPrefix("lumi-") == true, onInternalLink?(url, hit.range.location) == true {
            return
        }
        if event.clickCount == 1, trackLinkDrag(event, at: point) { return }
        // the panel body: a double-click opens the editor there (PANELREAD)
        if event.clickCount == 2, let owner, let dc = owner.doubleClick, let spot = owner.doubleClickSpot(at: point) {
            dc.handle(spot)
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: Link drag (SPEC-NAVEGACAO §5.6)

    /// The note path of the link being dragged (this view is its source).
    private var linkDragPath: String?

    /// A press on an internal note link: a drag past the threshold drags
    /// the link (a pane edge splits, outside the app opens a new window);
    /// anything else is the usual click, replayed to `super`. True = the
    /// press became a link drag.
    private func trackLinkDrag(_ event: NSEvent, at point: CGPoint) -> Bool {
        guard !event.modifierFlags.contains(.shift), let drag = owner?.linkDrag, let window,
              let hit = linkHit(at: point) else { return false }
        let url: URL? = (hit.value as? URL) ?? (hit.value as? String).flatMap { URL(string: $0) }
        guard let url, url.scheme?.hasPrefix("lumi-") != true, let path = drag.path(url) else { return false }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                // A click: AppKit's own tracking sees the same press + release.
                window.postEvent(next, atStart: true)
                return false
            }
            if LinkDragPayload.started(from: point, to: convert(next.locationInWindow, from: nil)) {
                beginLinkDrag(path, rect: hit.range, event: next, linkRect: hit.rect)
                return true
            }
        }
        return false
    }

    private func beginLinkDrag(_ path: String, rect range: NSRange, event: NSEvent, linkRect: CGRect) {
        owner?.hideTooltip()
        clearHover()
        let item = NSPasteboardItem()
        item.setData(Data(LinkDragPayload.payload(path).utf8), forType: NSPasteboard.PasteboardType(LinkDragPayload.typeIdentifier))
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let title = (textStorage?.string as NSString?)?.substring(with: range) ?? path
        let image = LinkDragImage.make(in: self, rect: linkRect, title: title)
        dragging.setDraggingFrame(CGRect(origin: linkRect.origin, size: image.size), contents: image)
        linkDragPath = path
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if linkDragPath != nil { return context == .withinApplication ? [.copy, .generic] : [] }
        return super.draggingSession(session, sourceOperationMaskFor: context)
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let path = linkDragPath else {
            super.draggingSession(session, endedAt: screenPoint, operation: operation)
            return
        }
        linkDragPath = nil
        let frames = NSApp.windows.filter { $0.isVisible }.map(\.frame)
        if LinkDragPayload.detached(accepted: !operation.isEmpty, at: screenPoint, windows: frames) {
            owner?.linkDrag?.detached(path)
        }
    }
    private var hoverArea: NSTrackingArea?
    private var lastHoverRange: NSRange?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateInsets()
        // TextKit 2 grows the document view's height as the viewport is
        // laid out (and on width reflow) — both move attachments.
        onLayout?()
    }

    /// The editor's own 12 pt insets (a panel body, PANELREAD) instead of
    /// the reading column's gutter.
    var compactInsets = false {
        didSet { if oldValue != compactInsets { updateInsets() } }
    }

    func updateInsets() {
        let inset = compactInsets ? NSSize(width: 12, height: 12)
            : NSSize(width: markdownHorizontalInset(viewWidth: bounds.width, readingWidth: readingWidth), height: 34)
        if textContainerInset != inset { textContainerInset = inset }
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    // MARK: Copy — attachments yield their markdown source

    override func copy(_ sender: Any?) {
        guard let storage = textStorage else { return super.copy(sender) }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= storage.length }
        guard !ranges.isEmpty else { return super.copy(sender) }
        let text = ranges.map { storage.lumiCopyText(in: $0) }.joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: Link hit-testing + hover

    /// The link under `point` (view coordinates), verified against the
    /// link's actual glyph segments — the insertion index alone would
    /// also match points past the end of a line.
    func linkHit(at point: CGPoint) -> MarkdownLinkHit? {
        guard let storage = textStorage, storage.length > 0,
              let layoutManager = textLayoutManager,
              let content = layoutManager.textContentManager
        else { return nil }
        let index = characterIndexForInsertion(at: point)
        let origin = textContainerOrigin
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            var range = NSRange()
            guard let value = storage.attribute(.link, at: candidate, longestEffectiveRange: &range,
                                                in: NSRange(location: 0, length: storage.length)),
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let textRange = NSTextRange(location: start, end: end)
            else { continue }
            var hit: CGRect?
            layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                if rect.contains(point) {
                    hit = rect
                    return false
                }
                return true
            }
            if let hit { return MarkdownLinkHit(value: value, range: range, rect: hit) }
        }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHeadingAffordance(at: convert(event.locationInWindow, from: nil))
        let hit = linkHit(at: convert(event.locationInWindow, from: nil))
        if hit?.range != lastHoverRange {
            lastHoverRange = hit?.range
            onHoverLink?(hit)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHover()
        headingAffordance.hide()
    }

    /// The `#` beside the heading under the pointer (copy a heading link).
    let headingAffordance = HeadingLinkAffordance()

    private func updateHeadingAffordance(at point: CGPoint) {
        guard headingAffordance.action != nil, let storage = textStorage, storage.length > 0,
              let tlm = textLayoutManager, let content = tlm.textContentManager else {
            headingAffordance.hide()
            return
        }
        if headingAffordance.contains(point, in: self) { return }
        let origin = textContainerOrigin
        let probe = CGPoint(x: max(point.x, origin.x + 2), y: point.y)
        let idx = characterIndexForInsertion(at: probe)
        let all = NSRange(location: 0, length: storage.length)
        for c in [idx, idx - 1] where c >= 0 && c < storage.length {
            var range = NSRange()
            guard let v = storage.attribute(.lumiAnchor, at: c, longestEffectiveRange: &range, in: all) as? String,
                  v.hasPrefix("h-"),
                  let loc = content.location(content.documentRange.location, offsetBy: range.location),
                  let frag = tlm.textLayoutFragment(for: loc) else { continue }
            let f = frag.layoutFragmentFrame
            let line = frag.textLineFragments.first?.typographicBounds ?? CGRect(x: 0, y: 0, width: f.width, height: f.height)
            let rect = CGRect(x: f.minX + origin.x, y: f.minY + line.minY + origin.y, width: f.width, height: line.height)
            guard point.y >= f.minY + origin.y - 2, point.y <= f.maxY + origin.y + 2 else { continue }
            let text = (storage.string as NSString).substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}")))
            guard !text.isEmpty else { continue }
            let color = owner?.style.map { NSColor($0.theme.textDim) } ?? .secondaryLabelColor
            headingAffordance.show(text, lineRect: rect, gutterX: origin.x, in: self, color: color)
            return
        }
        headingAffordance.hide()
    }

    func clearHover() {
        if lastHoverRange != nil {
            lastHoverRange = nil
            onHoverLink?(nil)
        }
    }
}

/// A hovered link: its `.link` value, character range and the glyph
/// segment rect under the cursor (text-view coordinates).
struct MarkdownLinkHit {
    let value: Any
    let range: NSRange
    let rect: CGRect
}

/// Owns the text stack for one read pane: renderer (diffing), layout
/// delegate (block chrome), attachment overlays, link routing and the
/// themed hover tooltip.
@MainActor
final class MarkdownDocumentController: NSObject, NSTextViewDelegate {
    let scrollView: NSScrollView
    let textView: MarkdownDocumentNSTextView
    let renderer = MarkdownDocumentRenderer()
    private let layoutDelegate = MarkdownLayoutDelegate()
    let overlays: MarkdownAttachmentOverlays
    private var linkAction: MarkdownLinkAction = .systemDefault
    /// Hover-preview hook (the app's hover card); nil → path tooltip.
    var linkHover: MarkdownLinkHover?
    /// Internal links drag into panes / a new window (nil: no link drag).
    var linkDrag: MarkdownLinkDrag?
    /// Ambiguous-link notices (CONTRACT links §1).
    var linkNotice: MarkdownLinkNotice?
    /// A double-click opens the host's editor there (nil: word selection).
    var doubleClick: MarkdownDoubleClick?
    private var vaultRoot: URL?
    private(set) var style: MarkdownRenderStyle?
    private weak var attachedSink: NSScrollView?
    private var tooltip: NSHostingView<AnyView>?
    private var pendingTooltip: DispatchWorkItem?
    private var hostedEnvKey: HostedEnvKey?
    private var remoteMedia: RemoteMediaScope?
    let interaction = MarkdownDocumentInteraction()
    private(set) weak var sync: SplitScrollSync?
    private var lastHeader: MarkdownHeader?
    private(set) var renderedDocument: MarkdownDocument?
    /// The last outside change flashed (`requestChangeFlash`).
    var lastChangeFlash: Int?
    private var syncScheduled = false
    /// Editable table grids (writable notes): the reader's source text
    /// and the app's edit sink.
    let tableHost = TableGridHost()
    private var tableSource = ""
    private var onTableEdit: ((TableRequest) -> Bool)?

    private struct HostedEnvKey: Equatable {
        let style: MarkdownRenderStyle
        let vaultRoot: URL?
        let embedDepth: Int
        let embedHost: String?
        let embedChain: [String]
        let budget: ObjectIdentifier?
        let remoteMedia: RemoteMediaScope?
    }

    override init() {
        scrollView = NSScrollView()
        textView = MarkdownDocumentNSTextView(usingTextLayoutManager: true)
        overlays = MarkdownAttachmentOverlays(environment: MarkdownHostedEnvironment(
            style: MarkdownRenderStyle(theme: LumiTheme.defaultDark.tokens),
            linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0
        ))
        super.init()
        configureTableHost()
        configureViews()
    }

    private func configureTableHost() {
        tableHost.text = { [weak self] in self?.tableSource ?? "" }
        tableHost.canEdit = { [weak self] in self?.onTableEdit != nil }
        tableHost.perform = { [weak self] request, _ in
            // The app plans against its own text (the editor's, the
            // replica's or the file's); this plan only tells the grid
            // where its cursor goes.
            guard let self, let onTableEdit = self.onTableEdit,
                  let plan = TableOps.plan(request, in: self.tableSource), onTableEdit(request) else { return nil }
            return plan
        }
        tableHost.onExit = { [weak self] in
            guard let self else { return }
            self.textView.window?.makeFirstResponder(self.textView)
        }
    }

    private func configureViews() {
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        // Keep the document origin at the real top of the pane (a unified
        // toolbar would otherwise auto-inset the clip view and hide the
        // title on first mount).
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

        let tv = textView
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.drawsBackground = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticLinkDetectionEnabled = false
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.delegate = self
        tv.textLayoutManager?.delegate = layoutDelegate
        tv.setAccessibilityLabel(L("markdown.note_a11y"))
        scrollView.documentView = tv

        overlays.container = tv
        overlays.layoutManager = tv.textLayoutManager
        overlays.containerOrigin = { [weak tv] in tv?.textContainerOrigin ?? .zero }
        overlays.visibleRect = { [weak tv] in tv?.visibleRect ?? .zero }
        overlays.relayout = { [weak self] in
            guard let self else { return }
            self.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            self.overlays.layout()
            // Attachment heights moved the blocks below them.
            self.scheduleSyncLayout()
        }
        tv.onInteraction = { [weak self] in self?.sync?.claim(.preview) }
        tv.owner = self
        tv.onFocus = { [weak self] in self?.sync?.previewDidFocus() }
        tv.onInternalLink = { [weak self] url, index in
            guard let self else { return false }
            return self.handleInternal(url, at: index)
        }
        // Deferred: this fires inside NSTextView.layout(), and the overlay
        // pass forces TextKit layout for the visible rect.
        tv.onLayout = { [weak self] in self?.overlays.setNeedsLayout() }
        tv.onHoverLink = { [weak self] hit in self?.hoverChanged(hit) }

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipBoundsChanged),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(faviconsChanged),
            name: FaviconCenter.didLoad, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(linkKindsChanged),
            name: MarkdownLinkKinds.didChange, object: nil
        )
    }

    /// The kind index learned kinds (SPEC-CORES-TIPOS §8.3): redraw the
    /// kind icons in place. Fixed boxes: a few characters re-lay out.
    @objc private func linkKindsChanged(_ note: Notification) {
        guard let storage = textView.textStorage, storage.length > 0,
              let tlm = textView.textLayoutManager, let content = tlm.textContentManager else { return }
        var hit = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value is LinkKindAttachment,
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let r = NSTextRange(location: start, end: end) else { return }
            tlm.invalidateLayout(for: r)
            hit = true
        }
        guard hit else { return }
        tlm.textViewportLayoutController.layoutViewport()
        textView.needsDisplay = true
    }

    /// A site icon arrived (or the source / setting changed): redraw the
    /// favicon attachments for that host. Their size is fixed, so this
    /// re-lays out a few characters, never the note.
    @objc private func faviconsChanged(_ note: Notification) {
        guard let storage = textView.textStorage, storage.length > 0,
              let tlm = textView.textLayoutManager, let content = tlm.textContentManager else { return }
        let host = note.userInfo?["host"] as? String
        var hit = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let fav = value as? FaviconAttachment, host == nil || fav.host == host,
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let r = NSTextRange(location: start, end: end) else { return }
            tlm.invalidateLayout(for: r)
            hit = true
        }
        guard hit else { return }
        tlm.textViewportLayoutController.layoutViewport()
        textView.needsDisplay = true
    }

    @objc private func clipBoundsChanged(_ note: Notification) {
        hideTooltip()
        overlays.layout()
        sync?.scrolled(.preview)
    }

    /// The task whose `lumi-task` link is at `index`.
    func drawnTask(_ url: URL, at index: Int) -> DrawnTask? {
        interaction.drawnTask(url, at: index, renderer: renderer)
    }

    /// Tasks, callouts, footnotes and `#anchors`. True when handled.
    func handleInternal(_ url: URL, at index: Int) -> Bool {
        switch interaction.handle(url, at: index, renderer: renderer) {
        case .external:
            return false
        case .handled:
            return true
        case .rerender:
            if let doc = interaction.document, let style {
                rerender(document: doc, style: style)
            }
            return true
        case let .scroll(anchor):
            // `#^id` / unknown headings: the host resolves them against
            // the note's text (block anchors have no run to scroll to).
            if !scrollToAnchor(anchor) { return linkAction.handle(url) }
            return true
        }
    }

    private func rerender(document: MarkdownDocument, style: MarkdownRenderStyle) {
        let transformed = interaction.transform(document)
        guard let update = renderer.update(header: lastHeader, document: transformed, style: style),
              let storage = textView.textStorage else { return }
        apply(update, to: storage)
    }

    private func apply(_ update: MarkdownDocumentRenderer.Update, to storage: NSTextStorage) {
        let apply = {
            storage.replaceCharacters(in: update.range, with: update.replacement)
        }
        // The block being read stays put when an edit lands above it (an
        // outside reload, a toggled callout above the viewport). TextKit 2
        // re-positions the fragments below an edit lazily, so the shift is
        // read off the first block after the edit — before and after —
        // and the viewport moves by it.
        let below = topOffsetBelowViewport().flatMap { top in
            top >= NSMaxRange(update.range) ? fragmentY(at: NSMaxRange(update.range)) : nil
        }
        if let content = textView.textLayoutManager?.textContentManager {
            content.performEditingTransaction(apply)
        } else {
            apply()
        }
        if let below, let now = fragmentY(at: update.range.location + update.replacement.length), abs(now - below) > 0.5 {
            shiftViewport(by: now - below)
        }
        if let linkNotice, let style {
            let changed = NSRange(location: update.range.location, length: update.replacement.length)
            LinkNoticeDecor.decorate(storage, in: changed, palette: MarkdownPalette.shared(style.theme), notice: linkNotice)
        }
        overlays.retain(only: Self.liveAttachments(in: storage))
        textView.needsLayout = true
        // NSTextView (TextKit 2) doesn't reliably run `layout()` after an
        // edit, so schedule the overlay pass explicitly.
        overlays.setNeedsLayout()
        scheduleSyncLayout()
    }

    /// Character offset of the block at the top of the viewport; nil at
    /// the very top (a note read from its start stays at its start).
    private func topOffsetBelowViewport() -> Int? {
        let clip = scrollView.contentView
        guard clip.bounds.minY > 1, clip.bounds.height > 0,
              let tlm = textView.textLayoutManager, let content = tlm.textContentManager,
              let frag = tlm.textLayoutFragment(for: CGPoint(x: 1, y: clip.bounds.minY - textView.textContainerOrigin.y + 1))
        else { return nil }
        return content.offset(from: content.documentRange.location, to: frag.rangeInElement.location)
    }

    /// Top of the laid-out block holding character `offset`.
    private func fragmentY(at offset: Int) -> CGFloat? {
        guard let storage = textView.textStorage, offset < storage.length,
              let tlm = textView.textLayoutManager, let content = tlm.textContentManager,
              let loc = content.location(content.documentRange.location, offsetBy: offset) else { return nil }
        tlm.ensureLayout(for: NSTextRange(location: loc))
        return tlm.textLayoutFragment(for: loc)?.layoutFragmentFrame.minY
    }

    private func shiftViewport(by dy: CGFloat) {
        guard let tlm = textView.textLayoutManager else { return }
        growToLayout(tlm)
        let clip = scrollView.contentView
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        let y = min(maxY, max(0, clip.bounds.minY + dy))
        guard abs(y - clip.bounds.minY) > 0.5 else { return }
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    @discardableResult
    func scrollToAnchor(_ name: String) -> Bool {
        guard let storage = textView.textStorage, let tlm = textView.textLayoutManager,
              let range = MarkdownDocumentInteraction.anchorRange(name, in: storage),
              let frame = MarkdownDocumentInteraction.frame(of: range, layoutManager: tlm) else { return false }
        defer { flash(frame) }
        growToLayout(tlm)
        let clip = scrollView.contentView
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        let y = min(maxY, max(0, frame.minY + textView.textContainerOrigin.y - 24))
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
            }
        }
        textView.setSelectedRange(NSRange(location: range.location, length: 0))
        return true
    }

    private func scheduleSyncLayout() {
        guard sync != nil, !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncScheduled = false
            if let doc = self.renderedDocument { self.sync?.previewDidLayout(doc) }
        }
    }

    // MARK: Update

    func update(
        header: MarkdownHeader?,
        document: MarkdownDocument,
        style newStyle: MarkdownRenderStyle,
        readingWidth: CGFloat,
        linkAction: MarkdownLinkAction,
        vaultRoot: URL?,
        embedDepth: Int,
        embedHost: String? = nil,
        embedChain: [String] = [],
        transclusionBudget: TransclusionBudget? = nil,
        remoteMedia: RemoteMediaScope? = nil,
        onToggleTask: ((DrawnTask) -> Void)? = nil,
        source: String = "",
        onTableEdit: ((TableRequest) -> Bool)? = nil,
        sync: SplitScrollSync? = nil
    ) {
        self.linkAction = linkAction
        self.remoteMedia = remoteMedia
        tableSource = source
        if (onTableEdit == nil) != (self.onTableEdit == nil) { hostedEnvKey = nil }
        self.onTableEdit = onTableEdit
        if onTableEdit == nil { tableHost.end() }
        self.vaultRoot = vaultRoot
        interaction.onToggleTask = onToggleTask
        if sync !== self.sync {
            self.sync = sync
            sync?.attach(preview: self)
        }
        lastHeader = header
        textView.readingWidth = readingWidth
        if style != newStyle {
            style = newStyle
            applyChrome(newStyle)
        }
        // Hosted views route links through `self`, so the (unequatable)
        // closure never forces a remount; only real inputs do.
        let envKey = HostedEnvKey(style: newStyle, vaultRoot: vaultRoot, embedDepth: embedDepth,
                                  embedHost: embedHost, embedChain: embedChain,
                                  budget: transclusionBudget.map(ObjectIdentifier.init),
                                  remoteMedia: remoteMedia)
        if envKey != hostedEnvKey {
            hostedEnvKey = envKey
            overlays.environment = MarkdownHostedEnvironment(
                style: newStyle,
                linkAction: MarkdownLinkAction { [weak self] url in self?.linkAction.handle(url) ?? false },
                vaultRoot: vaultRoot,
                embedDepth: embedDepth,
                tableHost: onTableEdit != nil ? tableHost : nil,
                embedHost: embedHost,
                embedChain: embedChain,
                transclusionBudget: transclusionBudget,
                remoteMedia: remoteMedia
            )
        }
        let transformed = interaction.transform(document)
        renderedDocument = transformed
        guard let update = renderer.update(header: header, document: transformed, style: newStyle),
              let storage = textView.textStorage
        else { return }
        hideTooltip()
        textView.clearHover()
        apply(update, to: storage)
    }

    /// The spot a double-click edits, or nil on a link or a task's
    /// checkbox (a `lumi-task` link): those keep their own click, and the
    /// second click of a fast double-click there never opens the editor.
    func doubleClickSpot(at point: CGPoint) -> PanelClickSpot? {
        guard textView.linkHit(at: point) == nil else { return nil }
        return clickSpot(at: point)
    }

    /// Where a click landed, as the source sees it: the top-level block's
    /// lines and the word under the pointer (with its earlier occurrences
    /// in that block).
    func clickSpot(at point: CGPoint) -> PanelClickSpot? {
        guard let storage = textView.textStorage, storage.length > 0, let doc = renderedDocument else { return nil }
        let i = min(max(0, textView.characterIndexForInsertion(at: point)), storage.length - 1)
        guard let block = renderer.blockIndex(atCharacter: i), doc.sourceLines.indices.contains(block),
              let start = renderer.characterOffset(ofBlock: block) else { return nil }
        let ns = storage.string as NSString
        let wr = textView.selectionRange(forProposedRange: NSRange(location: i, length: 0), granularity: .selectByWord)
        var word = wr.length > 0 && NSMaxRange(wr) <= ns.length ? ns.substring(with: wr) : ""
        word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if word.unicodeScalars.allSatisfy({ !CharacterSet.alphanumerics.contains($0) }) { word = "" }
        var occurrence = 0
        if !word.isEmpty, wr.location > start {
            var from = start
            while from < wr.location {
                let r = ns.range(of: word, options: [], range: NSRange(location: from, length: wr.location - from))
                guard r.location != NSNotFound else { break }
                occurrence += 1
                from = NSMaxRange(r)
            }
        }
        let end = block + 1 < doc.sourceLines.count ? doc.sourceLines[block + 1] : nil
        let inWord = word.isEmpty ? 0 : max(0, i - wr.location)
        return PanelClickSpot(line: doc.sourceLines[block], endLine: end, word: word, occurrence: occurrence, inWord: inWord)
    }

    private func applyChrome(_ style: MarkdownRenderStyle) {
        // Link colour / underline come from the runs (prose tokens:
        // primary text, 38% underline, dotted for vault links).
        textView.linkTextAttributes = [
            .cursor: NSCursor.pointingHand,
        ]
        // Same selection accent as the editor and the explorer row.
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor(style.theme.selection),
        ]
        hideTooltip()
    }

    static func liveAttachments(in storage: NSAttributedString) -> Set<ObjectIdentifier> {
        var live = Set<ObjectIdentifier>()
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if let attachment = value as? MarkdownBlockAttachment { live.insert(ObjectIdentifier(attachment)) }
        }
        return live
    }

    func attachSink(_ sink: MarkdownScrollViewSink?) {
        textView.shouldAutoFocus = sink?.shouldAutoFocus
        guard let sink, attachedSink !== scrollView else { return }
        attachedSink = scrollView
        sink.attach(scrollView)
    }

    // MARK: Links

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        hideTooltip()
        let url: URL?
        switch link {
        case let direct as URL: url = direct
        case let string as String: url = URL(string: string)
        default: url = nil
        }
        guard let url else { return false }
        if handleInternal(url, at: charIndex) { return true }
        if url.scheme?.hasPrefix("lumi-") == true { return true }
        // false → NSTextView hands the URL to NSWorkspace (https, mailto…).
        return linkAction.handle(url)
    }

    func textView(_ view: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt characterIndex: Int) -> String? {
        nil
    }

    // MARK: Tooltip

    /// Text-view rect → window content coordinates, top-left origin.
    func windowRect(_ rect: CGRect) -> CGRect {
        guard let content = textView.window?.contentView else { return rect }
        var r = content.convert(rect, from: textView)
        if !content.isFlipped { r.origin.y = content.bounds.height - r.maxY }
        return r
    }

    /// `Enter`: load the remote item whose placeholder has the keyboard, or
    /// that is at the selection / caret. False: there is none.
    func loadSelectedMedia() -> Bool {
        guard let remoteMedia else { return false }
        if remoteMedia.pressFocused() { return true }
        guard let storage = textView.textStorage else { return false }
        let index = textView.selectedRange().location
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            if let a = storage.attribute(.attachment, at: candidate, effectiveRange: nil) as? MarkdownBlockAttachment,
               case let .media(ref) = a.payload {
                return remoteMedia.press(ref)
            }
        }
        return false
    }

    /// The link at the selection / caret (keyboard `K`, `gf`): its value
    /// and window rect.
    func selectedLink() -> (URL, CGRect)? {
        guard let storage = textView.textStorage else { return nil }
        let index = textView.selectedRange().location
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            var range = NSRange()
            guard let value = storage.attribute(.link, at: candidate, longestEffectiveRange: &range,
                                                in: NSRange(location: 0, length: storage.length)) else { continue }
            let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
            guard let url, url.scheme?.hasPrefix("lumi-") != true else { continue }
            var rect = CGRect.zero
            if let tlm = textView.textLayoutManager, let content = tlm.textContentManager,
               let s = content.location(content.documentRange.location, offsetBy: range.location),
               let e = content.location(s, offsetBy: range.length), let tr = NSTextRange(location: s, end: e) {
                let origin = textView.textContainerOrigin
                tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, frame, _, _ in
                    rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                    return false
                }
            }
            return (url, windowRect(rect))
        }
        return nil
    }

    private func hoverChanged(_ hit: MarkdownLinkHit?) {
        pendingTooltip?.cancel()
        pendingTooltip = nil
        if let linkHover {
            let url: URL? = hit.flatMap { h in
                if let u = h.value as? URL { return u }
                return (h.value as? String).flatMap { URL(string: $0) }
            }
            if url?.scheme?.hasPrefix("lumi-") == true {
                _ = linkHover.handle(nil, .zero)
            } else if let hit, let url {
                if linkHover.handle(url, windowRect(hit.rect)) {
                    hideTooltip()
                    return
                }
            } else {
                _ = linkHover.handle(nil, .zero)
            }
        }
        guard let hit, var label = LinkTooltipLabel.label(for: hit.value, vaultRoot: vaultRoot) else {
            hideTooltip()
            return
        }
        if hit.range.location < (textView.textStorage?.length ?? 0),
           let notice = textView.textStorage?.attribute(.lumiLinkNotice, at: hit.range.location, effectiveRange: nil) as? String {
            label = notice + "\n" + label
        }
        let work = DispatchWorkItem { [weak self] in
            self?.showTooltip(label: label, linkRect: hit.rect)
        }
        pendingTooltip = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    private func showTooltip(label: String, linkRect: CGRect) {
        let theme = style?.theme ?? LumiTheme.defaultDark.tokens
        let root = AnyView(LinkTooltipBubble(label: label).environment(\.theme, theme).fixedSize())
        let host: NSHostingView<AnyView>
        if let tooltip {
            host = tooltip
            host.rootView = root
        } else {
            host = NSHostingView(rootView: root)
            host.sizingOptions = []
            tooltip = host
        }
        let size = host.fittingSize
        let inScroll = scrollView.convert(linkRect, from: textView)
        let bounds = scrollView.bounds
        let x = min(max(8, inScroll.minX), max(8, bounds.width - size.width - 8))
        // NSScrollView is not flipped: "below the link" is a smaller y.
        var y = inScroll.minY - 8 - size.height
        if y < 4 { y = inScroll.maxY + 8 }
        host.frame = CGRect(x: x, y: y, width: size.width, height: size.height).integral
        if host.superview !== scrollView {
            scrollView.addSubview(host, positioned: .above, relativeTo: nil)
        }
        host.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            host.animator().alphaValue = 1
        }
    }

    func hideTooltip() {
        pendingTooltip?.cancel()
        pendingTooltip = nil
        guard let tooltip, tooltip.superview != nil else { return }
        tooltip.removeFromSuperview()
    }
}

extension MarkdownDocumentController: SplitPreviewSurface {
    func blockTops(blockCount: Int) -> [CGFloat]? {
        guard let tlm = textView.textLayoutManager else { return nil }
        let originY = textView.textContainerOrigin.y
        return MarkdownDocumentInteraction.blockTops(layoutManager: tlm, renderer: renderer, blockCount: blockCount)?
            .map { $0 + originY }
    }

    var previewScrollView: MarkdownPlatformScrollView? { scrollView }
    func focusPreview() -> Bool { textView.window?.makeFirstResponder(textView) ?? false }
    var previewHasFocus: Bool { textView.window?.firstResponder === textView }

    var previewContentHeight: CGFloat { textView.frame.height }
    var previewViewportHeight: CGFloat { scrollView.contentView.bounds.height }
    var previewScrollOffset: CGFloat { scrollView.contentView.bounds.minY }

    func setPreviewScrollOffset(_ y: CGFloat) {
        let clip = scrollView.contentView
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// SwiftUI entry point for the macOS document surface.
struct MarkdownDocumentView: NSViewRepresentable {
    let header: MarkdownHeader?
    let document: MarkdownDocument
    let style: MarkdownRenderStyle
    let readingWidth: CGFloat
    var onToggleTask: ((DrawnTask) -> Void)?
    /// Source the document was parsed from (table grids read raw cells).
    var source: String = ""
    /// Apply a table grid request to the note; nil → tables read-only.
    var onTableEdit: ((TableRequest) -> Bool)?
    /// An outside change to flash once this text has rendered.
    var changeFlash: MarkdownChangeFlash? = nil
    @Environment(\.splitScrollSync) private var sync
    @Environment(\.markdownLinkAction) private var linkAction
    @Environment(\.markdownVaultRoot) private var vaultRoot
    @Environment(\.markdownScrollViewSink) private var scrollSink
    @Environment(\.markdownEmbedDepth) private var embedDepth
    @Environment(\.markdownLinkHover) private var linkHover
    @Environment(\.markdownLinkDrag) private var linkDrag
    @Environment(\.markdownLinkNotice) private var linkNotice
    @Environment(\.markdownEmbedHost) private var embedHost
    @Environment(\.markdownEmbedChain) private var embedChain
    @Environment(\.markdownHeadingLink) private var headingLink
    @Environment(\.markdownTransclusionBudget) private var transclusionBudget
    @Environment(\.markdownRemoteMedia) private var remoteMedia
    @Environment(\.markdownTaskStatus) private var taskStatus
    @Environment(\.markdownDoubleClick) private var doubleClick
    @Environment(\.markdownReaderCompactInsets) private var compactInsets
    @Environment(\.markdownAccessory) private var accessory

    func makeCoordinator() -> MarkdownDocumentController { MarkdownDocumentController() }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator
        push(to: controller)
        return controller.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        push(to: context.coordinator)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: MarkdownDocumentController) {
        coordinator.hideTooltip()
        coordinator.overlays.removeAll()
    }

    private func push(to controller: MarkdownDocumentController) {
        controller.linkNotice = linkNotice
        controller.doubleClick = doubleClick
        controller.overlays.accessory = header?.accessory == nil ? nil : accessory?.view
        controller.textView.compactInsets = compactInsets
        controller.update(
            header: header, document: document, style: style, readingWidth: readingWidth,
            linkAction: linkAction, vaultRoot: vaultRoot, embedDepth: embedDepth,
            embedHost: embedHost, embedChain: embedChain, transclusionBudget: transclusionBudget,
            remoteMedia: remoteMedia, onToggleTask: onToggleTask, source: source, onTableEdit: onTableEdit, sync: sync
        )
        controller.linkHover = linkHover
        controller.linkDrag = linkDrag
        controller.interaction.onTaskStatus = onToggleTask == nil ? nil : taskStatus?.apply
        controller.textView.headingAffordance.action = headingLink
        controller.attachSink(scrollSink)
        controller.requestChangeFlash(changeFlash)
    }
}
#endif
