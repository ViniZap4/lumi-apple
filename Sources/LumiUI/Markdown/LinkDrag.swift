import Foundation
import SwiftUI
import LumiKit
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
    /// The same for a link written as text (the Live editor's href:
    /// `nota`, `../a/b.md#x`); nil = this host has no Live editor drag.
    public let href: (@MainActor (String) -> String?)?
    /// The link was dropped outside every window: open it in a new one.
    public let detached: @MainActor (String) -> Void

    public init(path: @escaping @MainActor (URL) -> String?, href: (@MainActor (String) -> String?)? = nil,
                detached: @escaping @MainActor (String) -> Void) {
        self.path = path
        self.href = href
        self.detached = detached
    }
}

public extension EnvironmentValues {
    @Entry var markdownLinkDrag: MarkdownLinkDrag? = nil
}

/// Links in prose that belongs to another note than the pane's (SPEC-
/// QUADRO-VIVO §11: an issue's body and comments inside a board's or a
/// project's panel resolve from the issue note, not the board). The host
/// builds hover / click / drag hooks for a given note; `markdownLinks(from:)`
/// installs them on a subtree.
public struct MarkdownLinkScope {
    /// Hover (the hover card) for links written in `path` (`text`: the
    /// note's text, for wikilink detection; may be empty).
    public let hover: @MainActor (_ path: String, _ text: String) -> MarkdownLinkHover
    /// Follow a clicked link written in `path`. True = handled.
    public let open: @MainActor (_ path: String, _ text: String, _ url: URL) -> Bool
    /// Drag a link written in `path` (SPEC-NAVEGACAO §5.6).
    public let drag: @MainActor (_ path: String, _ text: String) -> MarkdownLinkDrag

    public init(hover: @escaping @MainActor (String, String) -> MarkdownLinkHover,
                open: @escaping @MainActor (String, String, URL) -> Bool,
                drag: @escaping @MainActor (String, String) -> MarkdownLinkDrag) {
        self.hover = hover
        self.open = open
        self.drag = drag
    }
}

public extension EnvironmentValues {
    /// The host's link hooks by note (nil: links resolve from the pane).
    @Entry var markdownLinkScope: MarkdownLinkScope? = nil
    /// Set with `markdownTrackedLinkHover` by `markdownLinks(from:)`: a
    /// click on a tracked link follows it here (the prose's `.link` runs
    /// are dropped while tracked).
    @Entry var markdownTrackedLinkOpen: (@MainActor (URL) -> Bool)? = nil
}

public extension View {
    /// Links in this subtree are written in note `path` (book-relative):
    /// hover, click and drag resolve from it, not from the pane's note.
    /// No-op when `path` is nil or the host gave no scope.
    func markdownLinks(from path: String?, text: String = "") -> some View {
        modifier(MarkdownLinkScopeModifier(path: path, text: text))
    }
}

struct MarkdownLinkScopeModifier: ViewModifier {
    let path: String?
    let text: String
    @Environment(\.markdownLinkScope) private var scope

    func body(content: Content) -> some View {
        if let scope, let path, !path.isEmpty {
            content
                .environment(\.markdownTrackedLinkHover, scope.hover(path, text))
                .environment(\.markdownTrackedLinkOpen, { url in scope.open(path, text, url) })
                .environment(\.markdownLinkDrag, scope.drag(path, text))
        } else {
            content
        }
    }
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
/// A lumi note-link drag started from a SwiftUI surface (panel prose,
/// board cards; the reader and the Live editor run their own): the same
/// pasteboard type and payload as the reader and the explorer rows, so
/// every pane drop zone takes it, and a drop no window took, outside the
/// app's windows, opens the note in a new window.
@MainActor
public final class LinkDragSession: NSObject, NSDraggingSource {
    static let shared = LinkDragSession()
    private var path: String?
    private var detached: ((String) -> Void)?
    private var ended: (() -> Void)?

    /// Begins the drag of note `path` from the current mouse event (a
    /// press or a drag). False when there is no such event / window.
    @discardableResult
    public static func begin(path: String, title: String, event: NSEvent? = NSApp.currentEvent,
                             detached: @escaping (String) -> Void, ended: (() -> Void)? = nil) -> Bool {
        guard let event, [.leftMouseDown, .leftMouseDragged].contains(event.type),
              let view = event.window?.contentView else { return false }
        let item = NSPasteboardItem()
        item.setData(Data(LinkDragPayload.payload(path).utf8), forType: NSPasteboard.PasteboardType(LinkDragPayload.typeIdentifier))
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let image = LinkDragImage.pill(title.isEmpty ? NoteTree.stem(path) : title)
        let p = view.convert(event.locationInWindow, from: nil)
        dragging.setDraggingFrame(CGRect(x: p.x - 10, y: p.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                                  contents: image)
        shared.path = path
        shared.detached = detached
        shared.ended = ended
        view.beginDraggingSession(with: [dragging], event: event, source: shared)
        return true
    }

    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .generic] : []
    }

    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let path = self.path, detached = self.detached, ended = self.ended
        self.path = nil
        self.detached = nil
        self.ended = nil
        ended?()
        guard let path else { return }
        let frames = NSApp.windows.filter { $0.isVisible }.map(\.frame)
        if LinkDragPayload.detached(accepted: !operation.isEmpty, at: screenPoint, windows: frames) { detached?(path) }
    }
}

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
        return pill(title)
    }

    /// The link's text on a pill (no pixels to copy).
    static func pill(_ title: String) -> NSImage {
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
