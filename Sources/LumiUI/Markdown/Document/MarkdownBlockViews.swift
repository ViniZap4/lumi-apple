import SwiftUI
import LumiKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

public extension EnvironmentValues {
    /// Width the hosted attachment is laid out at (tables use it as the
    /// minimum width so they span the column like the web's `width: 100%`).
    @Entry var markdownAttachmentWidth: CGFloat = 0
}

// MARK: - Code block

/// Fenced code as the web draws it (`.md-code`): a header with the
/// language label, Copy and a wrap toggle; a highlighted body that
/// scrolls horizontally unless wrapped.
struct MarkdownCodeBlockView: View {
    let language: String?
    let code: String

    @Environment(\.theme) private var theme
    @Environment(\.markdownScale) private var scale
    @Environment(\.markdownFontFamily) private var family
    @State private var wrapped: Bool
    @State private var copied = false
    @State private var hovering = false

    init(language: String?, code: String) {
        self.language = language
        self.code = code
        _wrapped = State(initialValue: MarkdownCodeWrapStore.isWrapped(code))
    }

    private var em: CGFloat {
        MarkdownRenderStyle(theme: theme, scale: scale, fontFamily: family).em
    }

    private var body_: String {
        var s = code
        while s.hasSuffix("\n") { s.removeLast() }
        return s.isEmpty ? " " : s
    }

    var body: some View {
        let palette = MarkdownPalette.shared(theme)
        VStack(alignment: .leading, spacing: 0) {
            header(palette)
            Rectangle().fill(Color(palette.codeBorder)).frame(height: 1)
            content(palette)
        }
        .background(Color(palette.codeBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(palette.codeBorder), lineWidth: 1))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("markdown.code.block_a11y", language ?? L("markdown.code.code")))
    }

    private func header(_ palette: MarkdownPalette) -> some View {
        HStack(spacing: 2) {
            Text((language ?? "text").lowercased())
                .font(.system(size: 11, design: .monospaced))
                .tracking(0.44)
                .foregroundStyle(Color(palette.marker))
            Spacer(minLength: 8)
            toolButton(copied ? L("markdown.code.copied") : L("markdown.code.copy"), active: copied, palette: palette) {
                copy()
            }
            .help(L("markdown.code.copy_help"))
            toolButton(L("markdown.code.wrap"), active: wrapped, palette: palette) {
                wrapped.toggle()
                MarkdownCodeWrapStore.set(code, wrapped: wrapped)
            }
            .help(wrapped ? L("markdown.code.nowrap_help") : L("markdown.code.wrap_help"))
            .accessibilityAddTraits(wrapped ? .isSelected : [])
        }
        .padding(.leading, 1.0 * em)
        .padding(.trailing, 0.45 * em)
        .frame(height: max(26, 2.15 * 11 + 2))
    }

    private func toolButton(_ title: String, active: Bool, palette: MarkdownPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(active ? theme.primary : Color(palette.marker))
                .padding(.horizontal, 8)
                .frame(height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(hovering || active ? 1 : 0.55)
    }

    @ViewBuilder
    private func content(_ palette: MarkdownPalette) -> some View {
        let text = Text(highlighted(palette))
            .font(.system(size: 0.84 * em, design: .monospaced))
            .lineSpacing(0.84 * em * 0.42)
            .textSelection(.enabled)
            .padding(.horizontal, 1.1 * em)
            .padding(.top, 0.85 * em)
            .padding(.bottom, 0.95 * em)
        if wrapped {
            text.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal) {
                text.fixedSize(horizontal: true, vertical: false)
            }
            .scrollIndicators(.automatic)
            #if canImport(AppKit)
            // the vertical wheel and the edges go to the note (LUMI-197)
            .background(TableWheelRouter())
            #endif
        }
    }

    private func highlighted(_ palette: MarkdownPalette) -> AttributedString {
        let source = body_
        var attr = AttributedString(source)
        attr.foregroundColor = Color(palette.text)
        let ns = source as NSString
        for token in CodeHighlighter.tokens(source, language: language) {
            guard NSMaxRange(token.range) <= ns.length,
                  let r = Range(token.range, in: source),
                  let lo = AttributedString.Index(r.lowerBound, within: attr),
                  let hi = AttributedString.Index(r.upperBound, within: attr)
            else { continue }
            let (color, italic) = Self.color(token.kind, theme: theme, palette: palette)
            attr[lo..<hi].foregroundColor = color
            if italic { attr[lo..<hi].font = .system(size: 0.84 * em, design: .monospaced).italic() }
        }
        return attr
    }

    /// Token colours: the web's `.tok-*` rules (app.css).
    static func color(_ kind: CodeHighlighter.Kind, theme: ThemeTokens, palette: MarkdownPalette) -> (Color, Bool) {
        switch kind {
        case .keyword: return (theme.secondary, false)
        case .string: return (theme.accent, false)
        case .number: return (theme.warning, false)
        case .comment: return (Color(palette.marker), true)
        case .function: return (theme.info, false)
        case .type, .heading: return (theme.primary, false)
        case .property: return (Color(MarkdownPalette.mix(palette.info, palette.text, 0.7)), false)
        case .tag, .deleted: return (theme.error, false)
        case .punctuation: return (Color(palette.dim), false)
        case .inserted: return (theme.accent, false)
        }
    }

    private func copy() {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(body_, forType: .string)
        #else
        UIPasteboard.general.string = body_
        #endif
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            copied = false
        }
    }
}

