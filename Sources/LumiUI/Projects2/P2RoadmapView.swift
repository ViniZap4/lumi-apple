import SwiftUI
import LumiKit

// The v2 Roadmap (SPEC-NAVEGACAO-PROJETOS §2 view 5, wave N4): the bars
// of `roadmap.read` on a timeline. Releases are diamonds at their due,
// issues bars from start to due, cycles quiet bands behind them, today a
// thin line. The keyboard owns it through the model (`j k` bar, `h l` /
// `H L` dates, `+ -` zoom, `t` today, `Tab` panel); the cursor bar always
// shows and scrolls into view. Motion uses the glide spring; Reduce Motion
// jumps in place.

struct P2RoadmapView: View {
    @Bindable var model: P2ViewModel
    var panelInset: CGFloat = 0
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    static let labelWidth: CGFloat = 220
    static let rowHeight: CGFloat = 30
    static let axisHeight: CGFloat = 22
    static let bandHeight: CGFloat = 24

    var body: some View {
        let ramp = theme.ramp
        Group {
            if model.roadmap == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.roadBars.isEmpty {
                P2Empty(icon: "calendar", text: model.query.isEmpty ? L("projects2.roadmap.empty") : L("projects2.empty_filtered"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        HStack(alignment: .top, spacing: 0) {
                            labels
                            timeline
                        }
                        .padding(.bottom, LumiSpace.sp3)
                    }
                    .onChange(of: model.cursorPath) { _, p in
                        guard let p else { return }
                        scroll { proxy.scrollTo("label." + p) }
                    }
                }
            }
        }
        .padding(model.panelDock == .left ? .leading : .trailing, panelInset)
        // the bars make room on the glide spring (in place under Reduce Motion)
        .animation(motion.animation(.glide), value: panelInset)
        .foregroundStyle(ramp.ink1)
    }

    private func scroll(_ body: () -> Void) {
        if let a = motion.animation(.glide) { withAnimation(a, body) } else { body() }
    }

    private var today: Int {
        let t = model.roadmap?.today ?? ""
        return PMDate.day(t.isEmpty ? (model.book?.today ?? "") : t) ?? 0
    }

    private var scale: RoadmapScale {
        P2Roadmap.scale(model.roadmap ?? P2RoadmapData(), today: model.book?.today ?? "", zoom: model.roadZoom)
    }

    // MARK: labels

