import SwiftUI
import LumiKit
import LumiUI

/// Places the hover card next to its link (below it, or above when there
/// is no room; `HoverPreview.place`) and brings it in with a short fade +
/// scale on the popover spring (instant under Reduce Motion). The card
/// stays while the pointer is on the link or the card; leaving both
/// starts the 300 ms grace, and the gap / safe triangle between them
/// does not count as leaving (DESIGN 1202).
struct HoverCardOverlay: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        GeometryReader { geo in
            if let card = appState.hoverCard {
                let size = CGSize(width: HoverCardView.size.width, height: card.isNote ? HoverCardView.size.height : 150)
                let frame = HoverPreview.place(anchor: card.anchor, size: size, container: geo.size)
                let anchorPoint = UnitPoint(x: max(0, min(1, (card.anchor.midX - frame.minX) / size.width)),
                                            y: frame.minY >= card.anchor.maxY ? 0 : 1)
                Self.card(HoverCardView(
                    kind: card.kind(appState),
                    keyboard: card.keyboard,
                    scale: appState.preferences.readingScale,
                    fontFamily: appState.preferences.readingFontFamily.markdownFamily,
                    onOpen: { appState.hoverOpen(.current) },
                    onSplit: card.isNote ? { appState.hoverOpen(.vsplit) } : nil,
                    onClose: { appState.closeHoverCard() },
                    onScrollView: { appState.hoverCardScrollView($0) }
                ), structured: card.structured, onLink: { appState.hoverCardLink($0) },
                   notice: card.notice, onConvert: card.source.flatMap { appState.hoverConvertAction($0) },
                   kindIcon: card.notePath.map { appState.pathStyle($0) })
                .environment(\.markdownEmbedHost, card.notePath)
                .environment(\.markdownSiteIcons, !appState.isCrossBook(card.fromLeaf))
                .onHover { inside in
                    guard !card.keyboard else { return }
                    if inside { appState.hoverIntentStore?.cardEnter() } else { appState.hoverIntentStore?.cardLeave() }
                }
                .offset(x: frame.minX, y: frame.minY)
                .id(card.id)
                // No exit fade: a replaced card is gone in the frame its
                // successor appears, so two cards never show (§4.1).
                .transition(appState.transition(.asymmetric(
                    insertion: .scale(scale: 0.96, anchor: anchorPoint).combined(with: .opacity),
                    removal: .identity)))
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { appState.hoverShellSize = $0 }
        // Navigation, pane / view / book change and other layers close
        // the card at once (§4.1 rules 2 and 9).
        .onChange(of: appState.hoverCloseSignature) { _, _ in
            if appState.hoverCard != nil || appState.hoverIntentStore?.state != .idle { appState.closeHoverCard(restoreFocus: false) }
        }
        #if canImport(AppKit)
        // Window blur / app deactivation (rule 7).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            appState.closeHoverCard(restoreFocus: false)
        }
        #endif
        .animation(appState.animation(.fast), value: appState.hoverCard?.id)
    }

    static func card(_ v: HoverCardView, structured: StructuredMini?, onLink: ((URL) -> Bool)? = nil,
                     notice: String? = nil, onConvert: (() -> Void)? = nil,
                     kindIcon: (icon: LumiIcon, tone: String)? = nil) -> HoverCardView {
        var v = v
        v.kindIcon = kindIcon
        v.structured = structured
        v.onLink = onLink
        v.notice = notice
        v.onConvert = onConvert
        return v
    }
}

extension HoverCardState {
    /// The hovered note's path (`![[#x]]` in its body resolves to it).
    var notePath: String? {
        if case let .note(n, _) = target { return n.path.isEmpty ? n.id : n.path }
        return nil
    }

    var isNote: Bool {
        if case .note = target { return true }
        return false
    }

    @MainActor
    func kind(_ appState: AppState) -> HoverCardView.Kind {
        switch target {
        case let .note(n, _):
            let path = n.path.isEmpty ? n.id : n.path
            let title = n.title.isEmpty ? NoteTree.stem(path) : n.title
            return .note(title: title, folder: NoteTree.dirOf(path), updated: HoverPreview.updatedLabel(n.updatedAt),
                         body: body, truncated: truncated, error: error)
        case let .missing(p):
            return .missing(path: p)
        case let .external(u):
            if let card = LinkRouting.urlCard(u) { return .external(card, href: u) }
            return .missing(path: u)
        }
    }
}
