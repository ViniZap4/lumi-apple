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
                .foregroundStyle(st.state == .over ? theme.toneText("danger") : st.state == .near ? theme.toneText("warning") : ramp.ink3)
        }
    }

    func label(_ s: PMCharts.Capacity, _ total: Double) -> String {
        guard let capacity else { return L("projects.capacity.none", PMFormat.est(total)) }
        let base = L("projects.capacity.of", PMFormat.est(total), PMFormat.est(capacity))
        switch s {
        case .over: return base + L("projects.capacity.over")
        case .near: return base + L("projects.capacity.near")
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
        .accessibilityLabel(L("projects.chart.burndown"))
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
            .lumiOnCommandClick { onOpen(true) }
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

// MARK: - Numbers count up softly (projects v2 §4)

/// A number that counts up from 0 when it appears and glides to a new
/// value when it changes (the gentle spring). Reduce Motion: the value at
/// once.
public struct CountUpText: View {
    let value: Double
    let format: (Double) -> String
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var shown: Double?

    public init(_ value: Double, format: @escaping (Double) -> String = { PMFormat.est($0) }) {
        self.value = value
        self.format = format
    }

    public var body: some View {
        CountUpLabel(value: shown ?? value, format: format)
            .onAppear {
                guard let a = motion.animation(.gentle), value > 0 else { return }
                shown = 0
                withAnimation(a.delay(0.05)) { shown = value }
            }
            .onChange(of: value) { _, v in
                if let a = motion.animation(.gentle) { withAnimation(a) { shown = v } } else { shown = v }
            }
    }
}

/// The animatable label behind `CountUpText`.
struct CountUpLabel: View, Animatable {
    var value: Double
    let format: (Double) -> String

    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { Text(format(value.rounded(toPlaces: 1))) }
}

private extension Double {
    func rounded(toPlaces p: Int) -> Double {
        let m = pow(10, Double(p))
        return (self * m).rounded() / m
    }
}

// MARK: - The issue panel of a project card (projects v2 §2)

/// The panel a project card opens (click / `md`): its issue's key, lane,
/// title, fields (the issue note's properties header) and body. Pure: the
/// app wires the writes (`issue.set`) and the opens.
public struct IssuePanelView: View {
    let issueKey: String?
    let lane: String
    let title: String
    let path: String
    let fields: [IssueField]
    let body_: MarkdownDocument?
    let cursor: Int
    let editTick: Int
    let readOnly: Bool
    let onCommit: (String, String) -> Void
    let onOpen: () -> Void
    let onSplit: () -> Void
    let onClose: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    public init(issueKey: String?, lane: String, title: String, path: String, fields: [IssueField], body: MarkdownDocument?,
                cursor: Int, editTick: Int, readOnly: Bool, onCommit: @escaping (String, String) -> Void,
                onOpen: @escaping () -> Void, onSplit: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.issueKey = issueKey
        self.lane = lane
        self.title = title
        self.path = path
        self.fields = fields
        self.body_ = body
        self.cursor = cursor
        self.editTick = editTick
        self.readOnly = readOnly
        self.onCommit = onCommit
        self.onOpen = onOpen
        self.onSplit = onSplit
        self.onClose = onClose
    }

    public var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let issueKey {
                    Text(issueKey)
                        .font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(theme.accent.opacity(0.14)))
                        .foregroundStyle(theme.toneText("accent"))
                }
                Text(lane.uppercased()).font(.system(size: LumiType.xxs, weight: .medium)).tracking(0.6).foregroundStyle(ramp.ink3)
                Spacer(minLength: 4)
                Button(L("projects.action.beside"), action: onSplit)
                    .buttonStyle(.plain).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2)
                    .help(L("projects.action.open_beside_o"))
                Button(L("projects.action.open_note"), action: onOpen)
                    .buttonStyle(.plain).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(theme.toneText("accent"))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(theme.accent.opacity(0.12)))
                    .help(L("projects.action.open_note_help"))
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(ramp.ink3).help(L("projects.action.close_esc"))
            }
            Text(title)
                .font(.system(size: LumiType.lg, weight: .semibold)).foregroundStyle(ramp.ink1)
                .fixedSize(horizontal: false, vertical: true)
            if !fields.isEmpty {
                IssuePropertiesHeader(path: path, issueKey: issueKey, fields: fields, cursor: cursor, editTick: editTick, compact: true,
                                      readOnly: readOnly, onCommit: onCommit)
                    .transition(motion.transition(.opacity))
            }
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ScrollView {
                if let body_ {
                    MarkdownView(body_).environment(\.markdownLite, true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(L("projects.no_description")).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(L("projects.hints.peek"))
                .font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.overlayBackground)
        .overlay(alignment: .leading) { Rectangle().fill(theme.border.opacity(0.7)).frame(width: 0.5) }
        .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.10), radius: 14, x: -4)
    }
}
