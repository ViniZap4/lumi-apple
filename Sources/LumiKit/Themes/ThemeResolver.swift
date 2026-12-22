import Foundation

/// Every colour of a theme file (docs/SPEC-THEMES.md §4, §5): what the file
/// leaves out is derived, what cannot be read is corrected and reported.
/// The tones and `ink-4` come from `ThemeColors`, as for a built-in.
public enum ThemeResolver {
    public struct Result: Sendable {
        /// nil when `errors` is not empty.
        public var theme: ThemeInfo?
        public var errors: [ThemeDiag] = []
        public var warnings: [ThemeDiag] = []
    }

    public static func load(_ data: Data, stem: String) -> Result {
        load(ThemeReader.read(data, stem: stem))
    }

    static func load(_ r: ThemeReader.Result) -> Result {
        guard let f = r.file else { return Result(errors: r.errors, warnings: r.warnings) }
        var out = resolve(f)
        out.warnings = r.warnings + out.warnings
        return out
    }

    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    private static let toneSlots = ThemeTone.allCases.map(\.slot)

    public static func resolve(_ f: ThemeFile) -> Result {
        var s: [ThemeSlot: ThemeColor] = [:], logo = f.logo, warnings: [ThemeDiag] = []
        if let base = f.extends.flatMap(ThemeCatalog.theme)?.colors {
            for k in ThemeSlot.allCases { s[k] = base[k] }
            if logo.isEmpty { logo = base.logo }
        }
        s.merge(f.slots) { $1 }
        guard let bg = s[.background], let written = s[.text], let p = s[.primary] else {
            return Result(errors: [ThemeDiag("missing_key", key: "colors")])
        }
        /// The only place a colour is corrected for contrast. Only what the
        /// file wrote is reported.
        func fix(_ k: ThemeSlot, toward ink: ThemeColor, floor: Double, on: [ThemeColor]) {
            set(k, s[k]!.pulled(toward: ink, floor: floor, on: on), floor: floor, on: on)
        }
        func set(_ k: ThemeSlot, _ to: ThemeColor, floor: Double, on: [ThemeColor]) {
            guard to != s[k] else { return }
            if let from = f.slots[k] {
                let worst = on.map { ThemeColor.contrast(from, $0) }.min() ?? 21
                warnings.append(ThemeDiag("contrast", key: k.rawValue, value: from.hex, to: to.hex, ratio: round2(min(21, worst)), floor: floor))
            }
            s[k] = to
        }

        // 1. Polarity and text.
        var dark = written.luminance > bg.luminance
        var text = written.pulled(toward: dark ? .white : .black, floor: 4.5, on: [bg])
        let had = ThemeColor.contrast(written, bg), reads = ThemeColor.contrast(text, bg) >= 4.5
        if !f.isLegacy, had < 2 || !reads {
            return Result(errors: [ThemeDiag("text_unreadable", key: "text", ratio: round2(had), floor: 4.5)])
        }
        if !reads {
            // An older file is never refused for this: it takes the other
            // polarity, where black or white always reaches the floor (§7).
            dark.toggle()
            text = written.pulled(toward: dark ? .white : .black, floor: 4.5, on: [bg])
        }
        set(.text, text, floor: 4.5, on: [bg])

        // 2. What the file leaves out.
        func derive(_ k: ThemeSlot, _ v: @autoclosure () -> ThemeColor) { if s[k] == nil { s[k] = v() } }
        let lamp = p.lch
        func turn(_ d: Double) -> ThemeColor { lamp.c < 0.03 ? p : .fromLCH(lamp.l, lamp.c, lamp.h + d) }
        func hue(_ h: Double) -> ThemeColor { .fromLCH(dark ? 0.76 : 0.52, max(0.10, min(0.15, lamp.c)), h) }
        derive(.secondary, turn(45))
        derive(.accent, turn(-60))
        derive(.error, hue(20))
        derive(.warning, hue(80))
        derive(.success, hue(145))
        derive(.info, hue(235))
        derive(.textDim, .mix(text, bg, 0.62))
        derive(.muted, s[.textDim]!)
        derive(.border, .mix(text, bg, 0.22))
        derive(.separator, .mix(text, bg, 0.12))
        derive(.selected, .mix(p, bg, 0.16))
        derive(.overlay, dark ? .mix(bg, .black, 0.84) : .mix(bg, .white, 0.50))
        if logo.isEmpty {
            logo = (f.isLegacy ? [.primary, .secondary, .accent] : [ThemeSlot.primary, .accent, .secondary, .success, .warning, .error]).map { s[$0]! }
        }

        // 3. Floors. The surfaces give way before the colours, while the
        // selected row stays visible.
        func holds(_ surface: ThemeColor) -> Bool {
            ThemeColor.contrast(text, surface) >= 4.5 && toneSlots.allSatisfy {
                ThemeColor.contrast(s[$0]!, bg) < 3 || ThemeColor.contrast(s[$0]!, surface) >= 3
            }
        }
        for k in [ThemeSlot.overlay, .selected] {
            let from = s[k]!
            var c = from
            for i in 1...25 where !holds(c) {
                let next = ThemeColor.mix(from, bg, 1 - Double(i) * 0.04)
                if k == .selected, ThemeColor.contrast(text, c) >= 4.5, ThemeColor.contrast(next, bg) < 1.12 { break }
                c = next
            }
            if c != from {
                if let w = f.slots[k] { warnings.append(ThemeDiag("surface", key: k.rawValue, value: w.hex, to: c.hex)) }
                s[k] = c
            }
        }
        let ink = dark ? text : .mix(text, .black, 0.45), over = s[.overlay]!
        for k in [ThemeSlot.textDim, .muted] { fix(k, toward: ink, floor: 4.5, on: [bg, over]) }
        fix(.border, toward: ink, floor: 1.3, on: [bg])
        for k in toneSlots { fix(k, toward: ink, floor: 3, on: [bg, over, s[.selected]!]) }

        let colors = ThemeColors(slots: ThemeSlot.allCases.map { s[$0]! }, logo: (0..<6).map { logo[$0 % logo.count] }, strong: f.strong)
        return Result(theme: ThemeInfo(file: f, appearance: f.appearance ?? (dark ? .dark : .light), colors: colors), warnings: warnings)
    }
}
