import SwiftUI
import LumiKit

// The panel's shared pieces (SPEC-QUADRO-VIVO §11): the chrome, the
// layout and the body (the live editor when the host provides one) serve
// a note issue (`P2PanelSections`, the quiet note §10.5 / §11.1) and a
// note-board card (`KanbanCardDetail`, its header, chips, "Daqui vai
// para" strip and activity). Quiet: no boxes around sections, one
// hairline under the header, tones by name.

/// The header block: kind icon, key, status pill; the title; progress.
struct IPHeaderBlock<Icon: View, Title: View>: View {
    var key: String = ""
    let status: (name: String, symbol: String, tone: String)
    var progress: QVProgress?
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var title: () -> Title
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                icon()
                if !key.isEmpty {
                    Text(key).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.ramp.ink3)
                }
                IPStatusPill(name: status.name, symbol: status.symbol, tone: status.tone)
                Spacer(minLength: 0)
            }
            title()
            if let p = progress, p.counts.total > 0 || p.counts.canceled > 0 {
                IPProgressLine(counts: p.counts, late: p.late)
            }
        }
    }
}

/// The property chips (primary always, the rest behind "+N", `z a`).
struct IPChips: View {
    let fields: [P2PanelField]
    var focused: Int?
    var hidden: Int
    var expanded: Bool
    var hintPrefix: String?
    let tap: (Int) -> Void
    let toggle: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        P2FlowWrap(spacing: 2) {
            ForEach(Array(fields.enumerated()), id: \.offset) { i, f in
                chip(i, f)
            }
            if hidden > 0 || expanded {
                let b = Button(action: toggle) {
                    Text(expanded ? L("projects2.ipanel.less") : L("projects2.ipanel.more", hidden))
                        .font(.system(size: 11)).foregroundStyle(theme.ramp.ink3)
                        .padding(.horizontal, 6).frame(height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("projects2.ipanel.props_help"))
                if let hintPrefix { b.lumiHintTarget("\(hintPrefix).props", action: toggle) } else { b }
            }
        }
        .padding(.leading, -6)
    }

    @ViewBuilder
    private func chip(_ i: Int, _ f: P2PanelField) -> some View {
        let c = IPPropChip(label: f.label, value: f.value.isEmpty ? "—" : f.value, focused: focused == i)
            .contentShape(Rectangle())
            .onTapGesture { tap(i) }
            .id("row-f-\(i)")
        if let hintPrefix { c.lumiHintTarget("\(hintPrefix).field.\(i)", action: { tap(i) }) } else { c }
    }
}

/// The "Daqui vai para" targets of a status / lane.
struct IPFlowTargets: Equatable {
    var forward: [String]
    var branch: [String]
    var ret: [String]
    /// The first step of the flow ("Começo do fluxo" when nothing returns).
    var start: Bool
}

/// "Daqui vai para": forward (`L`), branch (`J`), returns (`H`), each a
/// text row with its key cap; the click (or `x` / `Enter` on the row)
/// moves there.
struct IPFlowStrip: View {
    let targets: IPFlowTargets
    var focused: String?
    var hintPrefix: String?
    let label: (String) -> String
    let tone: (String) -> String
    let go: (String) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let t = targets
        VStack(alignment: .leading, spacing: 0) {
            IPHead(L("projects2.panel.goes_to_head"))
            P2FlowWrap(spacing: 4) {
                ForEach(t.forward, id: \.self) { target("L", $0) }
                ForEach(t.branch, id: \.self) { target("J", $0) }
                ForEach(t.ret, id: \.self) { target("H", $0, ret: true) }
                if t.ret.isEmpty {
                    if t.start {
                        Text(L("projects2.flow.start")).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
                            .frame(height: 24)
                    } else {
                        HStack(spacing: 6) {
                            P2Kbd("H")
                            Text(L("projects2.panel.reopen_hint")).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
                        }
                        .frame(height: 24)
                    }
                }
            }
            .padding(.leading, -6)
        }
    }

    @ViewBuilder
    private func target(_ key: String, _ id: String, ret: Bool = false) -> some View {
        let on = focused == id
        let b = Button { go(id) } label: {
            HStack(spacing: 6) {
                P2Kbd(key)
                Circle().fill(theme.toneIcon(tone(id))).frame(width: 6, height: 6)
                Text((ret ? "↺ " : "") + label(id)).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink1)
            }
            .padding(.horizontal, 6).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? theme.accent.opacity(0.10) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id("row-flow-" + id)
        if let hintPrefix { b.lumiHintTarget("\(hintPrefix).flow.\(id)", action: { go(id) }) } else { b }
    }
}

/// The panel's layout. With the live body the header sits on top and the
/// note's editor takes the room below it (it scrolls itself, like a
/// note); a card's activity sits below in its own scroll (at most ~40 %).
/// With the rendered body everything is one scroll.
struct IPPanelLayout<Header: View, Content: View, Footer: View>: View {
    var zoomed: Bool
    /// The body is the live editor (it fills and scrolls itself).
    var liveBody: Bool
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer
    @Environment(\.theme) private var theme

    private var hPad: CGFloat { zoomed ? 28 : 16 }

    var body: some View {
        if liveBody {
            GeometryReader { g in
                VStack(alignment: .leading, spacing: 0) {
                    measure { header() }
                        .padding(.top, 4)
                    Rectangle().fill(theme.ramp.hairlineSoft).frame(height: 1).padding(.top, 12)
                        .padding(.horizontal, hPad)
                    content()
                        .padding(.horizontal, zoomed ? 12 : 4)
                        .frame(maxWidth: zoomed ? 800 : .infinity, maxHeight: .infinity)
                        .frame(maxWidth: .infinity)
                        .layoutPriority(1)
                    if Footer.self != EmptyView.self {
                        Rectangle().fill(theme.ramp.hairlineSoft).frame(height: 1).padding(.horizontal, hPad)
                        ScrollView {
                            measure { footer() }.padding(.bottom, 14)
                        }
                        .frame(maxHeight: max(120, g.size.height * 0.4))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header()
                    Rectangle().fill(theme.ramp.hairlineSoft).frame(height: 1).padding(.top, 12).padding(.bottom, 10)
                    content()
                    footer()
                }
                .padding(.horizontal, hPad).padding(.top, 4).padding(.bottom, 16)
                // full screen: the reading measure, centred (§11)
                .frame(maxWidth: zoomed ? 760 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// The reading measure in full screen, the panel's padding otherwise.
    private func measure<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 0) { v() }
            .padding(.horizontal, hPad)
            .frame(maxWidth: zoomed ? 760 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

/// The body row under the panel cursor (not yet in the editor): a quiet
/// accent ring and "↵ editar" in the corner; `Enter` / `e` / `i` go in.
struct IPBodyFocus: ViewModifier {
    let on: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if on {
                    HStack(spacing: 4) { P2Kbd("↵"); Text(L("projects2.panel.body_enter")) }
                        .font(.system(size: 11)).foregroundStyle(theme.ramp.ink3)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Capsule().fill(theme.background.opacity(0.92)))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(on ? theme.accent.opacity(0.45) : .clear, lineWidth: 1))
    }
}
