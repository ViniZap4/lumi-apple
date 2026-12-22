import Foundation

/// Reads the theme files of other tools (docs/SPEC-THEMES.md §9): iTerm,
/// Alacritty, base16 / base24 and VS Code. Pure. The files come from
/// strangers: bounded in size and depth, and nothing a file names is ever
/// opened. The colours stay the source's own; contrast is corrected when the
/// theme is drawn. Held to spec/vectors/themes/{detect,import}.cases.json.
public enum ThemeImport {
    public static let maxBytes = 1 << 20
    static let maxDepth = 32

    public enum Format: String, Sendable {
        case lumi = "lumi-theme", iterm = "itermcolors", vscode, base16, base24, alacritty

        /// The tool, as messages show it.
        public var label: String {
            switch self {
            case .lumi: return "lumi"
            case .iterm: return "iTerm"
            case .vscode: return "VS Code"
            case .base16, .base24, .alacritty: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
            }
        }
    }

    public struct Theme: Equatable, Sendable {
        public var file: ThemeFile
        /// Where each slot came from (`ansi 1`, `base0D`, `editor.background`).
        public var from: [ThemeSlot: String]

        init(_ file: ThemeFile = ThemeFile(), from: [ThemeSlot: String] = [:]) { (self.file, self.from) = (file, from) }

        mutating func put(_ s: ThemeSlot, _ c: ThemeColor, _ source: String) { (file.slots[s], from[s]) = (c, source) }

        /// A theme with no usable accent gets its text colour as `primary`.
        func complete() throws(Failure) -> Theme {
            guard file.slots[.background] != nil, let text = file.slots[.text] else { throw .noColours }
            var t = self
            if file.slots[.primary] == nil { t.put(.primary, text, from[.text] ?? "") }
            return t
        }
    }

    public struct Result: Sendable {
        public var format: Format?
        /// One, or a dark and a light one that `pair` each other.
        public var themes: [Theme] = []
        public var error: ThemeDiag?
    }

    enum Failure: Error { case noColours, damaged, include(String) }

    // MARK: Detection

