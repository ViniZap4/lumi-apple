import SwiftUI
import LumiKit

// Ciclo (SPEC-NAVEGACAO-PROJETOS §6, wave N3): the sprint ruler over two
// columns, Backlog │ the viewed cycle with its capacity bar and burndown
// strip. Keyboard first: every gesture is a key of the view model (`[c`
// `]c` `c` `L` `H` `C` `S` `X`); clicks only move the cursor or view a
// cycle. Quiet: empty columns, zero counts and missing values draw no
// chrome of their own. Tones are theme tone names (SPEC-CORES-TIPOS).

struct P2CycleView: View {
    @Bindable var model: P2ViewModel
    var panelInset: CGFloat = 0
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        let ramp = theme.ramp
        if !model.cyc.loaded {
            Text(L("projects2.cycle.calculating")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.cyc.cycles.isEmpty {
            P2Empty(icon: "calendar", text: L("projects2.cycle.empty"))
        } else {
            // the prototype's layout: the ruler, then Backlog │ the cycle
            // (1 : 1.25, 18 pt apart), two quiet rounded sections
            VStack(spacing: 0) {
                P2Ruler(model: model)
                GeometryReader { g in
                    let gap: CGFloat = 18
                    let inner = max(0, g.size.width - 2 * LumiSpace.sp4 - 2 * gap - 1)
                    HStack(alignment: .top, spacing: gap) {
                        if model.columns.count == 2 {
                            column(0, model.columns[0]).frame(width: inner / 2.25)
                            Rectangle().fill(ramp.hairlineSoft).frame(width: 1).frame(maxHeight: .infinity)
                            column(1, model.columns[1]).frame(width: inner * 1.25 / 2.25)
                        }
                    }
                    .padding(.horizontal, LumiSpace.sp4)
                }
                .padding(model.panelDock == .left ? .leading : .trailing, panelInset)
                .animation(motion.animation(.glide), value: panelInset)
                // the cycle column crossfades when the viewed cycle moves (≤ 120 ms)
                .animation(motion.animation(.gentle), value: model.cyc.viewed)
            }
        }
    }

    @ViewBuilder
    private func column(_ i: Int, _ col: P2Column) -> some View {
        let ramp = theme.ramp
        let focused = model.boardCol == i && !model.panelFocused
        VStack(alignment: .leading, spacing: 1) {
            if i == 0 {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(col.label).font(.system(size: LumiType.md, weight: .semibold)).foregroundStyle(focused ? ramp.ink1 : ramp.ink2)
                    Text(L("projects2.cycle.rank")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                    Spacer(minLength: 0)
                    let sum = col.rows.reduce(0) { $0 + ($1.est ?? 0) }
                    if sum > 0 { Text("Σ " + P2Fmt.num(sum)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(ramp.ink3) }
                }
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 10)
            } else {
                P2CycleHeader(model: model, focused: focused, points: col.rows.reduce(0) { $0 + ($1.est ?? 0) })
            }
            if col.rows.isEmpty {
                Text(L(i == 0 ? "projects2.cycle.backlog_empty" : "projects2.cycle.nothing_planned"))
                    .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                    .padding(.horizontal, 8).padding(.vertical, 6)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(col.rows) { r in P2LineRow(model: model, line: P2Line(row: r), tree: false, compact: true) }
                    }
                }
                .onChange(of: model.cursorPath) { _, p in
                    guard let p, col.rows.contains(where: { $0.path == p }) else { return }
                    withAnimation(motion.animation(.snappy)) { proxy.scrollTo(p) }
                }
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(focused ? theme.accent.opacity(0.22) : .clear, lineWidth: 1))
        .id(i == 1 ? "cycle:" + (model.cyc.viewed ?? "") : "backlog")
        .transition(motion.transition(.opacity))
    }
}

