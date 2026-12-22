import SwiftUI
import LumiKit

// MARK: - View switch (Reading | Live | Source, Board | Source, …)

/// Compact segmented switch with a sliding selection. The views come
/// from the note-view registry, so any kind that registers several views
/// (kanban Board ⇄ Source, canvas Canvas ⇄ Source) gets one for free.
public struct ViewSwitchControl: View {
    let views: [NoteViewMode]
    let selection: NoteViewMode
    let canEdit: Bool
    var compact = false
    let onSelect: (NoteViewMode) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotion) private var motion
    @Namespace private var pill
    @State private var hover: NoteViewMode?

    public init(views: [NoteViewMode], selection: NoteViewMode, canEdit: Bool, compact: Bool = false,
                onSelect: @escaping (NoteViewMode) -> Void) {
        self.views = views
        self.selection = selection
        self.canEdit = canEdit
        self.compact = compact
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(views, id: \.self) { view in
                let selected = view == selection
                let enabled = canEdit || !view.isEditing
                Button {
                    onSelect(view)
                } label: {
                    Text(view.label)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? theme.text : (enabled ? theme.textDim : theme.textDim.opacity(0.45)))
                        .padding(.horizontal, compact ? 7 : 10)
                        .frame(height: compact ? 18 : 22)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous)
                                    .fill(theme.background)
                                    .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: 1.5, y: 0.5)
                                    .overlay(RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            } else if hover == view, enabled {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.text.opacity(0.05))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .onHover { hover = $0 ? view : (hover == view ? nil : hover) }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: compact ? 7 : 8, style: .continuous).fill(theme.text.opacity(0.06)))
        .animation(motion ? LumiSpring.snappy.animation : nil, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("shell.notebar.view_a11y"))
    }
}

// MARK: - Pane header

/// Slim header of a secondary pane: folder / title, the view switch
/// (only when the note offers several views) and close.
public struct PaneHeaderBar: View {
    let title: String
    let folder: String
    let views: [NoteViewMode]
    let selection: NoteViewMode
    let canEdit: Bool
    let focused: Bool
    var badge: String?
    /// Kind glyph before the title (doc / board / canvas).
    var icon: String?
    /// The kind tone of `icon` (SPEC-CORES-TIPOS §6).
    var iconTone: String?
    /// tmux-style zoom: the pane fills the note area.
    var zoomed: Bool
    /// Zoom / unzoom (button, double-click); nil hides the button.
    var onZoom: (() -> Void)?
    /// A cross-book pane (SPEC-PARTE2 §3.1): the other book's name, shown
    /// as a chip so the note is never mistaken for one of the open book.
    var book: String?
    let onSelect: (NoteViewMode) -> Void
    let onClose: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.kindTones) private var kindTones
    @State private var hoverClose = false
    @State private var hoverZoom = false

    let history: PaneHistoryButtons?

    public init(title: String, folder: String, views: [NoteViewMode], selection: NoteViewMode, canEdit: Bool,
                focused: Bool, badge: String? = nil, icon: String? = nil, iconTone: String? = nil, zoomed: Bool = false, onZoom: (() -> Void)? = nil,
                book: String? = nil, history: PaneHistoryButtons? = nil,
                onSelect: @escaping (NoteViewMode) -> Void, onClose: @escaping () -> Void) {
        self.history = history
        self.book = book
        self.title = title
        self.folder = folder
        self.views = views
        self.selection = selection
        self.canEdit = canEdit
        self.focused = focused
        self.badge = badge
        self.icon = icon
        self.iconTone = iconTone
        self.zoomed = zoomed
        self.onZoom = onZoom
        self.onSelect = onSelect
        self.onClose = onClose
    }

    public var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(focused ? theme.primary : theme.textDim.opacity(0.35))
                .frame(width: 5, height: 5)
            if let book {
                PaneBookChip(name: book)
                    .transition(.scale(scale: 0.85, anchor: .leading).combined(with: .opacity))
            }
            if !folder.isEmpty {
                Text(folder.split(separator: "/").joined(separator: " / ") + " /")
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .layoutPriority(-1)
            }
            if let history { PaneHistoryControl(history: history) }
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: iconTone.map { KindStyle.split($0).strong } == true ? .bold : .regular))
                    .foregroundStyle(iconTone.map { $0 == "ink" || !kindTones ? theme.textDim : theme.toneIcon($0) } ?? theme.textDim)
            }
            Text(title)
                .font(ShellFont.chromeBold)
                .foregroundStyle(focused ? theme.text : theme.textDim)
                .lineLimit(1)
                .truncationMode(.tail)
            if zoomed { ZoomBadge() }
            if let badge {
                Text(badge)
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 6)
            if views.count > 1 {
                ViewSwitchControl(views: views, selection: selection, canEdit: canEdit, compact: true, onSelect: onSelect)
            }
            if let onZoom {
                PaneZoomButton(zoomed: zoomed, action: onZoom)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hoverClose ? theme.text : theme.textDim)
                    .frame(width: 20, height: 18)
                    .background(RoundedRectangle(cornerRadius: 4).fill(hoverClose ? theme.text.opacity(0.08) : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
            .help(L("panes.close_help"))
            .accessibilityLabel(L("panes.close_a11y"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: ShellMetrics.paneHeaderHeight)
        .background(focused ? theme.text.opacity(theme.isDark ? 0.035 : 0.025) : Color.clear)
        .overlay(alignment: .bottom) { Hairline() }
        // Double-click the header: zoom (buttons inside keep their clicks).
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onZoom?() }
    }
}

