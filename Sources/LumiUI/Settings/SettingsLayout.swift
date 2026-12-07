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
                .layoutPriority(1)
            Divider()
            content
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// A settings row: the label column flexes (and wraps), the control keeps
/// its own size at the trailing edge.
public struct SettingsRowLayout<Label: View, Control: View>: View {
    let label: Label
    let control: Control

    public init(@ViewBuilder label: () -> Label, @ViewBuilder control: () -> Control) {
        self.label = label()
        self.control = control()
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 12) {
            label
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            control
                .frame(maxWidth: SettingsMetrics.controlMax, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)
        }
    }
}
