import SwiftUI

/// Layout pieces of the Settings sheet, kept in LumiUI so they render
/// offscreen in tests (LUMI-198). At any width: the sidebar shrinks
/// between `sidebarMin` and `sidebarMax`, the content column takes the
/// rest, a row's trailing control is never clipped or squeezed away, and
/// long text truncates instead of pushing the row wider.
public enum SettingsMetrics {
    public static let sidebarMin: CGFloat = 150
    public static let sidebarMax: CGFloat = 210
    public static let minSheetWidth: CGFloat = 480
    public static let controlMax: CGFloat = 220
}

/// Sidebar | divider | content, flexible.
public struct SettingsSplit<Sidebar: View, Content: View>: View {
    let sidebar: Sidebar
    let content: Content

    public init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder content: () -> Content) {
        self.sidebar = sidebar()
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(minWidth: SettingsMetrics.sidebarMin, idealWidth: SettingsMetrics.sidebarMax,
                       maxWidth: SettingsMetrics.sidebarMax, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            content
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// A settings row: the label column flexes (and wraps), the control keeps
/// its own size at the trailing edge. When the row is too narrow for a
/// readable label beside the control (a small window: labels wrapped one
/// letter per line and rows ran past the sheet's edge, LUMI-198), the
/// control moves under the label instead.
public struct SettingsRowLayout<Label: View, Control: View>: View {
    let label: Label
    let control: Control

    public init(@ViewBuilder label: () -> Label, @ViewBuilder control: () -> Control) {
        self.label = label()
        self.control = control()
    }

    public var body: some View {
        SettingsRowStack {
            label
            control
        }
    }
}

/// Label beside the control when the label keeps `labelMin`, else stacked.
public struct SettingsRowStack: Layout {
    public static let labelMin: CGFloat = 180
    var spacing: CGFloat = 12
    var vSpacing: CGFloat = 8

    public init() {}

    private struct Plan {
        var side: Bool
        var label: CGSize
        var control: CGSize
    }

    private func plan(_ width: CGFloat?, _ subviews: Subviews) -> Plan? {
        guard subviews.count == 2 else { return nil }
        let ideal = subviews[1].sizeThatFits(.unspecified)
        let cw = min(ideal.width, SettingsMetrics.controlMax)
        guard let width else {
            let l = subviews[0].sizeThatFits(.unspecified)
            return Plan(side: true, label: l, control: CGSize(width: cw, height: ideal.height))
        }
        if width - cw - spacing >= Self.labelMin {
            let l = subviews[0].sizeThatFits(ProposedViewSize(width: width - cw - spacing, height: nil))
            let c = subviews[1].sizeThatFits(ProposedViewSize(width: cw, height: nil))
            return Plan(side: true, label: CGSize(width: width - cw - spacing, height: l.height), control: c)
        }
        let l = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let c = subviews[1].sizeThatFits(ProposedViewSize(width: min(cw, width), height: nil))
        return Plan(side: false, label: CGSize(width: width, height: l.height), control: CGSize(width: min(c.width, width), height: c.height))
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let p = plan(proposal.width, subviews) else { return .zero }
        if p.side {
            return CGSize(width: proposal.width ?? (p.label.width + spacing + p.control.width),
                          height: max(p.label.height, p.control.height))
        }
        return CGSize(width: proposal.width ?? max(p.label.width, p.control.width),
                      height: p.label.height + vSpacing + p.control.height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let p = plan(bounds.width, subviews) else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(p.label))
        if p.side {
            subviews[1].place(at: CGPoint(x: bounds.maxX - p.control.width, y: bounds.minY), proposal: ProposedViewSize(p.control))
        } else {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + p.label.height + vSpacing), proposal: ProposedViewSize(p.control))
        }
    }
}
