import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

/// The floating rounded side panel of a card / issue (SPEC-NAVEGACAO §4):
/// 12 pt radius, docked left or right, properties header and the body.
/// It floats over the board (narrow: a bottom sheet) and slides in unless
/// Reduce Motion is on. Keys go through the view model, never here.
struct P2PanelOverlay: View {
    @Bindable var model: P2ViewModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        GeometryReader { geo in
            let placement = PanelLayout.placement(windowWidth: Double(geo.size.width))
            let isSheet = placement == .bottomSheet
            let width: CGFloat? = { if case let .side(w) = placement { return CGFloat(w) }; return nil }()
            ZStack {
                if model.panelOpen, model.panelRow != nil {
                    let full = model.panelZoomed
                    panel(model.panelRow!)
                        .lumiShake(trigger: model.refusal.panel)
                        // full screen (§11): the panel grows to the window
                        .frame(width: full ? geo.size.width - 20 : (isSheet ? nil : width),
                               height: full ? geo.size.height - 20 - 26 : (isSheet ? geo.size.height * 0.5 : nil))
                        .frame(maxWidth: isSheet ? .infinity : nil,
                               maxHeight: .infinity,
                               alignment: isSheet ? .bottom : .center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: full ? .top : isSheet ? .bottom : (model.panelDock == .left ? .leading : .trailing))
                        .padding(10)
                        .transition(motion.transition(.asymmetric(
                            insertion: .move(edge: isSheet ? .bottom : (model.panelDock == .left ? .leading : .trailing)).combined(with: .opacity),
                            removal: .move(edge: isSheet ? .bottom : (model.panelDock == .left ? .leading : .trailing)).combined(with: .opacity)
                                .animation(motion.exit ?? .default))))
                }
            }
            // a narrow pane docks the panel at the bottom (§3.2 `dock: bottom`)
            .onChange(of: isSheet, initial: true) { _, sheet in if model.panelSheet != sheet { model.panelSheet = sheet } }
            // the panel slides on glide (§13), the board insets on the same spring
            .animation(model.panelOpen ? motion.animation(.glide) : motion.exit, value: model.panelOpen)
            .animation(motion.animation(.snappy), value: model.panelDock)
            .animation(motion.animation(.glide), value: model.panelZoomed)
        }
        .allowsHitTesting(model.panelOpen)
    }

    private func panel(_ r: P2Row) -> some View {
        IPChrome(focused: model.panelFocused) {
            HStack(spacing: 2) {
                Text(L("projects2.ipanel.kind_issue")).font(.system(size: 11))
                    .foregroundStyle(theme.ramp.ink3)
                Spacer(minLength: 4)
                if model.canWrite, model.bodyDraft == nil {
                    IPBarButton(symbol: "pencil", help: L("projects2.ipanel.edit_here")) { model.beginBodyEdit() }
                        .lumiHintTarget("\(P2PanelHints.prefix(model)).edit", action: { [model] in model.beginBodyEdit() })
                }
                IPBarButton(symbol: model.panelZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            help: model.panelZoomed ? L("projects2.ipanel.unzoom") : L("projects2.ipanel.zoom")) {
                    model.setPanelZoom(!model.panelZoomed)
                }
                .lumiHintTarget("\(P2PanelHints.prefix(model)).zoom", action: { [model] in model.setPanelZoom(!model.panelZoomed) })
                IPBarButton(symbol: "arrow.up.forward.square", help: L("projects2.ipanel.edit_note")) { model.openPanelNote() }
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).full", action: { [model] in model.openPanelNote() },
                                    elsewhere: { [model] in model.openPanelNote(split: true) })
                IPBarButton(symbol: model.panelDock == .left ? "sidebar.right" : "sidebar.left", help: L("nav.panel.flip")) {
                    model.setDock(model.panelDock == .left ? .right : .left)
                }
                .lumiHintTarget("\(P2PanelHints.prefix(model)).flip", action: { [model] in
                    model.setDock(model.panelDock == .left ? .right : .left)
                })
                IPBarButton(symbol: "xmark", help: L("nav.panel.close"), size: 10) { model.closePanel() }
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).close", action: { [model] in model.closePanel() })
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.top, 8)
            P2PanelSections(model: model, row: r)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("nav.panel.title"))
    }
}

/// Hint-mode ids of the panel (SPEC-NAVEGACAO §3.3): the panel is its own
/// layer while it has the focus.
public enum P2PanelHints {
    /// Registry id prefix shared by the panel's fields, buttons and body links.
    @MainActor public static func prefix(_ model: P2ViewModel) -> String { "p2panel.\(ObjectIdentifier(model).hashValue)" }

    /// Ids of body links / checkboxes are `<prefix>.body.<n>`.
    public static func bodyPrefix(_ prefix: String) -> String { prefix + ".body" }

    /// The targets of the layer: the focused panel alone, else the window
    /// (which already includes an open-but-unfocused panel's).
    public static func select<T>(_ items: [T], id: (T) -> String, layer: P2HintLayer, panelPrefix: String) -> [T] {
        layer == .panel ? items.filter { id($0).hasPrefix(panelPrefix + ".") } : items
    }
}

#if canImport(AppKit)
@MainActor
enum P2PanelScrolling {
    static func scroll(_ sv: NSScrollView?, _ op: P2PanelScroll) {
        guard let sv, let doc = sv.documentView else { return }
        let clip = sv.contentView
        let page = clip.bounds.height
        let maxY = max(0, doc.frame.height - page)
        var y = clip.bounds.origin.y
        let down: CGFloat = doc.isFlipped ? 1 : -1
        switch op {
        case let .lines(n): y += down * CGFloat(n) * 40
        case let .half(n): y += down * CGFloat(n) * page / 2
        case .top: y = doc.isFlipped ? 0 : maxY
        case .bottom: y = doc.isFlipped ? maxY : 0
        }
        y = min(max(0, y), maxY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        sv.reflectScrolledClipView(clip)
    }
}
#endif
