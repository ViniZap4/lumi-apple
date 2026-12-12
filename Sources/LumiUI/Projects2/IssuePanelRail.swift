import SwiftUI
import LumiKit

// The open properties grid in a right rail (SPEC-QUADRO-VIVO §11.1): only
// under the device preference Lateral, and only when the note is a whole
// note wide enough (`IssuePropsPlacement.rail`). The line stays under the
// title; the docked / floating panel never shows the rail.

public extension EnvironmentValues {
    /// The device's placement of the open grid (`issue_props`).
    @Entry var issuePropsPlacement: IssuePropsPlacement = .line
}

/// A 280 pt right rail holding the open grid.
public struct PropRail<Content: View>: View {
    @ViewBuilder var content: () -> Content
    public init(@ViewBuilder content: @escaping () -> Content) { self.content = content }
    @Environment(\.theme) private var theme

    public var body: some View {
        ScrollView {
            content()
                .padding(.horizontal, 12).padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 280)
        .overlay(alignment: .leading) { Rectangle().fill(theme.ramp.hairlineSoft).frame(width: 1) }
    }
}
