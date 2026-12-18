import SwiftUI

/// Layout pieces of the Settings sheet, kept in LumiUI so they render
/// offscreen in tests (LUMI-198). At any width: the sidebar shrinks
/// between `sidebarMin` and `sidebarMax`, the content column takes the
/// rest, a row's trailing control is never clipped or squeezed away, and
/// long text truncates instead of pushing the row wider.
public enum SettingsMetrics {
    public static let sidebarMin: CGFloat = 200
    public static let sidebarMax: CGFloat = 240
    /// Share of the sheet width the sidebar asks for (within min...max).
    public static let sidebarShare: CGFloat = 0.4
    /// What the sheet asks for when it opens (it can be resized down to
    /// `minSheetWidth`).
    public static let idealSheetWidth: CGFloat = 760
    /// A label beside its control is never squeezed under this width; the
    /// row stacks the control under the label instead.
    public static let labelIdeal: CGFloat = 320
    public static let minSheetWidth: CGFloat = 480
    public static let controlMax: CGFloat = 300
    public static let contentPadding: CGFloat = 28
    public static let cardPadding: CGFloat = 12
    /// The reading width of the rows (the web's `.inner`, 780 px).
    public static let contentMax: CGFloat = 780

    /// Settings opens at ~70 % of the window, between the minimum and
    /// 1040 pt, so a large window gets a roomy sheet (LUMI-198).
    public static func sheetWidth(forWindow w: CGFloat) -> CGFloat {
        min(1040, max(minSheetWidth, (w * 0.7).rounded()))
    }

    public static func sheetHeight(forWindow h: CGFloat) -> CGFloat {
        min(860, max(480, (h * 0.82).rounded()))
    }
}

/// Sidebar | divider | content. The sidebar takes `sidebarShare` of the
/// width within `sidebarMin...sidebarMax`, so a narrow sheet gives the
/// content column the room it needs instead of a fixed-width sidebar.
public struct SettingsSplit<Sidebar: View, Content: View>: View {
    let sidebar: Sidebar
    let content: Content
    @Environment(\.theme) private var theme

    public init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder content: () -> Content) {
        self.sidebar = sidebar()
        self.content = content()
    }

    public var body: some View {
        SettingsSplitLayout {
            sidebar
            Rectangle().fill(theme.border)
            content
        }
    }
}

/// The geometry of `SettingsSplit` (three subviews: sidebar, 1 pt rule,
/// content). Every subview is proposed exactly its column, so nothing in
/// the content can widen the sheet past its window.
public struct SettingsSplitLayout: Layout {
    public init() {}

    public static func sidebarWidth(for width: CGFloat) -> CGFloat {
        min(SettingsMetrics.sidebarMax, max(SettingsMetrics.sidebarMin, (width * SettingsMetrics.sidebarShare).rounded()))
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width.map { $0.isFinite ? $0 : SettingsMetrics.idealSheetWidth } ?? SettingsMetrics.idealSheetWidth
        let h = proposal.height.map { $0.isFinite ? $0 : 640 } ?? 640
        return CGSize(width: max(w, SettingsMetrics.sidebarMin + 1), height: h)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let side = Self.sidebarWidth(for: bounds.width)
        let rest = max(0, bounds.width - side - 1)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: side, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + side, y: bounds.minY),
                          proposal: ProposedViewSize(width: 1, height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.minX + side + 1, y: bounds.minY),
                          proposal: ProposedViewSize(width: rest, height: bounds.height))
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
        // The ideal size (no width proposed, or an unbounded probe) is a
        // row with a label of `labelIdeal`, never the help text on one
        // endless line: that ideal sizes the sheet.
        guard let width, width.isFinite else {
            let l = subviews[0].sizeThatFits(ProposedViewSize(width: SettingsMetrics.labelIdeal, height: nil))
            return Plan(side: true, label: CGSize(width: min(l.width, SettingsMetrics.labelIdeal), height: l.height),
                        control: CGSize(width: cw, height: ideal.height))
        }
        let labelW = width - cw - spacing
        if labelW >= Self.labelMin {
            let l = subviews[0].sizeThatFits(ProposedViewSize(width: labelW, height: nil))
            let c = subviews[1].sizeThatFits(ProposedViewSize(width: cw, height: nil))
            // A control that will not shrink to `cw` still never pushes
            // the label under `labelMin`; stack instead.
            if width - c.width - spacing >= Self.labelMin {
                return Plan(side: true, label: CGSize(width: labelW, height: l.height),
                            control: CGSize(width: min(c.width, width), height: c.height))
            }
        }
        let w = max(0, width)
        let l = subviews[0].sizeThatFits(ProposedViewSize(width: w, height: nil))
        let c = subviews[1].sizeThatFits(ProposedViewSize(width: min(cw, w), height: nil))
        return Plan(side: false, label: CGSize(width: w, height: l.height),
                    control: CGSize(width: min(c.width, w), height: c.height))
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let p = plan(proposal.width, subviews) else { return .zero }
        let given = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        if p.side {
            return CGSize(width: given ?? (p.label.width + spacing + p.control.width),
                          height: max(p.label.height, p.control.height))
        }
        return CGSize(width: given ?? max(p.label.width, p.control.width),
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
