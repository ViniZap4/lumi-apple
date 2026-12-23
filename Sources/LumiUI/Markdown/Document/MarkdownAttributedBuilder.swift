import Foundation
import LumiKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Turns parsed markdown blocks into TextKit-ready attributed text: one
/// self-contained fragment per top-level block, each ending in a
/// paragraph separator so fragments concatenate (and splice) cleanly.
///
/// Typography follows the web's prose system (`app.css` `.md-body`):
/// one body size with an em-based rhythm, a modular heading scale with
/// tight leading and more space above than below, hanging list markers,
/// quiet quotes, coloured callouts, pill inline code / kbd / mark.
///
/// Pure function of `(block, style)` — no view state, no environment —
/// which is what makes the per-block fragment cache in
/// `MarkdownDocumentRenderer` sound.
@MainActor
final class MarkdownAttributedBuilder {
    let style: MarkdownRenderStyle
    let palette: MarkdownPalette
    private let fonts: MarkdownFontBook
    /// Task checkboxes seen so far in the current top-level block.
    fileprivate(set) var taskOrdinal = 0
    /// The registry status glyphs resolve against (the pane book's).
    private lazy var statusSet: StatusSet = style.statusSet

    init(style: MarkdownRenderStyle) {
        self.style = style
        self.palette = MarkdownPalette.shared(style.theme)
        self.fonts = MarkdownFontBook(family: style.fontFamily)
    }

    private struct Context {
        var indent: CGFloat = 0
        var textColor: MarkdownPlatformColor
        /// Extra right inset (callouts pad their content on both sides).
        var tailInset: CGFloat = 0
        var listDepth = 0
        /// Inside a done task: struck through.
        var strike = false
    }

    private var rootContext: Context { Context(indent: 0, textColor: palette.text) }

    // MARK: - Public entry points

    /// Fragment for a top-level block, trailing block gap included.
    func fragment(for block: MarkdownBlock) -> NSAttributedString {
        taskOrdinal = 0
        let out = build(block, rootContext)
        let after: CGFloat
        switch block {
        case let .heading(level, inline) where !InlineRenderer.containsMath(inline):
            after = style.headingSpacingAfter(level) + (level == 2 && !style.compactHeadings ? 0.4 * style.headingSize(2) + 1 : 0)
        default:
            after = style.blockGap
        }
        adjustLastParagraph(out) { $0.paragraphSpacing += after }
        return out
    }

    /// Title + tag chips + hairline rule rendered at the top of the note,
    /// inside the same text flow so the whole page selects as one. An
    /// empty title (the body opens with the same `# Title`) shows only
    /// the tags.
    func header(title: String, tags: [String], accessory: String? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        if !title.isEmpty {
            let font = fonts.font(size: style.titleSize, weight: .bold)
            let run = NSAttributedString(string: title, attributes: [
                .font: font,
                .foregroundColor: palette.text,
                .kern: -0.022 * style.titleSize,
            ])
            out.append(paragraph(run, ctx: rootContext, after: 0.45 * style.em) {
                $0.lineSpacing = self.lineGap(font, leading: 1.16)
            })
        }
        // the host's view under the title (the quiet properties line)
        if let accessory { out.append(accessoryParagraph(id: accessory)) }
        guard !title.isEmpty || !tags.isEmpty else { return out }
        if !tags.isEmpty {
            let line = NSMutableAttributedString()
            let chipFont = fonts.font(size: 12 * style.s, weight: .medium)
            for (i, tag) in tags.enumerated() {
                if i > 0 {
                    line.append(NSAttributedString(string: "\u{2003}\u{2002}", attributes: [.font: chipFont]))
                }
                line.append(NSAttributedString(string: "#\(tag)", attributes: [
                    .font: chipFont,
                    .foregroundColor: palette.accent,
                    .lumiChip: true,
                ]))
            }
            let chips = paragraph(line, ctx: Context(indent: 8 * style.s, textColor: palette.text), before: 4 * style.s, after: 12 * style.s) {
                $0.lineSpacing = 8 * self.style.s
            }
            wrap(chips, in: MarkdownDecoration(
                kind: .chips, indent: 0, padding: 0,
                fill: palette.accent.withAlphaComponent(0.12),
                stroke: palette.accent.withAlphaComponent(0.25),
                labelColor: palette.accent
            ))
            out.append(chips)
        }
        guard out.length > 0 else { return out }
        out.append(rule(ctx: rootContext, color: palette.rule, before: 0.6 * style.em, after: 1.5 * style.em, fade: false))
        return out
    }

    // MARK: - Blocks

    private func build(_ block: MarkdownBlock, _ ctx: Context) -> NSMutableAttributedString {
        switch block {
        case let .heading(level, inline):
            if InlineRenderer.containsMath(inline) {
                return attachmentParagraph(.mathHeading(inline: inline, level: level), source: plainSource(inline), ctx: ctx,
                                           before: style.headingSpacingBefore(level))
            }
            return heading(level: level, inline: inline, ctx: ctx)

        case let .paragraph(inline):
            if InlineRenderer.containsMath(inline) {
                return attachmentParagraph(.mathParagraph(inline: inline), source: plainSource(inline), ctx: ctx)
            }
            let run = inlineText(inline, base: InlineBase(size: style.em, weight: .regular, color: ctx.textColor, strike: ctx.strike))
            let font = fonts.font(size: style.em)
            return paragraph(run, ctx: ctx) { $0.lineSpacing = self.lineGap(font, leading: self.style.leading) }

        case let .codeBlock(language, code):
            let lang = language.map { $0.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? "" }?.lowercased()
            switch lang {
            case "mermaid":
                return attachmentParagraph(.mermaid(code: code), source: "```mermaid\n\(code)```", ctx: ctx)
            case "math", "latex", "tex":
                return attachmentParagraph(.mathBlock(latex: code), source: "```\(lang ?? "")\n\(code)```", ctx: ctx)
            default:
                let fence = "```" + (lang ?? "")
                return attachmentParagraph(.code(language: lang.flatMap { $0.isEmpty ? nil : $0 }, code: code),
                                           source: "\(fence)\n\(code.hasSuffix("\n") ? code : code + "\n")```", ctx: ctx)
            }

        case let .blockQuote(blocks):
            var inner = ctx
            inner.indent += style.quoteIndent
            inner.textColor = palette.dim
            let out = stack(blocks, ctx: inner, gap: style.rhythm)
            wrap(out, in: MarkdownDecoration(
                kind: .quote, indent: ctx.indent, padding: style.quotePadding,
                fill: palette.quoteFill, stroke: palette.quoteBar, labelColor: palette.dim
            ))
            return out

        case let .callout(callout):
            return self.callout(callout, ctx: ctx)

        case let .unorderedList(items):
            return list(items, ordered: false, start: 1, ctx: ctx)

        case let .orderedList(start, items):
            return list(items, ordered: true, start: start, ctx: ctx)

        case .thematicBreak:
            let m = max(0, 2.4 * style.em - style.rhythm)
            switch style.hrStyle {
            case .line: return rule(ctx: ctx, color: palette.hrLine, before: m, after: m, fade: false)
            case .gradient: return rule(ctx: ctx, color: palette.hrStart, end: palette.hrEnd, before: m, after: m, fade: true)
            }

        case let .media(ref):
            var alt = ref.alt
            if let size = ref.display.size { alt += "|\(size)" }
            if let align = ref.display.align { alt += "|\(align.rawValue)" }
            var source = "![\(alt)](\(ref.url.absoluteString)"
            if let title = ref.title { source += " \"\(title)\"" }
            source += ")"
            return attachmentParagraph(.media(ref), source: source, ctx: ctx, before: 0.3 * style.em)

        case let .mathBlock(latex):
            return attachmentParagraph(.mathBlock(latex: latex), source: "$$\(latex)$$", ctx: ctx)

        case let .table(table):
            return attachmentParagraph(.table(table), source: tableSource(table), ctx: ctx)

        case let .footnotes(items):
            return footnotes(items, ctx: ctx)
        }
    }

