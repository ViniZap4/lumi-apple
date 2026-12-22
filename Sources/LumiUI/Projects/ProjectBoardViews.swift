import SwiftUI
import LumiKit

// Backlog (SPEC-PROJECTS §4.2) with the "planejar sprint" mode, and
// Sprint (§4.3): header with goal, dates, burndown, capacity and "Fechar
// sprint" (carry to the backlog or the next sprint).

struct ProjectBacklogView: View {
    @Bindable var model: ProjectSheetModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        let ramp = theme.ramp
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: LumiSpace.sp3) {
                        head
                        if model.planning { planBar.transition(motion.transition(.opacity.combined(with: .offset(y: -6)))) }
                        if let e = model.backlogError {
                            Text(e).font(.callout).foregroundStyle(theme.toneText("warning"))
                        } else {
                            lanes
                        }
                    }
                    .padding(LumiSpace.sp4)
                    .animation(motion.animation(.snappy), value: model.planning)
                }
                .onChange(of: model.cursor) { _, c in
                    guard model.backlogCards.indices.contains(c) else { return }
                    let id = model.backlogCards[c].key
                    if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo(id) } } else { proxy.scrollTo(id) }
                }
            }
            PMHints(text: model.planning ? L("projects.hints.backlog_planning")
                    : L("projects.hints.backlog"))
        }
        .foregroundStyle(ramp.ink1)
    }

    private var head: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp2) {
            Text(L("projects.backlog")).font(.system(size: LumiType.md, weight: .semibold))
            Text(L("projects.count.cards", model.backlogCards.count) + " · " + L("projects.points", PMFormat.est(PlanCards.sum(model.backlogCards))))
                .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            Spacer()
            if !model.readOnly {
                PMButton(title: model.planning ? L("projects.action.leave_planning") : L("projects.action.plan_sprint"), primary: false) { model.run { await $0.togglePlanning() } }
                PMButton(title: L("projects.new.issue")) { model.beginCreate(.issue) }
            }
            PMButton(title: L("projects.action.open_board")) { model.onOpen(model.backlogPath, false) }
        }
    }

    private var planBar: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp3) {
            Text(L("projects.field.sprint")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            if model.plannableSprints.isEmpty {
                Text(L("projects.sprint.none_open")).font(.system(size: LumiType.xs)).foregroundStyle(theme.toneText("warning"))
                PMButton(title: L("projects.new.sprint")) { model.beginCreate(.sprint) }
            } else {
                Picker("", selection: Binding(get: { model.planTarget }, set: { v in model.planTarget = v; model.run { await $0.loadPlanTarget() } })) {
                    ForEach(model.plannableSprints) { s in
                        Text(s.name + (s.path == model.status?.current ? L("projects.sprint.current_paren") : "")).tag(s.path)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("projects.count.selected", model.selected.count) + " · +" + L("projects.points", PMFormat.est(model.pickedEst)))
                    .font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                PMMeter(used: model.planTargetUsed, extra: model.pickedEst, capacity: model.planTargetData?.capacity)
            }
            PMButton(title: L("projects.action.plan_n", model.selected.count), primary: true, help: L("projects.action.plan_help")) { model.run { await $0.planSelected() } }
                .disabled(model.selected.isEmpty || model.planTarget.isEmpty || model.busy)
                .opacity(model.selected.isEmpty ? 0.5 : 1)
        }
        .padding(LumiSpace.sp3)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.accentWash))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).strokeBorder(ramp.accentLine, lineWidth: 1))
    }

    private var lanes: some View {
        let ramp = theme.ramp
        let idx = Dictionary(uniqueKeysWithValues: model.backlogCards.enumerated().map { ($1.key, $0) })
        return HStack(alignment: .top, spacing: LumiSpace.sp3) {
            ForEach(model.backlogLanes, id: \.self) { lane in
                let cards = model.backlogCards.filter { $0.lane == lane }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(lane.uppercased()).font(.system(size: LumiType.xxs, weight: .semibold)).tracking(0.8).foregroundStyle(ramp.ink3)
                        Spacer()
                        Text("\(cards.count) · \(PMFormat.est(PlanCards.sum(cards)))").font(.system(size: LumiType.xxs).monospacedDigit())
                            .foregroundStyle(ramp.ink3)
                    }
                    ForEach(cards) { c in
                        card(c, selected: model.cursor == idx[c.key])
                            .id(c.key)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func card(_ c: PlanCard, selected cursorOn: Bool) -> some View {
        let ramp = theme.ramp
        let picked = model.selected.contains(c.key)
        return HStack(spacing: LumiSpace.sp2) {
            if model.planning {
                Image(systemName: picked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(picked ? theme.accent : ramp.ink3)
                    .font(.system(size: 13))
            } else if let sym = c.card.statusSymbol {
                Text("[\(sym)\(c.card.modifier ?? "")]").font(LumiType.mono(LumiType.xxs)).foregroundStyle(ramp.ink3)
            }
            Text(c.title).font(.system(size: LumiType.sm)).lineLimit(2).strikethrough(c.done).foregroundStyle(c.done ? ramp.ink3 : ramp.ink1)
            Spacer(minLength: 4)
            Text(PMFormat.est(c.est))
                .font(.system(size: LumiType.xxs, weight: .medium).monospacedDigit())
                .foregroundStyle(c.estKnown ? ramp.ink2 : ramp.ink4)
                .frame(minWidth: 18, minHeight: 18)
                .background(Circle().strokeBorder(ramp.hairline, lineWidth: 1))
                .help(c.estKnown ? L("projects.field.est") : L("projects.est.unknown"))
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).fill(picked ? ramp.accentWash : ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous)
            .strokeBorder(cursorOn ? theme.accent : picked ? ramp.accentLine : ramp.hairlineSoft, lineWidth: cursorOn ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.onOpen(c.issue?.path ?? model.backlogPath, false) }
        .onTapGesture {
            if let i = model.backlogCards.firstIndex(where: { $0.key == c.key }) { model.cursor = i }
            model.togglePick(c.key)
        }
        .lumiHintTarget("backlog.\(ObjectIdentifier(model).hashValue).\(c.key)", action: { [model] in
            model.onOpen(c.issue?.path ?? model.backlogPath, false)
        }, elsewhere: { [model] in
            model.onOpen(c.issue?.path ?? model.backlogPath, true)
        })
        .animation(motion.animation(.snappy), value: picked)
    }
}

// MARK: - Sprint

struct ProjectSprintView: View {
    @Bindable var model: ProjectSheetModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        let ramp = theme.ramp
        VStack(spacing: 0) {
            if (model.status?.sprints ?? []).isEmpty {
                VStack(spacing: LumiSpace.sp3) {
                    Text(L("projects.msg.no_sprint")).foregroundStyle(ramp.ink3)
                    if !model.readOnly { PMButton(title: L("projects.new.sprint"), primary: true) { model.beginCreate(.sprint) } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: LumiSpace.sp4) {
                        head
                        if model.closing { closeBox.transition(motion.transition(.opacity.combined(with: .offset(y: -6)))) }
                        stats
                        HStack(alignment: .top, spacing: LumiSpace.sp4) {
                            BurndownChart(points: model.sprintData?.status.burndown ?? [], today: model.today)
                                .frame(maxWidth: .infinity)
                            side.frame(width: 300)
                        }
                        cards
                    }
                    .padding(LumiSpace.sp4)
                    .animation(motion.animation(.snappy), value: model.closing)
                }
                PMHints(text: L("projects.hints.sprint"))
            }
        }
        .foregroundStyle(ramp.ink1)
    }

    private var head: some View {
        let ramp = theme.ramp
        let all = model.status?.sprints ?? []
        return HStack(spacing: LumiSpace.sp3) {
            Picker("", selection: Binding(get: { model.sprintChosen }, set: { v in model.run { await $0.chooseSprint(v) } })) {
                ForEach(all.reversed()) { s in
                    Text(s.name + (s.path == model.status?.current ? L("projects.sprint.current_dot") : s.isClosed ? L("projects.sprint.closed_dot") : "")).tag(s.path)
                }
            }
            .labelsHidden()
            .fixedSize()
            if let g = model.sprintData?.goal { Text(g).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink2).lineLimit(1) }
            Spacer()
            if !model.readOnly {
                PMButton(title: L("projects.new.sprint")) { model.beginCreate(.sprint) }
                if !model.sprintIsClosed { PMButton(title: L("projects.action.close_sprint")) { model.closing.toggle() } }
            }
            PMButton(title: L("projects.action.open_board")) { model.onOpen(model.sprintChosen, false) }
        }
    }

    private var closeBox: some View {
        let ramp = theme.ramp
        let open = (model.sprintData?.cards ?? []).filter { !$0.done }
        return VStack(alignment: .leading, spacing: LumiSpace.sp2) {
            Text(L("projects.close.title", model.sprintRow?.name ?? ProjectPaths.name(model.sprintChosen))).font(.system(size: LumiType.sm, weight: .semibold))
            Text(L("projects.close.carry", open.count, PMFormat.est(PlanCards.sum(open))))
                .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2)
            Picker("", selection: $model.carryNext) {
                Text(L("projects.msg.the_backlog")).tag(false)
                Text(L("projects.close.next_sprint")).tag(true)
            }
            .lumiRadioPicker()
            .labelsHidden()
            if model.carryNext {
                if model.carryOptions.isEmpty {
                    Text(L("projects.sprint.none_open_create")).font(.system(size: LumiType.xs)).foregroundStyle(theme.toneText("warning"))
                } else {
                    Picker("", selection: $model.carryTarget) {
                        ForEach(model.carryOptions) { s in Text(s.name).tag(s.path) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            HStack {
                PMButton(title: L("projects.action.close_sprint"), primary: true) { model.run { await $0.closeSprint() } }
                PMButton(title: L("projects.action.cancel")) { model.closing = false }
            }
        }
        .padding(LumiSpace.sp3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).strokeBorder(theme.warning.opacity(0.5), lineWidth: 1))
    }

    private var stats: some View {
        let ramp = theme.ramp
        let st = model.sprintData?.status
        let row = model.sprintRow
        let health = model.sprintHealth
        func stat(_ label: String, _ value: String, tint: Color? = nil, dot: Bool = false) -> some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                HStack(spacing: 5) {
                    if dot, let tint { Circle().fill(tint).frame(width: 7, height: 7) }
                    Text(value).font(.system(size: LumiType.md, weight: .semibold).monospacedDigit())
                }
            }
        }
        return HStack(spacing: LumiSpace.sp6) {
            stat(L("projects.stat.dates"), "\(PMDate.ddmm(st?.start ?? row?.start)) – \(PMDate.ddmm(st?.end ?? row?.end))")
            if let d = st?.daysLeft, !model.sprintIsClosed { stat(L("projects.stat.left"), L("projects.count.days", d)) }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("projects.chart.done")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                HStack(spacing: 0) {
                    CountUpText(model.sprintDoneEst)
                    Text(" / ")
                    CountUpText(model.sprintTotalEst)
                }
                .font(.system(size: LumiType.md, weight: .semibold).monospacedDigit())
            }
            if let h = health {
                stat(L("projects.stat.pace"), PMFormat.health(h.state), tint: PMStyle.health(h.state, theme), dot: true)
                stat(L("projects.stat.scope_added"), "+\(PMFormat.est(h.scopeAdded))")
            } else if model.sprintIsClosed {
                stat(L("projects.stat.state"), L("projects.stat.closed"))
            }
            Spacer()
        }
    }

    private var side: some View {
        let ramp = theme.ramp
        let total = model.sprintTotalEst, done = model.sprintDoneEst
        return VStack(alignment: .leading, spacing: LumiSpace.sp3) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("projects.stat.progress")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                HStack {
                    PMBar(value: total > 0 ? done / total : 0, height: 6)
                    Text("\(Int(total > 0 ? floor(100 * done / total) : 0))%").font(.system(size: LumiType.xs).monospacedDigit())
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L("projects.stat.capacity")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                PMMeter(used: total, capacity: model.sprintData?.capacity)
            }
            VStack(spacing: 0) {
                ForEach(model.sprintData?.status.lanes ?? []) { l in
                    HStack {
                        if l.complete { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(theme.primary) }
                        Text(l.title).font(.system(size: LumiType.sm))
                        Spacer()
                        Text("\(l.cards) · \(PMFormat.est(l.est)) pt").font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink3)
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
                }
            }
        }
    }

    private var cards: some View {
        let ramp = theme.ramp
        let list = model.sprintData?.cards ?? []
        return VStack(alignment: .leading, spacing: 4) {
            Text(L("projects.board.cards_header")).font(.system(size: LumiType.xxs, weight: .semibold)).tracking(0.8).foregroundStyle(ramp.ink3)
            if let e = model.sprintError { Text(e).font(.callout).foregroundStyle(theme.toneText("warning")) }
            ForEach(Array(list.enumerated()), id: \.element.key) { i, c in
                PMRow(selected: model.cursor == i, onTap: { model.cursor = i }, onOpen: { model.onOpen(c.issue?.path ?? model.sprintChosen, $0) }) {
                    HStack(spacing: LumiSpace.sp3) {
                        Text(c.lane).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).frame(width: 90, alignment: .leading).lineLimit(1)
                        if let sym = c.card.statusSymbol, sym != " ", sym != "x" {
                            Text("[\(sym)\(c.card.modifier ?? "")]").font(LumiType.mono(LumiType.xxs)).foregroundStyle(ramp.ink3)
                        }
                        Text(c.title).font(.system(size: LumiType.sm)).strikethrough(c.done).foregroundStyle(c.done ? ramp.ink3 : ramp.ink1).lineLimit(1)
                        Spacer()
                        if let a = c.issue?.assignee ?? c.card.assignees.first { Text("@" + a).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2) }
                        Text(PMFormat.est(c.est)).font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink2).frame(width: 24, alignment: .trailing)
                    }
                }
            }
        }
    }
}