/// The viewed cycle's head (the prototype's `ccol-head`): name and
/// state; one quiet line with the state, goal and dates; the capacity bar
/// (points planned over capacity, only with a capacity) and the burndown
/// strip (only with dates), both from `cycle.report` (§6.1.1).
struct P2CycleHeader: View {
    @Bindable var model: P2ViewModel
    let focused: Bool
    /// The points of the issues in the cycle (the column's estimates).
    var points: Double = 0
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let c = model.viewedCycle
        let r = model.cyc.report
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(c?.name ?? "").font(.system(size: LumiType.md, weight: .semibold)).foregroundStyle(focused ? ramp.ink1 : ramp.ink2).lineLimit(1)
                if let c {
                    Text((c.state == "active" ? "● " : "") + L("projects2.cycle.state." + c.state))
                        .font(.system(size: LumiType.xs)).foregroundStyle(c.state == "active" ? theme.toneIcon("primary") : ramp.ink3)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 6)
            if let c {
                Text(Self.sub(c, report: r)).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).lineLimit(1)
                    .padding(.horizontal, 8).padding(.bottom, 10)
            }
            if let r, let cap = r.capacity, cap > 0 {
                let planned = max(points, r.planned)
                HStack(spacing: 10) {
                    Text(L("projects2.cycle.capacity")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                    P2LoadBar(load: planned / cap, height: 6)
                    Text(P2Fmt.num(planned) + "/" + P2Fmt.num(cap)).font(.system(size: LumiType.xs, design: .monospaced)).foregroundStyle(ramp.ink3)
                        .fixedSize()
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            if let r, r.burndown.count >= 2 {
                HStack(spacing: 10) {
                    Text(L("projects2.cycle.burndown")).font(.system(size: 11.5)).foregroundStyle(ramp.ink3)
                    P2BurndownChart(points: r.burndown, compact: true, today: c?.state == "active" ? Self.todayIndex(r) : nil)
                        .frame(width: 260, height: 46)
                    Text(Self.burnNote(c, r)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(ramp.ink3).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.bottom, 10)
            }
        }
    }

    /// "ativo · meta “…” · 7 dez → 18 dez · 11/11 pts entregues" (the
    /// delivered points once closed); empty parts drop.
    static func sub(_ c: PNCycle, report r: P2CycleReport?) -> String {
        var parts = [L("projects2.cycle.state." + c.state)]
        if !c.goal.isEmpty { parts.append(L("projects2.cycle.goal", c.goal)) }
        if !c.start.isEmpty, !c.end.isEmpty { parts.append(P2CycleText.dates(c.start, c.end)) }
        let planned = r?.planned ?? c.planned, done = r?.done ?? c.done
        if c.state != "planned", planned > 0 { parts.append(L("projects2.cycle.delivered", P2Fmt.num(done), P2Fmt.num(planned))) }
        return parts.joined(separator: " · ")
    }

    /// The last burndown day with a measured value (today, while active).
    static func todayIndex(_ r: P2CycleReport) -> Int? {
        r.burndown.lastIndex { $0.remaining != nil }
    }

    /// "dia 4 de 12" while active; else "12 dias · 11 pts".
    static func burnNote(_ c: PNCycle?, _ r: P2CycleReport) -> String {
        let days = r.burndown.count
        if c?.state == "active", let t = todayIndex(r) { return L("projects2.cycle.day_of", t + 1, days) }
        return L("projects2.cycle.days_pts", days, P2Fmt.num(r.done))
    }
}

enum P2CycleText {
    /// "7 de dez. → 18 de dez." in the chosen language.
    static func dates(_ start: String, _ end: String) -> String {
        "\(day(start)) → \(day(end))"
    }

    static func day(_ iso: String) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: iso) else { return iso }
        f.locale = L10n.locale
        f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate("dMMM")
        return f.string(from: d)
    }
}

/// Planned over capacity: `primary` up to 100 %, `warning` past it.
struct P2LoadBar: View {
    let load: Double
    var height: CGFloat = 4
    @Environment(\.theme) private var theme
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.ramp.ink3.opacity(0.25))
                Capsule().fill(load > 1 ? theme.toneIcon("warning") : theme.accent)
                    .frame(width: max(load > 0 ? 3 : 0, g.size.width * min(1, max(0, load))))
            }
        }
        .frame(height: height)
    }
}

