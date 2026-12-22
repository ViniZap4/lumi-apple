import SwiftUI
import LumiKit

// Roadmap (SPEC-PROJECTS §4.4): a timeline from `roadmap.read` — sprints
// as bands, milestones as diamonds, epics as bars from start to target, a
// today line. Dragging an item (or h/l, H/L on the selected row) changes
// its dates through `note.meta.set` (`due`, `start`, `target`); bar edges
// move one date. w / m switch weeks / months, t scrolls to today.

struct ProjectRoadmapView: View {
    @Bindable var model: ProjectSheetModel
    @State private var drag: (index: Int, mode: RoadmapModel.DragMode, days: Int)?
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    static let labelWidth: CGFloat = 200
    static let rowHeight: CGFloat = 34
    static let axisHeight: CGFloat = 26
    static let bandHeight: CGFloat = 30

    var body: some View {
        let ramp = theme.ramp
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            if model.roadmap == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.roadItems.isEmpty && model.roadBands.isEmpty {
                Text(L("projects.roadmap.empty"))
                    .font(.callout).foregroundStyle(ramp.ink3).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        labels
                        timeline
                    }
                }
            }
        }
        .foregroundStyle(ramp.ink1)
    }

    private var toolbar: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp3) {
            Picker("", selection: $model.zoom) {
                ForEach(RoadmapZoom.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
            Button(L("projects.roadmap.today")) { model.scrollToTodayTick += 1 }.buttonStyle(.plain).font(.system(size: LumiType.xs, weight: .medium))
            HStack(spacing: LumiSpace.sp3) {
                legend(AnyView(RoundedRectangle(cornerRadius: 2).fill(ramp.surface3).frame(width: 14, height: 8)), L("projects.field.sprint"))
                legend(AnyView(Image(systemName: "diamond.fill").font(.system(size: 9)).foregroundStyle(theme.info)), "Marco")
                legend(AnyView(Capsule().fill(theme.accent).frame(width: 14, height: 5)), L("projects.field.epic"))
                legend(AnyView(Rectangle().fill(theme.error).frame(width: 2, height: 11)), L("projects.chart.today"))
            }
            Spacer()
            Text(L("projects.hints.roadmap"))
                .font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
        }
        .padding(.horizontal, LumiSpace.sp4).padding(.vertical, LumiSpace.sp2)
    }

    private func legend(_ swatch: AnyView, _ t: String) -> some View {
        HStack(spacing: 4) {
            swatch
            Text(t).font(.system(size: LumiType.xxs)).foregroundStyle(theme.ramp.ink2)
        }
    }

    private var labels: some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Self.axisHeight)
            Text("SPRINTS").font(.system(size: LumiType.xxs, weight: .semibold)).tracking(0.8).foregroundStyle(ramp.ink3)
                .frame(height: Self.bandHeight).padding(.leading, LumiSpace.sp3)
            ForEach(Array(model.roadItems.enumerated()), id: \.element.id) { i, it in
                HStack(spacing: 6) {
                    if it.kind == .milestone {
                        Image(systemName: "diamond.fill").font(.system(size: 7)).foregroundStyle(PMStyle.state(it.state, theme))
                    } else {
                        Capsule().fill(PMStyle.epic(it.color, theme)).frame(width: 8, height: 3)
                    }
                    Text(it.title).font(.system(size: LumiType.sm)).lineLimit(1)
                    Spacer()
                }
                .padding(.leading, LumiSpace.sp3)
                .frame(height: Self.rowHeight)
                .background(model.roadSelected == i ? theme.selectedBackground : .clear)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.onOpen(it.path, false) }
                .onTapGesture { model.roadSelected = i }
            }
        }
        .frame(width: Self.labelWidth)
        .overlay(alignment: .trailing) { Rectangle().fill(theme.ramp.hairlineSoft).frame(width: 1) }
    }

    private var timeline: some View {
        let scale = model.roadScale
        let ramp = theme.ramp
        let today = PMDate.day(model.roadmap?.today.isEmpty == false ? model.roadmap!.today : model.today) ?? 0
        let rows = CGFloat(model.roadItems.count)
        let height = Self.axisHeight + Self.bandHeight + rows * Self.rowHeight + 8
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    // Grid and axis.
                    ForEach(scale.ticks, id: \.day) { t in
                        Rectangle().fill(t.major ? ramp.hairline : ramp.hairlineSoft).frame(width: 1, height: height - 14)
                            .offset(x: t.x, y: 14)
                        Text(t.label).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).fixedSize()
                            .offset(x: t.x + 4, y: 4)
                    }
                    // Selected row wash.
                    if let s = model.roadSelected {
                        Rectangle().fill(theme.selectedBackground).frame(width: scale.width, height: Self.rowHeight)
                            .offset(y: Self.axisHeight + Self.bandHeight + CGFloat(s) * Self.rowHeight)
                    }
                    // Sprint bands (a column wash through every row).
                    ForEach(model.roadBands) { b in
                        let x = scale.x(b.start), w = max(scale.pxPerDay, scale.x(b.end + 1) - x)
                        Rectangle().fill(b.current ? ramp.accentWash : ramp.surface1.opacity(0.0))
                            .frame(width: w, height: height - Self.axisHeight)
                            .offset(x: x, y: Self.axisHeight)
                        Text(b.name).font(.system(size: LumiType.xxs, weight: b.current ? .semibold : .regular)).lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(width: max(0, w - 3), height: Self.bandHeight - 8, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 4).fill(b.closed ? ramp.surface2 : ramp.surface3))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(b.current ? theme.accent : ramp.hairlineSoft, lineWidth: 1))
                            .foregroundStyle(b.closed ? ramp.ink3 : ramp.ink1)
                            .offset(x: x + 1, y: Self.axisHeight + 4)
                            .help(b.goal.map { "\(b.name): \($0)" } ?? b.name)
                    }
                    // Items.
                    ForEach(Array(model.roadItems.enumerated()), id: \.element.id) { i, it in
                        item(i, it, scale)
                    }
                    // Today.
                    Rectangle().fill(theme.error).frame(width: 2, height: height - 14)
                        .offset(x: scale.x(today) + scale.pxPerDay / 2 - 1, y: 14)
                    Text(L("projects.roadmap.today_tick")).font(.system(size: 9)).foregroundStyle(theme.toneText("danger"))
                        .offset(x: scale.x(today) + scale.pxPerDay / 2 + 3, y: height - 18)
                    Color.clear.frame(width: 1, height: 1).id("today").offset(x: scale.x(today))
                }
                .frame(width: scale.width, height: height, alignment: .topLeading)
            }
            .defaultScrollAnchor(UnitPoint(x: min(1, max(0, scale.x(today) / max(1, scale.width))), y: 0))
            .onAppear { proxy.scrollTo("today", anchor: .center) }
            .onChange(of: model.scrollToTodayTick) { _, _ in
                if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo("today", anchor: .center) } } else { proxy.scrollTo("today", anchor: .center) }
            }
            .onChange(of: model.zoom) { _, _ in proxy.scrollTo("today", anchor: .center) }
        }
    }

    @ViewBuilder
    private func item(_ i: Int, _ it0: RoadItem, _ scale: RoadmapScale) -> some View {
        let ramp = theme.ramp
        let live = drag.map { $0.index == i ? RoadmapModel.applying(RoadmapModel.change(it0, $0.mode, days: $0.days), to: it0) : it0 } ?? it0
        let y = Self.axisHeight + Self.bandHeight + CGFloat(i) * Self.rowHeight
        if let s = live.start, let e = live.end {
            if live.kind == .milestone {
                let cx = scale.x(s) + scale.pxPerDay / 2
                HStack(spacing: 6) {
                    Image(systemName: "diamond.fill").font(.system(size: 15))
                        .foregroundStyle(PMStyle.state(live.state, theme))
                        .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                    Text(live.title).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink1).fixedSize()
                }
                .offset(x: cx - 8, y: y + 8)
                .gesture(dragGesture(i, .move, scale))
                .onTapGesture { model.roadSelected = i }
                .help("\(live.title) · " + L("projects.date.due") + " \(PMDate.short(PMDate.iso(s)))")
            } else {
                let x = scale.x(s), w = max(scale.pxPerDay, scale.x(e + 1) - x)
                let tint = PMStyle.epic(live.color, theme)
                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.28))
                        RoundedRectangle(cornerRadius: 4).fill(tint).frame(width: w * Double(live.percent) / 100)
                        RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(0.8), lineWidth: 1)
                        HStack(spacing: 0) {
                            Color.clear.frame(width: 6).contentShape(Rectangle()).gesture(dragGesture(i, .start, scale))
                            Spacer(minLength: 0)
                            Color.clear.frame(width: 6).contentShape(Rectangle()).gesture(dragGesture(i, .end, scale))
                        }
                    }
                    .frame(width: w, height: 16)
                    .gesture(dragGesture(i, .move, scale))
                    Text(live.title).font(.system(size: LumiType.xs)).fixedSize()
                    Text("\(live.percent)%").font(.system(size: LumiType.xxs).monospacedDigit()).foregroundStyle(ramp.ink3).fixedSize()
                }
                .offset(x: x, y: y + 9)
                .onTapGesture { model.roadSelected = i }
                .help("\(live.title) · \(PMDate.short(PMDate.iso(s))) – \(PMDate.short(PMDate.iso(e)))")
            }
        } else {
            Text(L("projects.roadmap.no_date")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink4).offset(x: 8, y: y + 10)
        }
    }

    private func dragGesture(_ i: Int, _ mode: RoadmapModel.DragMode, _ scale: RoadmapScale) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                guard !model.readOnly else { return }
                model.roadSelected = i
                drag = (i, mode, Int((v.translation.width / scale.pxPerDay).rounded()))
            }
            .onEnded { v in
                let days = Int((v.translation.width / scale.pxPerDay).rounded())
                drag = nil
                model.shiftRoadItem(i, mode: mode, days: days, delay: .zero)
            }
    }
}
