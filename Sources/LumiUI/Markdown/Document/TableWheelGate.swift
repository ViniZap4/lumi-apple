import Foundation

/// Who owns a scroll gesture over a horizontally scrolling table
/// (LUMI-197). The table takes a gesture only when it is clearly
/// horizontal and the table can still move that way; anything else
/// (vertical, diagonal, or at the edge) belongs to the note. The owner is
/// fixed when the gesture begins and its momentum follows it, so a
/// gesture never flips owner midway. A classic mouse wheel (no phases)
/// decides per event.
struct TableWheelGate {
    enum Owner: Equatable { case table, note }
    enum Phase: Sendable { case none, mayBegin, began, changed, stationary, ended, cancelled }

    /// How much more horizontal than vertical a gesture must be.
    static let horizontalBias: Double = 2

    private(set) var owner: Owner?
    init() {}

    /// - dx / dy: scrolling deltas as AppKit reports them (positive dx =
    ///   content moves right, i.e. towards the left edge).
    /// - canLeft / canRight: the table has room to move its content that way
    ///   (`canLeft` = content can move left = offset can grow).
    mutating func route(phase: Phase, momentum: Phase, dx: Double, dy: Double,
                        canLeft: Bool, canRight: Bool) -> Owner {
        func decide() -> Owner {
            guard abs(dx) > Self.horizontalBias * abs(dy), dx != 0 else { return .note }
            return (dx > 0 ? canRight : canLeft) ? .table : .note
        }
        switch (phase, momentum) {
        case (.none, .none):
            owner = nil
            return decide()
        case (.mayBegin, _):
            return owner ?? .note
        case (.began, _):
            owner = decide()
            return owner!
        case (.none, _):
            let o = owner ?? .note
            if momentum == .ended || momentum == .cancelled { owner = nil }
            return o
        default:
            // A gesture that began without us seeing it (pointer entered
            // mid-gesture) is decided on its first event.
            if owner == nil { owner = decide() }
            let o = owner ?? .note
            if phase == .cancelled { owner = nil }
            return o
        }
    }
}

#if canImport(AppKit)
import AppKit
import SwiftUI

extension TableWheelGate.Phase {
    init(_ p: NSEvent.Phase) {
        if p.isEmpty { self = .none }
        else if p.contains(.began) { self = .began }
        else if p.contains(.mayBegin) { self = .mayBegin }
        else if p.contains(.changed) { self = .changed }
        else if p.contains(.stationary) { self = .stationary }
        else if p.contains(.ended) { self = .ended }
        else if p.contains(.cancelled) { self = .cancelled }
        else { self = .none }
    }
}

/// Sits behind a table's (or a code block's) horizontal ScrollView and routes the wheel:
/// gestures the table cannot use (vertical, diagonal, at the edge) go to
/// the note's scroll view instead of dying in the table (LUMI-197).
struct TableWheelRouter: NSViewRepresentable {
    final class RouterView: NSView {
        private var gate = TableWheelGate()
        private weak var inner: NSScrollView?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.route(event) ?? event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        /// Routes one wheel event: nil when it went to the note's scroll
        /// view, else the event for the table. Internal for the tests.
        func route(_ event: NSEvent) -> NSEvent? {
            guard let window, (event.window ?? window) === window, let content = window.contentView else { return event }
            let phase = TableWheelGate.Phase(event.phase), momentum = TableWheelGate.Phase(event.momentumPhase)
            let p = convert(event.locationInWindow, from: nil)
            let midGesture = gate.owner != nil && !(phase == .none && momentum == .none)
            guard bounds.contains(p) || midGesture else { return event }
            // The note's scroll view: ours, walking up from this view (it
            // sits beside the table's scroller, never inside it).
            guard let outer = enclosingScrollView else { return event }
            if phase == .began || phase == .none && momentum == .none || inner == nil {
                var v = content.hitTest(content.convert(event.locationInWindow, from: nil))
                while let cur = v, !(cur is NSScrollView) { v = cur.superview }
                // Our own table's scroll view: the nearest one under the
                // pointer, below the note's. When SwiftUI's horizontal
                // scroller is no NSScrollView the climb reaches the note's
                // own: no inner then (LUMI-197 "still happening": the old
                // code handed such events back to the table, which kept
                // the vertical wheel).
                let found = v as? NSScrollView
                inner = found === outer || found.map({ !$0.isDescendant(of: outer) }) == true ? nil : found
            }
            let canLeft: Bool, canRight: Bool
            if let inner {
                let doc = inner.documentView?.frame.width ?? 0
                let visible = inner.contentView.bounds
                let maxOffset = max(0, doc - visible.width)
                canLeft = visible.minX < maxOffset - 0.5
                canRight = visible.minX > 0.5
            } else {
                // unknown edges: a clearly horizontal gesture stays with the
                // table; anything else still reaches the note
                canLeft = true
                canRight = true
            }
            let owner = gate.route(phase: phase, momentum: momentum,
                                   dx: Double(event.scrollingDeltaX), dy: Double(event.scrollingDeltaY),
                                   canLeft: canLeft, canRight: canRight)
            if owner == .table { return event }
            outer.scrollWheel(with: event)
            return nil
        }
    }

    func makeNSView(context: Context) -> RouterView { RouterView() }
    func updateNSView(_ nsView: RouterView, context: Context) {}
}
#endif