/// The burndown: remaining (solid, up to today) over the ideal line
/// (hairline). `compact` is Ciclo's strip; Relatórios draws it tall.
struct P2BurndownChart: View {
    let points: [P2CycleReport.Point]
    var compact = false
    /// The day to mark (a thin warning line), while the cycle is active.
    var today: Int? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        let top = max(1, points.map { max($0.ideal, $0.remaining ?? 0) }.max() ?? 1)
        Canvas { ctx, size in
            guard points.count >= 2 else { return }
            func pt(_ i: Int, _ v: Double) -> CGPoint {
                CGPoint(x: size.width * CGFloat(i) / CGFloat(points.count - 1), y: size.height * (1 - CGFloat(v / top)))
            }
            var ideal = Path()
            for (i, p) in points.enumerated() { i == 0 ? ideal.move(to: pt(i, p.ideal)) : ideal.addLine(to: pt(i, p.ideal)) }
            ctx.stroke(ideal, with: .color(theme.ramp.ink3), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            var rem = Path()
            var started = false
            for (i, p) in points.enumerated() {
                guard let v = p.remaining else { break }
                if started { rem.addLine(to: pt(i, v)) } else { rem.move(to: pt(i, v)); started = true }
            }
            ctx.stroke(rem, with: .color(theme.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if let today, points.indices.contains(today) {
                let x = pt(today, 0).x
                ctx.stroke(Path { p in p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) },
                           with: .color(theme.toneIcon("warning").opacity(0.7)), lineWidth: 1)
            }
        }
        .accessibilityLabel(L("projects2.chart.burndown"))
    }
}

/// The sprint ruler (§6.1, the lab prototype's `ruler.js`): one 34 pt
/// row on a hairline track. The labelled window (5 / 3 / 1 cycles by
/// width) sits in its time slots around the viewed cycle, each label with
/// a 2 pt underline in its state tone (dashed when planned), the viewed one
/// on the accent wash and ring, a dot on the active one; every other cycle
/// is a tick whose height is its points (floor 0.18), merged per mark past
/// ~200 cycles. The window's fractional centre glides on the `glide`
/// spring (Reduce Motion: it jumps). Hover shows the cycle's card; a press
/// or a drag on the track views the nearest cycle (scrub).
struct P2Ruler: View {
    @Bindable var model: P2ViewModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var width: CGFloat = 800
    @State private var hover: Int?
    @State private var scrubbing = false

    static let height: CGFloat = 34

