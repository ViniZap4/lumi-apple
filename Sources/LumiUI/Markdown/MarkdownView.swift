import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

/// Scale factor applied to all markdown typography. The read pane injects
/// this from `preferences.readingScale` so users can resize on the fly. The
/// default 1.0 matches the prior hard-coded sizes.
public struct MarkdownScaleKey: EnvironmentKey {
    public static let defaultValue: Double = 1.0
}

/// Controls the per-block staggered fade when a markdown document
/// mounts. Off → all blocks land instantly (no animation transactions
/// kicked off). On → each block fades + slides up with a small delay
/// based on its index, capped so very long notes don't take seconds to
/// settle.
public struct MarkdownStaggerKey: EnvironmentKey {
    public static let defaultValue: Bool = false
}

/// Vault root URL for the active note. Threaded through the renderer
/// so leaf views (the read pane's link tooltip resolver)
/// can produce vault-relative paths for in-vault `file://` links —
/// `./subfolder/note.md` rather than `/Users/…/Notes/myvault/subfolder/note.md`.
/// Optional because the renderer also runs in non-vault contexts
/// (previews, embedded markdown, server-bound vaults without a local
/// FS mirror).
public struct MarkdownVaultRootKey: EnvironmentKey {
    public static let defaultValue: URL? = nil
}

/// Lightweight-render flag for the three-column browser's preview pane.
/// When `true`, expensive WebView-based renderers (KaTeX block + paragraph,
/// Mermaid, YouTube/Vimeo embeds, inline video, PDF, embedded markdown)
/// collapse to a compact placeholder. Without this flag a fast `j/k` sweep
/// through a folder of math-heavy or media-heavy notes was spawning a
/// fresh WKWebView per matching block per selection — each one re-fetched
/// KaTeX / mermaid / etc. from the CDN. The opened-note view never sets
/// the flag, so full rendering still happens once the user commits to a
/// note. Off by default.
public struct MarkdownLiteKey: EnvironmentKey {
    public static let defaultValue: Bool = false
}

/// Body-font choice for markdown rendering. Default = system sans; the
/// read pane injects this from `preferences.readingFontFamily`.
public enum MarkdownFontFamily: Sendable {
    case system, serif, monospace
}

public struct MarkdownFontFamilyKey: EnvironmentKey {
    public static let defaultValue: MarkdownFontFamily = .system
}

public extension EnvironmentValues {
    var markdownScale: Double {
        get { self[MarkdownScaleKey.self] }
        set { self[MarkdownScaleKey.self] = newValue }
    }
    var markdownFontFamily: MarkdownFontFamily {
        get { self[MarkdownFontFamilyKey.self] }
        set { self[MarkdownFontFamilyKey.self] = newValue }
    }
    var markdownStagger: Bool {
        get { self[MarkdownStaggerKey.self] }
        set { self[MarkdownStaggerKey.self] = newValue }
    }
    /// See `MarkdownLiteKey`. Read by every heavy renderer (KaTeX block
    /// + paragraph, Mermaid, EmbedMedia, VideoMedia, PDFMedia,
    /// EmbeddedMarkdown) so they can opt out of WebView spawns inside a
    /// preview pass.
    var markdownLite: Bool {
        get { self[MarkdownLiteKey.self] }
        set { self[MarkdownLiteKey.self] = newValue }
    }
    /// See `MarkdownVaultRootKey`.
    var markdownVaultRoot: URL? {
        get { self[MarkdownVaultRootKey.self] }
        set { self[MarkdownVaultRootKey.self] = newValue }
    }
}