    private static func has(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "(?m)" + pattern, options: .regularExpression) != nil
    }

    private static func text(_ data: Data) -> String? {
        guard !data.contains(0), let s = String(validating: data, as: UTF8.self) else { return nil }
        return s.unicodeScalars.first == "\u{FEFF}" ? String(s.unicodeScalars.dropFirst()) : s
    }

    /// By content, never by extension. lumi's own files are looked for first:
    /// their `colors:` block is all that tells an older Alacritty file.
    /// nil: unknown, or a terminal file from before the format.
    public static func detect(_ data: Data) -> Format? { text(data).flatMap(detect) }

    static func detect(_ s: String) -> Format? {
        if ThemeReader.isLumiTheme(Array(s.utf8)) { return .lumi }
        switch ThemeText.trimmed(s).utf8.first {
        case 0x3C: return .iterm
        case 0x7B, 0x2F: return .vscode
        default: break
        }
        if has(s, #"^[ \t]*["']?base0[0-9A-Fa-f]["']?[ \t]*:"#) { return .base16 }
        return has(s, tomlColors) || has(s, #"^colors[ \t]*:"#) ? .alacritty : nil
    }

    private static let tomlColors = #"^[ \t]*(\[[ \t]*colors[ \t.\]]|colors[ \t]*[.=])"#

    // MARK: Import

    public static func read(_ data: Data, filename: String) -> Result {
        guard data.count <= maxBytes else { return Result(error: ThemeDiag("import_too_large")) }
        guard let text = text(data) else { return Result(error: ThemeDiag("import_unsupported")) }
        var format = detect(text), themes: [Theme]
        do {
            switch format {
            case .iterm: themes = try ITerm.read(ThemeText.trimmed(text))
            case .vscode: themes = [try VSCode.read(ThemeText.trimmed(text))]
            case .base16:
                themes = [try base(text)]
                if themes[0].from[.overlay] != nil { format = .base24 }
            case .alacritty: themes = [try alacritty(has(text, tomlColors) ? TOML.read(text) : nested(text))]
            default: return Result(format: format, error: ThemeDiag("import_unsupported"))
            }
        } catch Failure.include(let file) {
            return Result(format: format, error: ThemeDiag("import_include", value: ThemeText.clip(file)))
        } catch Failure.noColours {
            return Result(format: format, error: ThemeDiag("import_unsupported"))
        } catch {
            return Result(format: format, error: ThemeDiag("import_invalid"))
        }
        let stem = stem(filename)
        for i in themes.indices {
            var f = themes[i].file
            let suffix = themes.count == 2 ? (f.appearance == .dark ? " Dark" : " Light") : ""
            f.name = (cleaned(f.name, 40 - suffix.count) ?? cleaned(stem, 40 - suffix.count) ?? "Theme") + suffix
            f.id = ThemeFile.slug(f.name)
            if f.id.isEmpty { f.id = "theme" }
            f.author = f.author.flatMap { cleaned($0, 80) }
            themes[i].file = f
        }
        if themes.count == 2 { (themes[0].file.pair, themes[1].file.pair) = (themes[1].file.id, themes[0].file.id) }
        return Result(format: format, themes: themes)
    }

    /// The last part of a path with no extension.
    static func stem(_ filename: String) -> String {
        let base = filename.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        return base.lastIndex(of: ".").map { String(base[..<$0]) } ?? base
    }

    /// What a name may not hold is taken out; nil when nothing a person can
    /// see is left.
    private static func cleaned(_ s: String, _ limit: Int) -> String? {
        let kept = ThemeText.trimmed(String(String.UnicodeScalarView(s.unicodeScalars.filter { !ThemeText.isForbidden($0) })))
        let out = ThemeText.trimmed(String(String.UnicodeScalarView(kept.unicodeScalars.prefix(limit))))
        return ThemeText.isVisible(out) ? out : nil
    }

    // MARK: Colours

    /// `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `0xrrggbb`; bare hex only for
    /// base16. Alpha is composited over `over`, dropped without one.
    static func color(_ raw: String, over: ThemeColor? = nil, bare: Bool = false) -> ThemeColor? {
        var h = Array(ThemeText.trimmed(raw).utf8)
        if h.first == 0x23 { h.removeFirst() } else if h.starts(with: [0x30, 0x78]) || h.starts(with: [0x30, 0x58]) { h.removeFirst(2) } else if !bare { return nil }
        guard h.allSatisfy(ThemeReader.isHex) else { return nil }
        if h.count == 3 || h.count == 4 { h = h.flatMap { [$0, $0] } }
        guard h.count == 6 || h.count == 8, let c = ThemeColor(hex: String(decoding: h.prefix(6), as: UTF8.self)) else { return nil }
        guard h.count == 8, let over, let a = UInt8(String(decoding: h.suffix(2), as: UTF8.self), radix: 16) else { return c }
        return .mix(c, over, Double(a) / 255)
    }

    static func isColoured(_ c: ThemeColor) -> Bool { c.lch.c >= 0.05 }

    private static func hueGap(_ a: ThemeColor, _ b: ThemeColor) -> Double {
        let d = abs(a.lch.h - b.lch.h)
        return min(d, 360 - d)
    }

    // MARK: Terminal palettes (§9.2)

    struct Terminal {
        var background, foreground, selection: ThemeColor?
        var ansi = [ThemeColor?](repeating: nil, count: 16)

        func theme() throws(Failure) -> Theme {
            guard let bg = background, let fg = foreground else { throw .noColours }
            var t = Theme()
            t.put(.background, bg, "background")
            t.put(.text, fg, "foreground")
            for (slot, n) in [(ThemeSlot.error, 1), (.success, 2), (.warning, 3), (.primary, 4), (.secondary, 5), (.accent, 6)] {
                let x = ansi[n], y = ansi[n + 8]
                var use = x == nil ? n + 8 : n
                // The bright one only when it reads and keeps the hue: some
                // palettes keep greys there.
                if let x, let y, ThemeColor.contrast(x, bg) < 3, ThemeColor.contrast(y, bg) >= 3, isColoured(y), hueGap(x, y) <= 40 { use = n + 8 }
                if let c = ansi[use] { t.put(slot, c, "ansi \(use)") }
            }
            if let b = ansi[12], b != t.file.slots[.primary], isColoured(b), ThemeColor.contrast(b, bg) >= 3 {
                t.put(.info, b, "ansi 12")
            } else if let a = t.file.slots[.accent] {
                t.put(.info, a, t.from[.accent] ?? "")
            }
            if let d = ansi[8], ThemeColor.contrast(d, bg) >= 2, ThemeColor.contrast(d, bg) < ThemeColor.contrast(fg, bg) { t.put(.textDim, d, "ansi 8") }
            if let s = selection, ThemeColor.contrast(fg, s) >= 4.5 { t.put(.selected, s, "selection") }
            return try t.complete()
        }
    }

    private static let ansiNames = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"]

    private static func alacritty(_ v: [String: String]) throws(Failure) -> Theme {
        var bad = false
        func get(_ k: String) -> ThemeColor? {
            guard let s = v["colors." + k], !s.hasPrefix("Cell") else { return nil }
            let c = color(s)
            if c == nil { bad = true }
            return c
        }
        var t = Terminal(background: get("primary.background"), foreground: get("primary.foreground"), selection: get("selection.background"))
        for (i, n) in ansiNames.enumerated() { (t.ansi[i], t.ansi[i + 8]) = (get("normal." + n), get("bright." + n)) }
        if bad { throw .damaged }
        return try t.theme()
    }

    // MARK: base16, base24 (§9.3)

    private static func base(_ text: String) throws(Failure) -> Theme {
        let v = try nested(text)
        func get(_ n: String) -> ThemeColor? {
            let up = n.uppercased()
            return ["palette.base" + up, "base" + up, "palette.base" + n, "base" + n].lazy.compactMap { v[$0] }.first.flatMap { color($0, bare: true) }
        }
        for i in 0..<16 where get("0" + String(i, radix: 16)) == nil { throw .damaged }
        var slots: [(ThemeSlot, String)] = [(.background, "00"), (.separator, "01"), (.selected, "02"), (.textDim, "03"), (.muted, "04"), (.text, "05"),
                                            (.error, "08"), (.warning, "0a"), (.success, "0b"), (.accent, "0c"), (.primary, "0d"), (.secondary, "0e"), (.info, "0c")]
        if get("10") != nil, get("16") != nil { slots += [(.overlay, "10"), (.info, "16")] }
        var t = Theme()
        for (s, n) in slots { if let c = get(n) { t.put(s, c, "base" + n.uppercased()) } }
        t.file.name = [v["name"], v["scheme"]].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        t.file.author = v["author"]
        t.file.appearance = v["variant"].flatMap(ThemeInfo.Appearance.init(rawValue:))
        return t
    }

    // MARK: Key and value readers

    /// The longest key, and the longest path of keys. Every value has its
    /// whole path: without a limit one long key over many short ones would
    /// take thousands of times the file's size.
    static let maxPath = 256

    /// The values the readers above look at; no other is kept.
    private static func isWanted(_ path: String) -> Bool {
        ["colors.", "palette.base", "base"].contains { path.utf8.starts(with: $0.utf8) } || ["name", "scheme", "author", "variant"].contains(path)
    }

    /// Marks the path of a TOML `[[table]]`, which is never one of ours and
    /// does not count in its size.
    private static let inArray = "[]"

    /// `key` under `parent`; nil, and nothing built, when the path is too long.
    private static func joined(_ parent: String, _ key: String) -> String? {
        let marked = parent.utf8.starts(with: inArray.utf8) ? inArray.utf8.count : 0
        let size = parent.utf8.count - marked + key.utf8.count + (parent.isEmpty ? 0 : 1)
        guard size <= maxPath else { return nil }
        return parent.isEmpty ? key : parent + "." + key
    }

    /// The wanted values of a YAML file by dotted path, read as in §3.1. Lists are skipped; anchors, aliases and tags are refused.
    static func nested(_ text: String) throws(Failure) -> [String: String] {
        var out: [String: String] = [:], stack: [(indent: Int, path: String)] = []
        func isKey(_ c: UInt8) -> Bool {
            (0x61...0x7A).contains(c | 0x20) || (0x30...0x39).contains(c) || c == 0x5F || c == 0x2E || c == 0x2D
        }
        for (n, raw) in ThemeReader.unixLines(Array(text.utf8)).split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            var line = raw
            while let c = line.last, c == 0x20 || c == 0x09 || c == 0x0D { line.removeLast() }
            let body = line.drop { $0 == 0x20 }
            guard let first = body.first, first != 0x23, !(n < 5 && ThemeReader.string(body) == "---"), !body.starts(with: [0x2D, 0x20]),
                  !(first == 0x2D && body.count == 1) else { continue }
            let quoted = first == 0x22 || first == 0x27
            let key = body.dropFirst(quoted ? 1 : 0).prefix(while: isKey)
            var rest = body[key.endIndex...]
            if let q = rest.first, q == 0x22 || q == 0x27 { rest.removeFirst() }
            rest = rest.drop { $0 == 0x20 || $0 == 0x09 }
            guard first != 0x09, !key.isEmpty, rest.first == 0x3A else { throw .damaged }
            rest.removeFirst()
            let value = rest.drop { $0 == 0x20 || $0 == 0x09 }
            guard rest.isEmpty || value.startIndex > rest.startIndex else { throw .damaged }

            let indent = body.startIndex - line.startIndex
            while let top = stack.last, top.indent >= indent { stack.removeLast() }
            guard key.count <= maxPath, let path = joined(stack.last?.path ?? "", ThemeReader.string(key)) else { throw .damaged }
            guard let v = ThemeReader.scalar(value) else {
                if let c = value.first, "&*!".utf8.contains(c) { throw .damaged }
                continue // a value this reader does not need
            }
            if value.isEmpty || value.first == 0x23 && v.isEmpty {
                stack.append((indent, path))
                guard stack.count <= maxDepth else { throw .damaged }
                continue
            }
            guard !isWanted(path) || out.updateValue(v, forKey: path) == nil else { throw .damaged }
        }
        return out
    }

    /// The wanted strings of a TOML file by dotted path; the rest is skipped.
    struct TOML {
        private let s: [UInt8]
        private var i = 0
        private var out: [String: String] = [:]

        private init(_ text: String) { s = Array(text.utf8) }

        static func read(_ text: String) throws(Failure) -> [String: String] {
            var t = TOML(text), table = ""
            while true {
                t.space(lines: true)
                guard let c = t.now else { return t.out }
                if c != 0x5B {
                    try t.pair(table, 0)
                    continue
                }
                t.i += 1
                let array = t.now == 0x5B
                if array { t.i += 1 }
                let k = try t.key()
                guard t.take(0x5D), !array || t.take(0x5D) else { throw .damaged }
                table = array ? inArray + k : k
            }
        }

        private var now: UInt8? { i < s.count ? s[i] : nil }

        private mutating func space(lines: Bool) {
            while let c = now {
                if c == 0x20 || c == 0x09 || c == 0x0D || lines && c == 0x0A {
                    i += 1
                } else if c == 0x23, lines {
                    while let d = now, d != 0x0A { i += 1 }
                } else { return }
            }
        }

        private mutating func take(_ c: UInt8) -> Bool {
            space(lines: false)
            guard now == c else { return false }
            i += 1
            return true
        }

        private mutating func key() throws(Failure) -> String {
            var out = "", parts = 0
            while true {
                space(lines: false)
                let part: String
                if now == 0x22 || now == 0x27 {
                    part = try string()
                } else {
                    let start = i
                    while let c = now, (0x61...0x7A).contains(c | 0x20) || (0x30...0x39).contains(c) || c == 0x5F || c == 0x2D { i += 1 }
                    guard i > start else { throw .damaged }
                    part = String(decoding: s[start..<i], as: UTF8.self)
                }
                parts += 1
                guard parts <= maxDepth, let longer = joined(out, part) else { throw .damaged }
                out = longer
                if !take(0x2E) { return out }
            }
        }

        private mutating func string() throws(Failure) -> String {
            let q = s[i]
            if s[i...].starts(with: [q, q, q]) {
                var e = i + 3
                while e + 3 <= s.count, !(s[e] == q && s[e + 1] == q && s[e + 2] == q) { e += 1 }
                guard e + 3 <= s.count else { throw .damaged }
                defer { i = e + 3 }
                return String(decoding: s[(i + 3)..<e], as: UTF8.self)
            }
            var b: [UInt8] = []
            i += 1
            while let c = now {
                i += 1
                if c == q { return String(decoding: b, as: UTF8.self) }
                if c == 0x0A { throw .damaged }
                if c == 0x5C, q == 0x22 {
                    if let d = now { b.append(d); i += 1 } // no colour or name read here needs more
                } else { b.append(c) }
            }
            throw .damaged
        }

        private mutating func pair(_ table: String, _ depth: Int) throws(Failure) {
            let own = try key()
            guard let k = joined(table, own), take(0x3D), depth <= maxDepth else { throw .damaged }
            space(lines: false)
            guard let c = now else { throw .damaged }
            switch c {
            case 0x22, 0x27:
                let v = try string()
                guard !isWanted(k) || out.updateValue(v, forKey: k) == nil else { throw .damaged }
            case 0x7B:
                i += 1
                while true {
                    space(lines: true)
                    if take(0x7D) { return }
                    try pair(k, depth + 1)
                    space(lines: true)
                    if !take(0x2C) {
                        guard take(0x7D) else { throw .damaged }
                        return
                    }
                }
            case 0x5B: try skipArray()
            default:
                let start = i
                while let d = now, d != 0x2C, d != 0x7D, d != 0x0A, d != 0x23 { i += 1 }
                guard s[start..<i].contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { throw .damaged }
            }
        }

        private mutating func skipArray() throws(Failure) {
            var depth = 0
            while let c = now {
                switch c {
                case 0x22, 0x27: _ = try string(); continue
                case 0x23: space(lines: true); continue
                case 0x5B:
                    depth += 1
                    guard depth <= maxDepth else { throw .damaged }
                case 0x5D:
                    depth -= 1
                    if depth == 0 { i += 1; return }
                default: break
                }
                i += 1
            }
            throw .damaged
        }
    }

    // MARK: VS Code (§9.4)

    enum VSCode {
        private static let slots: [(ThemeSlot, [String])] = [
            (.text, ["editor.foreground", "foreground"]),
            (.overlay, ["editorWidget.background", "sideBar.background"]),
            (.selected, ["list.activeSelectionBackground", "editor.selectionBackground"]),
            (.textDim, ["descriptionForeground", "editorLineNumber.foreground"]),
            (.border, ["editorWidget.border", "panel.border", "sideBar.border"]),
            (.primary, ["textLink.foreground", "terminal.ansiBlue", "focusBorder", "button.background"]),
            (.secondary, ["terminal.ansiMagenta"]),
            (.accent, ["terminal.ansiCyan"]),
            (.error, ["editorError.foreground", "errorForeground", "terminal.ansiRed"]),
            (.warning, ["editorWarning.foreground", "terminal.ansiYellow"]),
            (.success, ["gitDecoration.addedResourceForeground", "terminal.ansiGreen"]),
            (.info, ["editorInfo.foreground", "terminal.ansiBrightBlue", "terminal.ansiCyan"]),
        ]

        static func read(_ text: String) throws(Failure) -> Theme {
            guard let doc = (try? JSONSerialization.jsonObject(with: Data(plain(text)))) as? [String: Any] else { throw .damaged }
            /// Absent and null count the same; another type is not a theme.
            func field<T>(_ k: String, _: T.Type) throws(Failure) -> T? {
                guard let v = doc[k], !(v is NSNull) else { return nil }
                guard let t = v as? T else { throw .damaged }
                return t
            }
            let colors = try field("colors", [String: Any].self) ?? [:]
            let include = try field("include", String.self) ?? "", type = try field("type", String.self)
            var t = Theme()
            t.file.name = try field("name", String.self) ?? ""
            func get(_ k: String, _ over: ThemeColor?) -> ThemeColor? { (colors[k] as? String).flatMap { color($0, over: over) } }
            let bg = get("editor.background", nil)
            if let bg { t.put(.background, bg, "editor.background") }
            for (slot, keys) in slots {
                for k in keys {
                    guard let c = get(k, bg), slot != .info || isColoured(c) else { continue }
                    t.put(slot, c, k)
                    break
                }
            }
            t.file.appearance = type.flatMap(ThemeInfo.Appearance.init(rawValue:))
            do { return try t.complete() } catch { throw include.isEmpty ? error : .include(include) }
        }

        /// JSON with no comments and no trailing commas; deep nesting is refused.
        static func plain(_ text: String) throws(Failure) -> [UInt8] {
            let s = Array(text.utf8)
            var out: [UInt8] = [], comma: Int?, depth = 0, i = 0
            out.reserveCapacity(s.count)
            while i < s.count {
                let c = s[i], next = i + 1 < s.count ? s[i + 1] : 0
                switch c {
                case 0x22:
                    var j = i + 1
                    while j < s.count, s[j] != 0x22 { j += s[j] == 0x5C ? 2 : 1 }
                    guard j < s.count else { throw .damaged }
                    out += s[i...j]
                    (i, comma) = (j, nil)
                case 0x2F where next == 0x2F:
                    while i < s.count, s[i] != 0x0A { i += 1 }
                    out.append(0x0A)
                case 0x2F where next == 0x2A:
                    var j = i + 2
                    while j + 1 < s.count, !(s[j] == 0x2A && s[j + 1] == 0x2F) { j += 1 }
                    guard j + 1 < s.count else { throw .damaged }
                    out.append(0x20)
                    i = j + 1
                case 0x20, 0x09, 0x0A, 0x0D: out.append(c)
                default:
                    if c == 0x7B || c == 0x5B {
                        depth += 1
                        guard depth <= maxDepth else { throw .damaged }
                    } else if c == 0x7D || c == 0x5D {
                        depth -= 1
                        if let comma { out[comma] = 0x20 }
                    }
                    comma = c == 0x2C ? out.count : nil
                    out.append(c)
                }
                i += 1
            }
            return out
        }
    }

    // MARK: iTerm (§9.2)

    enum ITerm {
        static func read(_ text: String) throws(Failure) -> [Theme] {
            guard let xml = plain(Array(text.utf8)) else { throw .damaged }
            let colours = try Plist.colours(xml)

            func variant(_ suffix: String) throws(Failure) -> Theme {
                var bad = false
                func at(_ name: String, _ over: ThemeColor?) -> ThemeColor? {
                    guard let c = colours[name + suffix] ?? colours[name] else { return nil }
                    guard let v = component(c) else { bad = true; return nil }
                    if let over, let a = c["Alpha Component"].flatMap(Double.init), a >= 0, a < 1 { return .mix(v, over, a) }
                    return v
                }
                let bg = at("Background Color", nil)
                var t = Terminal(background: bg, foreground: at("Foreground Color", bg), selection: at("Selection Color", bg))
                for i in 0..<16 { t.ansi[i] = at("Ansi \(i) Color", bg) }
                if bad { throw .damaged }
                return try t.theme()
            }
            guard colours["Background Color (Dark)"] != nil, colours["Background Color (Light)"] != nil else { return [try variant("")] }
            var dark = try variant(" (Dark)"), light = try variant(" (Light)")
            (dark.file.appearance, light.file.appearance) = (.dark, .light)
            return [dark, light]
        }

        /// The text with no DOCTYPE, before any parser sees it; nil with an
        /// entity, an inner DTD, or an encoding that would make the parser
        /// read other text than this. One pass: the DOCTYPE is followed to
        /// its end once, because a second is refused.
        static func plain(_ s: [UInt8]) -> [UInt8]? {
            func has(_ word: String, at i: Int) -> Bool {
                let w = Array(word.utf8)
                return i + w.count <= s.count && zip(s[i...], w).allSatisfy { ($0 >= 0x61 && $0 <= 0x7A ? $0 - 0x20 : $0) == $1 }
            }
            if has("<?XML", at: 0) {
                let head = s.prefix(maxPath)
                guard let end = head.indices.first(where: { $0 > 0 && s[$0] == 0x3E && s[$0 - 1] == 0x3F }) else { return nil }
                let parts = String(decoding: s[..<end], as: UTF8.self).lowercased().components(separatedBy: "encoding")
                guard parts.count <= 2 else { return nil }
                if parts.count == 2 {
                    let value = parts[1].filter { !$0.isWhitespace }
                    guard value.hasPrefix("=\"utf-8\"") || value.hasPrefix("='utf-8'") else { return nil }
                }
            }
            var doctype: Range<Int>?
            for i in s.indices where s[i] == 0x3C && i + 1 < s.count && s[i + 1] == 0x21 {
                if has("<!ENTITY", at: i) { return nil }
                guard has("<!DOCTYPE", at: i) else { continue }
                if doctype != nil { return nil }
                var quote: UInt8 = 0, j = i + 9
                while j < s.count, quote != 0 || s[j] != 0x3E {
                    if quote != 0 {
                        if s[j] == quote { quote = 0 }
                    } else if s[j] == 0x22 || s[j] == 0x27 {
                        quote = s[j]
                    } else if s[j] == 0x5B { return nil }
                    j += 1
                }
                if j == s.count { return nil }
                doctype = i..<(j + 1)
            }
            guard let doctype else { return s }
            // A space in its place: what is left must not join into another.
            return Array(s[..<doctype.lowerBound]) + [0x20] + s[doctype.upperBound...]
        }

        private static func component(_ c: [String: String]) -> ThemeColor? {
            var v: [Double] = []
            for k in ["Red Component", "Green Component", "Blue Component"] {
                guard let x = c[k].flatMap(Double.init), x.isFinite else { return nil }
                v.append(max(0, min(1, x)))
            }
            if c["Color Space"] == "P3" {
                // The same transfer curve; what sRGB cannot show is clipped.
                let (r, g, b) = (OKLab.lin(v[0]), OKLab.lin(v[1]), OKLab.lin(v[2]))
                v = [1.2249401763 * r - 0.2249401763 * g, -0.0420569547 * r + 1.0420569547 * g,
                     -0.0196375546 * r - 0.0786360456 * g + 1.0982736001 * b].map { OKLab.gam(max(0, min(1, $0))) }
            }
            return ThemeColor(r: v[0] * 255, g: v[1] * 255, b: v[2] * 255)
        }
    }

    /// The colour dictionaries of a property list. Only `dict`, `key` and the
    /// scalars are looked at; external entities are never loaded.
    private final class Plist: NSObject, XMLParserDelegate {
        private var colours: [String: [String: String]] = [:]
        private var keys = ["", ""], dicts = 0, depth = 0, chars = "", failure: Failure?

        static func colours(_ xml: [UInt8]) throws(Failure) -> [String: [String: String]] {
            let me = Plist(), p = XMLParser(data: Data(xml))
            p.shouldResolveExternalEntities = false
            p.externalEntityResolvingPolicy = .never
            p.delegate = me
            let ok = p.parse()
            if let f = me.failure { throw f }
            guard ok else { throw .damaged }
            return me.colours
        }

        private func stop(_ p: XMLParser, _ f: Failure) {
            failure = failure ?? f
            p.abortParsing()
        }

        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if depth == 0, name != "plist" { return stop(p, .noColours) }
            depth += 1
            if depth > maxDepth { return stop(p, .damaged) }
            chars = ""
            if name == "dict" {
                dicts += 1
                if dicts == 2 { colours[keys[0]] = [:] }
            }
        }

        func parser(_ p: XMLParser, foundCharacters s: String) {
            // One call may bring a whole megabyte, and a key is hashed often.
            chars.unicodeScalars.append(contentsOf: s.unicodeScalars.prefix(max(0, maxPath - chars.unicodeScalars.count)))
        }

        func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "dict": dicts -= 1
            case "key": if dicts == 1 || dicts == 2 { keys[dicts - 1] = ThemeText.trimmed(chars) }
            case "real", "integer", "string": if dicts == 2 { colours[keys[0]]?[keys[1]] = ThemeText.trimmed(chars) }
            default: break
            }
            depth -= 1
            chars = ""
        }
    }
}
