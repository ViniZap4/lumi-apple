import SwiftUI
import LumiKit

/// Tones → colours (SPEC-CORES-TIPOS §2): the one Mac resolver of a tone
/// name over the active theme. Nothing else maps tones to colours.
public extension ThemeTokens {
    /// The raw theme slot of a tone (`-strong` resolves to its base until
    /// SPEC-THEMES ships; callers draw it bold / filled). Invalid → dim.
    func toneSlot(_ tone: String) -> Color {
        let base = KindStyle.split(tone).base
        switch base {
        case "ink": return text
        case "muted": return textDim
        case "primary": return primary
        case "secondary": return secondary
        case "accent": return accent
        case "success": return success
        case "warning": return warning
        case "danger": return error
        case "info": return info
        default:
            if let n = Int(base), (1...6).contains(n), n - 1 < logoColors.count { return logoColors[n - 1] }
            return textDim
        }
    }

    /// A tone as an icon colour: the slot, pulled toward ink in OKLab until
    /// it holds 3:1 on the background (§9). Cached per theme.
    func toneIcon(_ tone: String) -> Color { KindToneCache.icon(self, tone) }
}

enum KindToneCache {
    private nonisolated(unsafe) static var cache: [ThemeTokens: [String: Color]] = [:]
    private static let lock = NSLock()

    static func icon(_ t: ThemeTokens, _ tone: String) -> Color {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[t]?[tone] { return hit }
        let c = RGB.of(t.toneSlot(tone)), ink = RGB.of(t.text), bg = RGB.of(t.background)
        let out = OKLab.readable(c, ink: ink, on: bg, minimum: 3)
        let color = Color(.sRGB, red: out.r, green: out.g, blue: out.b)
        cache[t, default: [:]][tone] = color
        return color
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
