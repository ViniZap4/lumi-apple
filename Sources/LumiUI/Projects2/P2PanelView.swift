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
                    panel(model.panelRow!)
                        .frame(width: isSheet ? nil : width,
                               height: isSheet ? geo.size.height * 0.5 : nil)
                        .frame(maxWidth: isSheet ? .infinity : nil,
                               maxHeight: .infinity,
                               alignment: isSheet ? .bottom : .center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: isSheet ? .bottom : (model.panelDock == .left ? .leading : .trailing))
                        .padding(10)
                        .transition(motion.transition(.move(edge: isSheet ? .bottom : (model.panelDock == .left ? .leading : .trailing)).combined(with: .opacity)))
                }
            }
            .animation(motion.animation(.snappy), value: model.panelOpen)
            .animation(motion.animation(.snappy), value: model.panelDock)
        }
        .allowsHitTesting(model.panelOpen)
    }

    private func panel(_ r: P2Row) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: LumiIcon.issue(type: r.type).symbolName)
                    .font(.system(size: 12)).foregroundStyle(theme.accent)
                Text(r.title).font(.system(size: LumiType.md, weight: .semibold)).foregroundStyle(ramp.ink1).lineLimit(2)
                Spacer(minLength: 4)
                Button { model.openPanelNote() } label: {
                    Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(ramp.ink3)
                }
                .buttonStyle(.plain).help(L("nav.panel.full")).accessibilityLabel(L("nav.panel.full"))
                .lumiHintTarget("\(P2PanelHints.prefix(model)).full", action: { [model] in model.openPanelNote() },
                                elsewhere: { [model] in model.openPanelNote(split: true) })
                Button { model.setDock(model.panelDock == .left ? .right : .left) } label: {
                    Image(systemName: model.panelDock == .left ? "sidebar.right" : "sidebar.left")
                        .font(.system(size: 11)).foregroundStyle(ramp.ink3)
                }
                .buttonStyle(.plain).help(L("nav.panel.flip")).accessibilityLabel(L("nav.panel.flip"))
                .lumiHintTarget("\(P2PanelHints.prefix(model)).flip", action: { [model] in
                    model.setDock(model.panelDock == .left ? .right : .left)
                })
                Button { model.closePanel() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(ramp.ink3)
                }
                .buttonStyle(.plain).help(L("nav.panel.close")).accessibilityLabel(L("nav.panel.close"))
                .lumiHintTarget("\(P2PanelHints.prefix(model)).close", action: { [model] in model.closePanel() })
            }
            .padding(12)
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.panelFields.enumerated()), id: \.offset) { i, f in
                    HStack(spacing: 8) {
                        Text(f.label).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).frame(width: 64, alignment: .leading)
                        Text(f.value).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink1).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(model.panelFocused && !model.panelInBody && i == model.panelField ? theme.primary.opacity(0.14) : .clear))
                    .contentShape(Rectangle())
                    .onTapGesture { model.panelFieldClicked(i) }
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).field.\(i)", action: { [model] in model.panelFieldClicked(i) })
                }
            }
            .padding(8)
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            P2PanelBody(text: model.panelBody, onToggleTask: model.canWrite ? { [model] in model.togglePanelTask($0) } : nil, onScrollView: { [model] sv in
                model.panelScrollView = sv
                #if canImport(AppKit)
                model.panelScroller = { [weak sv] op in P2PanelScrolling.scroll(sv, op) }
                #endif
            })
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(theme.primary.opacity(model.panelFocused && model.panelInBody ? 0.55 : 0), lineWidth: 1)
                .padding(2).allowsHitTesting(false))
        }
        .background(RoundedRectangle(cornerRadius: CGFloat(PanelLayout.cornerRadius), style: .continuous).fill(theme.background))
        .overlay(RoundedRectangle(cornerRadius: CGFloat(PanelLayout.cornerRadius), style: .continuous)
            .strokeBorder(model.panelFocused ? theme.primary.opacity(0.6) : theme.text.opacity(0.12), lineWidth: model.panelFocused ? 1 : 0.5))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("nav.panel.title"))
    }
}

/// The issue's note body, rendered by the same reader as every note
/// (headings, lists, tasks, links), never as raw markdown source. Editing
/// is the pencil in the header: it opens the issue note in the pane, the
/// same live session as any other note.
struct P2PanelBody: View {
    let text: String
    var onToggleTask: ((Int) -> Void)?
    var onScrollView: ((MarkdownPlatformScrollView) -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(L("nav.panel.empty"))
                .font(.system(size: LumiType.sm))
                .foregroundStyle(theme.ramp.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
        } else {
            MarkdownReader(title: "", text: text, scale: 0.88, contentAnimations: false, readingWidth: 560, onToggleTask: onToggleTask, showsHeader: false)
                .environment(\.markdownLite, true)
                .environment(\.markdownScrollViewSink, onScrollView.map { f in MarkdownScrollViewSink(attach: { f($0) }) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
