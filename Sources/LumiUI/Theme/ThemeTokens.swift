import SwiftUI

/// Resolved theme as colors. Mirrors the `Theme` shape in
/// `web-client/src/lib/themes.ts` and `tui-client/theme/builtin.go`.
public struct ThemeTokens: Sendable, Hashable {
    public let name: String
    public let isDark: Bool
    public let primary: Color
    public let secondary: Color
    public let accent: Color
    public let muted: Color
    public let background: Color
    public let selectedBackground: Color
    public let overlayBackground: Color
    public let text: Color
    public let textDim: Color
    public let border: Color
    public let separator: Color
    public let error: Color
    public let warning: Color
    public let info: Color
    public let logoColors: [Color]
    /// The `success` tone (SPEC-CORES-TIPOS §2, C3): the theme's own green;
    /// a theme without one falls back to the system green, never primary.
    public let success: Color

    public init(
        name: String,
        isDark: Bool,
        primary: Color,
        secondary: Color,
        accent: Color,
        muted: Color,
        background: Color,
        selectedBackground: Color,
        overlayBackground: Color,
        text: Color,
        textDim: Color,
        border: Color,
        separator: Color,
        error: Color,
        warning: Color,
        info: Color,
        logoColors: [Color],
        success: Color? = nil
    ) {
        self.name = name
        self.isDark = isDark
        self.primary = primary
        self.secondary = secondary
        self.accent = accent
        self.muted = muted
        self.background = background
        self.selectedBackground = selectedBackground
        self.overlayBackground = overlayBackground
        self.text = text
        self.textDim = textDim
        self.border = border
        self.separator = separator
        self.error = error
        self.warning = warning
        self.info = info
        self.logoColors = logoColors
        self.success = success ?? .green
    }
}

public extension ThemeTokens {
    /// The one selection accent used app-wide: editor visual selection,
    /// reader text selection, explorer cursor row (`selectionRow`).
    var selection: Color { accent.opacity(0.28) }
    /// The explorer / palette cursor row.
    var selectionRow: Color { accent.opacity(0.16) }
}

public extension ThemeTokens {
    /// Editor selection (vim visual mode, mouse selection): the web's
    /// `--editor-selection` (primary at 30%), strong enough to read on
    /// every theme (see the contrast tests).
    var editorSelection: Color { primary.opacity(isDark ? 0.32 : 0.26) }
}
