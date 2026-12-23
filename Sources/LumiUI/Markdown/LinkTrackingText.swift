import SwiftUI
import Foundation
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

// Links in SwiftUI prose that a host follows itself (batch 2026-12-02
// follow-up #1: Kanban cards and canvas text nodes). A SwiftUI `Text`
// opens `.link` runs through `openURL` and reports no hover, and the
// board / canvas gestures sit on top of it. With a tracking hook in the
// environment, paragraphs with links render through `LinkTrackingText`:
// link runs are tagged with a `TextAttribute`, a `TextRenderer` records
// where each lands, and a continuous hover reports the link under the
// pointer (with its rect, for the hover card). The host follows the
// hovered link on a click, so the runs carry no `.link` (no double open).

public extension EnvironmentValues {
    /// Set by hosts that follow links in SwiftUI prose themselves:
    /// called with the link under the pointer (and its rect in global /
    /// window-content coordinates), nil when it leaves.
    @Entry var markdownTrackedLinkHover: MarkdownLinkHover? = nil
}

/// A link run inside a tracked `Text`.
struct LinkMark: TextAttribute {
    let url: URL
}

/// Where the last draw put each link run (local coordinates). Written
/// from the renderer, read from hover callbacks.
final class LinkRunBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _runs: [(url: URL, rect: CGRect)] = []
    /// The link the pointer is on (the hook is called on changes only).
    var current: URL?

    var runs: [(url: URL, rect: CGRect)] {
        get { lock.lock(); defer { lock.unlock() }; return _runs }
        set { lock.lock(); _runs = newValue; lock.unlock() }
    }

    /// The link at `p`, and the union of its runs on that line.
    func link(at p: CGPoint) -> (url: URL, rect: CGRect)? {
        guard let hit = runs.first(where: { $0.rect.insetBy(dx: -1, dy: -1).contains(p) }) else { return nil }
        let rect = runs.filter { $0.url == hit.url && abs($0.rect.midY - hit.rect.midY) < 2 }
            .reduce(hit.rect) { $0.union($1.rect) }
        return (hit.url, rect)
    }
}

/// Draws the text as is and records the link runs' bounds.
struct LinkRunRecorder: TextRenderer {
    let box: LinkRunBox

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var found: [(url: URL, rect: CGRect)] = []
        for line in layout {
            for run in line {
                if let mark = run[LinkMark.self] { found.append((mark.url, run.typographicBounds.rect)) }
            }
            ctx.draw(line)
        }
        box.runs = found
    }
}

/// A paragraph / heading `Text` whose links report hover (see the file
/// comment). The caller applies font, colour and layout modifiers.
struct LinkTrackingText: View {
    let attributed: AttributedString
    let hover: MarkdownLinkHover
    /// Site icon before external links (nil: none).
    var iconSide: CGFloat? = nil
    var iconTint: Color = .secondary
    @State private var box: LinkRunBox
    @State private var global: CGRect = .zero
    @State private var local: CGSize = .zero
    /// The pointer is on a link: only then do the click / drag below take
    /// the press (elsewhere the host's own taps keep working).
    @State private var onLink = false
    /// The press a link drag already started from (one session per press).
    @State private var dragFrom: CGPoint?
    @Environment(\.markdownTrackedLinkOpen) private var open
    @Environment(\.markdownLinkDrag) private var linkDrag
    @Environment(\.markdownSiteIcons) private var siteIcons

    init(attributed: AttributedString, hover: MarkdownLinkHover, iconSide: CGFloat? = nil, iconTint: Color = .secondary,
         box: LinkRunBox = LinkRunBox()) {
        self.attributed = attributed
        self.hover = hover
        self.iconSide = iconSide
        self.iconTint = iconTint
        _box = State(initialValue: box)
    }

    /// The text as concatenated pieces, link runs tagged (their `.link`
    /// dropped: the host follows them; colour and underline stay).
    static func segmented(_ attributed: AttributedString) -> Text {
        var out = Text(verbatim: "")
        for run in attributed.runs {
            var piece = AttributedString(attributed[run.range])
            if let url = run.link {
                piece.link = nil
                out = Text("\(out)\(Text(piece).customAttribute(LinkMark(url: url)))")
            } else {
                out = Text("\(out)\(Text(piece))")
            }
        }
        return out
    }

    /// `segmented`, with a site icon before each external link.
    @MainActor
    static func segmented(_ attributed: AttributedString, iconSide: CGFloat?, iconTint: Color, siteIcons: Bool = true) -> Text {
        guard let iconSide, LinkFavicon.hasExternal(attributed) else { return segmented(attributed) }
        return LinkFavicon.compose(attributed, side: iconSide, dim: iconTint, siteIcons: siteIcons) { piece, url in
            var p = piece
            guard let url else { return Text(p) }
            p.link = nil
            return Text(p).customAttribute(LinkMark(url: url))
        }
    }

    var body: some View {
        Self.segmented(attributed, iconSide: iconSide, iconTint: iconTint, siteIcons: siteIcons)
            .textRenderer(LinkRunRecorder(box: box))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { global = $0 }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { local = $0 }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(p):
                    if let hit = box.link(at: p) {
                        guard box.current != hit.url else { return }
                        box.current = hit.url
                        if !onLink { onLink = true }
                        setCursor(link: true)
                        _ = hover.handle(hit.url, toGlobal(hit.rect))
                    } else {
                        leave()
                    }
                case .ended:
                    leave()
                }
            }
            // A click on a link follows it (hosts that set an opener).
            .gesture(SpatialTapGesture().onEnded { v in
                if let hit = box.link(at: v.location) { _ = open?(hit.url) }
            }, including: onLink && open != nil ? .all : .subviews)
            // A drag from a note link is a lumi link drag (SPEC-NAVEGACAO §5.6).
            .simultaneousGesture(DragGesture(minimumDistance: LinkDragPayload.threshold).onChanged { v in
                beginDrag(at: v.startLocation)
            }, including: onLink && linkDrag != nil ? .all : .subviews)
            .onDisappear { leave() }
    }

    private func beginDrag(at start: CGPoint) {
        guard dragFrom != start, let linkDrag, let hit = box.link(at: start), let path = linkDrag.path(hit.url) else { return }
        dragFrom = start
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        LinkDragSession.begin(path: path, title: NoteTree.stem(path), detached: { linkDrag.detached($0) })
        #endif
    }

    private func leave() {
        if onLink { onLink = false }
        guard box.current != nil else { return }
        box.current = nil
        setCursor(link: false)
        _ = hover.handle(nil, .zero)
    }

    /// A local rect in global (window-content) coordinates; the view may
    /// be scaled (canvas zoom).
    private func toGlobal(_ r: CGRect) -> CGRect {
        let sx = local.width > 0 ? global.width / local.width : 1
        let sy = local.height > 0 ? global.height / local.height : 1
        return CGRect(x: global.minX + r.minX * sx, y: global.minY + r.minY * sy, width: r.width * sx, height: r.height * sy)
    }

    private func setCursor(link: Bool) {
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        (link ? NSCursor.pointingHand : NSCursor.arrow).set()
        #endif
    }
}