    var body: some View {
        let ramp = theme.ramp
        let cs = model.cyc.cycles
        let viewed = max(0, model.viewedIndex)
        // the window narrows (5 → 3 → 1) before any name is cut
        let labels = P2RulerFit.labels(cs.map { ($0.name, $0.state == "active") }, viewed: viewed, width: width)
        let win = ProjNavCycles.window(n: cs.count, viewed: viewed, labels: labels) ?? (0, 0, 0)
        HStack(spacing: 14) {
            if labels == 1, let c = cs.indices.contains(viewed) ? cs[viewed] : nil {
                // the compact stepper "‹ S91 · ativo ›" (same keys)
                Text("‹ \(c.name) · \(L("projects2.cycle.state." + c.state)) ›")
                    .font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            } else {
                P2RulerTrack(cycles: cs, ticks: ProjNavCycles.ticks(cs), viewed: viewed, active: ProjNavCycles.activeIndex(cs),
                             labels: labels, first: win.first, last: win.last, width: width, centre: Double(win.centre))
                    .animation(motion.animation(.glide), value: win.centre)
                    .frame(height: Self.height)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(p): if !scrubbing { hover = nearest(p.x, n: cs.count, labels: labels, centre: Double(win.centre)) }
                        case .ended: if !scrubbing { hover = nil }
                        }
                    }
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            scrubbing = true
                            let i = nearest(v.location.x, n: cs.count, labels: labels, centre: Double(win.centre))
                            hover = i
                            if let i, i != model.viewedIndex { model.viewCycle(path: cs[i].path) }
                        }
                        .onEnded { _ in scrubbing = false; hover = nil })
                    .overlay(alignment: .topLeading) { card(cs, labels: labels, centre: Double(win.centre)) }
            }
            Button { model.openCyclePicker() } label: {
                Text(L("projects2.cycle.all", cs.count)).font(.system(size: 11.5)).foregroundStyle(ramp.ink2)
                    .padding(.horizontal, 10).padding(.vertical, 1)
                    .overlay(Capsule().strokeBorder(ramp.hairline, lineWidth: 1))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("c")
            .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).cycles", action: { [model] in model.openCyclePicker() })
        }
        .padding(.horizontal, LumiSpace.sp4)
        .padding(.top, 6).padding(.bottom, 10)
        .zIndex(2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("projects2.view.cycle"))
        .accessibilityValue(model.viewedCycle.map { P2CycleText.spoken($0) } ?? "")
        .accessibilityAdjustableAction { d in model.stepCycle(d == .increment ? 1 : -1) }
    }

    /// The cycle nearest to x on the track (the scrub and the hover card).
    private func nearest(_ x: CGFloat, n: Int, labels: Int, centre: Double) -> Int? {
        let xs = ProjNavCycles.positions(n: n, labels: labels, centre: centre)
        let pct = Double(x / max(1, width)) * 100
        return xs.indices.min { abs(xs[$0] - pct) < abs(xs[$1] - pct) }
    }

    /// The hover card under the track (name · state, dates, goal, points).
    @ViewBuilder
    private func card(_ cs: [PNCycle], labels: Int, centre: Double) -> some View {
        if let i = hover, cs.indices.contains(i) {
            let ramp = theme.ramp
            let c = cs[i]
            let xs = ProjNavCycles.positions(n: cs.count, labels: labels, centre: centre)
            let x = min(max(0, width * CGFloat(xs[i]) / 100 - 100), max(0, width - 200))
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name + " · " + L("projects2.cycle.state." + c.state)).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                if !c.start.isEmpty, !c.end.isEmpty {
                    Text(P2CycleText.dates(c.start, c.end)).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                }
                if !c.goal.isEmpty { Text(c.goal).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2).lineLimit(2) }
                Text(c.state == "planned" ? L("projects2.cycle.planned_pts", P2Fmt.num(c.planned))
                     : L("projects2.cycle.delivered", P2Fmt.num(c.done), P2Fmt.num(c.planned)))
                    .font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(width: 200, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ramp.surface2))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ramp.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: 14, y: 8)
            .offset(x: x, y: Self.height + 6)
            .allowsHitTesting(false)
            .transition(motion.transition(.opacity))
        }
    }
}

