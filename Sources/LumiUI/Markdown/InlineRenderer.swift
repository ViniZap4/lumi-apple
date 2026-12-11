import SwiftUI
import LumiKit

/// Walks `[InlineNode]` and produces an `AttributedString` ready to drop into
/// `Text`. SwiftUI handles tap-to-open for `.link` attributes natively, so
/// link click handling is free.
public enum InlineRenderer {
    /// Memoised `render`. SwiftUI re-evaluates `body` far more often than
    /// the inline tree changes; building an `AttributedString` each time
    /// was measurable on long previews. Keyed by tree + theme, bounded.
    @MainActor
    public static func cachedRender(_ nodes: [InlineNode], theme: ThemeTokens) -> AttributedString {
        let key = RenderKey(nodes: nodes, theme: theme)
        if let hit = renderCache[key] { return hit }
        let made = render(nodes, theme: theme)
        if renderCache.count >= renderCacheCapacity { renderCache.removeAll(keepingCapacity: true) }
        renderCache[key] = made
        return made
    }

    private struct RenderKey: Hashable {
        let nodes: [InlineNode]
        let theme: ThemeTokens
    }

    @MainActor private static var renderCache: [RenderKey: AttributedString] = [:]
    private static let renderCacheCapacity = 2_048

    @MainActor static var cachedRenderCount: Int { renderCache.count }
    @MainActor static func clearRenderCache() { renderCache.removeAll() }

    public static func render(_ nodes: [InlineNode], theme: ThemeTokens) -> AttributedString {
        var out = AttributedString()
        for node in nodes {
            out += render(node: node, theme: theme)
        }
        return out
    }

    private static func render(node: InlineNode, theme: ThemeTokens) -> AttributedString {
        switch node {
        case let .text(s):
            return dated(s, theme: theme)

        case let .strong(children):
            var attr = render(children, theme: theme)
            attr.inlinePresentationIntent = .stronglyEmphasized
            tint(&attr, MarkdownPalette.shared(theme).strong)
            return attr

        case let .emphasis(children):
            var attr = render(children, theme: theme)
            attr.inlinePresentationIntent = .emphasized
            tint(&attr, MarkdownPalette.shared(theme).emphasis)
            return attr

        case let .strikethrough(children):
            var attr = render(children, theme: theme)
            attr.inlinePresentationIntent = .strikethrough
            attr.strikethroughStyle = Text.LineStyle(pattern: .solid, color: Color(MarkdownPalette.shared(theme).strikeLine))
            tint(&attr, MarkdownPalette.shared(theme).strikeText)
            return attr

        case let .code(s):
            let p = MarkdownPalette.shared(theme)
            var attr = AttributedString(s)
            attr.inlinePresentationIntent = .code
            attr.backgroundColor = Color(p.inlineBackground)
            attr.foregroundColor = Color(p.inlineCodeText)
            return attr

        case let .link(destination, children):
            var attr = render(children, theme: theme)
            attr.foregroundColor = Color(MarkdownPalette.shared(theme).link)
            attr.underlineStyle = .single
            if let url = URL(string: destination) {
                attr.link = url
            }
            return attr

        case let .image(_, alt):
            // Inline images render as their alt text. Block images are lifted
            // to MarkdownBlock.media by the parser and handled separately.
            var attr = AttributedString(alt.isEmpty ? "[image]" : alt)
            attr.foregroundColor = theme.textDim
            return attr

        case let .math(latex, _):
            // Defensive fallback: a paragraph that *contains* `.math` is
            // routed by the renderer to `KaTeXParagraphView`, which never
            // calls this function. We still handle the case so the type
            // is total, in case a future path drops down to the native
            // Text renderer with math present. The output is the raw
            // LaTeX in code styling — readable, even if unrendered.
            var attr = AttributedString(latex)
            attr.inlinePresentationIntent = .code
            attr.foregroundColor = theme.accent
            attr.backgroundColor = theme.overlayBackground
            return attr

        case .lineBreak:
            return AttributedString("\n")

        case .softBreak:
            return AttributedString(" ")

        case let .mark(children):
            var attr = render(children, theme: theme)
            let p = MarkdownPalette.shared(theme)
            attr.backgroundColor = Color(p.markBackground)
            tint(&attr, p.markText)
            return attr

        case let .kbd(s):
            var attr = AttributedString(s)
            attr.inlinePresentationIntent = .code
            attr.backgroundColor = theme.overlayBackground
            return attr

        case let .footnoteRef(_, number):
            var attr = AttributedString("\(number)")
            attr.baselineOffset = 6
            attr.foregroundColor = Color(MarkdownPalette.shared(theme).footnote)
            return attr
        }
    }

