import Foundation

/// Reads a theme file (docs/SPEC-THEMES.md §3, §7). A line reader for the
/// small YAML subset, on bytes: files come from strangers, so nothing here
/// is a general parser and nothing it reads names another file. Pure; held
/// to spec/vectors/themes.
public enum ThemeReader {
    public struct Result: Equatable, Sendable {
        /// nil when `errors` is not empty.
        public var file: ThemeFile?
        public var errors: [ThemeDiag] = []
        public var warnings: [ThemeDiag] = []
        /// Where the file declares its `id`, from 1.
        var idLine: Int?
    }

    typealias Bytes = ArraySlice<UInt8>

    /// The text of a file with no BOM and with `\n` line ends; nil when it is
    /// not text.
    static func normalized(_ data: Data) -> [UInt8]? {
        var b = [UInt8](data)
        guard !b.contains(0), String(validating: b, as: UTF8.self) != nil else { return nil }
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { b.removeFirst(3) }
        return unixLines(b)
    }

    static func unixLines(_ b: [UInt8]) -> [UInt8] {
        guard b.contains(0x0D) else { return b }
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        for (i, c) in b.enumerated() where !(c == 0x0D && i + 1 < b.count && b[i + 1] == 0x0A) { out.append(c) }
        return out
    }

    /// A line that starts with `lumi-theme:` makes the file lumi's own.
    static func isLumiTheme(_ text: [UInt8]) -> Bool {
        text.split(separator: 0x0A).contains { l in
            guard l.starts(with: Array("lumi-theme".utf8)) else { return false }
            return l.dropFirst(10).drop { $0 == 0x20 }.first == 0x3A
        }
    }

    /// `stem` is the file's name without its extension.
    public static func read(_ data: Data, stem: String) -> Result { read(data, stem: stem, limit: ThemeFile.maxBytes) }

    static func read(_ data: Data, stem: String, limit: Int) -> Result {
        guard data.count <= limit else { return Result(errors: [ThemeDiag("too_large")]) }
        guard let text = normalized(data) else { return Result(errors: [ThemeDiag("not_text")]) }
        return isLumiTheme(text) ? readFile(text, stem: stem) : readLegacy(text)
    }

    // MARK: Values

    static func string(_ b: Bytes) -> String { String(decoding: b, as: UTF8.self) }

    private static func isBlank(_ c: UInt8) -> Bool { c == 0x20 || (0x09...0x0D).contains(c) && c != 0x0B }

    /// `#rrggbb`, then nothing or a comment: YAML would see only a comment.
    private static func bareColor(_ b: Bytes) -> Bytes? {
        guard b.count >= 7, b.first == 0x23, b.dropFirst().prefix(6).allSatisfy(isHex) else { return nil }
        let rest = b.dropFirst(7), after = rest.drop(while: isBlank)
        return rest.isEmpty || after.first == 0x23 && after.startIndex > rest.startIndex ? b.prefix(7) : nil
    }

