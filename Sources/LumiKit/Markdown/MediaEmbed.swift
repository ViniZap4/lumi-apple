import Foundation

// Embed display size and alignment, Obsidian-style (owner decision
// 2026-12-01):
//
//   ![[foto.png|400|center]]
//   ![[aula.mp4|640x360|left]]
//   ![[manual.pdf|100%x800]]
//   ![Diagrama|600|right](https://exemplo.com/d.png)
//   ![|560|center](https://youtu.be/abc123)
//
// LFM 1.1, SPEC-LFM §3.14: fields split at every `|` not preceded by `\`;
// the *parameter run* is read from the last field backwards (one size
// `W`/`WxH` in px or `%`, one alignment `left|center|right`, any order)
// and stops at the first field that is neither. Everything before the run
// is the alias (`![[…]]`) or the alt (`![…](…)`), as in LFM 1.0.

/// One dimension of an embed's display size.
public enum MediaLength: Sendable, Hashable, CustomStringConvertible {
    case px(Int)
    /// Percent of the reading measure (1–100).
    case percent(Int)

    /// Points for an available measure (1 px = 1 pt; a percent of the
    /// measure). Never wider than `available`.
    public func resolve(in available: Double) -> Double {
        switch self {
        case let .px(v): return min(Double(v), available)
        case let .percent(p): return available * Double(p) / 100
        }
    }

    public var description: String {
        switch self {
        case let .px(v): return "\(v)"
        case let .percent(p): return "\(p)%"
        }
    }

    /// One side: ASCII digits, optional `%`. Clamped to 10000 px / 100 %.
    /// `.some(nil)` is a zero side (consumed, sets nothing).
    static func parse(_ s: Substring) -> MediaLength?? {
        let isPercent = s.hasSuffix("%")
        let digits = isPercent ? s.dropLast() : s
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let trimmed = digits.drop { $0 == "0" }
        let limit = isPercent ? 100 : 10_000
        let v = trimmed.count > 6 ? limit : min(limit, Int(trimmed) ?? 0)
        if v == 0 { return .some(nil) }
        return .some(isPercent ? .percent(v) : .px(v))
    }
}

public enum MediaAlign: String, Sendable, Hashable, CaseIterable {
    case left, center, right
}

/// `W` or `WxH`. A zero side is omitted (`|0x300` → height only).
public struct MediaSize: Sendable, Hashable, CustomStringConvertible {
    public var width: MediaLength?
    public var height: MediaLength?

    public init(width: MediaLength?, height: MediaLength? = nil) {
        self.width = width
        self.height = height
    }

    public var isEmpty: Bool { width == nil && height == nil }

    public var description: String {
        let w = width?.description ?? "0"
        return height.map { "\(w)x\($0)" } ?? w
    }

    /// `400`, `640x360`, `100%x800`, `50%`, `0x300` (regex
    /// `^[0-9]+%?(x[0-9]+%?)?$`, lowercase `x`). Anything else is not a size.
    public static func parse<S: StringProtocol>(_ raw: S) -> MediaSize? {
        let s = Substring(raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
        let parts = s.split(separator: "x", maxSplits: 2, omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            guard let w = MediaLength.parse(parts[0]) else { return nil }
            return MediaSize(width: w)
        case 2:
            guard let w = MediaLength.parse(parts[0]), let h = MediaLength.parse(parts[1]) else { return nil }
            return MediaSize(width: w, height: h)
        default:
            return nil
        }
    }
}

/// Display parameters of a block embed. Empty when the source names none.
public struct MediaDisplay: Sendable, Hashable {
    public var size: MediaSize?
    public var align: MediaAlign?

    public init(size: MediaSize? = nil, align: MediaAlign? = nil) {
        self.size = size
        self.align = align
    }

    public static let none = MediaDisplay()
    public var isEmpty: Bool { size == nil && align == nil }

    public var width: MediaLength? { size?.width }
    public var height: MediaLength? { size?.height }