    private func heading(level: Int, inline: [InlineNode], ctx: Context) -> NSMutableAttributedString {
        let size = inComment ? min(style.headingSize(level), style.em + 2 * style.s) : style.headingSize(level)
        let color = palette.heading(level)
        let nodes = level >= 5 ? uppercased(inline) : inline
        let run = NSMutableAttributedString(attributedString: inlineText(nodes, base: InlineBase(
            size: size, weight: level == 1 ? .bold : .semibold, color: color,
            tracking: MarkdownRenderStyle.headingTracking(level) * size
        )))
        if run.length > 0 {
            run.addAttribute(.lumiAnchor, value: MarkdownText.slug(MarkdownParser.plainText(inline)), range: NSRange(location: 0, length: run.length))
        }
        let font = fonts.font(size: size, weight: .semibold)
        let out = paragraph(run, ctx: ctx, before: inComment ? 0.4 * style.em : style.headingSpacingBefore(level)) {
            $0.lineSpacing = self.lineGap(font, leading: MarkdownRenderStyle.headingLeading(level))
            #if canImport(AppKit)
            $0.headerLevel = level
            #endif
        }
        if level == 2, !inComment, !style.compactHeadings {
            wrap(out, in: MarkdownDecoration(
                kind: .headingRule, indent: ctx.indent, padding: 0.4 * size,
                fill: MarkdownPalette.mix(palette.heading(2), palette.background, 0.35), stroke: palette.rule, labelColor: palette.rule
            ), pad: false)
        }
        return out
    }

    private func uppercased(_ nodes: [InlineNode]) -> [InlineNode] {
        nodes.map { node in
            switch node {
            case let .text(s): return .text(s.uppercased())
            case let .strong(c): return .strong(uppercased(c))
            case let .emphasis(c): return .emphasis(uppercased(c))
            case let .strikethrough(c): return .strikethrough(uppercased(c))
            case let .mark(c): return .mark(uppercased(c))
            case let .link(d, c): return .link(destination: d, children: uppercased(c))
            default: return node
            }
        }
    }