    static func isHex(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) || (0x61...0x66).contains(c) || (0x41...0x46).contains(c) }

    /// One value; nil for anything outside the subset (§3.1).
    static func scalar(_ raw: Bytes) -> String? {
        let s = Bytes(ThemeText.trimmed(string(raw)).utf8)
        guard let q = s.first else { return "" }
        if let c = bareColor(s) { return string(c) }
        func tail(_ r: Bytes) -> Bool {
            let t = ThemeText.trimmed(string(r))
            return t.isEmpty || t.utf8.first == 0x23 && (r.first == 0x20 || r.first == 0x09)
        }
        if q == 0x23 { return "" }
        if q == 0x22 || q == 0x27 {
            var out: [UInt8] = [], i = s.startIndex + 1
            while i < s.endIndex {
                let c = s[i], next = i + 1 < s.endIndex ? s[i + 1] : 0
                if q == 0x22, c == 0x5C {
                    guard next == 0x22 || next == 0x5C else { return nil }
                    out.append(next)
                    i += 1
                } else if q == 0x27, c == q, next == q {
                    out.append(q)
                    i += 1
                } else if c == q {
                    return tail(s[(i + 1)...]) ? String(decoding: out, as: UTF8.self) : nil
                } else {
                    out.append(c)
                }
                i += 1
            }
            return nil
        }
        if "&*!|>{}[]%@`,?-".utf8.contains(q), s.count > 1 || q != 0x2D { return nil }
        var text = string(s)
        if let r = text.range(of: " #", options: .literal) { text = ThemeText.trimmed(text[..<r.lowerBound]) }
        return text.range(of: ": ", options: .literal) == nil ? text : nil
    }

    static func color(_ s: String) -> ThemeColor? { s.utf8.first == 0x23 ? ThemeColor(hex: s) : nil }

    /// `key:` or `key: value`; `extra` are the characters a key may hold
    /// besides letters and digits.
    private static func entry(_ b: Bytes) -> (key: String, rest: Bytes)? {
        func letter(_ c: UInt8) -> Bool { (0x61...0x7A).contains(c | 0x20) }
        guard let f = b.first, letter(f) else { return nil }
        let key = b.prefix { letter($0) || (0x30...0x39).contains($0) || $0 == 0x5F || $0 == 0x2D }
        let after = b[key.endIndex...]
        guard after.first == 0x3A else { return nil }
        let rest = after.dropFirst()
        guard rest.isEmpty || rest.first == 0x20 else { return nil }
        return (string(key), rest.drop { $0 == 0x20 })
    }

    // MARK: lumi-theme/1

    private static func readFile(_ text: [UInt8], stem: String) -> Result {
        var f = ThemeFile(), errors: [ThemeDiag] = [], warnings: [ThemeDiag] = []
        var seen: Set<String> = [], block = "", blockIndent = 0, version = "", extends = "", idLine: Int?
        func fail(_ code: String, _ line: Int?, _ key: String = "", _ value: String = "") {
            errors.append(ThemeDiag(code, line: line, key: key, value: ThemeText.clip(value)))
        }
        func color(_ line: Int, _ key: String, _ v: String) -> ThemeColor? {
            let c = Self.color(v)
            if c == nil { fail("bad_color", line, key, v) }
            return c
        }
        for (i, raw) in text.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            let n = i + 1
            var line = raw
            while let c = line.last, c == 0x20 || c == 0x09 || c == 0x0D { line.removeLast() }
            let body = line.drop { $0 == 0x20 }
            if body.isEmpty || body.first == 0x23 || n == 1 && string(line) == "---" { continue }
            if body.first == 0x09 { fail("syntax", n); continue }
            let indent = body.startIndex - line.startIndex, isItem = body.starts(with: [0x2D, 0x20])
            if indent == 0, !isItem { (block, blockIndent) = ("", 0) }
            if block == "?" { continue }
            if isItem {
                if block == "colors.logo", let v = scalar(body.dropFirst(2)) {
                    if let c = color(n, "logo", v) { f.logo.append(c) }
                } else { fail("syntax", n) }
                continue
            }
            guard let (key, rest) = entry(body) else { fail("syntax", n); continue }
            if block == "colors.logo" { block = "colors" }
            if indent > 0 {
                if block.isEmpty || blockIndent > 0 && indent != blockIndent { fail("syntax", n); continue }
                blockIndent = indent
            }
            let path = block.isEmpty ? key : block + "." + key
            guard seen.insert(path).inserted else { fail("duplicate_key", n, path); continue }
            if path == "colors.logo" {
                if rest.first == 0x5B {
                    let list = Bytes(ThemeText.trimmed(string(rest)).utf8)
                    guard list.last == 0x5D else { fail("syntax", n); continue }
                    for item in list.dropFirst().dropLast().split(separator: 0x2C, omittingEmptySubsequences: false) {
                        if let v = scalar(item) {
                            if let c = color(n, "logo", v) { f.logo.append(c) }
                        } else { fail("syntax", n) }
                    }
                } else if rest.isEmpty || rest.first == 0x23 {
                    block = "colors.logo"
                } else { fail("bad_color", n, "logo", string(rest)) }
                continue
            }
            guard let v = scalar(rest) else { fail("syntax", n); continue }
            func skip(_ value: String = v) { warnings.append(ThemeDiag("bad_value", line: n, key: key, value: ThemeText.clip(value))) }
            switch path {
            case "lumi-theme":
                version = v
                if v != "1" { fail("version", n, key, v) }
            case "id":
                (f.id, idLine) = (v, n)
                if !ThemeFile.isID(v) { fail("bad_id", n, key, v) }
            case "name":
                f.name = v
                if ThemeText.isBad(v, max: 40) || !ThemeText.isVisible(v) { fail("bad_name", n, key, v) }
            case "author":
                if ThemeText.isBad(v, max: 80) || !ThemeText.isVisible(v) { skip("") } else { f.author = v }
            case "appearance":
                f.appearance = ThemeInfo.Appearance(rawValue: v)
                if f.appearance == nil { fail("bad_value", n, key, v) }
            case "extends":
                extends = v
                if ThemeCatalog.theme(v) == nil { fail("extends_unknown", n, key, v) }
            case "pair":
                if ThemeFile.isID(v) { f.pair = v } else { skip() }
            case "colors", "tones", "options":
                if !v.isEmpty { fail("syntax", n) }
                block = key
            case "options.fill-background":
                if v != "true", v != "false" { skip() }
                f.fillBackground = v == "true"
            default:
                if block == "colors", let slot = ThemeSlot(rawValue: key) {
                    if let c = color(n, key, v) { f.slots[slot] = c }
                } else if block == "tones", key.hasSuffix("-strong"), let tone = ThemeTone(rawValue: String(key.dropLast(7))) {
                    if let c = color(n, key, v) { f.strong[tone] = c }
                } else {
                    warnings.append(ThemeDiag("unknown_key", line: n, key: path))
                    if block.isEmpty, v.isEmpty { block = "?" }
                }
            }
        }
        // A newer format is one message, not a list of what this one lacks.
        if let e = errors.first(where: { $0.code == "version" }) { return Result(errors: [e]) }
        if version == "1" {
            if !seen.contains("name") { fail("missing_key", nil, "name") }
            if extends.isEmpty {
                for k in ["colors.background", "colors.text", "colors.primary"] where !seen.contains(k) { fail("missing_key", nil, k) }
            }
            if f.logo.count > 6 { fail("bad_value", nil, "logo", String(f.logo.count)) }
            if idLine == nil {
                f.id = ThemeFile.slug(stem)
                if f.id.isEmpty { fail("bad_id", nil, "id", stem) }
            }
        }
        f.extends = extends.isEmpty ? nil : extends
        return Result(file: errors.isEmpty ? f : nil, errors: errors, warnings: warnings, idLine: idLine)
    }

    // MARK: The terminal's older files (§7)

    static let legacyKeys: [String: ThemeSlot] = [
        "primary": .primary, "secondary": .secondary, "accent": .accent, "muted": .muted, "background": .background, "selected_bg": .selected,
        "overlay_bg": .overlay, "text": .text, "text_dim": .textDim, "border": .border, "separator": .separator, "error": .error,
        "success": .success, "warning": .warning, "info": .info,
    ]

    /// `#rrggbb`, `#rgb` or an ANSI number, as the terminal draws them.
    static func legacyColor(_ v: String) -> ThemeColor? {
        let b = Array(v.utf8)
        func ends(_ n: Int) -> Bool {
            let rest = b.dropFirst(n)
            guard let c = rest.first else { return true }
            if c == 0x22 || c == 0x27 { return true }
            return isBlank(c) && rest.drop(while: isBlank).first == 0x23
        }
        if b.first == 0x23 {
            let hex = b.dropFirst().prefix { isHex($0) }
            if hex.count >= 6, ends(7) { return ThemeColor(hex: string(hex.prefix(6))) }
            if hex.count >= 3, ends(4) { return ThemeColor(hex: string(Bytes(hex.prefix(3).flatMap { [$0, $0] }))) }
            return nil
        }
        let digits = b.prefix { (0x30...0x39).contains($0) }
        guard (1...3).contains(digits.count), ends(digits.count), let n = Int(string(Bytes(digits))), n < 256 else { return nil }
        return xterm(n)
    }

    private static let ansi16: [UInt32] = [0x000000, 0xCD0000, 0x00CD00, 0xCDCD00, 0x0000EE, 0xCD00CD, 0x00CDCD, 0xE5E5E5,
                                           0x7F7F7F, 0xFF0000, 0x00FF00, 0xFFFF00, 0x5C5CFF, 0xFF00FF, 0x00FFFF, 0xFFFFFF]

    static func xterm(_ n: Int) -> ThemeColor {
        if n < 16 { return ThemeColor(ansi16[n]) }
        if n >= 232 {
            let g = Double(8 + 10 * (n - 232))
            return ThemeColor(r: g, g: g, b: g)
        }
        let steps: [Double] = [0, 95, 135, 175, 215, 255], c = n - 16
        return ThemeColor(r: steps[c / 36], g: steps[c / 6 % 6], b: steps[c % 6])
    }

    private static func unquoted(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }

    private static func readLegacy(_ text: [UInt8]) -> Result {
        var f = ThemeFile(), warnings = [ThemeDiag("legacy_format")], dark = "", inLogo = false, nameLine: Int?
        f.isLegacy = true
        func color(_ n: Int, _ key: String, _ v: String) -> ThemeColor? {
            let c = legacyColor(v)
            if c == nil, !v.isEmpty { warnings.append(ThemeDiag("bad_color", line: n, key: key, value: ThemeText.clip(v))) }
            return c
        }
        for (i, raw) in text.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            let t = ThemeText.trimmed(string(raw))
            guard let first = t.utf8.first, first != 0x23 else {
                inLogo = inLogo && !t.isEmpty
                continue
            }
            if inLogo, t.utf8.starts(with: "- ".utf8) {
                if let c = color(i + 1, "logo_colors", unquoted(ThemeText.trimmed(string(Bytes(t.utf8.dropFirst(2)))))) { f.logo.append(c) }
                continue
            }
            inLogo = false
            let b = Bytes(t.utf8)
            guard let colon = b.firstIndex(of: 0x3A) else { continue }
            let k = ThemeText.trimmed(string(b[..<colon])), v = unquoted(ThemeText.trimmed(string(b[(colon + 1)...])))
            switch k {
            case "name": (f.name, f.id, nameLine) = (v, v, i + 1)
            case "is_dark": dark = v
            case "fill_background": f.fillBackground = v == "true"
            case "logo_colors": (inLogo, f.logo) = (true, [])
            default:
                if let slot = legacyKeys[k], let c = color(i + 1, k, v) { f.slots[slot] = c }
            }
        }
        guard !f.id.isEmpty else { return Result(errors: [ThemeDiag("missing_key", key: "name")]) }
        // The id is this text and goes into settings files: refused, never
        // cleaned. People must see something of what is left of it.
        let u = f.id.unicodeScalars
        let shown = String(String.UnicodeScalarView(u.prefix(u.count > 40 ? 39 : 40)))
        if ThemeText.isBad(f.id, max: ThemeFile.maxBytes) || !ThemeText.isVisible(shown) {
            return Result(errors: [ThemeDiag("bad_name", line: nameLine, key: "name", value: ThemeText.clip(f.id))])
        }
        f.name = ThemeText.clip(f.name)
        f.logo = Array(f.logo.prefix(6))
        if !dark.isEmpty { f.appearance = dark == "true" ? .dark : .light }
        let isLight = f.appearance == .light || f.appearance == nil && f.slots[.background].map { $0.luminance > 0.18 } ?? true
        let base = ThemeCatalog.theme(isLight ? "tokyo-day" : "tokyo-night")!.colors
        for s in [ThemeSlot.background, .text, .primary] where f.slots[s] == nil { f.slots[s] = base[s] }
        return Result(file: f, warnings: warnings, idLine: nameLine)
    }
}
