import SwiftUI
import LumiKit

/// Tones → colours (SPEC-CORES-TIPOS §2, docs/SPEC-THEMES.md §6): the one
/// Mac resolver of a tone name over the active theme. Nothing else maps
/// tones to colours.
public extension ThemeTokens {
    /// A tone as a fill: the theme's slot, or its `-strong` step. Invalid → dim.
    func toneSlot(_ tone: String) -> Color { KindToneCache.tones(self, tone).slot }

    /// A tone as an icon or a line: 3:1 on the page (§9). Cached per theme.
    func toneIcon(_ tone: String) -> Color { KindToneCache.tones(self, tone).icon }

    /// A tone as text: 4.5:1 on the page and on floating surfaces.
    func toneText(_ tone: String) -> Color { KindToneCache.tones(self, tone).text }

    /// Small text on a selected row (`ramp.surface2`): moved only as far as
    /// 4.5:1 needs there.
    func onSelectedRow(_ c: Color) -> Color {
        let v = OKLab.readable(RGB.of(c), ink: colors.ink.rgb, on: RGB.of(ramp.surface2), minimum: 4.5)
        return Color(.sRGB, red: v.r, green: v.g, blue: v.b)
    }
}

enum KindToneCache {
    struct Tones { let slot, icon, text: Color }
    private nonisolated(unsafe) static var cache: [ThemeTokens: [String: Tones]] = [:]
    private static let lock = NSLock()

    static func tones(_ t: ThemeTokens, _ tone: String) -> Tones {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[t]?[tone] { return hit }
        let c = t.colors, base = color(c, tone), page = c[.background], ink = c.ink
        let out = Tones(slot: Color(base), icon: Color(base.pulled(toward: ink, floor: 3, on: [page])),
                        text: Color(base.pulled(toward: ink, floor: 4.5, on: [page, c[.overlay]])))
        cache[t, default: [:]][tone] = out
        return out
    }

    static func color(_ c: ThemeColors, _ tone: String) -> ThemeColor {
        let (base, strong) = KindStyle.split(tone)
        if let t = ThemeTone(rawValue: base) { return strong ? c.tone(t).strong : c[t.slot] }
        if base == "ink" { return c[.text] }
        if let n = Int(base), (1...6).contains(n) { return c.logo[n - 1] }
        return c[.textDim]
    }
}

/// An icon and its tone, as a value rows can carry.
public struct KindIconStyle: Equatable, Sendable {
    public var icon: LumiIcon
    public var tone: String
    public init(icon: LumiIcon, tone: String) { self.icon = icon; self.tone = tone }
}

/// A kind icon in its tone (explorer, tabs, Início, palette, switcher,
/// issue lists, hover card). `ink` draws in `inkColor` (the row's quiet
/// icon colour); `-strong` draws bold. The kind name is the label.
public struct KindIconView: View {
    let icon: LumiIcon
    let tone: String
    let size: CGFloat
    let inkColor: Color?
    @Environment(\.theme) private var theme
    @Environment(\.kindTones) private var kindTones

    public init(_ icon: LumiIcon, tone: String? = nil, size: CGFloat = 11, ink: Color? = nil) {
        self.icon = icon
        self.tone = tone ?? icon.tone
        self.size = size
        self.inkColor = ink
    }

    public var body: some View {
        Image(systemName: icon.symbolName)
            .font(.system(size: size, weight: KindStyle.split(tone).strong ? .bold : .regular))
            .foregroundStyle(color)
            .accessibilityLabel(icon.label)
    }

    private var color: Color {
        if !kindTones || tone == "ink" { return inkColor ?? theme.ramp.ink3 }
        return theme.toneIcon(tone)
    }
}

private struct KindTonesKey: EnvironmentKey {
    static let defaultValue = true
}

public extension EnvironmentValues {
    /// `appearance.kind-tones` (SPEC-CORES-TIPOS §11): off draws every
    /// kind icon in the row's text colour.
    var kindTones: Bool {
        get { self[KindTonesKey.self] }
        set { self[KindTonesKey.self] = newValue }
    }
}
