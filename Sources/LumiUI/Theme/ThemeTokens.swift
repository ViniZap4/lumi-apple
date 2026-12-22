import SwiftUI
import LumiKit

/// A theme's colours as SwiftUI colours. Every slot is in the theme
/// (docs/SPEC-THEMES.md §4), `success` included: nothing falls back to a
/// system colour.
public struct ThemeTokens: Sendable, Hashable {
    /// The theme's id.
    public let name: String
    /// The 8-bit colours behind the ones below (contrast, tones).
    public let colors: ThemeColors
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
    public let success: Color
    /// Tones `1` to `6`.
    public let logoColors: [Color]

    public init(name: String, colors c: ThemeColors) {
        self.name = name
        colors = c
        isDark = c.isDark
        primary = Color(c[.primary])
        secondary = Color(c[.secondary])
        accent = Color(c[.accent])
        muted = Color(c[.muted])
        background = Color(c[.background])
        selectedBackground = Color(c[.selected])
        overlayBackground = Color(c[.overlay])
        text = Color(c[.text])
        textDim = Color(c[.textDim])
        border = Color(c[.border])
        separator = Color(c[.separator])
        error = Color(c[.error])
        warning = Color(c[.warning])
        info = Color(c[.info])
        success = Color(c[.success])
        logoColors = c.logo.map { Color($0) }
    }

    public static func == (a: ThemeTokens, b: ThemeTokens) -> Bool { a.name == b.name && a.colors == b.colors }
    public func hash(into h: inout Hasher) { h.combine(name); h.combine(colors) }

    /// What a view draws with before a theme reaches it.
    public static let fallback = LumiTheme.defaultDark.tokens
    static let tokyoNight = LumiTheme.tokyoNight.tokens
    static let tokyoDay = LumiTheme.tokyoDay.tokens
}

public extension Color {
    init(_ c: ThemeColor) { self.init(.sRGB, red: c.rgb.r, green: c.rgb.g, blue: c.rgb.b) }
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
