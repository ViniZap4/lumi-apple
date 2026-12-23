import Foundation
import LumiKit

#if canImport(AppKit)
import AppKit
import QuartzCore

// Remote collaborators in the Mac editor (Source and Live Preview),
// matching the web (lib/remote-presence.ts + editor-theme.ts
// `.cm-ySelection*` / `.cm-peer-*`; DESIGN-LANGUAGE §6.6):
//   - the caret keeps the PEER's editing mode (awareness `mode`,
//     CRDT-CLIENT-PROTOCOL §4.5): a block over the character in vim
//     NORMAL / VISUAL (the character re-drawn in dark ink), an underline
//     in REPLACE, a 2 px line with a 6 px head dot (ringed in the editor
//     background) in INSERT or without vim;
//   - their selection tinted with `colorLight`;
//   - a name tag (dark ink on the peer colour) that pops in on bouncy at
//     every move of the peer, holds 1.5 s and fades; hovering the caret
//     shows it again. It is always whole inside the pane: above the caret,
//     or below it on the first visible line and when it would cover the line
//     being typed on or another tag; with neither side free it hides. A long
//     name ends in an ellipsis;
//   - a caret idle for 12 s dims to 45 %;
//   - the person's own other window is quieter: 70 %, and no tag until its
//     caret is pointed at, which then says so instead of a name.
// The caret GLIDES on the named glide spring (≤ 220 ms) only when the
// peer moved; when it shifts because the local user typed it snaps (the
// typing path never animates). Reduced motion: no glide, no pop, no fade.
//
// Everything is a non-interactive subview drawn with `draw(_:)`, placed
// below the mode-shaped vim cursor so the local cursor always wins.

/// Hex colour (`#rrggbb` / `#rrggbbaa`) → NSColor.
func remoteColor(_ hex: String) -> NSColor {
    let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    var v: UInt64 = 0
    Scanner(string: s).scanHexInt64(&v)
    if s.count == 8 {
        return NSColor(srgbRed: CGFloat((v >> 24) & 0xFF) / 255, green: CGFloat((v >> 16) & 0xFF) / 255,
                       blue: CGFloat((v >> 8) & 0xFF) / 255, alpha: CGFloat(v & 0xFF) / 255)
    }
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                   blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

/// Timings shared with the web (remote-presence.ts `LABEL_HOLD_MS`
/// 1.5 s, `IDLE_MS` 12 s).
enum RemoteCaretTiming {
    static let tagHold: TimeInterval = 1.5
    static let tagFade: TimeInterval = 0.4
    static let idleHold: TimeInterval = 9.6
    static let idleFade: TimeInterval = 2.4
    static let idleAlpha: CGFloat = 0.45
    static let ownAlpha: CGFloat = 0.7
    /// Upper bound of a glide (DESIGN-LANGUAGE: ≤ 220 ms near the editor).
    static let maxGlide: CFTimeInterval = 0.22
}

/// Selection tints of every peer (one view, drawn in one pass).
final class RemoteSelectionView: NSView {
    var spans: [(rect: CGRect, color: NSColor)] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        for s in spans where s.rect.intersects(dirtyRect) {
            s.color.setFill()
            NSBezierPath(roundedRect: s.rect, xRadius: 2, yRadius: 2).fill()
        }
    }
}

/// One peer's caret in their mode's shape: a 2 px bar + head dot, a
/// block over the character (re-drawn in dark ink) or an underline.
final class RemoteCaretView: NSView {
    var color: NSColor = .systemBlue { didSet { needsDisplay = true } }
    var ring: NSColor = .textBackgroundColor { didSet { needsDisplay = true } }
    var shape: PeerCaretShape = .bar { didSet { if shape != oldValue { needsDisplay = true } } }
    /// The covered character (block), drawn in `RemoteNameTagView.ink`.
    var glyph: NSAttributedString? { didSet { if glyph != oldValue { needsDisplay = true } } }
    /// Local geometry: the bar sits at x 4…6 from y `top` down; a block
    /// / underline fills x `inset`… for the cell's width.
    static let inset: CGFloat = 5
    static let top: CGFloat = 6

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    /// The covered cell in local coordinates.
    var cellRect: CGRect {
        CGRect(x: Self.inset, y: Self.top, width: max(0, bounds.width - Self.inset * 2), height: max(0, bounds.height - Self.top))
    }

