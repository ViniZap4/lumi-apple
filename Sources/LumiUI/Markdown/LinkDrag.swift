import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Dragging an internal note link out of a rendered note (SPEC-NAVEGACAO
/// §5.6): a pane's edge opens it in a split on that side, the pane's
/// centre opens it there (the panes' existing drop targets), and a drop
/// outside every window of the app opens it in a new window. External
/// links keep the system's behaviour (no lumi drag starts).
public struct MarkdownLinkDrag {
    /// The book-relative note path a link points to; nil = not an
    /// internal note (the press stays a plain click / selection).
    public let path: @MainActor (URL) -> String?
    /// The link was dropped outside every window: open it in a new one.
    public let detached: @MainActor (String) -> Void

    public init(path: @escaping @MainActor (URL) -> String?, detached: @escaping @MainActor (String) -> Void) {
        self.path = path
        self.detached = detached
    }
}

public extension EnvironmentValues {
    @Entry var markdownLinkDrag: MarkdownLinkDrag? = nil
}

/// The in-app note reference on the pasteboard: the same type and payload
/// as an explorer row's drag, so the panes' drop targets take both.
public enum LinkDragPayload {
    public static let typeIdentifier = "com.vinizap.lumi.note-ref"
    public static let prefix = "lumi-note:"

    public static func payload(_ path: String) -> String { prefix + path }

    public static func path(from payload: String) -> String? {
        payload.hasPrefix(prefix) ? String(payload.dropFirst(prefix.count)) : nil
    }

    /// Press travel before a press on a link becomes a drag (points).
    public static let threshold: CGFloat = 4

    /// A press that moved from `a` to `b` is a drag.
    public static func started(from a: CGPoint, to b: CGPoint) -> Bool {
        hypot(b.x - a.x, b.y - a.y) > threshold
    }

    /// A drag that ended at `point` (screen space) with no taker and
    /// outside every window of the app opens a new window; inside a
    /// window (a refused or missed drop) it does nothing.
    public static func detached(accepted: Bool, at point: CGPoint, windows: [CGRect]) -> Bool {
        !accepted && !windows.contains { $0.contains(point) }
    }
}

#if canImport(AppKit)
/// The drag image: the link's own pixels, else its text on a pill.
@MainActor
enum LinkDragImage {
    static func make(in view: NSView, rect: CGRect, title: String) -> NSImage {
        let r = rect.integral.intersection(view.bounds)
        if r.width >= 2, r.height >= 2, let rep = view.bitmapImageRepForCachingDisplay(in: r) {
            view.cacheDisplay(in: r, to: rep)
            let image = NSImage(size: r.size)
            image.addRepresentation(rep)
            return image
        }
        let s = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let size = CGSize(width: s.size().width + 16, height: s.size().height + 8)
        return NSImage(size: size, flipped: false) { b in
            NSColor.controlBackgroundColor.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
            s.draw(at: CGPoint(x: 8, y: 4))
            return true
        }
    }
}
#endif
