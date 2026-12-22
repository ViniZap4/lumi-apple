import SwiftUI
import LumiKit

/// Bottom-of-editor overlay that mirrors `VimMode.commandLine`'s prefix and
/// in-progress pattern. All state lives in the engine — this view is a
/// display-only reflection so there's no risk of de-syncing the engine's idea
/// of the pattern from the user-visible one.
///
/// The caret is a thin blinking rectangle drawn at the trailing edge of the
/// buffer; the blink is a Core Animation loop (`AmbientLayer`), not a
/// SwiftUI `repeatForever`, so it costs no per-frame app work. We don't try
/// to support cursor-mid-pattern (real vim does, but it's not worth the
/// engine surface for a v1 of search).
struct VimCommandLineOverlay: View {
    let prefix: Character
    let buffer: String
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            Text(String(prefix))
                .foregroundStyle(theme.toneText("accent"))
            Text(buffer)
                .foregroundStyle(theme.text)
            caret
                .frame(width: 8, height: 14)
                .padding(.leading, 2)
            Spacer(minLength: 0)
        }
        .font(.system(.callout, design: .monospaced))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme.overlayBackground)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)
        }
    }

    /// The editor's cursor moved here (command line / search); it blinks
    /// unless the user asked to reduce motion.
    @ViewBuilder private var caret: some View {
        if reduceMotion {
            Rectangle().fill(theme.accent)
        } else {
            AmbientLayer(.rect(theme.accent), loop: AmbientLoop([.opacity(from: 1, to: 0)], duration: 0.5))
        }
    }
}