    override func draw(_ dirtyRect: NSRect) {
        switch shape {
        case .bar:
            color.setFill()
            NSRect(x: Self.inset - 1, y: Self.top, width: 2, height: max(0, bounds.height - Self.top)).fill()
            ring.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 10, height: 10)).fill()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 6, height: 6)).fill()
        case .block:
            let r = cellRect
            color.withAlphaComponent(0.82 * color.alphaComponent).setFill()
            NSBezierPath(roundedRect: r, xRadius: 1, yRadius: 1).fill()
            if let glyph {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: r).addClip()
                glyph.draw(at: r.origin)
                NSGraphicsContext.restoreGraphicsState()
            }
        case .underline:
            let r = cellRect
            color.setFill()
            NSRect(x: r.minX, y: r.maxY - 2, width: r.width, height: 2).fill()
        }
    }

    /// Frame for a caret cell: the insertion point at `cell.minX` (bar)
    /// or the whole character cell (block / underline).
    static func frame(for cell: CGRect, shape: PeerCaretShape = .bar) -> CGRect {
        let width = shape == .bar ? 0 : cell.width
        return CGRect(x: cell.minX - inset, y: cell.minY - top, width: width + inset * 2, height: cell.height + top)
    }
}

/// Where a name tag goes (the web's `placeTag`, lib/peer-tags.ts).
struct RemoteTagSpot: Equatable {
    /// The pill, without its shadow.
    var box: CGRect
    var below = false
    /// Moved sideways to stay in the pane: no corner points at the caret.
    var aside = false

    /// Free space kept to the pane's sides.
    static let edge: CGFloat = 4
    static let maxWidth: CGFloat = 240

    static func width(in pane: CGRect) -> CGFloat { max(0, min(maxWidth, pane.width - 2 * edge)) }

    /// nil: nowhere. `y` grows downwards; `avoid`: what may not be covered.
    static func place(caret: CGRect, size: CGSize, pane: CGRect, avoid: [CGRect]) -> RemoteTagSpot? {
        guard caret.maxY > pane.minY, caret.minY < pane.maxY, caret.maxX >= pane.minX, caret.minX <= pane.maxX else { return nil }
        let x = caret.minX - 2, left = max(pane.minX + edge, min(x, pane.maxX - edge - size.width))
        for below in [false, true] {
            let box = CGRect(origin: CGPoint(x: left, y: below ? caret.maxY - 1 : caret.minY + 1 - size.height), size: size)
            if box.minY >= pane.minY, box.maxY <= pane.maxY, !avoid.contains(where: { $0.intersects(box) }) {
                return RemoteTagSpot(box: box, below: below, aside: abs(left - x) > 1)
            }
        }
        return nil
    }
}

/// The name tag pill.
final class RemoteNameTagView: NSView {
    var name: String = "" {
        didSet {
            guard name != oldValue else { return }
            textWidth = ceil((name as NSString).size(withAttributes: Self.attributes).width)
            needsDisplay = true
        }
    }
    /// Of the whole name.
    private var textWidth: CGFloat = 0
    /// The corner that points at the caret; nil: none does.
    enum Corner { case bottomLeft, topLeft }
    var corner: Corner? = .bottomLeft { didSet { if corner != oldValue { needsDisplay = true } } }
    var color: NSColor = .systemBlue { didSet { needsDisplay = true } }
    static let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    static let ink = NSColor(srgbRed: 14 / 255, green: 16 / 255, blue: 26 / 255, alpha: 1)
    static let height: CGFloat = 17
    static let shadowPad: CGFloat = 4

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    private static let attributes: [NSAttributedString.Key: Any] = {
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byTruncatingTail
        return [.font: font, .foregroundColor: ink, .kern: 0.1, .paragraphStyle: line]
    }()

