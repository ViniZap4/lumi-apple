import SwiftUI

/// Decides which scroll events pan a canvas. The canvas reads scroll
/// events through a window-wide monitor (SwiftUI has no wheel API on
/// macOS), so every event over its frame reached it — even with the
/// floating explorer or the palette floating on top, and even the
/// momentum of a scroll that began in another pane. The board then kept
/// sliding by itself (owner report 2026-12-03). A gesture now belongs to
/// the canvas only when it begins over the canvas with nothing covering
/// it, and its momentum follows that gesture.
struct CanvasWheelGate {
    enum Phase: Sendable { case none, mayBegin, began, changed, stationary, ended, cancelled }

    /// The current trackpad gesture began over the uncovered canvas.
    private(set) var owned = false

    mutating func accept(phase: Phase, momentum: Phase, inside: Bool, covered: Bool) -> Bool {
        if covered {
            // An overlay came up: whatever was in flight stops here.
            owned = false
            return false
        }
        switch (phase, momentum) {
        case (.none, .none):
            // A classic mouse wheel: no gesture, just where the pointer is.
            return inside
        case (.mayBegin, _), (.began, _):
            owned = inside
            return owned
        case (.none, _):
            // Momentum: only the tail of a gesture this canvas owned.
            let ok = owned
            if momentum == .ended || momentum == .cancelled { owned = false }
            return ok
        default:
            // changed / stationary / ended / cancelled of a gesture: the
            // momentum that may follow stays with its owner.
            return owned
        }
    }
}

public extension EnvironmentValues {
    /// An overlay (floating explorer, palette, help, hint mode) floats
    /// over the panes: surfaces under it must not take pointer scrolling.
    @Entry var lumiOverlayCovering: Bool = false
}

#if canImport(AppKit)
import AppKit

extension CanvasWheelGate.Phase {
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
#endif
