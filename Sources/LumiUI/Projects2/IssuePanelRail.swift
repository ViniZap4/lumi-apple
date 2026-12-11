import SwiftUI
import LumiKit

// The issue panel in full screen is a whole note (SPEC-QUADRO-VIVO §11,
// SPEC-PROPRIEDADES §9.1): there the device's placement preference
// applies, and the properties may sit in a right side rail. Docked or
// floating, the panel is already a side column and keeps the top line.

/// The device's "nota inteira" preference, passed in by the host (the
/// app's `issue_props` / `issue_props_hidden`) with how to change it.
public struct IssuePropsFullPrefs {
    public var placement: IssuePropsPlacement
    public var hidden: Bool
    public var setPlacement: @MainActor (IssuePropsPlacement) -> Void
    public var setHidden: @MainActor (Bool) -> Void

    public init(placement: IssuePropsPlacement = .rail, hidden: Bool = false,
                setPlacement: @escaping @MainActor (IssuePropsPlacement) -> Void = { _ in },
                setHidden: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.placement = placement
        self.hidden = hidden
        self.setPlacement = setPlacement
        self.setHidden = setHidden
    }
}

public extension EnvironmentValues {
    /// The whole-note properties preference (default: rail, shown).
    @Entry var issuePropsFull: IssuePropsFullPrefs = IssuePropsFullPrefs()
}

/// The properties as a right side rail: an aligned label / value list,
/// the same rows (and `row-f-N` ids, hints, cursor) as the top line.
struct IPRail: View {
    let fields: [P2PanelField]
    var focused: Int?
    var hidden: Int
    var expanded: Bool
    var hintPrefix: String?
    let tap: (Int) -> Void
    let toggle: () -> Void
    let toTop: () -> Void
    let hide: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(L("props.title")).font(.system(size: LumiType.xxs, weight: .medium)).foregroundStyle(ramp.ink3)
                    Spacer(minLength: 0)
                    Button(action: toTop) { Image(systemName: "rectangle.topthird.inset.filled").font(.system(size: 10.5)) }
                        .buttonStyle(.plain).foregroundStyle(ramp.ink3)
                        .help(L("projects2.props.layout_top"))
                    Button(action: hide) { Image(systemName: "sidebar.trailing").font(.system(size: 10.5)) }
                        .buttonStyle(.plain).foregroundStyle(ramp.ink3)
                        .help(L("projects2.props.hide") + " (␣vp)")
                }
                .padding(.bottom, 6)
                ForEach(Array(fields.enumerated()), id: \.offset) { i, f in row(i, f) }
                if hidden > 0 || expanded {
                    let b = Button(action: toggle) {
                        Text(expanded ? L("projects2.ipanel.less") : L("projects2.ipanel.more", hidden))
                            .font(.system(size: 11)).foregroundStyle(ramp.ink3)
                            .padding(.horizontal, 6).frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("projects2.ipanel.props_help"))
                    if let hintPrefix { b.lumiHintTarget("\(hintPrefix).props", action: toggle) } else { b }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 268)
        .overlay(alignment: .leading) { Rectangle().fill(ramp.hairlineSoft).frame(width: 1) }
    }

    @ViewBuilder
    private func row(_ i: Int, _ f: P2PanelField) -> some View {
        let ramp = theme.ramp
        let r = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(f.label).font(.system(size: 11)).foregroundStyle(ramp.ink3)
                .frame(width: 76, alignment: .leading).lineLimit(1)
            Text(f.value.isEmpty ? "—" : f.value).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink1)
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6).frame(minHeight: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(focused == i ? theme.accent.opacity(0.10) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { tap(i) }
        .id("row-f-\(i)")
        if let hintPrefix { r.lumiHintTarget("\(hintPrefix).field.\(i)", action: { tap(i) }) } else { r }
    }
}
