import SwiftUI
import LumiKit
import LumiUI

/// Hint mode labels (SPEC-NAVEGACAO §3.6): a small rounded chip in the
/// accent tone on the surface, beside every clickable thing (in the gutter
/// to its left, or on a block's top-left corner), never over the target's
/// first characters. Typed letters dim; type the label to click.
struct HintOverlay: View {
    let session: HintSession
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { g in
            let bounds = CGRect(origin: .zero, size: g.size)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.04).allowsHitTesting(false)
                ForEach(session.live, id: \.self) { i in
                    let text = session.labels[i]
                    let f = HintPlacement.frame(for: session.targets[i].frame, label: HintPlacement.size(text), in: bounds)
                    label(text)
                        .frame(width: f.width, height: f.height)
                        .position(x: f.midX, y: f.midY)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func label(_ text: String) -> some View {
        let typed = session.typed.count
        return HStack(spacing: 0) {
            Text(text.prefix(typed)).foregroundStyle(theme.accent.opacity(0.4))
            Text(text.dropFirst(typed)).foregroundStyle(theme.accent)
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
        .textCase(.uppercase)
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // the accent wash over the solid surface: readable on any background
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(theme.accent.opacity(0.12)))
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(theme.accent.opacity(0.4), lineWidth: 0.75))
        .shadow(color: .black.opacity(theme.isDark ? 0.3 : 0.1), radius: 2, y: 1)
    }
}
