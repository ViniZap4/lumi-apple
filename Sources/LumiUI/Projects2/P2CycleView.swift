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
            VStack(spacing: 0) {
                P2Ruler(model: model)
                Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
                HStack(alignment: .top, spacing: 0) {
                    if model.columns.count == 2 {
                        column(0, model.columns[0])
                        Rectangle().fill(ramp.hairlineSoft).frame(width: 1)
                        column(1, model.columns[1])
                    }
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
        VStack(alignment: .leading, spacing: 0) {
            if i == 0 {
                HStack(spacing: 6) {
                    Text(col.label).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(focused ? ramp.ink1 : ramp.ink2)
                    if !col.rows.isEmpty { Text("\(col.rows.count)").font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, LumiSpace.sp4).frame(height: 30)
            } else {
                P2CycleHeader(model: model, focused: focused)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(col.rows) { r in P2LineRow(model: model, line: P2Line(row: r), tree: false, compact: true) }
                    }
                    .padding(.vertical, LumiSpace.sp1)
                }
                .onChange(of: model.cursorPath) { _, p in
                    guard let p, col.rows.contains(where: { $0.path == p }) else { return }
                    withAnimation(motion.animation(.snappy)) { proxy.scrollTo(p) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .id(i == 1 ? "cycle:" + (model.cyc.viewed ?? "") : "backlog")
        .transition(motion.transition(.opacity))
    }
}

/// The viewed cycle's head: name, state, dates and goal; the capacity bar
/// (planned over capacity, only with a capacity) and the burndown strip
/// (only with dates). Points are the project's (§6.1.1).
struct P2CycleHeader: View {
    @Bindable var model: P2ViewModel
    let focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let c = model.viewedCycle
        let r = model.cyc.report
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if c?.state == "active" { Circle().fill(theme.toneIcon("primary")).frame(width: 6, height: 6) }
                Text(c?.name ?? "").font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(focused ? ramp.ink1 : ramp.ink2).lineLimit(1)
                if let c { Text(L("projects2.cycle.state." + c.state)).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
                if let c, !c.start.isEmpty, !c.end.isEmpty {
                    Text(P2CycleText.dates(c.start, c.end)).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let r, r.planned > 0 {
                    Text(L("projects2.cycle.delivered", P2Fmt.num(r.done), P2Fmt.num(r.planned)))
                        .font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3).lineLimit(1)
                }
            }
            if let g = c?.goal, !g.isEmpty {
                Text(g).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).lineLimit(1)
            }
            if let r, let cap = r.capacity, cap > 0 {
                HStack(spacing: 6) {
                    P2LoadBar(load: r.load ?? 0)
                    Text(L("projects2.cycle.load", P2Fmt.num(r.planned), P2Fmt.num(cap)))
                        .font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3).fixedSize()
                }
            }
            if let r, r.burndown.count >= 2 {
                P2BurndownChart(points: r.burndown, compact: true).frame(height: 26)
            }
        }
        .padding(.horizontal, LumiSpace.sp4).padding(.vertical, 6)
        .frame(minHeight: 30)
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
    @Environment(\.theme) private var theme
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.ramp.hairline)
                Capsule().fill(theme.toneIcon(load > 1 ? "warning" : "primary"))
                    .frame(width: max(load > 0 ? 3 : 0, g.size.width * min(1, max(0, load))))
            }
        }
        .frame(height: 4)
    }
}

/// The burndown: remaining (solid, up to today) over the ideal line
/// (hairline). `compact` is Ciclo's strip; Relatórios draws it tall.
struct P2BurndownChart: View {
    let points: [P2CycleReport.Point]
    var compact = false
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
            ctx.stroke(ideal, with: .color(theme.ramp.ink3.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var rem = Path()
            var started = false
            for (i, p) in points.enumerated() {
                guard let v = p.remaining else { break }
                if started { rem.addLine(to: pt(i, v)) } else { rem.move(to: pt(i, v)); started = true }
            }
            ctx.stroke(rem, with: .color(theme.toneIcon("primary")), lineWidth: compact ? 1.5 : 2)
        }
        .accessibilityLabel(L("projects2.chart.burndown"))
    }
}

/// The sprint ruler (§6.1): the labelled window of up to five cycles and
/// every other cycle as a tick (merged when closer than 2 pt). A click
/// views the nearest cycle; the window glides on the `glide` spring.
struct P2Ruler: View {
    @Bindable var model: P2ViewModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var width: CGFloat = 800