    /// Horizontal placement inside a measure of `available` points:
    /// `x` offset and `width` of the media box. Without a width the box
    /// spans the measure (`x == 0`). Default alignment is `fallback`.
    public func box(available: Double, fallback: MediaAlign = .center) -> (x: Double, width: Double) {
        let avail = max(1, available)
        guard let width = size?.width else { return (0, avail) }
        let w = max(1, width.resolve(in: avail))
        switch align ?? fallback {
        case .left: return (0, w)
        case .center: return ((avail - w) / 2, w)
        case .right: return (avail - w, w)
        }
    }
}

/// The `|` fields of an embed and its parameter run (SPEC-LFM §3.14).
public struct MediaEmbedFields: Sendable, Hashable {
    public var display: MediaDisplay
    /// Fields before the run, joined back with `|` (escapes kept as
    /// written); nil when there are none.
    public var rest: String?
    /// Index of the first field of the run (`fields.count` when empty).
    public var runStart: Int
    /// Index of the size / alignment field in the run.
    public var sizeIndex: Int?
    public var alignIndex: Int?

    /// Splits at every `|` not preceded by `\`. Ranges are Character
    /// offsets into `s`; the separator is not part of a field.
    public static func split(_ s: String) -> [Range<Int>] {
        let c = Array(s)
        var out: [Range<Int>] = []
        var start = 0
        var i = 0
        while i < c.count {
            if c[i] == "\\" { i += 2; continue }
            if c[i] == "|" {
                out.append(start..<i)
                start = i + 1
            }
            i += 1
        }
        out.append(start..<c.count)
        return out
    }

    /// The parameter run over candidate fields (walked from the last one).
    public static func run(_ fields: [String]) -> MediaEmbedFields {
        var out = MediaEmbedFields(display: .none, rest: nil, runStart: fields.count)
        var sizeTaken = false
        var i = fields.count - 1
        while i >= 0 {
            let t = fields[i].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if !sizeTaken, let size = MediaSize.parse(t) {
                sizeTaken = true
                out.sizeIndex = i
                out.display.size = size.isEmpty ? nil : size
            } else if out.alignIndex == nil, let align = MediaAlign(rawValue: t.lowercased()) {
                out.alignIndex = i
                out.display.align = align
            } else {
                break
            }
            out.runStart = i
            i -= 1
        }
        if out.runStart > 0 { out.rest = fields[..<out.runStart].joined(separator: "|") }
        return out
    }

    /// `text` = everything after the target (wikilink) or the whole written
    /// alt (markdown, where the first field is always the alt).
    public static func parse(written: String, firstIsText: Bool) -> MediaEmbedFields {
        let chars = Array(written)
        let fields = split(written).map { String(chars[$0]) }
        guard firstIsText else { return run(fields) }
        var r = run(Array(fields.dropFirst()))
        let rest = r.rest.map { fields[0] + "|" + $0 } ?? fields[0]
        r.rest = rest
        r.runStart += 1
        r.sizeIndex = r.sizeIndex.map { $0 + 1 }
        r.alignIndex = r.alignIndex.map { $0 + 1 }
        return r
    }

    /// `a\|b` → `a|b` (the alias reads escaped pipes as text).
    public static func unescapePipes(_ s: String) -> String {
        s.replacingOccurrences(of: "\\|", with: "|")
    }
}

public extension MediaKind {
    /// Extensions a `![[…]]` embed treats as a media file (not a note).
    static let embedMediaExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "avif", "bmp", "heic", "heif", "tiff",
        "mp4", "webm", "mov", "m4v", "ogv", "mkv",
        "mp3", "wav", "ogg", "m4a", "flac",
        "pdf",
    ]
}

// MARK: - Source syntax (editing)

/// One embed located in a source line, with the spans of its display
/// parameters so an edit can touch only those characters.
///
/// All ranges are **Character** offsets into the line (the vim engine's
/// unit); `utf16(_:)` converts for the text view / CRDT path.
public struct MediaEmbedSyntax: Sendable, Hashable {
    public enum Form: Sendable, Hashable { case wikilink, markdown }

    public var form: Form
    /// The whole embed, `![[…]]` or `![…](…)`.
    public var range: Range<Int>
    /// Where the `|`-field list ends: before `]]` (wikilink) or before `](`
    /// (markdown). New fields are inserted here.
    public var fieldsEnd: Int
    /// `|400` (pipe included) and its parsed value.
    public var sizeField: Range<Int>?
    public var alignField: Range<Int>?
    public var display: MediaDisplay