    /// Text with its date tokens as chips (SPEC-DATES §1): the short
    /// label in the chip's tone on a faint fill; the glyph rides on
    /// `DateChipIconKey` (`Text` composition draws the SF Symbol).
    static func dated(_ s: String, theme: ThemeTokens) -> AttributedString {
        guard DateChips.mayContain(s) else { return AttributedString(s) }
        let chips = DateChips.scan(s, today: DateChips.today())
        guard !chips.isEmpty else { return AttributedString(s) }
        let p = MarkdownPalette.shared(theme)
        let ns = s as NSString
        var out = AttributedString()
        var cursor = 0
        for c in chips where c.range.location >= cursor {
            if c.range.location > cursor { out += AttributedString(ns.substring(with: NSRange(location: cursor, length: c.range.location - cursor))) }
            let tone: MarkdownPlatformColor
            switch c.tone {
            case .normal: tone = p.dim
            case .today: tone = p.accent
            case .overdue: tone = p.error
            case .muted: tone = p.ink3
            }
            var a = AttributedString(c.label + "\u{2009}")
            a.foregroundColor = Color(tone)
            a[DateChipIconKey.self] = c.icon.symbol
            out += a
            cursor = NSMaxRange(c.range)
        }
        if cursor < ns.length { out += AttributedString(ns.substring(from: cursor)) }
        return out
    }

    /// Whether `a` carries date chips (see `composeDates`).
    static func hasDates(_ a: AttributedString) -> Bool {
        a.runs.contains { $0[DateChipIconKey.self] != nil }
    }

    /// `Text` for `a` with each date chip's glyph before its label.
    static func composeDates(_ a: AttributedString) -> Text {
        var out = Text(verbatim: "")
        for run in a.runs {
            let piece = AttributedString(a[run.range])
            if let icon = run[DateChipIconKey.self] {
                let c = run.foregroundColor ?? .secondary
                out = Text("\(out)\(Text(Image(systemName: icon)).foregroundColor(c))\u{2009}\(Text(piece))")
            } else {
                out = Text("\(out)\(Text(piece))")
            }
        }
        return out
    }

    /// Colour the runs that have no colour of their own (a link inside
    /// bold stays a link).
    private static func tint(_ attr: inout AttributedString, _ color: MarkdownPlatformColor) {
        let c = Color(color)
        for run in attr.runs where run.foregroundColor == nil {
            attr[run.range].foregroundColor = c
        }
    }

    /// True iff the inline tree contains at least one `.math` node anywhere,
    /// including inside `.strong` / `.emphasis` / `.link` children.
    /// Drives the renderer's decision to swap the native Text path for the
    /// KaTeX paragraph WebView so math expressions line up on the baseline
    /// next to their prose.
    public static func containsMath(_ nodes: [InlineNode]) -> Bool {
        for node in nodes {
            switch node {
            case .math: return true
            case let .strong(children),
                 let .emphasis(children),
                 let .strikethrough(children),
                 let .mark(children):
                if containsMath(children) { return true }
            case let .link(_, children):
                if containsMath(children) { return true }
            case .text, .code, .image, .lineBreak, .softBreak, .kbd, .footnoteRef:
                continue
            }
        }
        return false
    }

    /// True iff the inline tree contains at least one `.link` node anywhere.
    /// Drives the read-pane's pointing-hand cursor swap on macOS — SwiftUI
    /// Text doesn't change cursor for AttributedString `.link` attributes
    /// natively, so the renderer attaches an `.onHover` to whole-paragraph
    /// granularity when this is true.
    public static func containsLink(_ nodes: [InlineNode]) -> Bool {
        for node in nodes {
            switch node {
            case .link: return true
            case let .strong(children),
                 let .emphasis(children),
                 let .strikethrough(children),
                 let .mark(children):
                if containsLink(children) { return true }
            case .footnoteRef: return true
            case .text, .code, .image, .math, .lineBreak, .softBreak, .kbd:
                continue
            }
        }
        return false
    }
}

/// The SF Symbol of a date chip run (`InlineRenderer.dated`).
enum DateChipIconKey: AttributedStringKey {
    typealias Value = String
    static let name = "lumi.dateChipIcon"
}
