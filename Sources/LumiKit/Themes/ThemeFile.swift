import Foundation

/// An error (the file is not used) or a warning (it is), docs/SPEC-THEMES.md
/// §3.3. `code` is stable; `message` is copy. Only the code may be logged.
public struct ThemeDiag: Hashable, Sendable {
    public enum Kind: String, Sendable { case error, warning, `import` }

    public var code: String
    /// From 1; nil when no line is to blame.
    public var line: Int?
    public var key = ""
    public var value = ""
    public var to = ""
    public var ratio: Double?
    public var floor: Double?

    init(_ code: String, line: Int? = nil, key: String = "", value: String = "", to: String = "", ratio: Double? = nil, floor: Double? = nil) {
        self.code = code
        self.line = line
        self.key = key
        self.value = value
        self.to = to
        self.ratio = ratio
        self.floor = floor
    }

    /// The sentence people read. `format` names an imported file's tool.
    public func message(_ kind: Kind, format: String = "", _ lang: ResolvedLanguage = L10n.current) -> String {
        let number = ratio.map { $0.formatted(.number.precision(.fractionLength(0...2)).locale(L10n.locale(for: lang))) } ?? ""
        return ThemeCopy.fill("settings.theme.\(kind.rawValue).\(code)",
                              ["line": line.map(String.init) ?? "", "key": ThemeText.clip(key), "value": value, "to": to, "ratio": number, "format": format],
                              lang, noLine: line == nil)
    }
}

/// The messages of spec/vectors/themes/messages.json, with its own
/// `{placeholders}`.
enum ThemeCopy {
    static func fill(_ id: String, _ values: [String: String], _ lang: ResolvedLanguage, noLine: Bool = false) -> String {
        var text = Substring(L10n.tr(id, language: lang))
        if noLine, let r = text.range(of: "{line}: ") {
            text = text[r.upperBound...]
            text = Substring(text.prefix(1).uppercased() + text.dropFirst())
        }
        // One pass: a value that looks like a placeholder stays as it is.
        var out = ""
        while let open = text.firstIndex(of: "{"), let close = text[open...].firstIndex(of: "}") {
            out += text[..<open]
            out += values[String(text[text.index(after: open)..<close])] ?? String(text[open...close])
            text = text[text.index(after: close)...]
        }
        return out + text
    }
}

/// What a theme file says, before any derivation.
public struct ThemeFile: Equatable, Sendable {
    public var id = ""
    public var name = ""
    public var author: String?
    public var appearance: ThemeInfo.Appearance?
    public var extends: String?
    public var pair: String?
    public var slots: [ThemeSlot: ThemeColor] = [:]
    public var logo: [ThemeColor] = []
    public var strong: [ThemeTone: ThemeColor] = [:]
    /// Terminal only.
    public var fillBackground = false
    /// The terminal's format from before `lumi-theme/1` (§7).
    public var isLegacy = false

    public static let maxBytes = 8 * 1024