    /// The first embed in `line` (`![[…]]` or `![…](…)`), or nil.
    public static func find(in line: String) -> MediaEmbedSyntax? {
        let c = Array(line)
        var i = 0
        while i + 1 < c.count {
            if c[i] == "!", c[i + 1] == "[", i == 0 || c[i - 1] != "\\" {
                if i + 2 < c.count, c[i + 2] == "[", let s = wikilink(c, at: i) { return s }
                if let s = markdown(c, at: i) { return s }
            }
            i += 1
        }
        return nil
    }

    private static func wikilink(_ c: [Character], at start: Int) -> MediaEmbedSyntax? {
        var j = start + 3
        while j + 1 < c.count, !(c[j] == "]" && c[j + 1] == "]") {
            if c[j] == "\n" { return nil }
            j += 1
        }
        guard j + 1 < c.count else { return nil }
        let inner = start + 3
        guard j > inner else { return nil }
        return build(.wikilink, c, range: start..<(j + 2), fieldsStart: inner, fieldsEnd: j)
    }

    private static func markdown(_ c: [Character], at start: Int) -> MediaEmbedSyntax? {
        // Alt: up to the matching `]` (no nesting in practice), then `(…)`.
        var j = start + 2
        var depth = 0
        while j < c.count {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "[" { depth += 1 } else if c[j] == "]" {
                if depth == 0 { break }
                depth -= 1
            }
            if c[j] == "\n" { return nil }
            j += 1
        }
        guard j + 1 < c.count, c[j] == "]", c[j + 1] == "(" else { return nil }
        var k = j + 2
        var paren = 0
        while k < c.count {
            if c[k] == "\\" { k += 2; continue }
            if c[k] == "(" { paren += 1 } else if c[k] == ")" {
                if paren == 0 { break }
                paren -= 1
            }
            if c[k] == "\n" { return nil }
            k += 1
        }
        guard k < c.count else { return nil }
        return build(.markdown, c, range: start..<(k + 1), fieldsStart: start + 2, fieldsEnd: j)
    }

    private static func build(_ form: Form, _ c: [Character], range: Range<Int>, fieldsStart: Int, fieldsEnd: Int) -> MediaEmbedSyntax {
        var s = MediaEmbedSyntax(form: form, range: range, fieldsEnd: fieldsEnd, display: .none)
        // Field ranges (absolute) after the target / within the alt.
        let text = String(c[fieldsStart..<fieldsEnd])
        let local = MediaEmbedFields.split(text).map { ($0.lowerBound + fieldsStart)..<($0.upperBound + fieldsStart) }
        let fields = local.map { String(c[$0]) }
        let r = form == .wikilink
            ? MediaEmbedFields.run(Array(fields.dropFirst()))
            : MediaEmbedFields.parse(written: text, firstIsText: true)
        let offset = form == .wikilink ? 1 : 0
        s.display = r.display
        // A field's span includes the `|` before it.
        if let i = r.sizeIndex { let f = local[i + offset]; s.sizeField = (f.lowerBound - 1)..<f.upperBound }
        if let i = r.alignIndex { let f = local[i + offset]; s.alignField = (f.lowerBound - 1)..<f.upperBound }
        return s
    }

    /// UTF-16 range of a Character range in `line`.
    public static func utf16(_ r: Range<Int>, in line: String) -> NSRange {
        let lo = line.index(line.startIndex, offsetBy: r.lowerBound)
        let hi = line.index(lo, offsetBy: r.count)
        return NSRange(lo..<hi, in: line)
    }
}

/// A change to one embed's display parameters.
public enum MediaEmbedChange: Sendable, Hashable {
    /// nil = original size (the field is removed).
    case size(MediaSize?)
    /// nil = default alignment (the field is removed).
    case align(MediaAlign?)

    /// Toolbar presets, same as the web (`SIZE_PRESETS`): P/M/G (240,
    /// 400, 640 px), 100% of the measure, original (no size).
    public static let presets: [(id: String, label: String, size: MediaSize?)] = [
        ("s", "P", MediaSize(width: .px(240))),
        ("m", "M", MediaSize(width: .px(400))),
        ("l", "G", MediaSize(width: .px(640))),
        ("full", "100%", MediaSize(width: .percent(100))),
        ("orig", "Original", nil),
    ]

