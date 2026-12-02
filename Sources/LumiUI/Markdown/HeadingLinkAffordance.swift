import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

/// Copy a link to a heading (SPEC-PARTE2 "Links para títulos e blocos"):
/// every heading in Reading and Live shows on hover a small `#` at its
/// left; a click copies `[[nota#Título]]`, ⌥-click `![[nota#Título]]`.
/// The host (the app) builds and copies the link and shows the toast.
public struct MarkdownHeadingLink {
    /// Heading text as shown; `embed` = ⌥-click (transclusion).
    public let copy: @MainActor (_ heading: String, _ embed: Bool) -> Void

    public init(copy: @escaping @MainActor (_ heading: String, _ embed: Bool) -> Void) {
        self.copy = copy
    }
}

public extension EnvironmentValues {
    /// nil → no `#` affordance (previews, hover cards, embeds).
    @Entry var markdownHeadingLink: MarkdownHeadingLink? = nil
}

#if canImport(AppKit)
/// The `#` a text view shows left of the heading under the pointer.
@MainActor
final class HeadingLinkAffordance {
    private var button: HashButton?
    private(set) var heading: String?
    var action: MarkdownHeadingLink?

    /// Show for `heading` beside `lineRect` (host view coordinates).
    func show(_ heading: String, lineRect: CGRect, gutterX: CGFloat, in host: NSView, color: NSColor) {
        guard action != nil else { hide(); return }
        let size = CGSize(width: 18, height: min(22, max(16, lineRect.height)))
        let x = gutterX >= size.width + 6 ? gutterX - size.width - 4 : lineRect.maxX + 4
        let frame = CGRect(x: max(2, x), y: lineRect.midY - size.height / 2,
                           width: size.width, height: size.height)
        let b = button ?? HashButton(frame: frame)
        b.frame = frame
        b.color = color
        b.onClick = { [weak self] option in
            guard let self, let h = self.heading else { return }
            self.action?.copy(h, option)
        }
        if b.superview !== host {
            b.removeFromSuperview()
            host.addSubview(b)
        }
        b.toolTip = "Copiar link para este título (⌥: transclusão)"
        button = b
        self.heading = heading
        b.needsDisplay = true
    }

    func hide() {
        button?.removeFromSuperview()
        button = nil
        heading = nil
    }

    /// The pointer is over the `#` itself.
    func contains(_ point: CGPoint, in host: NSView) -> Bool {
        guard let b = button, b.superview === host else { return false }
        return b.frame.insetBy(dx: -4, dy: -4).contains(point)
    }

    final class HashButton: NSView {
        var onClick: ((Bool) -> Void)?
        var color: NSColor = .secondaryLabelColor
        private var hovered = false
        private var area: NSTrackingArea?

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
        override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }

        override func mouseDown(with event: NSEvent) {
            onClick?(event.modifierFlags.contains(.option))
        }

        override func draw(_ dirtyRect: NSRect) {
            if hovered {
                color.withAlphaComponent(0.12).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: color.withAlphaComponent(hovered ? 0.95 : 0.55),
            ]
            let s = NSAttributedString(string: "#", attributes: attrs)
            let sz = s.size()
            s.draw(at: CGPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2))
        }

        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityLabel() -> String? { "Copiar link para este título" }
        override func isAccessibilityElement() -> Bool { true }
    }
}
#endif