/// Wrap toggles survive the hosted view being unmounted when it scrolls
/// away (and re-renders of the note).
@MainActor
enum MarkdownCodeWrapStore {
    private static var wrapped: Set<Int> = []
    static func isWrapped(_ code: String) -> Bool { wrapped.contains(code.hashValue) }
    static func set(_ code: String, wrapped on: Bool) {
        if on { wrapped.insert(code.hashValue) } else { wrapped.remove(code.hashValue) }
    }
}

// MARK: - Table

/// GFM table (`.md-table`): hairline frame and row rules, a tinted
/// header band, zebra rows, tabular numbers, horizontal scroll when the
/// columns don't fit.
struct MarkdownTableView: View {
    let table: MarkdownTable

    @Environment(\.theme) private var theme
    @Environment(\.markdownScale) private var scale
    @Environment(\.markdownFontFamily) private var family
    @Environment(\.markdownAttachmentWidth) private var width
    @Environment(\.openURL) private var openURL

    private var em: CGFloat {
        MarkdownRenderStyle(theme: theme, scale: scale, fontFamily: family).em
    }

    var body: some View {
        let palette = MarkdownPalette.shared(theme)
        let widths = TableLayout.columnWidths(for: table, available: width, em: em)
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { col, cell in
                        cellView(cell, col: col, header: true, palette: palette, widths: widths)
                    }
                }
                .background(Color(palette.tableHeader))
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    TableRule(color: Color(palette.rule))
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            cellView(cell, col: col, header: false, palette: palette, widths: widths)
                        }
                    }
                    .background(index % 2 == 1 ? Color(palette.tableZebra) : Color.clear)
                }
            }
            .frame(width: widths.reduce(0, +), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .scrollIndicators(.automatic)
        #if canImport(AppKit)
        .background(TableWheelRouter())
        #endif
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(palette.rule), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("markdown.table.a11y"))
    }

    private func alignment(_ col: Int) -> (Alignment, TextAlignment) {
        switch col < table.alignments.count ? table.alignments[col] : .none {
        case .right: return (.trailing, .trailing)
        case .center: return (.center, .center)
        default: return (.leading, .leading)
        }
    }

    private func cellView(_ cell: [InlineNode], col: Int, header: Bool, palette: MarkdownPalette, widths: [CGFloat]) -> some View {
        let (frameAlign, textAlign) = alignment(col)
        let size = 0.92 * em
        return TableCellText(cell: cell, theme: theme) { url in if let url { openURL(url) } }
            .font(.system(size: size, weight: header ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(header ? Color(palette.heading(1)) : theme.text)
            .multilineTextAlignment(textAlign)
            .lineSpacing(size * 0.25)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, TableLayout.cellPadding(size).h)
            .padding(.vertical, TableLayout.cellPadding(size).v)
            // Fill the row: zebra / header backgrounds span the tallest
            // cell, so short cells line up with wrapped neighbours (#13).
            .frame(width: col < widths.count ? widths[col] : nil, alignment: Alignment(horizontal: frameAlign.horizontal, vertical: .top))
            .frame(maxHeight: .infinity, alignment: .top)
            .textSelection(.enabled)
    }
}

/// A full-width hairline between table rows: one view spanning the grid,
/// so every column's border sits at the same height.
struct TableRule: View {
    let color: Color
    var body: some View {
        color.frame(height: 1).gridCellUnsizedAxes(.horizontal)
    }
}

/// Table width: the attachment width, or more when the columns need it
/// (a horizontal scroll). The grid always gets a concrete width so cells
/// wrap and the measured height is the drawn height (#13: a nil width
/// made each cell measure as one line, then wrap, and the box clipped
/// the header and the last rows).
enum TableLayout {
    static func contentWidth(columns: Int, available: CGFloat, em: CGFloat) -> CGFloat {
        let minColumn = 7 * em
        return max(max(1, available - 2), CGFloat(max(1, columns)) * minColumn)
    }