    /// `:imgsize` argument (web `sizeArg`): a size, a preset id or label,
    /// or `orig`/`original`/`none`/`0` (= original). nil when invalid.
    public static func sizeArgument(_ raw: String) -> MediaEmbedChange? {
        let a = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !a.isEmpty else { return nil }
        if ["orig", "original", "none", "0"].contains(a) { return .size(nil) }
        if let p = presets.first(where: { $0.id == a || $0.label.lowercased() == a }) { return .size(p.size) }
        guard let size = MediaSize.parse(a) else { return nil }
        return .size(size.isEmpty ? nil : size)
    }

    /// `:imgalign` argument (web `alignArg`): left/center/right, or
    /// `none`/`default`/`padrao`/`padrão` (= default). nil when invalid.
    public static func alignArgument(_ raw: String) -> MediaEmbedChange? {
        let a = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if ["none", "default", "padrao", "padrão"].contains(a) { return .align(nil) }
        return MediaAlign(rawValue: a).map { .align($0) }
    }
}

/// A minimal edit inside one line: replace `range` (Character offsets)
/// with `replacement`.
public struct MediaEmbedLineEdit: Sendable, Hashable {
    public var range: Range<Int>
    public var replacement: String

    /// The same edit as a `TextEdit`, for a line starting at UTF-16
    /// offset `lineStart` of the document.
    public func textEdit(line: String, lineStart: Int) -> TextEdit {
        let r = MediaEmbedSyntax.utf16(range, in: line)
        return TextEdit(location: lineStart + r.location, length: r.length, replacement: replacement)
    }
}

public enum MediaEmbedPlanner {
    /// The edit that applies `change` to the first embed of `line`, or nil
    /// when the line has no embed or the change is already in effect.
    /// Only the parameter run is touched (SPEC-LFM §3.14): an existing
    /// field's value is replaced (the pipe stays), a missing one is
    /// inserted in the canonical order (`|400` before the alignment,
    /// `|center` at the end), and a cleared one is deleted with its pipe.
    public static func plan(line: String, change: MediaEmbedChange) -> MediaEmbedLineEdit? {
        guard let s = MediaEmbedSyntax.find(in: line) else { return nil }
        return plan(s, change: change)
    }

    public static func plan(_ s: MediaEmbedSyntax, change: MediaEmbedChange) -> MediaEmbedLineEdit? {
        switch change {
        case let .size(size):
            guard size != s.display.size || (size == nil && s.sizeField != nil) else { return nil }
            return edit(field: s.sizeField, value: size?.description,
                        insertAt: s.alignField.map { min($0.lowerBound, s.fieldsEnd) } ?? s.fieldsEnd)
        case let .align(align):
            guard align != s.display.align else { return nil }
            return edit(field: s.alignField, value: align?.rawValue, insertAt: s.fieldsEnd)
        }
    }

    private static func edit(field: Range<Int>?, value: String?, insertAt: Int) -> MediaEmbedLineEdit? {
        switch (field, value) {
        case let (f?, v?): return MediaEmbedLineEdit(range: (f.lowerBound + 1)..<f.upperBound, replacement: v)
        case let (f?, nil): return MediaEmbedLineEdit(range: f, replacement: "")
        case let (nil, v?): return MediaEmbedLineEdit(range: insertAt..<insertAt, replacement: "|" + v)
        case (nil, nil): return nil
        }
    }

    /// Width (pt) from a resize drag, snapped to 10 pt and kept within
    /// `40…available` (web `snapWidth`). A px height scales with it (aspect
    /// kept; a height-only size keeps its height); a % height is dropped.
    public static func resized(_ current: MediaSize?, toWidth width: Double, available: Double) -> MediaSize {
        let snapped = max(40, min((width / 10).rounded() * 10, max(40, (available / 10).rounded(.down) * 10), 10_000))
        let w = Int(snapped)
        if let current, case let .px(ch)? = current.height {
            if case let .px(cw)? = current.width, cw > 0 {
                return MediaSize(width: .px(w), height: .px(min(10_000, max(1, Int((Double(ch) * Double(w) / Double(cw)).rounded())))))
            }
            if current.width == nil { return MediaSize(width: .px(w), height: .px(ch)) }
        }
        return MediaSize(width: .px(w))
    }
}
