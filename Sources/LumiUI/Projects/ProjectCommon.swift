import SwiftUI
import LumiKit

// Shared pieces of the project sheet (SPEC-PROJECTS §4): panels, the
// meter, the burndown sparkline, the computed-state colours and the row
// chrome every list view uses. Theme tokens only; pt-BR copy.

enum PMStyle {
    static func health(_ s: String?, _ t: ThemeTokens) -> Color {
        switch s {
        case "on_track": return t.primary
        case "at_risk": return t.warning
        case "behind": return t.error
        default: return t.textDim
        }
    }

    static func state(_ s: String?, _ t: ThemeTokens) -> Color {
        switch s {
        case "concluído": return t.primary
        case "atrasado": return t.error
        default: return t.info
        }
    }

    /// An epic `color`: canvas preset 1–6, `#rrggbb`, or a tone token.
    static func epic(_ c: String?, _ t: ThemeTokens) -> Color {
        guard let c, !c.isEmpty else { return t.accent }
        if let n = Int(c), (1...6).contains(n) { return StructuredStyle.preset(n) }
        if c.hasPrefix("#"), c.count == 7 { return Color(hex: c) }
        return TaskStatusLook.color(c, theme: t)
    }

    static func capacity(_ s: PMCharts.Capacity, _ t: ThemeTokens) -> Color {
        switch s {
        case .over: return t.error
        case .near: return t.warning
        default: return t.accent
        }
    }
}

/// A titled panel (Sprint atual, Marcos, Épicos …).
struct PMPanel<Content: View>: View {
    let title: String
    var trailing: String?
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: LumiSpace.sp3) {
            HStack {
                Text(title.uppercased())
                    .font(.system(size: LumiType.xxs, weight: .semibold))
                    .tracking(LumiType.trackingCaps * LumiType.xxs)
                    .foregroundStyle(ramp.ink3)
                Spacer()
                if let trailing { Text(trailing).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
            }
            content
        }
        .padding(LumiSpace.sp4)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).strokeBorder(ramp.hairlineSoft, lineWidth: 1))
    }
}

/// A thin progress bar (0…1, clamped) with an optional overflow tick.
struct PMBar: View {
    let value: Double
    var tint: Color?
    var height: CGFloat = 4
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        let ramp = theme.ramp
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(ramp.hairline)
                Capsule().fill(tint ?? theme.accent)
                    .frame(width: max(value > 0 ? height : 0, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .animation(motion.animation(.gentle), value: value)
        .accessibilityElement()
        .accessibilityValue("\(Int((value * 100).rounded())) %")
    }
}

/// The capacity meter: Σ est against `capacity`, with the selection's
/// extra on top (plan mode).
struct PMMeter: View {
    let used: Double
    var extra: Double = 0
    let capacity: Double?
    @Environment(\.theme) private var theme

    var body: some View {
        let total = used + extra
        let st = PMCharts.capacity(used: total, of: capacity)
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                let scale = max(total, capacity ?? 0, 1)
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(ramp.hairline)
                    Capsule().fill(PMStyle.capacity(st.state, theme).opacity(0.55)).frame(width: w * min(1, total / scale))
                    Capsule().fill(PMStyle.capacity(st.state, theme)).frame(width: w * min(1, used / scale))
                    if let capacity, capacity > 0, total > capacity {
                        Rectangle().fill(theme.text).frame(width: 2).offset(x: w * capacity / scale - 1)
                    }
                }
            }
            .frame(height: 6)
            Text(label(st.state, total))
                .font(.system(size: LumiType.xxs))
                .foregroundStyle(st.state == .over ? theme.error : st.state == .near ? theme.warning : ramp.ink3)
        }
    }

    func label(_ s: PMCharts.Capacity, _ total: Double) -> String {
        guard let capacity else { return "\(PMFormat.est(total)) pontos · sem capacidade definida" }
        let base = "\(PMFormat.est(total)) de \(PMFormat.est(capacity)) pontos"
        switch s {
        case .over: return base + " · acima da capacidade"
        case .near: return base + " · perto do limite"
        default: return base
        }
    }
}

/// The burndown as a sparkline: remaining (accent) over the ideal line,
/// a dot on today.
struct PMSparkline: View {
    let points: [SprintStatusRead.BurnPoint]
    let today: String
    @Environment(\.theme) private var theme