    /// Per-column widths by content (LUMI-206). `natural` is a column's
    /// widest cell on one line, `minimum` its longest unbreakable word
    /// (both with cell padding). Short columns (natural <= `shortCap`)
    /// keep their natural width and never wrap; the other columns share
    /// what is left, the longest-text column taking the surplus. When even
    /// the minimums do not fit, the grid is wider than `available` and the
    /// table scrolls horizontally.
    static func columnWidths(natural: [CGFloat], minimum: [CGFloat], available: CGFloat, shortCap: CGFloat) -> [CGFloat] {
        let n = natural.count
        guard n > 0 else { return [] }
        let avail = max(1, available)
        let nat = (0..<n).map { max(natural[$0], minimum[$0]) }
        if nat.reduce(0, +) <= avail {
            // Everything fits on one line: the widest column takes the slack.
            var w = nat
            if let widest = nat.indices.max(by: { nat[$0] < nat[$1] }) { w[widest] += avail - nat.reduce(0, +) }
            return w
        }
        var w = nat
        let flex = (0..<n).filter { nat[$0] > shortCap }
        guard !flex.isEmpty else { return w }
        let fixedSum = (0..<n).filter { !flex.contains($0) }.reduce(CGFloat(0)) { $0 + nat[$1] }
        let room = avail - fixedSum
        let minSum = flex.reduce(CGFloat(0)) { $0 + minimum[$1] }
        if room <= minSum {
            for i in flex { w[i] = minimum[i] }
            return w
        }
        // Distribute the room above the minimums by how much each column
        // would like to grow.
        let want = flex.reduce(CGFloat(0)) { $0 + (nat[$1] - minimum[$1]) }
        let spare = room - minSum
        for i in flex {
            w[i] = minimum[i] + (want > 0 ? spare * (nat[i] - minimum[i]) / want : 0)
        }
        return w
    }

    /// Widths for a rendered table, measured with the cell font.
    static func columnWidths(for table: MarkdownTable, available: CGFloat, em: CGFloat) -> [CGFloat] {
        let size = 0.92 * em
        let pad = 2 * cellPadding(size).h + 2
        let n = max(1, table.header.count)
        var natural = [CGFloat](repeating: 0, count: n)
        var minimum = [CGFloat](repeating: 0, count: n)
        func measure(_ cells: [[InlineNode]], bold: Bool) {
            #if canImport(AppKit)
            let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            #endif
            for (c, cell) in cells.enumerated() where c < n {
                let text = MarkdownParser.plainText(cell)
                #if canImport(AppKit)
                let attrs: [NSAttributedString.Key: Any] = [.font: font]
                let whole = (text as NSString).size(withAttributes: attrs).width
                var longest: CGFloat = 0
                for word in text.split(separator: " ") {
                    longest = max(longest, (String(word) as NSString).size(withAttributes: attrs).width)
                }
                #else
                let whole = CGFloat(text.count) * size * 0.56
                let longest = CGFloat(text.split(separator: " ").map(\.count).max() ?? 0) * size * 0.56
                #endif
                // Inline code and links run a little wider than the plain face.
                natural[c] = max(natural[c], whole * 1.06 + pad)
                minimum[c] = max(minimum[c], longest * 1.06 + pad)
            }
        }
        measure(table.header, bold: true)
        for row in table.rows { measure(row, bold: false) }
        return snapped(columnWidths(natural: natural, minimum: minimum, available: available - 2, shortCap: 14 * em))
    }

    /// Column widths on whole points, the running total rounded (so the
    /// sum moves by less than a point): every cell starts on the pixel
    /// grid. A fractional column origin put the cells' text, inline code
    /// and links between device pixels, which read blurrier than the
    /// paragraph text around the table (owner 2026-12-18).
    static func snapped(_ widths: [CGFloat]) -> [CGFloat] {
        var out: [CGFloat] = []
        out.reserveCapacity(widths.count)
        var acc: CGFloat = 0, placed: CGFloat = 0
        for w in widths {
            acc += w
            let edge = acc.rounded()
            out.append(edge - placed)
            placed = edge
        }
        return out
    }

    /// A cell's insets for a cell font size, on whole points (see `snapped`).
    static func cellPadding(_ size: CGFloat) -> (h: CGFloat, v: CGFloat) {
        ((0.95 * size).rounded(), (0.55 * size).rounded())
    }
}

// MARK: - Image zoom