/// The other book's chip on a cross-book pane (SPEC-PARTE2 §3.1): book
/// glyph + name in an accent hairline capsule.
public struct PaneBookChip: View {
    let name: String
    @Environment(\.theme) private var theme
    public init(name: String) { self.name = name }

    /// The name, cut at 22 characters (the full one is in the tooltip).
    static func short(_ name: String) -> String {
        name.count > 22 ? String(name.prefix(21)).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "book.closed")
                .font(.system(size: 8.5, weight: .semibold))
            Text(Self.short(name))
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(theme.primary)
        .padding(.horizontal, 6)
        .frame(height: 16)
        .fixedSize()
        .background(Capsule().fill(theme.primary.opacity(0.08)))
        .overlay(Capsule().strokeBorder(theme.primary.opacity(0.55), lineWidth: 0.75))
        .help(L("panes.cross_book_help", name))
        .accessibilityLabel(L("panes.cross_book_a11y", name))
    }
}

/// "zoomed" pill (pane header, note bar, status line).
public struct ZoomBadge: View {
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 8, weight: .bold))
            Text(L("panes.zoomed"))
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(theme.primary)
        .padding(.horizontal, 6)
        .frame(height: 16)
        .background(Capsule().fill(theme.primary.opacity(0.14)))
        .fixedSize()
        .accessibilityLabel(L("panes.zoomed_a11y"))
    }
}

/// Zoom / unzoom button (⌃w z).
public struct PaneZoomButton: View {
    let zoomed: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hover = false

    public init(zoomed: Bool, action: @escaping () -> Void) {
        self.zoomed = zoomed
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(zoomed ? theme.primary : (hover ? theme.text : theme.textDim))
                .frame(width: 20, height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(zoomed ? theme.primary.opacity(0.12) : (hover ? theme.text.opacity(0.08) : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(zoomed ? L("panes.unzoom_help") : L("panes.zoom_help"))
        .accessibilityLabel(zoomed ? L("panes.unzoom_a11y") : L("panes.zoom_a11y"))
    }
}

/// Where a dragged note will land on a pane: the half it will take
/// (edges) or the whole pane (centre), with a caption.
public struct PaneDropHighlight: View {
    let zone: PaneDropZone
    @Environment(\.theme) private var theme

    public init(zone: PaneDropZone) { self.zone = zone }

    public var body: some View {
        GeometryReader { geo in
            let r = zone.highlight
            let rect = CGRect(x: r.x * geo.size.width, y: r.y * geo.size.height,
                              width: r.width * geo.size.width, height: r.height * geo.size.height).insetBy(dx: 4, dy: 4)
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.primary.opacity(0.14))
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.primary.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: zone == .center ? [6, 4] : []))
                Label(zone.label, systemImage: Self.symbol(zone))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(theme.background.opacity(0.92)))
            }
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    public static func symbol(_ zone: PaneDropZone) -> String {
        switch zone {
        case .left: return "rectangle.lefthalf.inset.filled"
        case .right: return "rectangle.righthalf.inset.filled"
        case .top: return "rectangle.tophalf.inset.filled"
        case .bottom: return "rectangle.bottomhalf.inset.filled"
        case .center: return "rectangle.inset.filled"
        }
    }
}

