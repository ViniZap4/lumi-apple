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
// Size = `W` or `WxH` (bare number = px, or `%` of the measure); align =
// `left|center|right`. For `![[…]]` the first field that is neither a
// size nor an alignment is the alias; for `![alt|…](url)` the alt is the
// text before the first `|`.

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

    static func parse(_ s: Substring) -> MediaLength? {
        guard !s.isEmpty else { return nil }
        let isPercent = s.hasSuffix("%")
        let digits = isPercent ? s.dropLast() : s
        guard !digits.isEmpty, digits.count <= 5, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let v = Int(digits), v > 0 else { return nil }
        if isPercent { return v <= 100 ? .percent(v) : nil }
        return .px(v)
    }
}

public enum MediaAlign: String, Sendable, Hashable, CaseIterable {
    case left, center, right
}

/// `W` or `WxH`.
public struct MediaSize: Sendable, Hashable, CustomStringConvertible {
    public var width: MediaLength
    public var height: MediaLength?

    public init(width: MediaLength, height: MediaLength? = nil) {
        self.width = width
        self.height = height
    }

    public var description: String {
        height.map { "\(width)x\($0)" } ?? width.description
    }

    /// `400`, `640x360`, `100%x800`, `50%`. Anything else is not a size.
    public static func parse<S: StringProtocol>(_ raw: S) -> MediaSize? {
        let s = Substring(raw.trimmingCharacters(in: .whitespaces))
        let parts = s.split(separator: "x", maxSplits: 2, omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            return MediaLength.parse(parts[0]).map { MediaSize(width: $0) }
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

/// Classification of the `|` fields after a wikilink target or an image
/// alt: the first size, the first alignment, and (wikilinks) the alias.
public struct MediaEmbedFields: Sendable, Hashable {
    public var display: MediaDisplay
    public var alias: String?

    /// `fields` excludes the target (wikilink) / the alt (markdown image).
    /// For a wikilink the first field that is neither a size nor an
    /// alignment is the alias; later ones are ignored.
    public static func classify(_ fields: [Substring]) -> MediaEmbedFields {
        var out = MediaEmbedFields(display: .none, alias: nil)
        for f in fields {
            let t = f.trimmingCharacters(in: .whitespaces)
            if let size = MediaSize.parse(t) {
                if out.display.size == nil { out.display.size = size }
            } else if let align = MediaAlign(rawValue: t.lowercased()) {
                if out.display.align == nil { out.display.align = align }
            } else if out.alias == nil, !t.isEmpty {
                out.alias = t
            }
        }
        return out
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
        let pipes = (inner..<j).filter { c[$0] == "|" }
        return build(.wikilink, c, range: start..<(j + 2), fieldsStart: pipes.first ?? j, fieldsEnd: j, pipes: pipes)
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
        let pipes = ((start + 2)..<j).filter { c[$0] == "|" && c[$0 - 1] != "\\" }
        return build(.markdown, c, range: start..<(k + 1), fieldsStart: pipes.first ?? j, fieldsEnd: j, pipes: pipes)
    }

    private static func build(_ form: Form, _ c: [Character], range: Range<Int>, fieldsStart: Int, fieldsEnd: Int, pipes: [Int]) -> MediaEmbedSyntax {
        var s = MediaEmbedSyntax(form: form, range: range, fieldsEnd: fieldsEnd, display: .none)
        for (n, p) in pipes.enumerated() {
            let end = n + 1 < pipes.count ? pipes[n + 1] : fieldsEnd
            let text = String(c[(p + 1)..<end]).trimmingCharacters(in: .whitespaces)
            if let size = MediaSize.parse(text) {
                if s.sizeField == nil { s.sizeField = p..<end; s.display.size = size }
            } else if let align = MediaAlign(rawValue: text.lowercased()) {
                if s.alignField == nil { s.alignField = p..<end; s.display.align = align }
            }
        }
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

    /// Toolbar presets (S/M/L/100%/original).
    public static let presets: [(label: String, size: MediaSize?)] = [
        ("S", MediaSize(width: .px(240))),
        ("M", MediaSize(width: .px(400))),
        ("L", MediaSize(width: .px(640))),
        ("100%", MediaSize(width: .percent(100))),
        ("Original", nil),
    ]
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
    /// Only the parameter field is touched: an existing field's value is
    /// replaced (the pipe stays), a missing one is inserted (`|400` before
    /// an alignment field, `|center` at the end of the field list), and a
    /// cleared one is deleted with its pipe.
    public static func plan(line: String, change: MediaEmbedChange) -> MediaEmbedLineEdit? {
        guard let s = MediaEmbedSyntax.find(in: line) else { return nil }
        return plan(s, change: change)
    }

    public static func plan(_ s: MediaEmbedSyntax, change: MediaEmbedChange) -> MediaEmbedLineEdit? {
        switch change {
        case let .size(size):
            guard size != s.display.size else { return nil }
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
    /// `10…available`. A `WxH` px size keeps its aspect ratio; any other
    /// height is dropped.
    public static func resized(_ current: MediaSize?, toWidth width: Double, available: Double) -> MediaSize {
        let snapped = max(10, min((width / 10).rounded() * 10, max(10, (available / 10).rounded(.down) * 10)))
        let w = Int(snapped)
        if let current, case let .px(cw) = current.width, case let .px(ch)? = current.height, cw > 0 {
            return MediaSize(width: .px(w), height: .px(max(1, Int((Double(ch) * Double(w) / Double(cw)).rounded()))))
        }
        return MediaSize(width: .px(w))
    }
}