/// macOS cursor swap so paragraphs containing links visibly invite a
/// click. SwiftUI's Text + AttributedString `.link` doesn't trigger
/// `NSCursor.pointingHand` natively (the I-beam from
/// `.textSelection(.enabled)` wins). We attach the swap on the whole
/// paragraph: less precise than per-glyph hit-testing, but a single
/// `.onHover` is cheap and matches the typical lumi note shape (most
/// link-heavy paragraphs are bullets whose content is mostly the link).
/// iOS / iPadOS / visionOS keep the default cursor — touch UIs don't
/// have a hover state to react to.
extension View {
    @ViewBuilder
    func pointingHandIfContainsLink(_ inline: [InlineNode]) -> some View {
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        if InlineRenderer.containsLink(inline) {
            self.onHover { hovering in
                if hovering {
                    NSCursor.pointingHand.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Unconditional pointing-hand on hover. Used for definitely-clickable
    /// affordances (task-list checkboxes, future toggle pills) where the
    /// element is always interactive, not "interactive only if it
    /// happens to contain a link".
    @ViewBuilder
    func pointingHandOnHover() -> some View {
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        self.onHover { hovering in
            if hovering {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        #else
        self
        #endif
    }
}

/// Resolves a Font for the active family + size. Headings stay on the
/// chosen family too — keeps reading visually coherent.
func markdownBodyFont(size: CGFloat, weight: Font.Weight, family: MarkdownFontFamily) -> Font {
    switch family {
    case .system: return .system(size: size, weight: weight)
    case .serif: return .system(size: size, weight: weight, design: .serif)
    case .monospace: return .system(size: size, weight: weight, design: .monospaced)
    }
}

/// SwiftUI markdown renderer for *secondary* surfaces — the tree
/// browser's preview pane and embedded (`![](note.md)`) notes. The read
/// pane itself uses the TextKit `MarkdownDocumentView` via
/// `MarkdownReader`.
///
/// Blocks are keyed by `MarkdownBlockID` (content hash + occurrence), not
/// by position: inserting a block no longer re-binds every later block's
/// `@State` (KaTeX / Mermaid render results, media players) to the wrong
/// content. A plain `VStack` is used deliberately — these surfaces are
/// either hosted outside a SwiftUI `ScrollView` (where `LazyVStack` was
/// eager anyway) or short.
public struct MarkdownView: View {
    public let document: MarkdownDocument
    /// Where this document's block indices sit in the surrounding
    /// stagger cascade. Lets a host (e.g. a reader with its own header
    /// items) reserve the first N indices and have the body continue
    /// the cascade smoothly.
    public let indexOffset: Int
    @Environment(\.markdownScale) private var scale

    public init(_ document: MarkdownDocument, indexOffset: Int = 0) {
        self.document = document
        self.indexOffset = indexOffset
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14 * scale) {
            ForEach(IdentifiedBlock.list(document.blocks)) { item in
                StaggeredBlock(index: item.index + indexOffset) {
                    BlockView(block: item.block)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A block paired with its stable identity, for `ForEach`.
struct IdentifiedBlock: Identifiable {
    let id: MarkdownBlockID
    let index: Int
    let block: MarkdownBlock

    static func list(_ blocks: [MarkdownBlock]) -> [IdentifiedBlock] {
        zip(MarkdownBlockIdentity.ids(for: blocks), blocks).enumerated().map { index, pair in
            IdentifiedBlock(id: pair.0, index: index, block: pair.1)
        }
    }
}

/// Heuristic threshold for the per-block fade-in cascade. Below this
/// the stagger animation feels nice (and the count is small enough
/// that the timers don't pile up). Above it the cascade fires once
/// per scroll into-view inside LazyVStack — visually distracting and
/// expensive — so the renderer flips stagger off for large notes.
public let largeMarkdownBlockThreshold: Int = 60

/// Cascade pacing for `StaggeredBlock`. 14 blocks fade in within ~0.5s;
/// anything past the cap lands at the same time so long documents don't
/// take seconds to settle.
private enum StaggerCascade {
    static let stepDelay: Double = 0.035
    static let delayCap: Double = 0.45

    static func delay(for index: Int) -> Double {
        min(Double(index) * stepDelay, delayCap)
    }
}

/// Per-block wrapper that fades + slides into place when the markdown
/// document mounts. Cascade pacing comes from `StaggerCascade`. When
/// `markdownStagger` is off we short-circuit to the bare content view
/// — no @State, no .onAppear, no animation transactions — so a
/// 500-block preview doesn't fire 500 closures.
public struct StaggeredBlock<Content: View>: View {
    let index: Int
    @ViewBuilder let content: () -> Content

    @Environment(\.markdownStagger) private var stagger

    public init(index: Int, @ViewBuilder content: @escaping () -> Content) {
        self.index = index
        self.content = content
    }

    public var body: some View {
        if stagger {
            AnimatedBlock(index: index, content: content)
        } else {
            content()
        }
    }
}

private struct AnimatedBlock<Content: View>: View {
    let index: Int
    @ViewBuilder let content: () -> Content
    @State private var visible = false

    var body: some View {
        content()
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 8)
            .onAppear {
                let delay = StaggerCascade.delay(for: index)
                Task { @MainActor in
                    withAnimation(.easeOut(duration: 0.30).delay(delay)) {
                        visible = true
                    }
                }
            }
    }
}

struct BlockView: View {
    let block: MarkdownBlock
    @Environment(\.theme) private var theme
    @Environment(\.markdownScale) private var scale
    @Environment(\.markdownHeadingsCompact) private var compactHeadings
    @Environment(\.markdownHeadingsCard) private var cardHeadings
    @Environment(\.markdownFontFamily) private var fontFamily
    @Environment(\.markdownHrStyle) private var hrStyle
    @Environment(\.markdownTrackedLinkHover) private var trackedLinks
    @Environment(\.markdownSiteIcons) private var siteIcons

    var body: some View {
        switch block {
        case let .heading(level, inline):
            // Headings with inline math route through KaTeX so
            // expressions like `## $\Sigma_1$ form of HALT` actually
            // render the math glyph instead of falling back to raw
            // LaTeX in italic-code styling.
            if InlineRenderer.containsMath(inline) {
                KaTeXHeadingView(inline: inline, level: level)
                    .padding(.top, (level <= 2 && !compactHeadings && !cardHeadings ? 8 : 4) * scale)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                headingView(level: level, inline: inline)
            }

        case let .paragraph(inline):
            // Routing logic for paragraphs:
            //   - math present → KaTeXParagraphView (WKWebView)
            //   - otherwise → SwiftUI Text (links via `openURL`)
            if InlineRenderer.containsMath(inline) {
                KaTeXParagraphView(inline: inline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                paragraphView(inline: inline)
            }

        case let .codeBlock(language, code):
            // Fenced code blocks whose language label is `mermaid` get
            // rendered as a diagram (offscreen render → native image, see
            // `MermaidRenderer`) instead of as syntax-highlighted source. Standard fences fall through
            // to CodeBlockView.
            if MermaidSource.isMermaidFence(language) {
                MermaidView(code: code)
            } else {
                CodeBlockView(language: language, code: code)
            }

        case let .blockQuote(blocks):
            BlockQuoteView(blocks: blocks)

        case let .unorderedList(items):
            ListBlockView(items: items, ordered: false, start: 1)

        case let .orderedList(start, items):
            ListBlockView(items: items, ordered: true, start: start)

        case .thematicBreak:
            // "Divisor": calm hairline by default, gradient opt-in.
            Rectangle()
                .fill(hrStyle == .gradient
                      ? AnyShapeStyle(LinearGradient(stops: [.init(color: theme.primary.opacity(0), location: 0),
                                                             .init(color: theme.primary.opacity(0.55), location: 0.22),
                                                             .init(color: theme.secondary.opacity(0.55), location: 0.78),
                                                             .init(color: theme.secondary.opacity(0), location: 1)],
                                                     startPoint: .leading, endPoint: .trailing))
                      : AnyShapeStyle(theme.border.opacity(0.9)))
                .frame(height: 1)
                .padding(.vertical, 8)

        case let .media(ref):
            MediaView(reference: ref)

        case let .mathBlock(latex):
            KaTeXBlockView(latex: latex)

        case let .callout(callout):
            BlockQuoteView(blocks: [.paragraph(inline: callout.title.isEmpty ? [.text(callout.rawKind.capitalized)] : [.strong(callout.title)])] + callout.blocks)

        case let .table(table):
            MarkdownTableView(table: table)

        case let .footnotes(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items, id: \.id) { item in
                    Text(AttributedString("\(item.number). ") + InlineRenderer.render(item.inline, theme: theme))
                }
            }
            .font(.footnote)
            .foregroundStyle(theme.textDim)
        }
    }

    /// Heading without inline math. Links are clickable through the
    /// `openURL` environment action; the pointing-hand cursor applies on
    /// macOS when the heading contains a link.
    @ViewBuilder
    private func headingView(level: Int, inline: [InlineNode]) -> some View {
        if let trackedLinks, InlineRenderer.containsLink(inline) {
            LinkTrackingText(attributed: InlineRenderer.cachedRender(inline, theme: theme), hover: trackedLinks,
                             iconSide: LinkFavicon.side(fontSize: headingSize(level) * scale), iconTint: theme.textDim)
                .font(headingFont(level))
                .foregroundStyle(headingColor(level))
                .padding(.top, (level <= 2 && !compactHeadings && !cardHeadings ? 8 : 4) * scale)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            plainHeading(level: level, attributed: InlineRenderer.cachedRender(inline, theme: theme))
                .pointingHandIfContainsLink(inline)
        }
    }

    @ViewBuilder
    private func paragraphView(inline: [InlineNode]) -> some View {
        if let trackedLinks, InlineRenderer.containsLink(inline) {
            // The host follows these links (board cards, canvas nodes):
            // hover reports them; no text selection over its gestures.
            LinkTrackingText(attributed: InlineRenderer.cachedRender(inline, theme: theme), hover: trackedLinks,
                             iconSide: LinkFavicon.side(fontSize: 15 * scale), iconTint: theme.textDim)
                .font(markdownBodyFont(size: 15 * scale, weight: .regular, family: fontFamily))
                .foregroundStyle(theme.text)
                .lineSpacing(3 * scale)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            plainParagraph(attributed: InlineRenderer.cachedRender(inline, theme: theme))
                .pointingHandIfContainsLink(inline)
        }
    }

    @ViewBuilder
    private func plainHeading(level: Int, attributed: AttributedString) -> some View {
        proseText(attributed, fontSize: headingSize(level) * scale)
            .font(headingFont(level))
            .foregroundStyle(headingColor(level))
            .padding(.top, (level <= 2 && !compactHeadings && !cardHeadings ? 8 : 4) * scale)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private func plainParagraph(attributed: AttributedString) -> some View {
        proseText(attributed, fontSize: 15 * scale)
            .font(markdownBodyFont(size: 15 * scale, weight: .regular, family: fontFamily))
            .foregroundStyle(theme.text)
            .textSelection(.enabled)
            .lineSpacing(3 * scale)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The text, with a site icon before each external link (favicon
    /// or globe, `LinkFavicon`).
    private func proseText(_ attributed: AttributedString, fontSize: CGFloat) -> Text {
        guard LinkFavicon.hasExternal(attributed) else {
            return InlineRenderer.hasDates(attributed) ? InlineRenderer.composeDates(attributed) : Text(attributed)
        }
        return LinkFavicon.compose(attributed, side: LinkFavicon.side(fontSize: fontSize), dim: theme.textDim, siteIcons: siteIcons) { piece, _ in Text(piece) }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        if cardHeadings { return Self.cardHeading(level) }
        if compactHeadings { return Self.compactHeading(level) }
        switch level {
        case 1: return 30
        case 2: return 24
        case 3: return 19
        case 4: return 17
        case 5: return 15
        default: return 14
        }
    }

    /// Heading sizes of a compact surface (the floating panel, comments):
    /// a calm hierarchy, never a page title (SPEC-QUADRO-VIVO §11).
    static func compactHeading(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 18
        case 2: return 16.5
        case 3: return 15.5
        default: return 15
        }
    }

    /// Heading sizes of a note embedded in a board card or canvas node
    /// (SPEC-QUADRO-VIVO §11 compact embeds): at most one step over the
    /// 15 pt body, so an embedded `# Title` never reads as a page title.
    static func cardHeading(_ level: Int) -> CGFloat {
        level <= 2 ? 16.5 : 15.5
    }

    private func headingColor(_ level: Int) -> Color {
        compactHeadings ? theme.text : Color(MarkdownPalette.shared(theme).heading(level))
    }

    private func headingFont(_ level: Int) -> Font {
        if cardHeadings { return markdownBodyFont(size: Self.cardHeading(level) * scale, weight: .semibold, family: fontFamily) }
        if compactHeadings { return markdownBodyFont(size: Self.compactHeading(level) * scale, weight: .semibold, family: fontFamily) }
        let base: CGFloat
        switch level {
        case 1: base = 30
        case 2: base = 24
        case 3: base = 19
        case 4: base = 17
        case 5: base = 15
        default: base = 14
        }
        return markdownBodyFont(size: base * scale, weight: .semibold, family: fontFamily)
    }
}

struct CodeBlockView: View {
    let language: String?
    let code: String
    @Environment(\.theme) private var theme
    @Environment(\.markdownScale) private var scale

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(size: 13 * scale, design: .monospaced))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        #if canImport(AppKit)
        .background(TableWheelRouter())
        #endif
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.overlayBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.border.opacity(0.4), lineWidth: 0.5)
        )
        .overlay(alignment: .topTrailing) {
            if let language, !language.isEmpty {
                Text(language.lowercased())
                    .font(.system(size: 10, design: .monospaced).weight(.medium))
                    .foregroundStyle(theme.textDim)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(theme.background.opacity(0.7))
                    )
                    .padding(8)
            }
        }
    }
}

struct BlockQuoteView: View {
    let blocks: [MarkdownBlock]
    @Environment(\.theme) private var theme

    var body: some View {
        // Earlier version put the left accent bar in an HStack as a
        // RoundedRectangle(width: 3) with no explicit height. In an
        // HStack(.top), a Shape with one axis fixed and the other
        // unconstrained claims "fill" on the unconstrained axis — there
        // was no upper bound, so the bar (and the HStack) stretched
        // through the rest of the document, pushing every block after
        // the blockquote far off-screen. Switching to an overlay anchors
        // the bar's height to the content VStack instead.
        VStack(alignment: .leading, spacing: 8) {
            ForEach(IdentifiedBlock.list(blocks)) { item in
                BlockView(block: item.block)
                    .opacity(0.82)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(MarkdownPalette.shared(theme).quoteBar))
                .frame(width: 3)
        }
        .background(
            Color(MarkdownPalette.shared(theme).quoteFill)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        )
    }
}

struct ListBlockView: View {
    let items: [ListItemContent]
    let ordered: Bool
    let start: Int
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(IdentifiedListItem.list(items)) { row in
                ListRowView(
                    item: row.item,
                    index: row.index,
                    ordered: ordered,
                    start: start
                )
            }
        }
    }
}

/// A list item paired with a stable identity (content hash +
/// occurrence, same scheme as blocks).
struct IdentifiedListItem: Identifiable {
    let id: MarkdownBlockID
    let index: Int
    let item: ListItemContent

    static func list(_ items: [ListItemContent]) -> [IdentifiedListItem] {
        var seen: [Int: Int] = [:]
        return items.enumerated().map { index, item in
            let hash = item.hashValue
            let occurrence = seen[hash, default: 0]
            seen[hash] = occurrence + 1
            return IdentifiedListItem(id: MarkdownBlockID(contentHash: hash, occurrence: occurrence), index: index, item: item)
        }
    }
}

/// One row in a list. The tooltip is rendered as a global overlay at
/// the `MarkdownReader` level (via `LinkHoverAnchorPreferenceKey`) so
/// no row-local zIndex hoist is needed — the overlay naturally draws
/// above every block. The earlier per-row zIndex shuffle caused
/// hover-driven re-renders to ripple back into the row's layout and
/// nudge the link out from under the cursor (F.54 → F.56 cycle).
private struct ListRowView: View {
    let item: ListItemContent
    let index: Int
    let ordered: Bool
    let start: Int
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            markerView()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(IdentifiedBlock.list(item.blocks)) { child in
                    BlockView(block: child.block)
                }
            }
        }
    }

    /// Either a numeric/bullet marker (regular list) or a checkbox glyph
    /// (GitHub-style task list). Task-list markers carry pointing-hand
    /// cursor on macOS so the reader can tell they're interactive —
    /// even though click-to-toggle isn't wired yet, the affordance is
    /// in place for when it lands.
    @ViewBuilder
    private func markerView() -> some View {
        if let status = item.status {
            TaskStatusGlyph(symbol: status, modifier: item.modifier ?? "", size: 14)
                .frame(minWidth: 18, alignment: .trailing)
        } else if let cb = item.checkbox {
            Image(systemName: cb == .checked ? "checkmark.square.fill" : "square")
                .font(.body)
                .foregroundStyle(cb == .checked ? theme.primary : Color(MarkdownPalette.shared(theme).checkBorder))
                .frame(minWidth: 18, alignment: .trailing)
                .pointingHandOnHover()
        } else {
            Text(textMarker)
                .font(.body.monospacedDigit())
                .foregroundStyle(Color(MarkdownPalette.shared(theme).listMarker))
                .frame(minWidth: 18, alignment: .trailing)
        }
    }

    private var textMarker: String {
        ordered ? "\(start + index)." : "•"
    }
}