    var body: some View {
        let ideal = PMCharts.ideal(points)
        let actual = PMCharts.actual(points, today: today)
        let top = max(points.map(\.remaining).max() ?? 1, ideal.first ?? 1, 1)
        Canvas { ctx, size in
            guard points.count > 1 else { return }
            let n = Double(points.count - 1)
            func pt(_ i: Int, _ v: Double) -> CGPoint {
                CGPoint(x: size.width * Double(i) / n, y: 2 + (size.height - 4) * (1 - v / top))
            }
            var ip = Path()
            for (i, v) in ideal.enumerated() { i == 0 ? ip.move(to: pt(i, v)) : ip.addLine(to: pt(i, v)) }
            ctx.stroke(ip, with: .color(theme.ramp.ink4), lineWidth: 1)
            var ap = Path()
            for (i, p) in actual.enumerated() { i == 0 ? ap.move(to: pt(i, p.remaining)) : ap.addLine(to: pt(i, p.remaining)) }
            ctx.stroke(ap, with: .color(theme.accent), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            if let last = actual.last {
                let c = pt(actual.count - 1, last.remaining)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(theme.accent))
                var tl = Path()
                tl.move(to: CGPoint(x: c.x, y: 0))
                tl.addLine(to: CGPoint(x: c.x, y: size.height))
                ctx.stroke(tl, with: .color(theme.warning.opacity(0.7)), lineWidth: 1)
            }
        }
        .accessibilityLabel("Burndown")
    }
}

/// A list row of the sheet: hover + the keyboard cursor, a click selects,
/// double-click (or ⌘-click) opens.
struct PMRow<Content: View>: View {
    let selected: Bool
    var onTap: () -> Void = {}
    var onOpen: (_ split: Bool) -> Void = { _ in }
    @ViewBuilder var content: Content
    @State private var hover = false
    @Environment(\.theme) private var theme

    var body: some View {
        content
            .padding(.horizontal, LumiSpace.sp2).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous)
                .fill(selected ? theme.selectedBackground : hover ? theme.ramp.surface2 : .clear))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(count: 2) { onOpen(false) }
            .simultaneousGesture(TapGesture().modifiers(.command).onEnded { onOpen(true) })
            .onTapGesture { onTap() }
    }
}

/// A small text button in the sheet's style.
struct PMButton: View {
    let title: String
    var primary = false
    var help: String?
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: LumiType.xs, weight: primary ? .semibold : .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .foregroundStyle(primary ? theme.background : theme.text)
                .background(RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous)
                    .fill(primary ? theme.accent : theme.ramp.surface2))
                .overlay(RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous)
                    .strokeBorder(primary ? .clear : theme.ramp.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(help ?? title)
    }
}

/// A small pill (status, lane).
struct PMPill: View {
    let text: String
    var tint: Color?
    @Environment(\.theme) private var theme

    var body: some View {
        let c = tint ?? theme.info
        Text(text)
            .font(.system(size: LumiType.xxs, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .foregroundStyle(c)
            .background(Capsule().fill(c.opacity(0.14)))
    }
}

/// A key hint line at the bottom of a view.
/// The project note view draws its own legend line: the per-view hint
/// lines step aside there.
struct PMHintsHiddenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var pmHintsHidden: Bool {
        get { self[PMHintsHiddenKey.self] }
        set { self[PMHintsHiddenKey.self] = newValue }
    }
}

struct PMHints: View {
    let text: String
    @Environment(\.theme) private var theme
    @Environment(\.pmHintsHidden) private var hidden

    var body: some View {
        if !hidden { line }
    }

    private var line: some View {
        Text(text)
            .font(.system(size: LumiType.xxs))
            .foregroundStyle(theme.ramp.ink3)
            .padding(.horizontal, LumiSpace.sp4).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(theme.ramp.hairlineSoft).frame(height: 1) }
    }
}

public extension ProjectSheetModel {
    /// Fire-and-forget from a SwiftUI action.
    func run(_ f: @escaping @MainActor (ProjectSheetModel) async -> Void) {
        Task { @MainActor in await f(self) }
    }
}