    /// The canonical text (§3.4): reading it gives the same theme.
    public func text() -> String {
        func quoted(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var out = "lumi-theme: 1\n"
        func line(_ k: String, _ v: String?) { if let v, !v.isEmpty { out += "\(k): \(v)\n" } }
        line("id", id)
        line("name", quoted(name))
        line("author", author.map(quoted))
        line("appearance", appearance?.rawValue)
        line("extends", extends)
        line("pair", pair)
        if !slots.isEmpty || !logo.isEmpty {
            out += "colors:\n"
            for s in ThemeSlot.allCases { line("  " + s.rawValue, slots[s].map { quoted($0.hex) }) }
            if !logo.isEmpty { line("  logo", "[" + logo.map { quoted($0.hex) }.joined(separator: ", ") + "]") }
        }
        if !strong.isEmpty {
            out += "tones:\n"
            for t in ThemeTone.allCases { line("  \(t.rawValue)-strong", strong[t].map { quoted($0.hex) }) }
        }
        if fillBackground { out += "options:\n  fill-background: true\n" }
        return out
    }

    /// The id of a file that declares none (§3.2); "" when nothing is left.
    public static func slug(_ stem: String) -> String {
        var out = "", dash = false
        for u in stem.unicodeScalars {
            // One scalar for one, as the other clients lowercase.
            let l = u.properties.lowercaseMapping.unicodeScalars.first ?? u
            guard ("a"..."z").contains(l) || ("0"..."9").contains(l) else { dash = true; continue }
            if dash, !out.isEmpty { out += "-" }
            dash = false
            out.unicodeScalars.append(l)
        }
        out = String(out.prefix(40))
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// `[a-z0-9][a-z0-9-]{0,39}`: also what makes an id safe as a file name.
    public static func isID(_ s: String) -> Bool {
        let u = Array(s.utf8)
        func plain(_ c: UInt8) -> Bool { (0x61...0x7A).contains(c) || (0x30...0x39).contains(c) }
        return (1...40).contains(u.count) && plain(u[0]) && u.allSatisfy { plain($0) || $0 == 0x2D }
    }
}

/// Text compared byte by byte, as the other clients compare ids and the
/// folder its names: Swift's `==` takes "é" written in two ways for the same.
struct ExactText: Hashable, Sendable {
    let utf8: [UInt8]
    init(_ s: String) { utf8 = Array(s.utf8) }
}

/// The text rules of names and messages (§3.2, §3.3).
enum ThemeText {
    /// What a name may not hold: controls, line separators, zero-width
    /// spaces and bidirectional marks.
    static func isForbidden(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0...0x1F, 0x7F...0x9F, 0x2028, 0x2029, 0x200B, 0xFEFF, 0x200E, 0x200F, 0x061C, 0x202A...0x202E, 0x2066...0x2069: return true
        default: return false
        }
    }

    static func isBad(_ s: String, max: Int) -> Bool {
        s.isEmpty || s.unicodeScalars.count > max || s.unicodeScalars.contains(where: isForbidden)
    }

    /// Code points that draw nothing by themselves; the spec's fixed list,
    /// because Unicode tables differ by version.
    private static let blank: [ClosedRange<UInt32>] = [
        0x09...0x0D, 0x20...0x20, 0x85...0x85, 0xA0...0xA0, 0xAD...0xAD, 0x34F...0x34F, 0x61C...0x61C, 0x115F...0x1160, 0x1680...0x1680,
        0x17B4...0x17B5, 0x180B...0x180F, 0x2000...0x200F, 0x2028...0x202F, 0x205F...0x206F, 0x2800...0x2800, 0x3000...0x3000,
        0x3164...0x3164, 0xFE00...0xFE0F, 0xFEFF...0xFEFF, 0xFFA0...0xFFA0, 0xFFF0...0xFFFB, 0x1BCA0...0x1BCA3, 0x1D159...0x1D159,
        0x1D173...0x1D17A, 0xE0000...0xE0FFF,
    ]

    /// Whether `s` has a character a person can see.
    static func isVisible(_ s: some StringProtocol) -> Bool {
        s.unicodeScalars.contains { u in !blank.contains { $0.contains(u.value) } }
    }

    static func printable(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars { out.append(isForbidden(u) ? "\u{FFFD}" : u) }
        return String(out)
    }

    /// A value from a file, as a message shows it.
    static func clip(_ s: String) -> String {
        let p = printable(s)
        return p.unicodeScalars.count > 40 ? String(String.UnicodeScalarView(p.unicodeScalars.prefix(39))) + "…" : p
    }

    static func isSpace(_ u: Unicode.Scalar) -> Bool { u.properties.isWhitespace }

    static func trimmed(_ s: some StringProtocol) -> String {
        let u = s.unicodeScalars
        guard let a = u.firstIndex(where: { !isSpace($0) }), let b = u.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(String.UnicodeScalarView(u[a...b]))
    }
}