    /// Sibling blocks inside a container, separated by `gap`.
    private func stack(_ blocks: [MarkdownBlock], ctx: Context, gap: CGFloat) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for (i, block) in blocks.enumerated() {
            let part = build(block, ctx)
            if i < blocks.count - 1 {
                var g = gap
                if case let .heading(level, _) = block { g = style.headingSpacingAfter(level) }
                adjustLastParagraph(part) { $0.paragraphSpacing += g }
            }
            out.append(part)
        }
        if out.length == 0 {
            out.append(paragraph(NSAttributedString(string: " "), ctx: ctx))
        }
        return out
    }

    // MARK: Callouts

    // MARK: Comments (timeline)

    /// A parsed `[!comment]` header (SPEC-QUADRO-VIVO §10.1).
    struct CommentMeta: Equatable {
        var author: String
        var agent: Bool
        var at: String
        var edited: Bool
        var re: String?

        static let regex = try? NSRegularExpression(pattern:
            #"^@([A-Za-z0-9._-]{1,64})( \(agente\))? · (\d{4}-\d{2}-\d{2}) (\d{2}:\d{2})( · editado)?( · re \^(c[1-9][0-9]*))?\s*(?:\^c[1-9][0-9]*)?\s*$"#)

        static func parse(_ title: String, id: String?) -> CommentMeta? {
            guard let id, id.range(of: #"^c[1-9][0-9]*$"#, options: .regularExpression) != nil, let regex else { return nil }
            let t = title.trimmingCharacters(in: .whitespaces)
            let ns = t as NSString
            guard let m = regex.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
            func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            return CommentMeta(author: g(1) ?? "", agent: g(2) != nil, at: (g(3) ?? "") + " " + (g(4) ?? ""), edited: g(5) != nil, re: g(7))
        }

        var date: Date? {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.date(from: at)
        }
    }

    /// Inside a comment body: headings capped at body + 2 pt, no h2 rule.
    private var inComment = false

    /// A comment as a timeline entry: avatar, author, relative time,
    /// replies indented, body scaled down; no callout box.
    private func comment(_ c: MarkdownCallout, _ meta: CommentMeta, ctx: Context) -> NSMutableAttributedString {
        let s = style.s
        let reply = meta.re != nil
        let base = ctx.indent + (reply ? 30 * s : 0)
        let open = c.fold != .closed
        let size = 0.86 * style.em
        let avatarSide = (1.3 * size).rounded()
        var titleCtx = ctx
        titleCtx.indent = base
        let title = NSMutableAttributedString()
        let font = fonts.font(size: size, weight: .semibold)
        let tone = meta.agent ? palette.info : palette.accent
        let avatar = NSMutableAttributedString(attachment: commentAvatar(meta.author, agent: meta.agent, tone: tone, side: avatarSide, font: font))
        avatar.addAttributes([.font: font, .lumiSourceText: "[!\(c.rawKind)]\(c.fold == .open ? "+" : c.fold == .closed ? "-" : "") "], range: NSRange(location: 0, length: avatar.length))
        title.append(avatar)
        title.append(NSAttributedString(string: "\u{2002}", attributes: [.font: font]))
        title.append(NSAttributedString(string: meta.author, attributes: [.font: font, .foregroundColor: palette.strong]))
        let meta2 = fonts.font(size: 0.95 * size)
        var tail = ""
        if meta.agent { tail += " · " + L("projects2.comment.agent") }
        let when = meta.date.map { L10n.relative($0) } ?? meta.at
        tail += " · " + when
        if meta.edited { tail += " · " + L("projects2.comment.edited") }
        var tailAttrs: [NSAttributedString.Key: Any] = [.font: meta2, .foregroundColor: palette.ink3]
        #if canImport(AppKit)
        tailAttrs[.toolTip] = meta.at
        #endif
        title.append(NSAttributedString(string: tail, attributes: tailAttrs))
        if c.fold == .closed {
            title.append(NSAttributedString(string: " · " + L("projects2.comment.resolved"), attributes: [.font: meta2, .foregroundColor: palette.success]))
        }
        if c.fold != .none, let url = URL(string: "lumi-callout://toggle/\(MarkdownCalloutKey.key(c))") {
            title.addAttribute(.link, value: url, range: NSRange(location: 0, length: title.length))
        }
        let out = paragraph(title, ctx: titleCtx, before: 0.5 * style.em) {
            $0.lineSpacing = self.lineGap(font, leading: 1.4)
        }
        if !open { taskOrdinal += MarkdownCalloutKey.taskCount(c.blocks) }
        if open, !c.blocks.isEmpty {
            adjustLastParagraph(out) { $0.paragraphSpacing += 0.2 * self.style.em }
            var bodyStyle = style
            bodyStyle.scale = style.scale * 0.94
            let sub = MarkdownAttributedBuilder(style: bodyStyle)
            sub.inComment = true
            sub.taskOrdinal = taskOrdinal
            var inner = Context(indent: base + avatarSide + 0.55 * size, textColor: palette.text)
            inner.tailInset = ctx.tailInset
            out.append(sub.stack(c.blocks, ctx: inner, gap: sub.style.rhythm * 0.7))
            taskOrdinal = sub.taskOrdinal
        }
        adjustLastParagraph(out) { $0.paragraphSpacing += 0.35 * self.style.em }
        guard open, !c.blocks.isEmpty else { return out }
        wrap(out, in: MarkdownDecoration(kind: .thread, indent: base, padding: (avatarSide / 2).rounded(.down),
                                         fill: .clear, stroke: palette.separator, labelColor: palette.ink3), pad: false)
        return out
    }

    private func commentAvatar(_ author: String, agent: Bool, tone: MarkdownPlatformColor, side: CGFloat, font: MarkdownPlatformFont) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        let fill = MarkdownPalette.mix(tone, palette.background, 0.8)
        let letter = String(author.prefix(1)).uppercased()
        #if canImport(AppKit)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            fill.setFill()
            NSBezierPath(ovalIn: r).fill()
            let f = NSFont.systemFont(ofSize: side * 0.52, weight: .bold)
            let str = NSAttributedString(string: agent ? "✦" : letter, attributes: [.font: f, .foregroundColor: tone])
            let sz = str.size()
            str.draw(at: NSPoint(x: (side - sz.width) / 2, y: (side - sz.height) / 2))
            return true
        }
        attachment.image = image
        #endif
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
        return attachment
    }

    private func callout(_ c: MarkdownCallout, ctx: Context) -> NSMutableAttributedString {
        if c.kind == "comment", let meta = CommentMeta.parse(plainSource(c.title), id: c.id) {
            return comment(c, meta, ctx: ctx)
        }
        let color = palette.callout(c.kind)
        let titleColor = palette.calloutTitle(c.kind)
        let titleSize = 0.95 * style.em
        let foldable = c.fold != .none
        let open = c.fold != .closed

        var inner = ctx
        inner.indent += 3 + style.calloutPaddingH
        inner.tailInset += style.calloutPaddingH

        // Title: icon + text, semibold, tinted.
        let title = NSMutableAttributedString()
        let iconFont = fonts.font(size: titleSize, weight: .semibold)
        let icon = NSMutableAttributedString(attachment: calloutIcon(kind: c.kind, color: color, font: iconFont))
        icon.addAttribute(.font, value: iconFont, range: NSRange(location: 0, length: icon.length))
        icon.addAttribute(.lumiSourceText, value: "[!\(c.rawKind)]\(c.fold == .open ? "+" : c.fold == .closed ? "-" : "") ", range: NSRange(location: 0, length: icon.length))
        title.append(icon)
        title.append(NSAttributedString(string: "\u{2002}", attributes: [.font: iconFont]))
        var titleNodes: [InlineNode] = c.title.isEmpty
            ? [.text(c.rawKind.prefix(1).uppercased() + c.rawKind.dropFirst())]
            : c.title
        if c.kind == "comment" {
            // LFM 1.4 comment: "@author · when" (the `^id` is hidden by the
            // parser, `re ^root` becomes ↳); folded = resolved (✓).
            titleNodes = titleNodes.map { n in
                if case let .text(t) = n {
                    return .text(t.replacingOccurrences(of: #"\s*·\s*re\s+\^[A-Za-z0-9-]+"#, with: " · ↳", options: .regularExpression))
                }
                return n
            }
            if c.fold == .closed { titleNodes.insert(.text("✓ " + L("projects2.comment.resolved") + " · "), at: 0) }
        }
        title.append(inlineText(titleNodes, base: InlineBase(size: titleSize, weight: .semibold, color: titleColor)))
        if foldable, let url = URL(string: "lumi-callout://toggle/\(MarkdownCalloutKey.key(c))") {
            title.addAttribute(.link, value: url, range: NSRange(location: 0, length: title.length))
        }
        let titlePara = paragraph(title, ctx: inner) {
            $0.lineSpacing = self.lineGap(iconFont, leading: 1.35)
            if foldable { $0.tailIndent -= 1.4 * self.style.em }
        }
        let out = titlePara
        if !open { taskOrdinal += MarkdownCalloutKey.taskCount(c.blocks) }
        if open, !c.blocks.isEmpty {
            adjustLastParagraph(out) { $0.paragraphSpacing += 0.35 * self.style.em }
            out.append(stack(c.blocks, ctx: inner, gap: style.rhythm))
        }
        wrap(out, in: MarkdownDecoration(
            kind: .callout(foldable: foldable, open: open), indent: ctx.indent, padding: style.calloutPaddingV,
            fill: color.withAlphaComponent(0.07), stroke: color.withAlphaComponent(0.24), labelColor: color,
            labelFont: fonts.font(size: titleSize, weight: .semibold)
        ))
        return out
    }

    private func calloutIcon(kind: String, color: MarkdownPlatformColor, font: MarkdownPlatformFont) -> NSTextAttachment {
        let name: String
        switch kind {
        case "comment": name = "bubble.left"
        case "warning", "danger": name = "exclamationmark.triangle"
        case "tip", "success": name = "checkmark"
        case "question": name = "questionmark.circle"
        case "todo": name = "circle.dashed"
        case "example": name = "list.bullet"
        case "quote": name = "quote.opening"
        case "abstract": name = "doc.text"
        default: name = "info.circle"
        }
        let attachment = NSTextAttachment()
        #if canImport(AppKit)
        let config = NSImage.SymbolConfiguration(pointSize: font.pointSize * 0.92, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        attachment.image = NSImage(systemSymbolName: name, accessibilityDescription: kind)?.withSymbolConfiguration(config)
        #else
        let config = UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.92, weight: .semibold)
        attachment.image = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal)
        attachment.accessibilityLabel = kind
        #endif
        let side = font.pointSize
        let size = attachment.image?.size ?? CGSize(width: side, height: side)
        let h = min(side, size.height)
        let w = size.height > 0 ? size.width * h / size.height : side
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - h) / 2, width: w, height: h)
        return attachment
    }

    // MARK: Lists

    private func list(_ items: [ListItemContent], ordered: Bool, start: Int, ctx: Context) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        var inner = ctx
        inner.indent += style.listMarkerColumn
        inner.listDepth += 1
        if ctx.strike {
            // A list nested in a done task reads normally (web).
            inner.strike = false
            inner.textColor = palette.text
        }
        let digits = String(start + items.count - 1).count
        for (index, item) in items.enumerated() {
            // Marker first: a checkbox's ordinal must precede the ones of
            // tasks nested inside its item.
            let marker = markerRun(item: item, ordered: ordered, number: start + index, depth: ctx.listDepth, digits: digits)
            var itemCtx = inner
            if item.checkbox == .checked {
                itemCtx.textColor = palette.dim
                itemCtx.strike = true
            }
            let content = stack(item.blocks, ctx: itemCtx, gap: 0.4 * style.em)
            let firstPara = (content.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
            let firstIsText = content.length > 0
                && content.attribute(.attachment, at: 0, effectiveRange: nil) == nil
                && content.attribute(.lumiDecorations, at: 0, effectiveRange: nil).map({ ($0 as? [MarkdownDecoration])?.allSatisfy { $0.kind == .pills } ?? false }) ?? true
            let tabs = [
                NSTextTab(textAlignment: .right, location: ctx.indent + style.listMarkerWidth),
                NSTextTab(textAlignment: .left, location: inner.indent),
            ]
            if firstIsText {
                content.insert(marker, at: 0)
                let range = NSRange(location: 0, length: firstPara.length + marker.length)
                mutateParagraphStyle(content, range: range) {
                    $0.firstLineHeadIndent = ctx.indent
                    $0.tabStops = tabs
                }
            } else {
                let lone = paragraph(marker, ctx: inner, after: 2 * style.s) {
                    $0.firstLineHeadIndent = ctx.indent
                    $0.tabStops = tabs
                }
                content.insert(lone, at: 0)
            }
            if index < items.count - 1 {
                adjustLastParagraph(content) { $0.paragraphSpacing += self.style.listItemGap }
            }
            out.append(content)
        }
        return out
    }

    private func markerRun(item: ListItemContent, ordered: Bool, number: Int, depth: Int, digits: Int) -> NSAttributedString {
        let font = fonts.font(size: style.em)
        let out = NSMutableAttributedString(string: "\t", attributes: [.font: font])
        if let checkbox = item.checkbox {
            let checked = checkbox == .checked
            let attachment = item.status.map { statusAttachment(symbol: $0, modifier: item.modifier ?? "", font: font) }
                ?? checkboxAttachment(checked: checked, font: font)
            let glyph = NSMutableAttributedString(attachment: attachment)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .lumiSourceText: item.status.map { "[\($0)\(item.modifier ?? "")] " } ?? (checked ? "[x] " : "[ ] "),
                .lumiTask: taskOrdinal,
            ]
            if style.tasksInteractive, let url = URL(string: "lumi-task://toggle/\(taskOrdinal)") {
                attrs[.link] = url
            }
            taskOrdinal += 1
            glyph.addAttributes(attrs, range: NSRange(location: 0, length: glyph.length))
            out.append(glyph)
        } else if ordered {
            let size = 0.94 * style.em
            out.append(NSAttributedString(string: "\(number).", attributes: [
                .font: MarkdownPlatformFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                .foregroundColor: palette.listMarker,
            ]))
        } else {
            let glyph: String
            switch depth {
            case 0: glyph = "•"
            case 1: glyph = "◦"
            default: glyph = "▪"
            }
            out.append(NSAttributedString(string: glyph, attributes: [
                .font: font,
                .foregroundColor: depth == 0 ? palette.listMarker : MarkdownPalette.mix(palette.listMarker, palette.background, 0.7),
            ]))
        }
        out.append(NSAttributedString(string: "\t", attributes: [.font: font]))
        return out
    }

    private var statusAttachments: [String: NSTextAttachment] = [:]

    /// A non-plain status marker (LFM 1.3): the status icon in its tone
    /// plus the modifier badge (SPEC-PROJECTS §2.1).
    private func statusAttachment(symbol: String, modifier: String, font: MarkdownPlatformFont) -> NSTextAttachment {
        let key = symbol + "\u{1}" + modifier
        if let cached = statusAttachments[key] { return cached }
        let look = TaskStatusLook.resolve(symbol, modifier: modifier, set: statusSet)
        let side = (1.02 * font.pointSize).rounded()
        let attachment = NSTextAttachment()
        attachment.image = Self.statusImage(symbol: look.symbolName, color: TaskStatusLook.platformColor(look.tone, palette: palette),
                                            badge: TaskStatusLook.modifierSymbol(modifier),
                                            badgeColor: TaskStatusLook.platformColor(TaskStatusLook.modifierTone(modifier), palette: palette),
                                            side: side)
        #if canImport(UIKit)
        attachment.accessibilityLabel = look.label
        #endif
        attachment.bounds = CGRect(x: 0, y: -0.15 * font.pointSize, width: side, height: side)
        statusAttachments[key] = attachment
        return attachment
    }

    static func statusImage(symbol: String, color: MarkdownPlatformColor, badge: String?, badgeColor: MarkdownPlatformColor,
                            side: CGFloat) -> MarkdownPlatformImage {
        #if canImport(AppKit)
        func sym(_ name: String, _ c: NSColor, _ size: CGFloat) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [c])))
        }
        let main = sym(symbol, color, 0.82 * side)
        let small = badge.flatMap { sym($0, badgeColor, 0.42 * side) }
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            if let main {
                let s = main.size
                main.draw(in: CGRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
            }
            if let small {
                let s = small.size
                small.draw(in: CGRect(x: rect.width - s.width, y: rect.height - s.height, width: s.width, height: s.height))
            }
            return true
        }
        #else
        let cfg = UIImage.SymbolConfiguration(pointSize: 0.82 * side, weight: .semibold)
        return UIImage(systemName: symbol, withConfiguration: cfg)?.withTintColor(color, renderingMode: .alwaysOriginal) ?? UIImage()
        #endif
    }

    /// One shared attachment per checkbox state: image attachments are
    /// stateless, and sharing keeps attribute dictionaries uniquable.
    private var checkboxes: [Bool: NSTextAttachment] = [:]

    private func checkboxAttachment(checked: Bool, font: MarkdownPlatformFont) -> NSTextAttachment {
        if let cached = checkboxes[checked] { return cached }
        let attachment = NSTextAttachment()
        let side = (1.02 * font.pointSize).rounded()
        attachment.image = Self.checkboxImage(
            checked: checked, side: side,
            border: palette.checkBorder, fill: palette.primary, check: palette.background
        )
        #if canImport(UIKit)
        attachment.accessibilityLabel = checked ? L("markdown.task.checked") : L("markdown.task.unchecked")
        #endif
        attachment.bounds = CGRect(x: 0, y: -0.15 * font.pointSize, width: side, height: side)
        checkboxes[checked] = attachment
        return attachment
    }

    /// The web's task checkbox: rounded square, 1.5 pt border; checked →
    /// primary fill with a background-coloured tick.
    static func checkboxImage(checked: Bool, side: CGFloat, border: MarkdownPlatformColor, fill: MarkdownPlatformColor, check: MarkdownPlatformColor) -> MarkdownPlatformImage {
        let draw: (CGContext) -> Void = { cg in
            let rect = CGRect(x: 0.75, y: 0.75, width: side - 1.5, height: side - 1.5)
            let path = CGPath(roundedRect: rect, cornerWidth: side * 0.3, cornerHeight: side * 0.3, transform: nil)
            if checked {
                cg.addPath(path)
                cg.setFillColor(fill.cgColor)
                cg.fillPath()
                cg.setStrokeColor(check.cgColor)
                cg.setLineWidth(max(1.6, side * 0.12))
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.move(to: CGPoint(x: side * 0.27, y: side * 0.52))
                cg.addLine(to: CGPoint(x: side * 0.44, y: side * 0.68))
                cg.addLine(to: CGPoint(x: side * 0.74, y: side * 0.34))
                cg.strokePath()
            } else {
                cg.addPath(path)
                cg.setStrokeColor(border.cgColor)
                cg.setLineWidth(1.5)
                cg.strokePath()
            }
        }
        #if canImport(AppKit)
        return NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            if let cg = NSGraphicsContext.current?.cgContext { draw(cg) }
            return true
        }
        #else
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { ctx in draw(ctx.cgContext) }
        #endif
    }

    // MARK: Rules, attachments, footnotes

    private func rule(ctx: Context, color: MarkdownPlatformColor, end: MarkdownPlatformColor? = nil, before: CGFloat, after: CGFloat, fade: Bool) -> NSMutableAttributedString {
        let run = NSAttributedString(string: "\u{00A0}", attributes: [.font: fonts.font(size: 4)])
        let out = paragraph(run, ctx: ctx, before: before, after: after)
        let deco = MarkdownDecoration(kind: .rule, indent: ctx.indent, padding: fade ? 1 : 0,
                                      fill: color, stroke: end ?? color, labelColor: color)
        wrap(out, in: deco)
        out.addAttribute(.lumiSourceText, value: "---", range: NSRange(location: 0, length: 1))
        return out
    }

    /// The host's view under the title (`MarkdownHeader.accessory`): a
    /// block attachment right under the title (its own spacing after) and 16 pt above the text
    /// (SPEC-QUADRO-VIVO §11.1); copied text skips it.
    func accessoryParagraph(id: String) -> NSAttributedString {
        let out = attachmentParagraph(.accessory(id: id), source: "", ctx: rootContext)
        adjustLastParagraph(out) { $0.paragraphSpacing = 16 * self.style.s }
        return out
    }

    private func attachmentParagraph(
        _ payload: MarkdownBlockAttachment.Payload,
        source: String,
        ctx: Context,
        before: CGFloat = 0
    ) -> NSMutableAttributedString {
        let height = MarkdownAttachmentHeightCache.height(for: payload, width: 0, scale: style.scale)
            ?? MarkdownBlockAttachment.estimatedHeight(for: payload, scale: style.s)
        let attachment = MarkdownBlockAttachment(payload: payload, height: height, spokenText: spokenText(for: payload))
        attachment.topLevel = ctx.indent == 0 && ctx.listDepth == 0 && ctx.tailInset == 0
        let run = NSMutableAttributedString(attachment: attachment)
        run.addAttributes([
            .font: fonts.font(size: 1),
            .lumiSourceText: source,
        ], range: NSRange(location: 0, length: run.length))
        return paragraph(run, ctx: ctx, before: before) { $0.tailIndent = -ctx.tailInset }
    }

    private func spokenText(for payload: MarkdownBlockAttachment.Payload) -> String {
        switch payload {
        case let .mathBlock(latex): return L("markdown.a11y.math", latex)
        case let .mathParagraph(inline), let .mathHeading(inline, _): return plainSource(inline)
        case .mermaid: return L("markdown.a11y.mermaid")
        case let .media(ref):
            let label = ref.alt.isEmpty ? L("markdown.a11y.media", ref.url.lastPathComponent) : ref.alt
            return ref.title.map { "\(label). \($0)" } ?? label
        case let .code(language, code): return L("markdown.a11y.code", language ?? L("markdown.code.code"), code)
        case let .table(t): return L("markdown.a11y.table", t.header.count, t.rows.count)
        case .accessory: return ""
        }
    }

    private func tableSource(_ t: MarkdownTable) -> String {
        func row(_ cells: [[InlineNode]]) -> String {
            "| " + cells.map { plainSource($0).replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        let sep = "| " + t.alignments.map { a -> String in
            switch a {
            case .left: return ":--"
            case .center: return ":-:"
            case .right: return "--:"
            case .none: return "---"
            }
        }.joined(separator: " | ") + " |"
        return ([row(t.header), sep] + t.rows.map(row)).joined(separator: "\n")
    }

    private func footnotes(_ items: [MarkdownFootnote], ctx: Context) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        let size = 0.875 * style.em
        let font = fonts.font(size: size)
        var inner = ctx
        inner.indent += 1.6 * size
        inner.textColor = palette.dim
        for (i, item) in items.enumerated() {
            let line = NSMutableAttributedString(string: "\t", attributes: [.font: font])
            line.append(NSAttributedString(string: "\(item.number).", attributes: [
                .font: MarkdownPlatformFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                .foregroundColor: palette.footnote,
            ]))
            line.append(NSAttributedString(string: "\t", attributes: [.font: font]))
            line.append(inlineText(item.inline, base: InlineBase(size: size, weight: .regular, color: palette.dim)))
            var back: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.footnote]
            if let url = URL(string: "lumi-fn://back/\(item.id)") { back[.link] = url }
            line.append(NSAttributedString(string: " ", attributes: [.font: font]))
            line.append(NSAttributedString(string: "\u{21A9}\u{FE0E}", attributes: back))
            line.addAttribute(.lumiAnchor, value: "fn-\(item.id)", range: NSRange(location: 0, length: line.length))
            let para = paragraph(line, ctx: inner, before: i == 0 ? max(0, 3 * style.em - style.rhythm) : 0, after: i < items.count - 1 ? 0.35 * size : 0) {
                $0.firstLineHeadIndent = ctx.indent
                $0.tabStops = [
                    NSTextTab(textAlignment: .right, location: ctx.indent + 1.15 * size),
                    NSTextTab(textAlignment: .left, location: inner.indent),
                ]
                $0.lineSpacing = self.lineGap(font, leading: 1.6)
            }
            out.append(para)
        }
        // Hairline above the list (`border-top`, `padding-top: 1.1em`).
        let firstRange = (out.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        let existing = (out.attribute(.lumiDecorations, at: 0, effectiveRange: nil) as? [MarkdownDecoration]) ?? []
        out.addAttribute(.lumiDecorations, value: existing + [MarkdownDecoration(
            kind: .footnotes, indent: ctx.indent, padding: 1.1 * size,
            fill: palette.rule, stroke: palette.rule, labelColor: palette.rule
        )], range: firstRange)
        mutateParagraphStyle(out, range: firstRange) { $0.paragraphSpacingBefore += 1.1 * size }
        return out
    }

    // MARK: - Inline

    private struct InlineBase {
        var size: CGFloat
        var weight: MarkdownPlatformFont.Weight
        var color: MarkdownPlatformColor
        var bold = false
        var italic = false
        var strike = false
        var link: URL?
        var tracking: CGFloat = 0
        var marked = false
        /// An internal link with no target (SPEC-CORES-TIPOS §8.2).
        var unresolved = false
    }

    private func inlineText(_ nodes: [InlineNode], base: InlineBase) -> NSAttributedString {
        let out = NSMutableAttributedString()
        appendInline(nodes, state: base, into: out)
        return out
    }

    private func appendInline(_ nodes: [InlineNode], state: InlineBase, into out: NSMutableAttributedString) {
        for node in nodes {
            switch node {
            case let .text(s):
                appendText(s, state: state, into: out)
            case let .strong(children):
                var next = state
                next.bold = true
                if next.color == palette.text { next.color = palette.strong }
                appendInline(children, state: next, into: out)
            case let .emphasis(children):
                var next = state
                next.italic = true
                if next.color == palette.text { next.color = palette.emphasis }
                appendInline(children, state: next, into: out)
            case let .strikethrough(children):
                var next = state
                next.strike = true
                next.color = palette.strikeText
                appendInline(children, state: next, into: out)
            case let .mark(children):
                var next = state
                next.marked = true
                if next.link == nil { next.color = palette.markText }
                appendInline(children, state: next, into: out)
            case let .code(s):
                var attrs = textAttributes(state)
                let size = 0.86 * state.size
                attrs[.font] = fonts.font(size: size, weight: state.bold ? .semibold : .regular, monospaced: true)
                attrs[.foregroundColor] = state.link == nil ? palette.inlineCodeText : palette.link
                attrs[.lumiPill] = MarkdownPill(kind: .code, fill: palette.inlineBackground, stroke: palette.inlineCodeStroke)
                attrs.removeValue(forKey: .kern)
                appendPadded(s, attrs: attrs, pad: 0.4 * size, into: out)
            case let .kbd(s):
                var attrs = textAttributes(state)
                let size = 0.78 * state.size
                attrs[.font] = fonts.font(size: size, weight: .medium, monospaced: true)
                attrs[.foregroundColor] = palette.text
                attrs[.baselineOffset] = 0.08 * state.size
                attrs[.lumiPill] = MarkdownPill(kind: .kbd, fill: palette.codeBackground, stroke: palette.codeBorder)
                appendPadded(s, attrs: attrs, pad: 0.5 * size, into: out)
            case let .footnoteRef(id, number):
                var attrs = textAttributes(state)
                let size = 0.72 * state.size
                attrs[.font] = MarkdownPlatformFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
                attrs[.baselineOffset] = 0.42 * state.size
                attrs[.foregroundColor] = palette.footnote
                attrs.removeValue(forKey: .underlineStyle)
                if let url = URL(string: "lumi-fn://ref/\(id)") { attrs[.link] = url }
                attrs[.lumiAnchor] = "fnref-\(id)"
                attrs[.lumiSourceText] = "[^\(id)]"
                out.append(NSAttributedString(string: "\u{2009}\(number)", attributes: attrs))
            case let .link(destination, children):
                var next = state
                next.link = Self.url(from: destination)
                next.color = palette.link
                if let url = next.link, LinkFavicon.wantsIcon(url) {
                    appendFavicon(url, state: next, into: out)
                } else if let url = next.link, let hook = style.linkKinds, LinkKindIcon.isInternal(url),
                          !Self.imageOnly(children), let k = hook.url(url) {
                    appendKindIcon(k, url: url, hook: hook, state: next, into: out)
                    if k.style == .unresolved {
                        next.unresolved = true
                        next.color = palette.ink3
                    }
                }
                appendInline(children, state: next, into: out)
            case let .image(_, alt):
                var attrs = textAttributes(state)
                attrs[.foregroundColor] = palette.dim
                out.append(NSAttributedString(string: alt.isEmpty ? "[image]" : alt, attributes: attrs))
            case let .math(latex, _):
                var attrs = textAttributes(state)
                attrs[.font] = fonts.font(size: state.size * 0.9, monospaced: true)
                attrs[.foregroundColor] = palette.accent
                out.append(NSAttributedString(string: latex, attributes: attrs))
            case .lineBreak:
                out.append(NSAttributedString(string: markdownLineSeparator, attributes: textAttributes(state)))
            case .softBreak:
                out.append(NSAttributedString(string: " ", attributes: textAttributes(state)))
            }
        }
    }

    /// Body text, with inline `#tags` drawn as chips (Obsidian syntax:
    /// `#` after a space or line start, then letters/digits/`_-/`, at
    /// least one non-digit).
    private func appendText(_ s: String, state: InlineBase, into out: NSMutableAttributedString) {
        // Date tokens become chips (SPEC-DATES §1; presentation only).
        if state.link == nil, DateChips.mayContain(s) {
            let chips = DateChips.scan(s, today: today, done: state.strike)
            if !chips.isEmpty {
                let ns = s as NSString
                var cursor = 0
                for c in chips where c.range.location >= cursor {
                    if c.range.location > cursor {
                        appendPlainText(ns.substring(with: NSRange(location: cursor, length: c.range.location - cursor)), state: state, into: out)
                    }
                    appendDateChip(c, state: state, into: out)
                    cursor = NSMaxRange(c.range)
                }
                if cursor < ns.length { appendPlainText(ns.substring(from: cursor), state: state, into: out) }
                return
            }
        }
        appendPlainText(s, state: state, into: out)
    }

    /// Today for relative chip labels (per builder: one render pass).
    private lazy var today: String = DateChips.today()

    /// The chip colour of a tone (theme tones only).
    func dateChipColor(_ t: DateChipSpec.Tone) -> MarkdownPlatformColor {
        switch t {
        case .normal: return palette.dim
        case .today: return palette.accent
        case .overdue: return palette.error
        case .muted: return palette.ink3
        }
    }

    /// A date chip: the line glyph (copy: the token as written) and the
    /// short label, on a faint rounded fill in the chip's tone.
    private func appendDateChip(_ c: DateChipSpec, state: InlineBase, into out: NSMutableAttributedString) {
        let color = dateChipColor(c.tone)
        let size = 0.86 * state.size
        let font = fonts.font(size: size, weight: .medium)
        var attrs = textAttributes(state)
        attrs[.font] = font
        attrs[.foregroundColor] = color
        attrs.removeValue(forKey: .kern)
        attrs.removeValue(forKey: .strikethroughStyle)
        attrs[.lumiPill] = MarkdownPill(kind: .date, fill: color.withAlphaComponent(c.tone == .muted ? 0.07 : 0.11))
        let icon = NSMutableAttributedString(attachment: Self.dateIconAttachment(c.icon, color: color, font: font))
        var iconAttrs = attrs
        iconAttrs[.lumiSourceText] = c.raw
        icon.addAttributes(iconAttrs, range: NSRange(location: 0, length: icon.length))
        let pad = 0.32 * size
        if out.length > 0, !state.strike {
            let last = NSRange(location: out.length - 1, length: 1)
            let existing = (out.attribute(.kern, at: last.location, effectiveRange: nil) as? CGFloat) ?? 0
            out.addAttribute(.kern, value: existing + pad, range: last)
        }
        icon.addAttribute(.kern, value: 0.22 * size, range: NSRange(location: 0, length: icon.length))
        out.append(icon)
        var labelAttrs = attrs
        labelAttrs[.lumiSourceText] = ""
        let label = NSMutableAttributedString(string: c.label, attributes: labelAttrs)
        label.addAttribute(.kern, value: pad, range: NSRange(location: label.length - 1, length: 1))
        out.append(label)
    }

    static func dateIconAttachment(_ icon: DateIcon, color: MarkdownPlatformColor, font: MarkdownPlatformFont) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        #if canImport(AppKit)
        let config = NSImage.SymbolConfiguration(pointSize: font.pointSize * 0.92, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        attachment.image = NSImage(systemSymbolName: icon.symbol, accessibilityDescription: icon.label)?.withSymbolConfiguration(config)
        #else
        let config = UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.92, weight: .regular)
        attachment.image = UIImage(systemName: icon.symbol, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal)
        attachment.accessibilityLabel = icon.label
        #endif
        let side = font.pointSize * 0.95
        let size = attachment.image?.size ?? CGSize(width: side, height: side)
        let h = min(side, size.height)
        let w = size.height > 0 ? size.width * h / size.height : side
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - h) / 2, width: w, height: h)
        return attachment
    }

    private func appendPlainText(_ s: String, state: InlineBase, into out: NSMutableAttributedString) {
        guard state.link == nil, s.contains("#"),
              let regex = Self.tagRegex else {
            out.append(NSAttributedString(string: s, attributes: textAttributes(state)))
            return
        }
        let ns = s as NSString
        var cursor = 0
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(at: 1)
            if r.location > cursor {
                out.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: r.location - cursor)), attributes: textAttributes(state)))
            }
            var attrs = textAttributes(state)
            let size = 0.86 * state.size
            attrs[.font] = fonts.font(size: size, weight: .medium)
            attrs[.foregroundColor] = palette.tagText
            attrs[.lumiPill] = MarkdownPill(kind: .tag, fill: palette.tagFill)
            attrs.removeValue(forKey: .kern)
            appendPadded(ns.substring(with: r), attrs: attrs, pad: 0.42 * size, into: out)
            cursor = NSMaxRange(r)
        }
        if cursor < ns.length {
            out.append(NSAttributedString(string: ns.substring(from: cursor), attributes: textAttributes(state)))
        }
    }

    /// The site icon before an external link (batch 1203): a fixed-size
    /// attachment (favicon or globe, resolved at draw time), part of the
    /// link run so a click on it follows the link; copy skips it.
    private func appendFavicon(_ url: URL, state: InlineBase, into out: NSMutableAttributedString) {
        #if canImport(AppKit)
        let font = fonts.font(size: state.size)
        let side = LinkFavicon.side(fontSize: state.size)
        let attachment = FaviconAttachment(host: style.siteIcons ? FaviconHost.of(url) : nil, side: side,
                                           tint: MarkdownPalette.mix(palette.link, palette.background, 0.65), capHeight: font.capHeight)
        let run = NSMutableAttributedString(attachment: attachment)
        run.addAttributes([
            .font: font,
            .link: url,
            .lumiSourceText: "",
            .kern: 0.28 * state.size,
        ], range: NSRange(location: 0, length: run.length))
        out.append(run)
        #endif
    }

    /// The kind icon before an internal link (SPEC-CORES-TIPOS §8): the
    /// favicon's metrics, part of the link run, skipped by copy.
    private func appendKindIcon(_ k: KindStyle.LinkIcon, url: URL, hook: MarkdownLinkKinds, state: InlineBase,
                                into out: NSMutableAttributedString) {
        #if canImport(AppKit)
        let font = fonts.font(size: state.size)
        let attachment = LinkKindAttachment(url: url, hook: hook, icon: k, side: LinkKindIcon.side(fontSize: state.size),
                                            theme: style.theme, capHeight: font.capHeight)
        let run = NSMutableAttributedString(attachment: attachment)
        // A word joiner keeps the icon on the line of the link's text.
        run.append(NSAttributedString(string: "\u{2060}"))
        run.addAttributes([
            .font: font,
            .link: url,
            .lumiSourceText: "",
        ], range: NSRange(location: 0, length: run.length))
        run.addAttribute(.kern, value: LinkKindIcon.gap(fontSize: state.size), range: NSRange(location: 0, length: 1))
        out.append(run)
        #endif
    }

    /// A link whose content is only an image gets no kind icon.
    static func imageOnly(_ nodes: [InlineNode]) -> Bool {
        var image = false
        for n in nodes {
            switch n {
            case .image: image = true
            case let .text(t) where t.trimmingCharacters(in: .whitespaces).isEmpty: continue
            case .softBreak, .lineBreak: continue
            default: return false
            }
        }
        return image
    }

    static let tagRegex = try? NSRegularExpression(pattern: "(?:^|(?<=\\s))(#(?=[\\p{L}\\p{N}_/-]*[\\p{L}_/-])[\\p{L}\\p{N}_/-]+)")

    /// Append a pill run with `pad` of breathing room on both sides
    /// (kern on the previous character and on the run's last one), so
    /// the drawn background never touches the neighbouring glyphs.
    private func appendPadded(_ s: String, attrs: [NSAttributedString.Key: Any], pad: CGFloat, into out: NSMutableAttributedString) {
        guard !s.isEmpty else { return }
        if out.length > 0 {
            let last = NSRange(location: out.length - 1, length: 1)
            let existing = (out.attribute(.kern, at: last.location, effectiveRange: nil) as? CGFloat) ?? 0
            out.addAttribute(.kern, value: existing + pad, range: last)
        }
        let run = NSMutableAttributedString(string: s, attributes: attrs)
        let tail = (s as NSString).length
        run.addAttribute(.kern, value: pad, range: NSRange(location: tail - 1, length: 1))
        out.append(run)
    }

    private func textAttributes(_ s: InlineBase) -> [NSAttributedString.Key: Any] {
        let weight: MarkdownPlatformFont.Weight = s.bold ? (s.weight.rawValue >= MarkdownPlatformFont.Weight.semibold.rawValue ? .heavy : .semibold) : s.weight
        var attrs: [NSAttributedString.Key: Any] = [
            .font: fonts.font(size: s.size, weight: weight, italic: s.italic),
            .foregroundColor: s.color,
        ]
        if s.tracking != 0 { attrs[.kern] = s.tracking }
        if s.strike {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attrs[.strikethroughColor] = s.link == nil ? palette.strikeLine : palette.linkLine
        }
        if s.marked {
            attrs[.lumiPill] = MarkdownPill(kind: .mark, fill: palette.markBackground)
        }
        if let link = s.link {
            attrs[.link] = link
            let isInternal = link.isFileURL || link.scheme == nil
            attrs[.underlineStyle] = isInternal
                ? NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
                : NSUnderlineStyle.single.rawValue
            attrs[.underlineColor] = palette.linkLine
            if s.unresolved {
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDash.rawValue
                attrs[.underlineColor] = palette.unresolvedLine
                attrs[.lumiLinkUnresolved] = true
            }
        }
        return attrs
    }

    static func url(from destination: String) -> URL? {
        if let url = URL(string: destination) { return url }
        if let escaped = destination.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            return URL(string: escaped)
        }
        return nil
    }

    /// Markdown-ish source for an inline tree — what copy and VoiceOver
    /// get for paragraphs that render through KaTeX.
    func plainSource(_ nodes: [InlineNode]) -> String {
        var out = ""
        for node in nodes {
            switch node {
            case let .text(s): out += s
            case let .strong(c), let .emphasis(c), let .strikethrough(c): out += plainSource(c)
            case let .mark(c): out += "==\(plainSource(c))=="
            case let .code(s): out += "`\(s)`"
            case let .kbd(s): out += "<kbd>\(s)</kbd>"
            case let .footnoteRef(id, _): out += "[^\(id)]"
            case let .link(_, c): out += plainSource(c)
            case let .image(_, alt): out += alt
            case let .math(latex, display): out += display == .block ? "$$\(latex)$$" : "$\(latex)$"
            case .lineBreak: out += "\n"
            case .softBreak: out += " "
            }
        }
        return out
    }

    // MARK: - Paragraph plumbing

    /// Extra line spacing that turns `font`'s natural line height into
    /// `leading` × its size (CSS `line-height`).
    private func lineGap(_ font: MarkdownPlatformFont, leading: CGFloat) -> CGFloat {
        #if canImport(AppKit)
        let natural = font.ascender - font.descender + font.leading
        #else
        let natural = font.lineHeight
        #endif
        return max(0, font.pointSize * leading - natural)
    }

    /// One paragraph: `content` + "\n", with a fresh paragraph style
    /// spanning the whole range (terminator included, which is where
    /// TextKit reads paragraph attributes from for empty lines).
    private func paragraph(
        _ content: NSAttributedString,
        ctx: Context,
        before: CGFloat = 0,
        after: CGFloat = 0,
        configure: ((NSMutableParagraphStyle) -> Void)? = nil
    ) -> NSMutableAttributedString {
        let out = NSMutableAttributedString(attributedString: content)
        let terminatorAttrs: [NSAttributedString.Key: Any] = out.length > 0
            ? out.attributes(at: out.length - 1, effectiveRange: nil).filter { Self.terminatorKeys.contains($0.key) }
            : [.font: fonts.font(size: style.em)]
        var hasPills = false
        out.enumerateAttribute(.lumiPill, in: NSRange(location: 0, length: out.length), options: []) { value, _, stop in
            if value != nil { hasPills = true; stop.pointee = true }
        }
        out.append(NSAttributedString(string: "\n", attributes: terminatorAttrs))
        let ps = NSMutableParagraphStyle()
        ps.firstLineHeadIndent = ctx.indent
        ps.headIndent = ctx.indent
        ps.tailIndent = -ctx.tailInset
        ps.paragraphSpacingBefore = before
        ps.paragraphSpacing = after
        configure?(ps)
        let full = NSRange(location: 0, length: out.length)
        out.addAttribute(.paragraphStyle, value: ps, range: full)
        if hasPills {
            out.addAttribute(.lumiDecorations, value: [MarkdownDecoration(
                kind: .pills, indent: 0, padding: 0, fill: .clear, stroke: .clear, labelColor: .clear
            )], range: full)
        }
        return out
    }

    /// Stamp `deco` on every paragraph of `s` (outermost container last),
    /// flagging the first / last paragraph so the chrome is padded and
    /// rounded only at the container's real edges, then make sure those
    /// edges have room for the padding.
    private func wrap(_ s: NSMutableAttributedString, in deco: MarkdownDecoration, pad: Bool = true) {
        var ranges: [NSRange] = []
        (s.string as NSString).enumerateSubstrings(
            in: NSRange(location: 0, length: s.length),
            options: [.byParagraphs, .substringNotRequired]
        ) { _, _, enclosing, _ in ranges.append(enclosing) }
        for (i, range) in ranges.enumerated() {
            let existing = (s.attribute(.lumiDecorations, at: range.location, effectiveRange: nil) as? [MarkdownDecoration]) ?? []
            s.addAttribute(.lumiDecorations, value: existing + [deco.with(isFirst: i == 0, isLast: i == ranges.count - 1)], range: range)
        }
        guard pad, let first = ranges.first, let last = ranges.last else { return }
        mutateParagraphStyle(s, range: first) { $0.paragraphSpacingBefore = max($0.paragraphSpacingBefore, deco.padding) }
        mutateParagraphStyle(s, range: last) { $0.paragraphSpacing = max($0.paragraphSpacing, deco.padding) }
    }

    /// Attributes a paragraph terminator inherits from its last run —
    /// typography only, never content (link, attachment, source text)
    /// or run decoration (code background, underline, chip).
    private static let terminatorKeys: Set<NSAttributedString.Key> = [.font, .foregroundColor]

    private func adjustLastParagraph(_ s: NSMutableAttributedString, _ change: (NSMutableParagraphStyle) -> Void) {
        guard s.length > 0 else { return }
        let ns = s.string as NSString
        let range = ns.paragraphRange(for: NSRange(location: s.length - 1, length: 0))
        mutateParagraphStyle(s, range: range, change)
    }

    private func mutateParagraphStyle(_ s: NSMutableAttributedString, range: NSRange, _ change: (NSMutableParagraphStyle) -> Void) {
        guard range.length > 0 else { return }
        // The paragraph's own style, wherever it starts in the range: a
        // list marker inserted in front carries none, and reading only the
        // first character took `.default` and dropped the item's
        // `headIndent` (wrapped lines fell back to column 0).
        var current: NSParagraphStyle = .default
        s.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, _, stop in
            if let p = value as? NSParagraphStyle { current = p; stop.pointee = true }
        }
        let ps = (current.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        change(ps)
        s.addAttribute(.paragraphStyle, value: ps, range: range)
    }
}