/// How many cycles the ruler labels (§6.1, owner 2026-12-18): the width's
/// count (5 / 3 / 1), narrowed by two while a label other than the viewed
/// one would not fit its slot (the viewed name always shows in full, its
/// overflow taken half from each neighbour). One label is the compact
/// stepper, which shows the full name.
enum P2RulerFit {
    static var font: MarkdownPlatformFont { .systemFont(ofSize: 12.5, weight: .semibold) }
    /// Padding (9 + 9) and the active dot (6 + 5).
    static func width(_ name: String, active: Bool) -> CGFloat {
        (name as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 18 + (active ? 11 : 0)
    }
    /// The narrowest a label may be cut to ("Sprint…24").
    static var minLabel: CGFloat { ("Sprint…24" as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }

    static func labels(_ cycles: [(name: String, active: Bool)], viewed: Int, width: CGFloat) -> Int {
        let n = cycles.count
        var l = ProjNavCycles.labels(width: Double(width))
        while l > 1 {
            guard let w = ProjNavCycles.window(n: n, viewed: viewed, labels: l) else { return l }
            let shown = w.last - w.first + 1
            let slot = l >= n ? width / CGFloat(max(1, n)) : width * CGFloat(ProjNavCycles.labelShare / 100) / CGFloat(l)
            let gap: CGFloat = 8
            let v = min(max(viewed, 0), n - 1)
            let over = max(0, Self.width(cycles[v].name, active: cycles[v].active) - (slot - gap))
            let fits = (w.first...w.last).allSatisfy { i in
                i == v || Self.width(cycles[i].name, active: cycles[i].active) <= slot - gap - (abs(i - v) == 1 ? over / 2 : 0)
            }
            if fits || shown <= 1 { return l }
            l -= 2
        }
        return 1
    }
}

/// The ruler's track for a fractional window centre: SwiftUI animates
/// `centre` on the glide spring and lays every frame out from it, so the
/// labels and ticks slide together (positions are continuous in it).
struct P2RulerTrack: View, @preconcurrency Animatable {
    let cycles: [PNCycle]
    let ticks: [PNTick]
    let viewed: Int
    let active: Int
    let labels: Int
    let first: Int
    let last: Int
    let width: CGFloat
    var centre: Double
    @Environment(\.theme) private var theme

    var animatableData: Double {
        get { centre }
        set { centre = newValue }
    }

    /// Tick heights (prototype: 4 pt + h × 22 pt).
    static func tickHeight(_ h: Double) -> CGFloat { 4 + CGFloat(h) * 22 }

    var body: some View {
        let ramp = theme.ramp
        let n = cycles.count
        let xs = ProjNavCycles.positions(n: n, labels: labels, centre: centre)
        let m = ProjNavCycles.groupSize(n: n, labels: labels, track: Double(width), minPitch: ProjNavCycles.minPitchPx)
        let buckets = ProjNavCycles.buckets(ticks, first: first, last: last, m: m)
        // a label never spills into its neighbour's slot (long names truncate)
        let slot = labels >= n ? width / CGFloat(max(1, n)) : width * CGFloat(ProjNavCycles.labelShare / 100) / CGFloat(labels)
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(ramp.hairline).frame(height: 1)
            Canvas { ctx, size in
                for b in buckets where xs.indices.contains(b.from) && xs.indices.contains(b.to) {
                    let x = size.width * CGFloat((b.from...b.to).map { xs[$0] }.reduce(0, +) / Double(b.to - b.from + 1)) / 100
                    let h = Self.tickHeight(b.height)
                    let strong = b.tone == "primary"
                    let w: CGFloat = strong || b.style == "outline" ? 3 : 2
                    let rect = CGRect(x: x - w / 2, y: size.height - 1 - h, width: w, height: h)
                    let color = theme.toneIcon(b.tone)
                    let path = Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: 1, topTrailing: 1))
                    switch b.style {
                    case "outline": ctx.stroke(path, with: .color(color.opacity(0.45)), lineWidth: 1)
                    case "dotted":
                        ctx.stroke(Path { p in p.move(to: CGPoint(x: x, y: size.height - 1)); p.addLine(to: CGPoint(x: x, y: size.height - 1 - h)) },
                                   with: .color(color.opacity(0.6)), style: StrokeStyle(lineWidth: w, dash: [1.5, 2]))
                    default: ctx.fill(path, with: .color(color.opacity(strong ? 1 : 0.75)))
                    }
                }
            }
            ForEach(Array(cycles.enumerated()), id: \.element.path) { i, c in
                if i >= first, i <= last, xs.indices.contains(i) {
                    // the viewed name always in full; the others fit their
                    // slots (P2RulerFit), a cut is the last resort
                    label(c, ticks.indices.contains(i) ? ticks[i] : nil, on: i == viewed, isActive: i == active,
                          slot: i == viewed ? .infinity : slot)
                        .alignmentGuide(HorizontalAlignment.leading) { d in d.width / 2 - width * CGFloat(xs[i]) / 100 }
                        .alignmentGuide(VerticalAlignment.bottom) { d in d[.bottom] + 6 }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    private func label(_ c: PNCycle, _ t: PNTick?, on: Bool, isActive: Bool, slot: CGFloat) -> some View {
        let ramp = theme.ramp
        let planned = c.state == "planned"
        let tone = theme.toneIcon(isActive ? "primary" : (t?.tone ?? "muted"))
        return HStack(spacing: 5) {
            if isActive { Circle().fill(theme.toneIcon("primary")).frame(width: 6, height: 6) }
            Text(c.name).font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(on ? ramp.ink1 : planned ? ramp.ink3 : ramp.ink2)
                .lineLimit(1).truncationMode(.middle)
        }
        // never cut to a stub: at least "Sprint…24"-wide
        .frame(maxWidth: max(P2RulerFit.minLabel, slot - 8 - 18))
        .padding(.horizontal, 9).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(on ? theme.accent.opacity(0.18) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(on ? theme.accent.opacity(0.55) : .clear, lineWidth: 1))
        .overlay(alignment: .bottom) {
            // the 2 pt underline in the state tone (dashed when planned)
            Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 400, y: 0)) }
                .stroke(tone.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: planned ? [3, 2] : []))
                .frame(height: 2)
                .clipped()
        }
        // its slot on the track: a short stem from the underline down
        .overlay(alignment: .bottom) {
            Rectangle().fill(tone.opacity(planned ? 0.45 : 0.7)).frame(width: isActive ? 3 : 2, height: 5).offset(y: 5)
        }
        .fixedSize()
    }
}