/// Click-to-zoom for reader images. One shared model: the reader shows
/// the overlay, the app's key router closes it on any key.
@MainActor
@Observable
public final class MarkdownZoom {
    public static let shared = MarkdownZoom()

    public struct Item: Equatable {
        public var url: URL
        public var caption: String?
        /// The note the image is written in (a relative reference
        /// resolves from its folder).
        public var notePath: String?
        /// A remote image, as it was loaded: the zoom asks for nothing.
        var image: PlatformImage?

        public init(url: URL, caption: String? = nil, notePath: String? = nil) {
            self.url = url
            self.caption = caption
            self.notePath = notePath
        }

        /// A book attachment loads through the open book's source (disk,
        /// or the files API with the account token on a server book);
        /// anything else on this device (no source) by URL.
        @MainActor
        public var throughAttachments: Bool { isBookAttachment(url) && AttachmentCenter.shared.source != nil }
    }

    public var item: Item?

    public func present(_ url: URL, caption: String?, notePath: String? = nil) {
        item = Item(url: url, caption: caption, notePath: notePath)
    }
    func present(_ url: URL, caption: String?, notePath: String?, image: PlatformImage) {
        var item = Item(url: url, caption: caption, notePath: notePath)
        item.image = image
        self.item = item
    }

    public func dismiss() { item = nil }
}

/// Full-pane zoomed image over a dimmed backdrop; click or any key closes.
struct MarkdownZoomOverlay: View {
    let item: MarkdownZoom.Item
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                image
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                if let caption = item.caption {
                    Text(caption)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(32)
        }
        .contentShape(Rectangle())
        .onTapGesture { MarkdownZoom.shared.dismiss() }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { MarkdownZoom.shared.dismiss() }
        #if os(macOS)
        .onHover { inside in if inside { NSCursor.pointingHand.set() } }
        #endif
    }

    /// A server book's image is a relative reference the system cannot
    /// fetch (it needs the token): the same attachment path as the reader.
    @ViewBuilder
    private var image: some View {
        if let image = item.image {
            Image(platformImage: image).resizable().scaledToFit()
        } else if item.throughAttachments {
            AttachmentGate(url: item.url, alt: item.caption ?? "", image: true) { file, img in
                if let img {
                    Image(platformImage: img).resizable().scaledToFit()
                } else if let file {
                    AsyncImage(url: file) { phase in
                        if case let .success(image) = phase { image.resizable().scaledToFit() } else { ProgressView() }
                    }
                }
            }
            .environment(\.markdownEmbedHost, item.notePath)
        } else if !RemoteMedia.isRemote(item.url) {
            AsyncImage(url: item.url) { phase in
                if case let .success(image) = phase {
                    image.resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
        }
    }
}


/// A table cell's text. A cell with links follows them itself (LUMI-145):
/// the link runs are tagged and located by a text renderer, and a tap on
/// one opens it. A SwiftUI `Text` link under the cell gestures (the grid's
/// click-to-edit, the document's own click handling) never fired.
struct TableCellText: View {
    let attributed: AttributedString
    let hasLink: Bool
    /// The link under the tap, or nil for a tap elsewhere in the text.
    let onTap: (URL?) -> Void
    @State private var box: LinkRunBox

    init(cell: [InlineNode], theme: ThemeTokens, box: LinkRunBox = LinkRunBox(), onTap: @escaping (URL?) -> Void) {
        attributed = Self.gluingSeparators(InlineRenderer.render(cell, theme: theme))
        hasLink = InlineRenderer.containsLink(cell)
        self.onTap = onTap
        _box = State(initialValue: box)
    }

    /// A separator (`·`, `–`, `—`, `|`) never opens a line: the space
    /// before it becomes a no-break space, so it stays with the word
    /// before it, as the web wraps the same cell ("`Quadros/` · `Mapas/`").
    static func gluingSeparators(_ a: AttributedString) -> AttributedString {
        var out = a
        for sep in ["·", "–", "—", "|"] {
            while let r = out.range(of: " " + sep) {
                let space = r.lowerBound..<out.characters.index(after: r.lowerBound)
                let attrs = out[space].runs.first?.attributes ?? AttributeContainer()
                out.replaceSubrange(space, with: AttributedString("\u{00A0}", attributes: attrs))
            }
        }
        return out
    }

    var body: some View {
        if hasLink {
            LinkTrackingText.segmented(attributed)
                .textRenderer(LinkRunRecorder(box: box))
                .contentShape(Rectangle())
                .onTapGesture(count: 1, coordinateSpace: .local) { p in onTap(box.link(at: p)?.url) }
        } else {
            Text(attributed)
        }
    }
}