/// Fold identity of a callout: everything but its fold state, so the
/// reader can remember "the user opened this one" across re-renders.
enum MarkdownCalloutKey {
    static func key(_ c: MarkdownCallout) -> Int {
        var h = Hasher()
        h.combine(c.kind)
        h.combine(c.rawKind)
        h.combine(c.title)
        h.combine(c.blocks)
        return h.finalize()
    }

    /// `document` with the callouts in `toggled` flipped open ↔ closed.
    static func apply(_ toggled: Set<Int>, to document: MarkdownDocument) -> MarkdownDocument {
        guard !toggled.isEmpty else { return document }
        return MarkdownDocument(
            blocks: document.blocks.map { flip($0, toggled) },
            baseURL: document.baseURL,
            sourceLines: document.sourceLines,
            lineCount: document.lineCount,
            tasks: document.tasks
        )
    }

    private static func flip(_ block: MarkdownBlock, _ toggled: Set<Int>) -> MarkdownBlock {
        switch block {
        case var .callout(c):
            if c.fold != .none, toggled.contains(key(c)) { c.fold = c.fold == .open ? .closed : .open }
            c.blocks = c.blocks.map { flip($0, toggled) }
            return .callout(c)
        case let .blockQuote(blocks):
            return .blockQuote(blocks: blocks.map { flip($0, toggled) })
        case let .unorderedList(items):
            return .unorderedList(items: items.map { $0.with(blocks: $0.blocks.map { flip($0, toggled) }) })
        case let .orderedList(start, items):
            return .orderedList(start: start, items: items.map { $0.with(blocks: $0.blocks.map { flip($0, toggled) }) })
        default:
            return block
        }
    }

    /// Task checkboxes in `blocks` (document order, nested included).
    static func taskCount(_ blocks: [MarkdownBlock]) -> Int {
        blocks.reduce(0) { n, b in
            switch b {
            case let .unorderedList(items), let .orderedList(_, items):
                return n + items.reduce(0) { $0 + ($1.checkbox == nil ? 0 : 1) + taskCount($1.blocks) }
            case let .blockQuote(inner): return n + taskCount(inner)
            case let .callout(c): return n + taskCount(c.blocks)
            default: return n
            }
        }
    }
}