    /// Of the pill, at most `width` wide.
    func size(upTo width: CGFloat) -> CGSize { CGSize(width: min(textWidth + 12, width), height: Self.height) }

    override func draw(_ dirtyRect: NSRect) {
        let pill = bounds.insetBy(dx: Self.shadowPad, dy: Self.shadowPad)
        let path = Self.pillPath(pill, corner: corner)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()
        color.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        let height = (name as NSString).size(withAttributes: Self.attributes).height
        (name as NSString).draw(with: NSRect(x: pill.minX + 6, y: pill.midY - height / 2, width: max(0, pill.width - 12), height: height),
                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: Self.attributes)
    }

    /// Rounded 5 px, except a 1 px corner pointing at the caret.
    static func pillPath(_ r: CGRect, corner: Corner?) -> NSBezierPath {
        let big: CGFloat = 5, bottom: CGFloat = corner == .bottomLeft ? 1 : big, top: CGFloat = corner == .topLeft ? 1 : big
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.minX + top, y: r.minY))
        p.line(to: NSPoint(x: r.maxX - big, y: r.minY))
        p.appendArc(withCenter: NSPoint(x: r.maxX - big, y: r.minY + big), radius: big, startAngle: 270, endAngle: 0)
        p.line(to: NSPoint(x: r.maxX, y: r.maxY - big))
        p.appendArc(withCenter: NSPoint(x: r.maxX - big, y: r.maxY - big), radius: big, startAngle: 0, endAngle: 90)
        p.line(to: NSPoint(x: r.minX + bottom, y: r.maxY))
        p.appendArc(withCenter: NSPoint(x: r.minX + bottom, y: r.maxY - bottom), radius: bottom, startAngle: 90, endAngle: 180)
        p.line(to: NSPoint(x: r.minX, y: r.minY + top))
        p.appendArc(withCenter: NSPoint(x: r.minX + top, y: r.minY + top), radius: top, startAngle: 180, endAngle: 270)
        p.close()
        return p
    }
}

/// Text-view geometry the overlay needs (VimAppKitTextView; a seam for
/// tests).
@MainActor
protocol RemoteCaretGeometry: AnyObject {
    /// Insertion-point cell for a UTF-16 offset (view coordinates).
    func remoteCaretCell(at offset: Int) -> CGRect?
    /// The character cell a block / underline covers at `offset` (one
    /// space wide when `eol`), and the character in its font (nil at
    /// line end and for tabs).
    func remoteCharacterCell(at offset: Int, eol: Bool) -> (rect: CGRect, glyph: NSAttributedString?)?
    /// The note text (UTF-16), for the caret shape rules.
    var remoteText: NSString { get }
    /// Line-fragment rects covering a UTF-16 range (view coordinates).
    func remoteSelectionRects(_ range: NSRange) -> [CGRect]
    var remoteTextLength: Int { get }
    /// The line this user types on; nil without the keyboard.
    var remoteLocalLine: CGRect? { get }
}

/// Owns the peer views inside the text view and keeps them in place.
@MainActor
final class RemoteCaretsOverlay {
    private struct Peer {
        let caret: RemoteCaretView
        let tag: RemoteNameTagView
        var cursor: RemoteCursor
        var tagHide: DispatchWorkItem?
        var idle: DispatchWorkItem?
        var tagVisible = false
        /// Where its caret is drawn; nil: nowhere.
        var cell: CGRect?
    }

    private weak var host: NSView?
    private weak var geometry: RemoteCaretGeometry?
    let selectionView = RemoteSelectionView()
    private var peers: [UInt64: Peer] = [:]
    private(set) var update = RemoteCursorUpdate.empty
    private var relayoutScheduled = false
    private var tagsScheduled = false
    /// The peer that was pointed at: its tag gets its place first.
    private var hovered: UInt64?
    /// The editor background (the head dot's ring).
    var ringColor: NSColor = .textBackgroundColor {
        didSet { for p in peers.values { p.caret.ring = ringColor } }
    }
    /// Motion policy (app setting + system Reduce Motion).
    var motion: LumiMotion = .full
    /// Tests: pin "time passes" decisions (no timers when false).
    var timersEnabled = true