extension P2CycleText {
    /// The hover card's text: name, state, dates, goal and the points.
    static func hover(_ c: PNCycle) -> String {
        var parts = [c.name + " · " + L("projects2.cycle.state." + c.state)]
        if !c.start.isEmpty, !c.end.isEmpty { parts.append(dates(c.start, c.end)) }
        if !c.goal.isEmpty { parts.append(c.goal) }
        parts.append(c.state == "planned" ? L("projects2.cycle.planned_pts", P2Fmt.num(c.planned))
                     : L("projects2.cycle.delivered", P2Fmt.num(c.done), P2Fmt.num(c.planned)))
        return parts.joined(separator: "\n")
    }

    /// "S91, ativo, 7 de 21 pontos"-like value for VoiceOver.
    static func spoken(_ c: PNCycle) -> String {
        c.name + ", " + L("projects2.cycle.state." + c.state) + ", " + L("projects2.cycle.delivered", P2Fmt.num(c.done), P2Fmt.num(c.planned))
    }
}

// MARK: - the cycle picker (`c`, §6.4) and the carry prompt (`X`, §6.2.1)

struct P2CyclePickerCard: View {
    @Bindable var model: P2ViewModel
    let picker: P2CyclePicker
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let rows = model.cyclePickerRows
        let byPath = Dictionary(model.cyc.cycles.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(ramp.ink3)
                Text(picker.query.isEmpty ? L("projects2.cycle.picker.prompt") : picker.query)
                    .font(.system(size: LumiType.sm)).foregroundStyle(picker.query.isEmpty ? ramp.ink3 : ramp.ink1)
                Spacer(minLength: 0)
            }
            .padding(LumiSpace.sp3)
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, r in row(r, byPath[r.path]).id(r.kind == "cycle" ? r.path : "group:" + r.key) }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: picker.cursor) { _, c in proxy.scrollTo(c) }
            }
            .frame(maxHeight: 380)
        }
        .frame(width: 380)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).stroke(ramp.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .padding(.top, 60)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func row(_ r: PNPickerRow, _ c: PNCycle?) -> some View {
        let ramp = theme.ramp
        switch r.kind {
        case "label":
            Text(L(r.key == "planned" ? "projects2.cycle.picker.planned" : "projects2.cycle.picker.closed", r.count))
                .font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink3)
                .padding(.horizontal, LumiSpace.sp3).padding(.top, 8).padding(.bottom, 2)
        case "group":
            let on = picker.cursor == "group:" + r.key
            HStack(spacing: 6) {
                Image(systemName: r.open ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(ramp.ink3)
                Text(P2CyclePickerText.group(r)).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LumiSpace.sp3).frame(height: 24)
            .background(on ? ramp.surface3 : .clear)
        default:
            let on = picker.cursor == r.path
            HStack(spacing: 8) {
                if c?.state == "active" { Circle().fill(theme.toneIcon("primary")).frame(width: 5, height: 5) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.name).font(.system(size: LumiType.sm, weight: on ? .semibold : .regular)).foregroundStyle(ramp.ink1).lineLimit(1)
                    if let g = c?.goal, !g.isEmpty { Text(g).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if let c, !c.start.isEmpty, !c.end.isEmpty {
                    Text(P2CycleText.dates(c.start, c.end)).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).fixedSize()
                }
                if let c, c.planned > 0 {
                    P2LoadBar(load: c.state == "planned" ? 0 : c.done / c.planned).frame(width: 40)
                }
            }
            .padding(.horizontal, LumiSpace.sp3).frame(height: 36)
            .background(on ? ramp.surface3 : .clear)
            .contentShape(Rectangle())
            .onTapGesture { model.viewCycle(path: r.path); model.closeCyclePicker() }
        }
    }
}