    private var labels: some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Self.axisHeight + Self.bandHeight)
            ForEach(model.roadBars) { bar in
                let on = bar.path == model.cursorPath
                HStack(spacing: 6) {
                    glyph(bar)
                    if !bar.key.isEmpty {
                        Text(bar.key).font(.system(size: LumiType.xxs, weight: .medium, design: .monospaced)).foregroundStyle(ramp.ink3)
                    }
                    Text(bar.title).font(.system(size: LumiType.sm, weight: on ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, LumiSpace.sp3)
                .frame(height: Self.rowHeight)
                .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(on ? ramp.surface3 : .clear).padding(.horizontal, 4))
                .contentShape(Rectangle())
                .onTapGesture { model.click(bar.path) }
                .id("label." + bar.path)
                .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).bar.\(bar.path)", action: { [model] in model.click(bar.path) })
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(width: Self.labelWidth)
        .overlay(alignment: .trailing) { Rectangle().fill(theme.ramp.hairlineSoft).frame(width: 1) }
    }

    @ViewBuilder
    private func glyph(_ bar: P2RoadBar) -> some View {
        if bar.kind == .release {
            Image(systemName: "diamond.fill").font(.system(size: 8)).foregroundStyle(tint(bar))
        } else {
            Capsule().fill(tint(bar)).frame(width: 9, height: 3)
        }
    }

    /// Tones, never hex (SPEC-CORES-TIPOS): a release by its status, an
    /// issue by its category.
    private func tint(_ bar: P2RoadBar) -> Color {
        switch bar.category {
        case "released", P2Category.done: return theme.toneIcon("success")
        case "active": return theme.toneIcon("accent")
        case P2Category.canceled: return theme.ramp.ink4
        default: return bar.kind == .release ? theme.toneIcon("info") : theme.toneIcon("muted")
        }
    }

    // MARK: timeline

    private var timeline: some View {
        let scale = self.scale
        let ramp = theme.ramp
        let bars = model.roadBars
        let height = Self.axisHeight + Self.bandHeight + CGFloat(bars.count) * Self.rowHeight
        let todayX = scale.x(today) + scale.pxPerDay / 2
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    ForEach(scale.ticks, id: \.day) { t in
                        Rectangle().fill(t.major ? ramp.hairline : ramp.hairlineSoft).frame(width: 1, height: height - 12)
                            .offset(x: t.x, y: 12)
                        Text(t.label).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).fixedSize()
                            .offset(x: t.x + 4, y: 3)
                    }
                    ForEach(P2Roadmap.bands(model.roadmap ?? P2RoadmapData()), id: \.path) { b in
                        let x = scale.x(b.start), w = max(scale.pxPerDay, scale.x(b.end + 1) - x)
                        Rectangle().fill(b.current ? ramp.accentWash : .clear)
                            .frame(width: w, height: height - Self.axisHeight)
                            .offset(x: x, y: Self.axisHeight)
                        Text(b.name).font(.system(size: LumiType.xxs, weight: b.current ? .semibold : .regular)).lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(width: max(0, w - 3), height: Self.bandHeight - 6, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 4).fill(b.closed ? ramp.surface1 : ramp.surface2))
                            .foregroundStyle(b.closed ? ramp.ink3 : ramp.ink2)
                            .offset(x: x + 1, y: Self.axisHeight + 2)
                    }
                    // the cursor row's wash, across the whole timeline
                    if let i = bars.firstIndex(where: { $0.path == model.cursorPath }) {
                        Rectangle().fill(ramp.surface3.opacity(0.6)).frame(width: scale.width, height: Self.rowHeight)
                            .offset(y: Self.axisHeight + Self.bandHeight + CGFloat(i) * Self.rowHeight)
                    }
                    ForEach(Array(bars.enumerated()), id: \.element.id) { i, bar in
                        mark(bar, i, scale)
                    }
                    Rectangle().fill(theme.toneIcon("danger")).frame(width: 1.5, height: height - 12)
                        .offset(x: todayX - 0.75, y: 12)
                    Color.clear.frame(width: 1, height: 1).id("today").offset(x: todayX)
                }
                .frame(width: scale.width, height: height, alignment: .topLeading)
            }
            .defaultScrollAnchor(UnitPoint(x: min(1, max(0, todayX / max(1, scale.width))), y: 0))
            .onAppear { proxy.scrollTo("today", anchor: .center) }
            .onChange(of: model.roadToday) { _, _ in scroll { proxy.scrollTo("today", anchor: .center) } }
            .onChange(of: model.roadZoom) { _, _ in proxy.scrollTo("today", anchor: .center) }
            .onChange(of: model.cursorPath) { _, p in
                guard let p else { return }
                scroll { proxy.scrollTo("bar." + p, anchor: .center) }
            }
        }
    }

    @ViewBuilder
    private func mark(_ bar: P2RoadBar, _ i: Int, _ scale: RoadmapScale) -> some View {
        let ramp = theme.ramp
        let on = bar.path == model.cursorPath
        let y = Self.axisHeight + Self.bandHeight + CGFloat(i) * Self.rowHeight
        let x = scale.x(bar.start), w = max(scale.pxPerDay, scale.x(bar.end + 1) - x)
        let c = tint(bar)
        Group {
            if bar.kind == .release {
                HStack(spacing: 6) {
                    Image(systemName: "diamond.fill").font(.system(size: on ? 15 : 13)).foregroundStyle(c)
                    if bar.percent >= 0 {
                        Text("\(bar.percent)%").font(.system(size: LumiType.xxs).monospacedDigit()).foregroundStyle(ramp.ink3).fixedSize()
                    }
                }
                .offset(x: x + scale.pxPerDay / 2 - 7, y: y + 7)
            } else {
                RoundedRectangle(cornerRadius: 4).fill(c.opacity(on ? 0.55 : 0.32))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(c.opacity(on ? 1 : 0.7), lineWidth: on ? 1.5 : 1))
                    .frame(width: w, height: 14)
                    .offset(x: x, y: y + 8)
            }
        }
        .onTapGesture { model.click(bar.path) }
        .help(help(bar))
        Color.clear.frame(width: 1, height: 1).id("bar." + bar.path).offset(x: x, y: y)
    }

    private func help(_ bar: P2RoadBar) -> String {
        let a = PMDate.short(PMDate.iso(bar.start)), b = PMDate.short(PMDate.iso(bar.end))
        return bar.start == bar.end ? "\(bar.title) · \(a)" : "\(bar.title) · \(a) – \(b)"
    }
}