    var body: some View {
        let ramp = theme.ramp
        let cs = model.cyc.cycles
        let viewed = max(0, model.viewedIndex)
        let labels = ProjNavCycles.labels(width: Double(width))
        let win = ProjNavCycles.window(n: cs.count, viewed: viewed, labels: labels) ?? (0, 0, 0)
        let xs = ProjNavCycles.positions(n: cs.count, labels: labels, centre: Double(win.centre))
        let ticks = ProjNavCycles.ticks(cs)
        let m = ProjNavCycles.groupSize(n: cs.count, labels: labels, track: Double(width), minPitch: ProjNavCycles.minPitchPx)
        let buckets = ProjNavCycles.buckets(ticks, first: win.first, last: win.last, m: m)
        HStack(spacing: LumiSpace.sp3) {
            if labels == 1, let c = cs.indices.contains(viewed) ? cs[viewed] : nil {
                // the compact stepper "‹ S91 · ativo ›" (same keys)
                Text("‹ \(c.name) · \(L("projects2.cycle.state." + c.state)) ›")
                    .font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                    .frame(maxWidth: .infinity)
            } else {
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in
                        for b in buckets {
                            let x = size.width * CGFloat((b.from...b.to).map { xs[$0] }.reduce(0, +) / Double(b.to - b.from + 1)) / 100
                            let h = max(3, (size.height - 8) * CGFloat(b.height))
                            let rect = CGRect(x: x - 1, y: size.height - h, width: ticks.indices.contains(b.from) && b.tone == "primary" ? 3 : 2, height: h)
                            let color = theme.toneIcon(b.tone)
                            switch b.style {
                            case "outline": ctx.stroke(Path(rect), with: .color(color.opacity(0.6)), lineWidth: 0.5)
                            case "dotted": ctx.fill(Path(rect), with: .color(color.opacity(0.35)))
                            default: ctx.fill(Path(rect), with: .color(color.opacity(b.tone == "muted" ? 0.55 : 1)))
                            }
                        }
                    }
                    ForEach(win.first...win.last, id: \.self) { i in
                        if cs.indices.contains(i) {
                            label(cs[i], ticks[i], on: i == viewed)
                                .position(x: width * CGFloat(xs[i]) / 100, y: 17)
                        }
                    }
                }
                .frame(height: 34)
                .contentShape(Rectangle())
                .onTapGesture { p in
                    // snap to the nearest cycle by x
                    let pct = Double(p.x / max(1, width)) * 100
                    if let i = xs.indices.min(by: { abs(xs[$0] - pct) < abs(xs[$1] - pct) }) { model.viewCycle(path: cs[i].path) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .animation(motion.animation(.glide), value: win.centre)
            }
            Button { model.openCyclePicker() } label: {
                Text(L("projects2.cycle.all", cs.count)).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("c")
            .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).cycles", action: { [model] in model.openCyclePicker() })
        }
        .padding(.horizontal, LumiSpace.sp4)
        .frame(height: 38)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("projects2.view.cycle"))
        .accessibilityValue(model.viewedCycle.map { P2CycleText.spoken($0) } ?? "")
        .accessibilityAdjustableAction { d in model.stepCycle(d == .increment ? 1 : -1) }
    }

    private func label(_ c: PNCycle, _ t: PNTick, on: Bool) -> some View {
        let ramp = theme.ramp
        let tone = theme.toneIcon(c.state == "active" ? "primary" : t.tone)
        return HStack(spacing: 3) {
            if c.state == "active" { Circle().fill(theme.toneIcon("primary")).frame(width: 5, height: 5) }
            Text(c.name).font(.system(size: LumiType.xxs, weight: on ? .semibold : .regular)).foregroundStyle(on ? ramp.ink1 : ramp.ink2)
                .lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(on ? theme.accent.opacity(0.14) : .clear))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.sm).stroke(on ? theme.accent.opacity(0.5) : .clear, lineWidth: 0.5))
        .overlay(alignment: .bottom) {
            Rectangle().fill(tone).frame(height: 2).opacity(c.state == "planned" ? 0.5 : 1)
                .mask(c.state == "planned" ? AnyView(HStack(spacing: 2) { ForEach(0..<12, id: \.self) { _ in Rectangle().frame(width: 3) } }) : AnyView(Rectangle()))
        }
        .fixedSize()
        .help(P2CycleText.hover(c))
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
        let rows = model.book?.list(query: "status:all", project: model.isOverview ? "" : model.scope) ?? []
        let per = model.registry.statuses.map { s in (s, rows.filter { model.registry.status($0.status)?.id == s.id }.count) }.filter { $0.1 > 0 }
        if model.cyc.table {
            table([L("projects2.chart.col.status"), L("projects2.chart.col.issues")], per.map { [$0.0.name, "\($0.1)"] })
        } else {
            VStack(alignment: .leading, spacing: LumiSpace.sp3) {
                HStack(spacing: LumiSpace.sp5) {
                    stat(L("projects2.reports.open"), rows.filter { P2Category.isOpen($0.category) }.count)
                    stat(L("projects2.reports.done"), rows.filter { $0.category == P2Category.done }.count)
                    stat(L("projects2.reports.total"), rows.count)
                }
                ForEach(per, id: \.0.id) { s, n in
                    HStack(spacing: LumiSpace.sp2) {
                        Image(systemName: p2StatusSymbol(s.category)).font(.system(size: 11)).foregroundStyle(p2StatusColor(s.category, theme))
                        Text(s.name).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2).frame(width: 90, alignment: .leading)
                        P2Meter(value: rows.isEmpty ? 0 : Double(n) / Double(rows.count)).frame(width: 160)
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