    init(host: NSView, geometry: RemoteCaretGeometry) {
        self.host = host
        self.geometry = geometry
        selectionView.frame = host.bounds
        selectionView.autoresizingMask = [.width, .height]
    }

    private var motionAllowed: Bool {
        motion.allowed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Caret views by peer (tests / renders).
    var caretViews: [UInt64: RemoteCaretView] { peers.mapValues(\.caret) }
    var tagViews: [UInt64: RemoteNameTagView] { peers.mapValues(\.tag) }

    // MARK: Updates

    /// New cursors from the session. `moved` peers glide and pop their
    /// tag; the rest snap.
    func apply(_ new: RemoteCursorUpdate, below anchor: NSView?) {
        update = new
        guard let host else { return }
        if selectionView.superview == nil, !new.cursors.isEmpty {
            host.addSubview(selectionView, positioned: .below, relativeTo: anchor)
        }
        let live = Set(new.cursors.map(\.clientID))
        for (id, p) in peers where !live.contains(id) {
            p.tagHide?.cancel()
            p.idle?.cancel()
            p.caret.removeFromSuperview()
            p.tag.removeFromSuperview()
            peers[id] = nil
        }
        var gliding = Set<UInt64>()
        for c in new.cursors {
            var p = peers[c.clientID] ?? makePeer(c, in: host, below: anchor)
            let fresh = peers[c.clientID] == nil
            p.cursor = c
            p.caret.color = remoteColor(c.color)
            p.caret.shape = c.mode.shape
            p.tag.color = remoteColor(c.color)
            p.tag.name = Self.label(c)
            peers[c.clientID] = p
            let moved = new.moved.contains(c.clientID)
            if moved, !fresh { gliding.insert(c.clientID) }
            place(c.clientID, animated: moved && !fresh)
            if moved || fresh { touched(c.clientID, fresh: fresh) }
        }
        placeTags(gliding: gliding)
        layoutSelections()
    }

    /// Text reflowed (edit, resize, font, Source ⇄ Live): re-place
    /// without animation, once per runloop turn.
    func setNeedsLayout() {
        guard !relayoutScheduled, !peers.isEmpty else { return }
        relayoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.relayoutScheduled = false
            self.relayoutNow()
        }
    }

    func relayoutNow() {
        for id in peers.keys { place(id, animated: false) }
        placeTags()
        layoutSelections()
    }

