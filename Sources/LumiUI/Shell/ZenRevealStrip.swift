import SwiftUI

/// Modo zen's revealed top strip: the bar the hot corner brings in under
/// the traffic lights and the corner dock. Opaque, in the shell's chrome
/// colour (the title bar shows `theme.background`), with the same
/// hairline under it as the normal top bar, so the note scrolling under
/// it never shows through the controls (owner report, 2026-12-01).
///
/// - Full window width, overlaid: the page never moves when it appears.
/// - Fades in and out with the dock and the lights (`animation`: the
///   glide spring, a ≤ 100 ms dissolve under Reduce Motion, DESIGN-LANGUAGE
///   §6.10 #26); fully transparent and click-through while hidden.
public struct ZenRevealStrip: View {
    let isRevealed: Bool
    let height: CGFloat
    let animation: Animation?
    @Environment(\.theme) private var theme

    public init(isRevealed: Bool, height: CGFloat, animation: Animation?) {
        self.isRevealed = isRevealed
        self.height = height
        self.animation = animation
    }

    /// The strip covers the title bar (traffic lights) and the dock row.
    public static func height(titlebar: CGFloat, dock: CGFloat = 28) -> CGFloat {
        max(dock, titlebar)
    }

    public var body: some View {
        theme.background
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay(alignment: .bottom) { Hairline() }
            // Takes the clicks it covers while shown (none reach the
            // hidden page under it); none at all while hidden.
            .contentShape(Rectangle())
            .opacity(isRevealed ? 1 : 0)
            .allowsHitTesting(isRevealed)
            .accessibilityHidden(true)
            .animation(animation, value: isRevealed)
    }
}