enum P2CyclePickerText {
    static func group(_ r: PNPickerRow) -> String {
        if r.key == "none" { return L("projects2.cycle.picker.no_date", r.count) }
        let parts = r.key.split(separator: "-")
        let year = parts.first.map(String.init) ?? r.key
        let q = parts.count > 1 ? String(parts[1].dropFirst()) : ""
        return L("projects2.cycle.picker.quarter", year, q, r.count)
    }
}

struct P2CarryCard: View {
    @Bindable var model: P2ViewModel
    let prompt: P2CarryPrompt
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let name = model.cyc.cycles.first { $0.path == prompt.cycle }?.name ?? ""
        let next = prompt.next.flatMap { p in model.cyc.cycles.first { $0.path == p }?.name }
        VStack(alignment: .leading, spacing: 0) {
            Text(L("projects2.cycle.carry.title", name)).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                .padding(LumiSpace.sp3)
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            option(0, next.map { L("projects2.cycle.carry.next", prompt.open, $0) } ?? L("projects2.cycle.carry.no_next"), enabled: next != nil)
            option(1, L("projects2.cycle.carry.backlog", prompt.open), enabled: true)
        }
        .frame(width: 340)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).stroke(ramp.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .padding(.top, 60)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func option(_ i: Int, _ text: String, enabled: Bool) -> some View {
        let ramp = theme.ramp
        let on = prompt.cursor == i
        return HStack {
            Text(text).font(.system(size: LumiType.sm)).foregroundStyle(enabled ? ramp.ink1 : ramp.ink3)
            Spacer(minLength: 0)
            if on { Text("⏎").font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
        }
        .padding(.horizontal, LumiSpace.sp3).frame(height: 32)
        .background(on ? ramp.surface3 : .clear)
    }
}

// MARK: - Relatórios (§6.1.1): velocity, burndown, counts; `t` reads a table

struct P2Reports: View {
    @Bindable var model: P2ViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: LumiSpace.sp4) {
            HStack(spacing: LumiSpace.sp4) {
                ForEach(P2Chart.allCases, id: \.rawValue) { c in
                    Text(title(c)).font(.system(size: LumiType.xs, weight: model.chart == c ? .semibold : .regular))
                        .foregroundStyle(model.chart == c ? ramp.ink1 : ramp.ink3)
                }
                Spacer(minLength: 0)
            }
            Group {
                switch model.chart {
                case .velocity: velocity
                case .burndown: burndown
                case .counts: counts
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
        }
        .padding(LumiSpace.sp5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func title(_ c: P2Chart) -> String {
        switch c {
        case .velocity: return L("projects2.chart.velocity")
        case .burndown: return L("projects2.chart.burndown")
        case .counts: return L("projects2.chart.counts")
        }
    }

    @ViewBuilder
    private var velocity: some View {
        let ramp = theme.ramp
        let v = model.velocity
        if !model.cyc.loaded {
            Text(L("projects2.cycle.calculating")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
        } else if v.bars.isEmpty {
            Text(L("projects2.chart.no_closed")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
        } else if model.cyc.table {
            table([L("projects2.chart.col.cycle"), L("projects2.chart.col.delivered"), L("projects2.chart.col.planned")],
                  v.bars.map { [$0.name, P2Fmt.num($0.done), P2Fmt.num($0.planned)] })
        } else {
            let top = max(1, v.bars.map { max($0.done, $0.planned) }.max() ?? 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("projects2.chart.average", P2Fmt.num(v.average))).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(v.bars.suffix(12)) { c in
                        VStack(spacing: 3) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 2).stroke(ramp.hairline, lineWidth: 1)
                                    .frame(width: 18, height: 120 * CGFloat(c.planned / top))
                                RoundedRectangle(cornerRadius: 2).fill(theme.toneIcon(c.under ? "warning" : "primary"))
                                    .frame(width: 18, height: max(2, 120 * CGFloat(c.done / top)))
                            }
                            .frame(height: 120, alignment: .bottom)
                            Text(c.name).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).lineLimit(1)
                                .truncationMode(.head).frame(width: 72)
                        }
                        .help(P2CycleText.hover(c))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var burndown: some View {
        let ramp = theme.ramp
        if let r = model.cyc.report, r.burndown.count >= 2 {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.viewedCycle?.name ?? "").font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink2)
                if model.cyc.table {
                    table([L("projects2.chart.col.date"), L("projects2.chart.col.ideal"), L("projects2.chart.col.remaining")],
                          r.burndown.map { [$0.date, P2Fmt.num($0.ideal), $0.remaining.map(P2Fmt.num) ?? ""] })
                } else {
                    P2BurndownChart(points: r.burndown).frame(height: 160)
                    HStack {
                        Text(P2CycleText.day(r.burndown.first?.date ?? ""))
                        Spacer(minLength: 0)
                        if r.planned > 0 { Text(L("projects2.cycle.delivered", P2Fmt.num(r.done), P2Fmt.num(r.planned))) }
                        Spacer(minLength: 0)
                        Text(P2CycleText.day(r.burndown.last?.date ?? ""))
                    }
                    .font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                }
            }
        } else {
            Text(L("projects2.chart.no_dates")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
        }
    }

    @ViewBuilder
    private var counts: some View {
        let ramp = theme.ramp
        // read once per load (P2IssueCounts), never per render
        let c = model.cyc.counts
        let per = c.perStatus.compactMap { p in model.registry.statuses.first { $0.id == p.status }.map { ($0, p.count) } }
        if model.cyc.table {
            table([L("projects2.chart.col.status"), L("projects2.chart.col.issues")], per.map { [$0.0.name, "\($0.1)"] })
        } else {
            VStack(alignment: .leading, spacing: LumiSpace.sp3) {
                HStack(spacing: LumiSpace.sp5) {
                    stat(L("projects2.reports.open"), c.open)
                    stat(L("projects2.reports.done"), c.done)
                    stat(L("projects2.reports.total"), c.total)
                }
                ForEach(per, id: \.0.id) { s, n in
                    HStack(spacing: LumiSpace.sp2) {
                        Image(systemName: p2StatusSymbol(s.category)).font(.system(size: 11)).foregroundStyle(p2StatusColor(s.category, theme))
                        Text(s.name).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2).frame(width: 90, alignment: .leading)
                        P2Meter(value: c.total == 0 ? 0 : Double(n) / Double(c.total)).frame(width: 160)
                        Text("\(n)").font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3)
                    }
                }
            }
        }
    }

    private func stat(_ label: String, _ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.system(size: LumiType.xl, weight: .semibold)).foregroundStyle(theme.ramp.ink1)
            Text(label).font(.system(size: LumiType.xxs)).foregroundStyle(theme.ramp.ink3)
        }
    }

    /// A chart's table (`t`): plain rows, monospaced numbers.
    private func table(_ head: [String], _ rows: [[String]]) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(head.indices, id: \.self) { i in
                    Text(head[i]).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink3)
                        .frame(width: i == 0 ? 160 : 90, alignment: i == 0 ? .leading : .trailing)
                }
            }
            .frame(height: 22)
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(rows[r].indices, id: \.self) { i in
                        Text(rows[r][i]).font(.system(size: LumiType.xs, design: i == 0 ? .default : .monospaced)).foregroundStyle(ramp.ink1)
                            .lineLimit(1).frame(width: i == 0 ? 160 : 90, alignment: i == 0 ? .leading : .trailing)
                    }
                }
                .frame(height: 22)
            }
        }
    }
}