    /// The local cursor moved, or the pane scrolled: the carets stay where
    /// they are in the text, but a tag may be in the way now. Nothing to do
    /// while no tag shows; once per runloop turn.
    func setTagsNeedPlace() {
        guard !tagsScheduled, !relayoutScheduled, peers.values.contains(where: { $0.tagVisible }) else { return }
        tagsScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.tagsScheduled = false
            self.placeTags()
        }
    }

    func removeAll() {
        apply(.empty, below: nil)
        selectionView.removeFromSuperview()
    }

    // MARK: Hover (web: hovering a caret shows the name again)

    func hover(at point: CGPoint) {
        let under = peers.filter { !$0.value.caret.isHidden && $0.value.caret.frame.insetBy(dx: -3, dy: 0).contains(point) }.keys.sorted()
        guard let first = under.first else { return }
        let isNew = !under.contains { $0 == hovered } || !under.allSatisfy { peers[$0]?.tagVisible == true }
        if isNew { hovered = first }
        for id in under {
            showTag(id, pop: false)
            scheduleTagHide(id)
        }
        if isNew { placeTags() }
    }

    // MARK: Internals

    private static func label(_ c: RemoteCursor) -> String { c.isOwn ? L("editor.peer.you") : c.name }

    private func makePeer(_ c: RemoteCursor, in host: NSView, below anchor: NSView?) -> Peer {
        let caret = RemoteCaretView()
        caret.wantsLayer = true
        caret.ring = ringColor
        let tag = RemoteNameTagView()
        tag.wantsLayer = true
        tag.alphaValue = 0
        tag.isHidden = true
        host.addSubview(caret, positioned: .below, relativeTo: anchor)
        host.addSubview(tag, positioned: .below, relativeTo: anchor)
        return Peer(caret: caret, tag: tag, cursor: c)
    }

    private func place(_ id: UInt64, animated: Bool) {
        guard let p = peers[id], let geometry else { return }
        let length = geometry.remoteTextLength
        let anchor = min(max(0, p.cursor.anchor), length)
        let head = min(max(0, p.cursor.head), length)
        let shape = PeerCaretCell(mode: p.cursor.mode, anchor: anchor, head: head, text: geometry.remoteText)
        var cell: CGRect?
        var glyph: NSAttributedString?
        if shape.shape == .bar {
            cell = geometry.remoteCaretCell(at: head)
        } else if let c = geometry.remoteCharacterCell(at: shape.at, eol: shape.eol) {
            cell = c.rect
            glyph = c.glyph
        }
        peers[id]?.cell = cell
        guard let cell else {
            p.caret.isHidden = true
            return
        }
        p.caret.isHidden = false
        p.caret.glyph = glyph
        move(p.caret, to: RemoteCaretView.frame(for: cell, shape: shape.shape), animate: animated && motionAllowed)
    }

    /// Every tag that shows, in turn: each keeps clear of the line being typed
    /// on and of the ones before it. One that fades out stays where it is and
    /// takes no place.
    private func placeTags(gliding: Set<UInt64> = []) {
        guard let host else { return }
        for p in peers.values where !p.tagVisible && p.cell == nil { p.tag.isHidden = true }
        let shown = peers.filter { $0.value.tagVisible }.keys.sorted { ($0 == hovered ? 0 : 1, $0) < ($1 == hovered ? 0 : 1, $1) }
        guard !shown.isEmpty else { return }
        let pane = host.visibleRect, width = RemoteTagSpot.width(in: pane), pad = RemoteNameTagView.shadowPad
        // Neighbouring lines touch, and a tag reaches a little into its own.
        var avoid = geometry?.remoteLocalLine.map { [CGRect(x: pane.minX, y: $0.minY + 3, width: pane.width, height: max(0, $0.height - 6))] } ?? []
        for (n, id) in shown.enumerated() {
            guard let p = peers[id] else { continue }
            guard n < PeerText.maxNames, let cell = p.cell,
                  let spot = RemoteTagSpot.place(caret: cell, size: p.tag.size(upTo: width), pane: pane, avoid: avoid) else {
                p.tag.isHidden = true
                continue
            }
            avoid.append(spot.box)
            // From another place, it comes in where it is now.
            let glides = gliding.contains(id) && !p.tag.isHidden
            p.tag.isHidden = false
            p.tag.corner = spot.aside ? nil : spot.below ? .topLeft : .bottomLeft
            move(p.tag, to: spot.box.insetBy(dx: -pad, dy: -pad), animate: glides && motionAllowed)
        }
    }

    /// Spring glide (glide spring, ≤ 220 ms) from where the view is *now*
    /// on screen (mid-flight included) to its new frame; instant when
    /// not animating.
    private func move(_ view: NSView, to frame: CGRect, animate: Bool) {
        // On its way there, or there: left alone.
        if view.frame == frame { return }
        let layer = view.layer
        let from = layer?.presentation()?.position ?? layer?.position
        let wasPlaced = view.frame != .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.removeAnimation(forKey: "glide")
        view.frame = frame
        CATransaction.commit()
        guard animate, wasPlaced, view.window != nil, let layer, let from, from != layer.position else { return }
        let spring = motion.level == .gentle ? LumiSpring.glide.gentled
            : (stiffness: LumiSpring.glide.stiffness, damping: LumiSpring.glide.damping)
        let a = CASpringAnimation(keyPath: "position")
        a.fromValue = NSValue(point: from)
        a.toValue = NSValue(point: layer.position)
        a.mass = 1
        a.stiffness = spring.stiffness
        a.damping = spring.damping
        a.duration = min(a.settlingDuration, RemoteCaretTiming.maxGlide)
        layer.add(a, forKey: "glide")
    }

    /// The peer acted: full caret, name tag pops and holds, idle timer.
    private func touched(_ id: UInt64, fresh: Bool) {
        guard var p = peers[id] else { return }
        p.idle?.cancel()
        p.caret.layer?.removeAnimation(forKey: "idle")
        let isOwn = p.cursor.isOwn
        p.caret.alphaValue = isOwn ? RemoteCaretTiming.ownAlpha : 1
        if fresh, motionAllowed, p.caret.window != nil {
            // Arrival: a short grow (web `peer-caret-in`, scaleY .3 → 1).
            let grow = CASpringAnimation(keyPath: "transform.scale.y")
            grow.fromValue = 0.3
            grow.toValue = 1
            grow.stiffness = LumiSpring.glide.stiffness
            grow.damping = LumiSpring.glide.damping
            grow.duration = min(grow.settlingDuration, RemoteCaretTiming.maxGlide)
            p.caret.layer?.add(grow, forKey: "arrive")
        }
        peers[id] = p
        if !isOwn {
            showTag(id, pop: true)
            scheduleTagHide(id)
        }
        guard timersEnabled else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.dim(id) }
        }
        peers[id]?.idle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RemoteCaretTiming.idleHold, execute: work)
    }

    private func showTag(_ id: UInt64, pop: Bool) {
        guard var p = peers[id] else { return }
        let wasVisible = p.tagVisible
        p.tag.layer?.removeAnimation(forKey: "fade")
        p.tag.alphaValue = 1
        p.tagVisible = true
        peers[id] = p
        guard pop, motionAllowed, p.tag.window != nil, let layer = p.tag.layer else { return }
        // Name tags pop from .55 (bouncy); a tag already showing re-pops
        // lightly (.92) so a typing peer does not strobe.
        let s = CASpringAnimation(keyPath: "transform.scale")
        s.fromValue = wasVisible ? 0.92 : 0.55
        s.toValue = 1
        s.mass = 1
        s.stiffness = LumiSpring.bouncy.stiffness
        s.damping = LumiSpring.bouncy.damping
        s.duration = min(s.settlingDuration, 0.45)
        layer.add(s, forKey: "pop")
        if !wasVisible {
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.toValue = 1
            o.duration = LumiDuration.tap
            layer.add(o, forKey: "fadeIn")
        }
    }

    private func scheduleTagHide(_ id: UInt64) {
        peers[id]?.tagHide?.cancel()
        guard timersEnabled else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hideTag(id) }
        }
        peers[id]?.tagHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RemoteCaretTiming.tagHold, execute: work)
    }

    func hideTag(_ id: UInt64) {
        guard var p = peers[id] else { return }
        p.tagVisible = false
        peers[id] = p
        if hovered == id { hovered = nil }
        // One that had no room may have it now.
        setTagsNeedPlace()
        if motionAllowed, p.tag.window != nil {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = RemoteCaretTiming.tagFade
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                p.tag.animator().alphaValue = 0
            }
        } else {
            p.tag.alphaValue = 0
        }
    }

    func dim(_ id: UInt64) {
        guard let p = peers[id] else { return }
        if motionAllowed, p.caret.window != nil {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = RemoteCaretTiming.idleFade
                ctx.timingFunction = CAMediaTimingFunction(name: .linear)
                p.caret.animator().alphaValue = RemoteCaretTiming.idleAlpha
            }
        } else {
            p.caret.alphaValue = RemoteCaretTiming.idleAlpha
        }
    }

    private func layoutSelections() {
        guard let geometry else { return }
        var spans: [(CGRect, NSColor)] = []
        let length = geometry.remoteTextLength
        for c in update.cursors {
            let sel = c.selection
            let loc = min(sel.location, length)
            let r = NSRange(location: loc, length: min(sel.length, length - loc))
            guard r.length > 0 else { continue }
            let color = remoteColor(c.colorLight)
            for rect in geometry.remoteSelectionRects(r) { spans.append((rect, color)) }
        }
        selectionView.spans = spans
    }
}

#endif
