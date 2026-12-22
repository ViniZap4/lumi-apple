import Foundation

/// The 15 named colours of a theme (docs/SPEC-THEMES.md §4). The raw value
/// is the key a theme file uses.
public enum ThemeSlot: String, CaseIterable, Sendable {
    // The order of the generated catalogue's table.
    case background, overlay, selected, text
    case textDim = "text-dim"
    case muted, border, separator, primary, secondary, accent, success, warning, error, info
}

/// The tones a theme gives four colours to (SPEC-CORES-TIPOS §2).
public enum ThemeTone: String, CaseIterable, Sendable {
    case primary, secondary, accent, success, warning, danger, info

    public var slot: ThemeSlot {
        switch self {
        case .primary: return .primary
        case .secondary: return .secondary
        case .accent: return .accent
        case .success: return .success
        case .warning: return .warning
        case .danger: return .error
        case .info: return .info
        }
    }
}

/// Every colour of a theme: the slots, the six palette colours (tones `1`
/// to `6`) and the `-strong` tones set by hand.
public struct ThemeColors: Hashable, Sendable {
    /// In `ThemeSlot.allCases` order.
    private var slots: [ThemeColor]
    public var logo: [ThemeColor]
    public var strongOverrides: [ThemeTone: ThemeColor]

    /// `slots` in `ThemeSlot.allCases` order.
    init(slots: [ThemeColor], logo: [ThemeColor], strong: [ThemeTone: ThemeColor] = [:]) {
        precondition(slots.count == ThemeSlot.allCases.count && logo.count == 6)
        self.slots = slots
        self.logo = logo
        self.strongOverrides = strong
    }

    private static let index: [ThemeSlot: Int] = Dictionary(uniqueKeysWithValues: ThemeSlot.allCases.enumerated().map { ($1, $0) })

    public subscript(_ s: ThemeSlot) -> ThemeColor {
        get { slots[Self.index[s]!] }
        set { slots[Self.index[s]!] = newValue }
    }

    /// Dark when the text is lighter than the page (§4.1).
    public var isDark: Bool { self[.text].luminance > self[.background].luminance }

    /// What inks are pulled toward (§5.1).
    public var ink: ThemeColor { isDark ? self[.text] : .mix(self[.text], .black, 0.45) }

    /// The faintest ink (§5.2): text at 36 %, never under 2.2:1.
    public var ink4: ThemeColor {
        ThemeColor.mix(self[.text], self[.background], 0.36).pulled(toward: ink, floor: 2.2, on: [self[.background]])
    }

    public struct Tone: Hashable, Sendable {
        public var icon, text, soft, strong, onStrong, on: ThemeColor
    }

    /// The colours a client draws one tone with (§6).
    public func tone(_ t: ThemeTone) -> Tone {
        let base = self[t.slot], bg = self[.background]
        let strong = strongOverrides[t] ?? Self.strong(of: base)
        return Tone(icon: base, text: base.pulled(toward: ink, floor: 4.5, on: [bg, self[.overlay]]),
                    soft: .mix(base, bg, 0.16), strong: strong, onStrong: label(on: strong), on: label(on: base))
    }

    /// Same hue, chroma +25 %, one clear step deeper; lighter only when
    /// there is no room to go deeper (§6.2). A fill: its label carries the
    /// contrast, so it has no floor.
    static func strong(of base: ThemeColor) -> ThemeColor {
        let v = base.lch
        for d in [-0.10, 0.10] {
            let x = ThemeColor.fromLCH(v.l + d, v.c * 1.25, v.h)
            if ThemeColor.distance(x, base) >= 0.08 { return x }
        }
        return base
    }

    /// The ink on a fill (§6.3): page, text, black, white; the first with 4.5:1.
    public func label(on fill: ThemeColor) -> ThemeColor {
        let options = [self[.background], self[.text], .black, .white]
        return options.first { ThemeColor.contrast($0, fill) >= 4.5 }
            ?? options.max { ThemeColor.contrast($0, fill) < ThemeColor.contrast($1, fill) }!
    }
}
