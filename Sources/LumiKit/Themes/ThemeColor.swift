import Foundation

/// An sRGB colour in 8-bit channels, the only colour a theme carries
/// (`#rrggbb`). The maths is docs/SPEC-THEMES.md §4 and §5, the same on
/// every client (vectors: spec/vectors/themes).
public struct ThemeColor: Hashable, Sendable {
    public let value: UInt32

    public init(_ value: UInt32) { self.value = value & 0xFFFFFF }

    /// `#rrggbb` or `rrggbb`; nil for anything else.
    public init?(hex: some StringProtocol) {
        var v: UInt32 = 0
        var n = 0
        for (i, c) in hex.utf8.enumerated() {
            if i == 0, c == 0x23 { continue }
            let d: UInt32
            switch c {
            case 0x30...0x39: d = UInt32(c - 0x30)
            case 0x61...0x66: d = UInt32(c - 0x61 + 10)
            case 0x41...0x46: d = UInt32(c - 0x41 + 10)
            default: return nil
            }
            n += 1
            guard n <= 6 else { return nil }
            v = v << 4 | d
        }
        guard n == 6 else { return nil }
        value = v
    }

    public static let black = ThemeColor(0x000000)
    public static let white = ThemeColor(0xFFFFFF)

    public var hex: String { "#" + String(String(value | 0x1000000, radix: 16).dropFirst()) }

    var r: Double { Double(value >> 16 & 255) }
    var g: Double { Double(value >> 8 & 255) }
    var b: Double { Double(value & 255) }

    /// The colour as sRGB fractions.
    public var rgb: RGB { RGB(r / 255, g / 255, b / 255) }

    /// From channels in 0…255, rounded half up.
    init(r: Double, g: Double, b: Double) {
        func c(_ x: Double) -> UInt32 { UInt32((max(0, min(255, x)) + 0.5).rounded(.down)) }
        value = c(r) << 16 | c(g) << 8 | c(b)
    }

    /// `p` of `a` over `b`, per sRGB channel (§4.2).
    public static func mix(_ a: ThemeColor, _ b: ThemeColor, _ p: Double) -> ThemeColor {
        ThemeColor(r: a.r * p + b.r * (1 - p), g: a.g * p + b.g * (1 - p), b: a.b * p + b.b * (1 - p))
    }

    public var luminance: Double { OKLab.luminance(rgb) }

    /// The WCAG 2 ratio.
    public static func contrast(_ a: ThemeColor, _ b: ThemeColor) -> Double { OKLab.contrast(a.rgb, b.rgb) }

    func holds(_ floor: Double, on surfaces: [ThemeColor]) -> Bool {
        surfaces.allSatisfy { Self.contrast(self, $0) >= floor }
    }

    /// Moved toward `target` in 4 % steps until it holds `floor` on every
    /// surface (§5.1).
    public func pulled(toward target: ThemeColor, floor: Double, on surfaces: [ThemeColor]) -> ThemeColor {
        for k in 0...25 {
            let m = Self.mix(self, target, 1 - Double(k) * 0.04)
            if m.holds(floor, on: surfaces) { return m }
        }
        return target
    }

    /// The OKLab distance (0…1 scale).
    public static func distance(_ a: ThemeColor, _ b: ThemeColor) -> Double {
        let x = OKLab.lab(a.rgb), y = OKLab.lab(b.rgb)
        return ((x.l - y.l) * (x.l - y.l) + (x.a - y.a) * (x.a - y.a) + (x.b - y.b) * (x.b - y.b)).squareRoot()
    }

    /// OKLCH: lightness, chroma, hue in degrees.
    var lch: (l: Double, c: Double, h: Double) {
        let v = OKLab.lab(rgb)
        return (v.l, hypot(v.a, v.b), atan2(v.b, v.a) * 180 / .pi)
    }

    /// From OKLCH; chroma falls until the colour is in sRGB (§4.2).
    static func fromLCH(_ l: Double, _ c: Double, _ h: Double) -> ThemeColor {
        let l = max(0, min(1, l)), rad = h * .pi / 180, co = cos(rad), s = sin(rad)
        func at(_ c: Double) -> (ThemeColor, Bool) {
            let v = OKLab.linear(.init(l: l, a: c * co, b: c * s))
            let ok = [v.r, v.g, v.b].allSatisfy { $0 >= -0.0001 && $0 <= 1.0001 }
            return (ThemeColor(r: 255 * OKLab.gam(v.r), g: 255 * OKLab.gam(v.g), b: 255 * OKLab.gam(v.b)), ok)
        }
        let (whole, fits) = at(c)
        if fits { return whole }
        var lo = 0.0, hi = c
        for _ in 0..<24 {
            let m = (lo + hi) / 2
            if at(m).1 { lo = m } else { hi = m }
        }
        return at(lo).0
    }
}
