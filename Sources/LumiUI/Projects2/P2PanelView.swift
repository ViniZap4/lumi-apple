import SwiftUI
import LumiKit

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
                Button { model.setDock(model.panelDock == .left ? .right : .left) } label: {
                    Image(systemName: model.panelDock == .left ? "sidebar.right" : "sidebar.left")
                        .font(.system(size: 11)).foregroundStyle(ramp.ink3)
                }
                .buttonStyle(.plain).help(L("nav.panel.flip")).accessibilityLabel(L("nav.panel.flip"))
                Button { model.closePanel() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(ramp.ink3)
                }
                .buttonStyle(.plain).help(L("nav.panel.close")).accessibilityLabel(L("nav.panel.close"))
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
                        .fill(model.panelFocused && i == model.panelField ? theme.primary.opacity(0.14) : .clear))
                }
            }
            .padding(8)
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            P2PanelBody(text: model.panelBody)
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
    @Environment(\.theme) private var theme

    var body: some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(L("nav.panel.empty"))
                .font(.system(size: LumiType.sm))
                .foregroundStyle(theme.ramp.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
        } else {
            MarkdownReader(title: "", text: text, scale: 0.88, contentAnimations: false, readingWidth: 560, showsHeader: false)
                .environment(\.markdownLite, true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