/// Inline row actions in the explorer (hovered / selected note): Open,
/// Open right, Open below.
public struct ExplorerRowActions: View {
    let onOpen: () -> Void
    let onRight: () -> Void
    let onBelow: () -> Void
    @Environment(\.theme) private var theme

    public init(onOpen: @escaping () -> Void, onRight: @escaping () -> Void, onBelow: @escaping () -> Void) {
        self.onOpen = onOpen
        self.onRight = onRight
        self.onBelow = onBelow
    }

    public static var items: [(symbol: String, help: String)] { [
        ("arrow.up.right.square", L("explorer.row.open")),
        ("rectangle.righthalf.inset.filled", L("explorer.row.right")),
        ("rectangle.bottomhalf.inset.filled", L("explorer.row.below")),
    ] }

    public var body: some View {
        HStack(spacing: 2) {
            RowActionButton(symbol: Self.items[0].symbol, help: Self.items[0].help, action: onOpen)
            RowActionButton(symbol: Self.items[1].symbol, help: Self.items[1].help, action: onRight)
            RowActionButton(symbol: Self.items[2].symbol, help: Self.items[2].help, action: onBelow)
        }
        .padding(.horizontal, 3)
        .frame(height: ShellMetrics.rowHeight - 4)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(theme.overlayBackground.opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
    }
}

struct RowActionButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5))
                .foregroundStyle(hover ? theme.primary : theme.textDim)
                .frame(width: 22, height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(hover ? theme.primary.opacity(0.12) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Explorer row

/// One explorer row (yazi look): icon, name, folder count, cursor bar.
/// Shared by the full-screen explorer and the floating one.
public struct ExplorerRowLabel: View, Equatable {
    let name: String
    let isFolder: Bool
    let count: Int
    let isCursor: Bool
    let active: Bool
    let isOpen: Bool
    let hidden: Bool
    var icon: String?
    /// The kind tone of the icon (SPEC-CORES-TIPOS §6); nil = untoned.
    var tone: String?
    @Environment(\.theme) private var theme
    @Environment(\.kindTones) private var kindTones
    @Environment(\.lumiSlab) private var slab
    @Environment(\.lumiDensity) private var density

    public init(name: String, isFolder: Bool, count: Int, isCursor: Bool, active: Bool, isOpen: Bool, hidden: Bool,
                icon: String? = nil, tone: String? = nil) {
        self.icon = icon
        self.tone = tone
        self.name = name
        self.isFolder = isFolder
        self.count = count
        self.isCursor = isCursor
        self.active = active
        self.isOpen = isOpen
        self.hidden = hidden
    }

    /// Rows whose inputs did not change skip their body when the cursor
    /// moves (`.equatable()`): only the two rows that change redraw.
    nonisolated public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.isFolder == b.isFolder && a.count == b.count && a.isCursor == b.isCursor
            && a.active == b.active && a.isOpen == b.isOpen && a.hidden == b.hidden && a.icon == b.icon
            && a.tone == b.tone
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon ?? (isFolder ? "folder" : "doc.text"))
                .font(.system(size: 10.5, weight: tone.map { KindStyle.split($0).strong } == true ? .bold : .regular))
                .foregroundStyle(iconColor)
                .frame(width: 14)
                // a restricted folder's lock says so (SPEC-ENTERPRISE §8)
                .accessibilityLabel(isFolder && icon == RestrictedFolders.lockSymbol ? L("explorer.restricted") : "")
                .accessibilityHidden(!(isFolder && icon == RestrictedFolders.lockSymbol))
            Text(name)
                .font(.system(size: density.rowFont - 0.5, weight: isFolder ? .medium : .regular, design: .monospaced))
                .foregroundStyle(nameColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if isFolder, count > 0 || icon == nil {
                Text("\(count)")
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .frame(height: density.rowHeight)
        .background(alignment: .leading) {
            if isCursor {
                // The cursor slab: one per column, travelling between rows
                // on the glide spring (matched geometry) when the column
                // provides a namespace.
                cursorSlab
            }
        }
    }

    /// Only the icon is toned; an untoned (ink) icon keeps the quiet
    /// row ink, lit by the cursor.
    private var iconColor: Color {
        if let tone, kindTones, tone != "ink" { return theme.toneIcon(tone) }
        if isCursor && active { return theme.primary }
        return isFolder && tone == nil ? theme.secondary.opacity(0.9) : theme.ramp.ink3
    }

    @ViewBuilder
    private var cursorSlab: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        let body = ZStack(alignment: .leading) {
            shape.fill(active ? theme.selectionRow : theme.text.opacity(0.06))
            if active {
                Capsule().fill(theme.primary).frame(width: 2.5).padding(.vertical, 4)
                    .shadow(color: theme.ramp.accentGlow, radius: 4)
            }
        }
        .padding(.horizontal, 3)
        if let slab {
            body.matchedGeometryEffect(id: "slab", in: slab)
        } else {
            body
        }
    }

    private var nameColor: Color {
        if isOpen { return theme.primary }
        let base = isFolder ? theme.ramp.ink1 : theme.ramp.ink2
        return hidden ? base.opacity(0.55) : base
    }
}

// MARK: - Floating panel (floating explorer)

/// Centred overlay (about 80% × 80%) on a scrim: the floating explorer's
/// frame (SPEC-PARTE2 §2). A click on the scrim dismisses. The host adds
/// the scale / fade transition (instant under Reduce Motion).
public struct FloatingPanel<Content: View, Footer: View>: View {
    let title: String
    let path: String
    let hints: [(String, String)]
    /// Narrow window: a full-height sheet instead of the centred card.
    var compact = false
    /// Where the panel grows from (its trigger).
    var origin: UnitPoint = .top
    /// The header icon: the level (shelf, server, book).
    var icon: String = "folder"
    let onDismiss: () -> Void
    let content: Content
    let footer: Footer
    @Environment(\.theme) private var theme

    public init(title: String, path: String, hints: [(String, String)], compact: Bool = false, origin: UnitPoint = .top,
                icon: String = "folder", onDismiss: @escaping () -> Void,
                @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.compact = compact
        self.origin = origin
        self.icon = icon
        self.title = title
        self.path = path
        self.hints = hints
        self.onDismiss = onDismiss
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                // Scrim: a tint plus a radial vignette, no blur (§3).
                ZStack {
                    Color.black.opacity(theme.isDark ? 0.30 : 0.08)
                    RadialGradient(colors: [.clear, .black.opacity(theme.isDark ? 0.28 : 0.10)], center: .center,
                                   startRadius: min(geo.size.width, geo.size.height) * 0.3, endRadius: max(geo.size.width, geo.size.height) * 0.75)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
                .lumiEnter(MotionFrom(opacity: 0), spring: .soft)
                if compact {
                    panel
                        .frame(width: geo.size.width - 12, height: geo.size.height - 8)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .lumiEnter(MotionFrom(y: 40, opacity: 0, anchor: .bottom), spring: .bouncy)
                } else {
                    // Uses more of the window (space pass): 90% × 88%.
                    panel
                        .frame(width: max(360, geo.size.width * 0.9), height: max(260, geo.size.height * 0.88))
                        .lumiEnter(.overlay(from: origin), spring: .bouncy)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.primary)
                    .contentTransition(.symbolEffect(.replace))
                Text(title)
                    .font(ShellFont.chromeBold)
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Text(path)
                    .font(ShellFont.chrome)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 8)
                ForEach(Array(hints.enumerated()), id: \.offset) { _, h in
                    HStack(spacing: 4) {
                        KeyCap(h.0)
                        Text(h.1).font(ShellFont.small).foregroundStyle(theme.textDim)
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .overlay(alignment: .bottom) { Hairline() }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .lumiGlass(theme: theme, radius: LumiRadius.xl)
        .contentShape(Rectangle())
        .onTapGesture {} // clicks inside never reach the scrim
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("explorer.floating_a11y"))
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: - Hover card

/// The hover link preview card (SPEC-PARTE2 §4, DESIGN 1202): theme
/// surface, hairline border, radius 10, compact prose. A header with the
/// note's title, its path as a breadcrumb and two quiet actions ("abrir",
/// "abrir ao lado"), then the note (or the linked section) — scrollable,
/// its links clickable. External links get a URL card (no fetch).
public struct HoverCardView: View {
    public enum Kind {
        case note(title: String, folder: String, updated: String, body: String?, truncated: Bool, error: String?)
        case missing(path: String)
        case external(LinkRouting.URLCard, href: String)
    }

    let kind: Kind
    let keyboard: Bool
    let scale: Double
    let fontFamily: MarkdownFontFamily
    let onOpen: () -> Void
    let onSplit: (() -> Void)?
    let onClose: () -> Void
    var onScrollView: ((MarkdownPlatformScrollView) -> Void)?
    /// A link clicked inside the card. True = handled in-app.
    public var onLink: ((URL) -> Bool)?
    /// Test seam: render the excerpt with another view (offscreen PNGs).
    var excerptOverride: ((String) -> AnyView)?
    /// A canvas / board target: drawn as a mini canvas / board instead of
    /// its raw text.
    public var structured: StructuredMini?
    /// A quiet warning about the link itself (CONTRACT links §1: an
    /// ambiguous wikilink — the card names the note it picked).
    public var notice: String?
    /// "Converter em link markdown" for the hovered wikilink (§3).
    public var onConvert: (() -> Void)?
    /// The target's kind icon and tone (SPEC-CORES-TIPOS §6).
    public var kindIcon: (icon: LumiIcon, tone: String)?
    @Environment(\.theme) private var theme

    public static let size = HoverPreview.cardSize

    public init(kind: Kind, keyboard: Bool, scale: Double = 1, fontFamily: MarkdownFontFamily = .system,
                onOpen: @escaping () -> Void, onSplit: (() -> Void)?, onClose: @escaping () -> Void,
                onScrollView: ((MarkdownPlatformScrollView) -> Void)? = nil) {
        self.kind = kind
        self.keyboard = keyboard
        self.scale = scale
        self.fontFamily = fontFamily
        self.onOpen = onOpen
        self.onSplit = onSplit
        self.onClose = onClose
        self.onScrollView = onScrollView
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.top, 10)
                .padding(.bottom, 8)
            if notice != nil || onConvert != nil { noticeRow }
            Hairline()
            content
            if keyboard { keyHints }
        }
        .frame(width: Self.size.width)
        .frame(maxHeight: isNote ? Self.size.height : nil)
        .background(ElevatedSurface(radius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.text.opacity(0.10), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("links.hover.a11y"))
    }

    private var isNote: Bool {
        if case .note = kind { return true }
        return false
    }

    /// `a/b/c` → `a › b › c`; the root reads "livro".
    static func breadcrumb(_ folder: String) -> String {
        let parts = folder.split(separator: "/").map(String.init)
        return parts.isEmpty ? L("links.hover.root") : parts.joined(separator: " › ")
    }

    @ViewBuilder
    private var header: some View {
        switch kind {
        case let .note(title, folder, updated, _, _, _):
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        // Per-type icon (SPEC-NAVEGACAO §6).
                        if let structured {
                            Image(systemName: structured.kind.symbol)
                                .font(.system(size: 11))
                                .foregroundStyle(theme.textDim)
                                .accessibilityHidden(true)
                        } else {
                            KindIconView(kindIcon?.icon ?? .note, tone: kindIcon?.tone, size: 11, ink: theme.textDim)
                        }
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                    }
                    HStack(spacing: 5) {
                        Text(Self.breadcrumb(folder))
                            .lineLimit(1)
                            .truncationMode(.head)
                        if !updated.isEmpty {
                            Text("·").opacity(0.5)
                            Text(updated).lineLimit(1)
                        }
                    }
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
                }
                Spacer(minLength: 6)
                quiet("abrir", keys: keyboard ? "⏎" : nil, action: onOpen)
                if let onSplit { quiet("abrir ao lado", keys: keyboard ? "⌃w f" : nil, action: onSplit) }
            }
        case let .missing(path):
            VStack(alignment: .leading, spacing: 2) {
                Text(NoteTree.stem(path))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textDim)
                Text(L("explorer.empty.in_folder", path))
                    .font(ShellFont.small)
                    .foregroundStyle(theme.toneText("warning"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case let .external(card, _):
            HStack(spacing: 10) {
                Image(systemName: card.mail ? "envelope" : (card.secure ? "lock" : "globe"))
                    .font(.system(size: 13))
                    .foregroundStyle(card.secure || card.mail ? theme.info : theme.warning)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.host)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    if !card.path.isEmpty {
                        Text(card.path)
                            .font(ShellFont.small)
                            .foregroundStyle(theme.textDim)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 6)
                quiet(card.mail ? "escrever" : "abrir no navegador", keys: keyboard ? "⏎" : nil, action: onOpen)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case let .note(title, _, _, body, truncated, error):
            if let structured {
                StructuredMiniView(structured)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let body {
                VStack(spacing: 0) {
                    Group {
                        if let excerptOverride {
                            excerptOverride(body)
                        } else {
                            MarkdownReader(title: title, text: body, scale: 0.82 * scale, fontFamily: fontFamily,
                                           readingWidth: Self.size.width - 28, onInAppLink: onLink, showsHeader: false)
                                .environment(\.markdownLite, true)
                                .environment(\.markdownScrollViewSink, onScrollView.map { f in MarkdownScrollViewSink { f($0) } })
                        }
                    }
                    .frame(maxHeight: .infinity)
                    if truncated {
                        Text("…")
                            .font(ShellFont.small)
                            .foregroundStyle(theme.textDim)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 4)
                    }
                }
            } else if let error {
                Text(error)
                    .font(ShellFont.chrome)
                    .foregroundStyle(theme.textDim)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("explorer.loading")).font(ShellFont.chrome).foregroundStyle(theme.textDim)
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            }
        case .missing:
            Text(L("explorer.unresolved.follow"))
                .font(ShellFont.small)
                .foregroundStyle(theme.textDim)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        case let .external(_, href):
            Text(href)
                .font(ShellFont.small)
                .foregroundStyle(theme.textDim)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The link's notice (ambiguous wikilink) and the convert action.
    private var noticeRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let notice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.warning)
                    Text(notice)
                        .font(ShellFont.small)
                        .foregroundStyle(theme.textDim)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let onConvert {
                quiet("converter em link markdown", keys: nil, action: onConvert)
                    .padding(.leading, notice == nil ? -7 : 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
    }

    /// Keyboard card (`K`): the keys, one quiet line.
    private var keyHints: some View {
        HStack(spacing: 10) {
            if isNote { hint("j k", "rolar") }
            Spacer(minLength: 6)
            hint("esc", "fechar")
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .overlay(alignment: .top) { Hairline() }
    }

    private func hint(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            KeyCap(keys)
            Text(label).font(ShellFont.small).foregroundStyle(theme.textDim)
        }
    }

    /// A quiet text action (no fill until hovered).
    private func quiet(_ label: String, keys: String?, action: @escaping () -> Void) -> some View {
        QuietCardButton(label: label, keys: keys, action: action)
    }
}

private struct QuietCardButton: View {
    let label: String
    let keys: String?
    let action: () -> Void
    @State private var hover = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 11.5, weight: .medium))
                if let keys { Text(keys).font(ShellFont.small).opacity(0.65) }
            }
            .foregroundStyle(hover ? theme.primary : theme.textDim)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.text.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(label)
    }
}


/// The pane header's ‹ › (SPEC-NAVEGACAO §1.4): dim at an edge, the same
/// verbs as Ctrl-o / Ctrl-i.
public struct PaneHistoryButtons {
    public var canBack: Bool
    public var canForward: Bool
    public var back: () -> Void
    public var forward: () -> Void

    public init(canBack: Bool, canForward: Bool, back: @escaping () -> Void, forward: @escaping () -> Void) {
        self.canBack = canBack
        self.canForward = canForward
        self.back = back
        self.forward = forward
    }
}

struct PaneHistoryControl: View {
    let history: PaneHistoryButtons
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            step("chevron.left", on: history.canBack, help: L("nav.back"), action: history.back)
            step("chevron.right", on: history.canForward, help: L("nav.forward"), action: history.forward)
        }
    }

    private func step(_ symbol: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(on ? theme.textDim : theme.textDim.opacity(0.3))
                .frame(width: 16, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
