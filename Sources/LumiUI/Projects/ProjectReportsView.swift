import SwiftUI
import LumiKit

// Relatórios (SPEC-PROJECTS §4.6): velocity bars from
// `project.status.velocity`, burndown and burn-up of a sprint from
// `sprint.status` + the cards' ➕ stamps, and the work per lane now
// (markdown keeps only ➕/✅ stamps, not lane moves, so there is no
// cumulative-flow history; same as the web).

struct ProjectReportsView: View {
    @Bindable var model: ProjectSheetModel
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let st = model.status
        ScrollView {
            VStack(alignment: .leading, spacing: LumiSpace.sp4) {
                VelocityChart(sprints: (st?.velocity ?? []).map { ($0.name, $0.doneEst) }, average: st?.velocityAverage ?? 0)
                    .modifier(ChartFocus(on: model.reportChart == 2))
                if model.reportTable, let st { velocityTable(st) }
                if !(st?.sprints ?? []).isEmpty {
                    HStack(spacing: LumiSpace.sp2) {
                        Text(L("projects.field.sprint")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                        Picker("", selection: Binding(get: { model.reportSprint }, set: { v in model.run { await $0.chooseReportSprint(v) } })) {
                            ForEach((st?.sprints ?? []).reversed()) { s in
                                Text(s.name + (s.path == st?.current ? L("projects.sprint.current_dot") : s.isClosed ? L("projects.sprint.closed_dot") : "")).tag(s.path)
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                    if let d = model.reportData {
                        HStack(alignment: .top, spacing: LumiSpace.sp3) {
                            BurndownChart(points: d.status.burndown, today: model.today, title: L("projects.chart.burndown") + " · \(d.name)")
                                .modifier(ChartFocus(on: model.reportChart == 0))
                            BurnUpChart(points: ProjectSheetModel.burnUp(d), today: model.today, title: L("projects.chart.burnup") + " · \(d.name)")
                                .modifier(ChartFocus(on: model.reportChart == 1))
                        }
                        lanes(d)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
            }
            .padding(LumiSpace.sp4)
        }
        .foregroundStyle(ramp.ink1)
    }

    /// `t`: the numbers behind the velocity chart.
    private func velocityTable(_ st: ProjectStatus) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(st.velocity.enumerated()), id: \.offset) { _, v in
                HStack {
                    Text(v.name).font(.system(size: LumiType.xs))
                    Spacer()
                    Text(PMFormat.est(v.doneEst)).font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink2)
                }
            }
        }
        .padding(LumiSpace.sp3)
        .background(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).fill(ramp.surface1))
    }

    private func lanes(_ d: SprintData) -> some View {
        let ramp = theme.ramp
        let total = d.status.lanes.reduce(0) { $0 + $1.est }
        let n = max(1, d.status.lanes.count)
        func tint(_ i: Int, _ l: SprintStatusRead.Lane) -> Color {
            l.complete ? theme.primary : theme.accent.opacity(0.35 + 0.65 * Double(i + 1) / Double(n))
        }
        return VStack(alignment: .leading, spacing: LumiSpace.sp2) {
            HStack {
                Text(L("projects.reports.work_by_lane")).font(.system(size: LumiType.xs, weight: .semibold))
                Spacer()
                Text(L("projects.points", PMFormat.est(total))).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(Array(d.status.lanes.enumerated()), id: \.offset) { i, l in
                        if l.est > 0 {
                            RoundedRectangle(cornerRadius: 3).fill(tint(i, l))
                                .frame(width: max(2, (g.size.width - CGFloat(n * 2)) * l.est / max(total, 1)))
                        }
                    }
                }
            }
            .frame(height: 12)
            HStack(spacing: LumiSpace.sp4) {
                ForEach(Array(d.status.lanes.enumerated()), id: \.offset) { i, l in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(tint(i, l)).frame(width: 9, height: 9)
                        Text(l.title).font(.system(size: LumiType.xs))
                        Text("\(PMFormat.est(l.est)) pt · \(l.cards)").font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                    }
                }
            }
        }
        .padding(LumiSpace.sp4)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).strokeBorder(ramp.hairlineSoft, lineWidth: 1))
    }
}

// MARK: - Create dialogs

/// Novo projeto / sprint / marco / épico / issue. Validates with the
/// planners' rules first (ProjectForms), then runs the op; the op's pt-BR
/// message shows inline. ↩ submits; Esc cancels.
struct ProjectCreateDialog: View {
    @Bindable var model: ProjectSheetModel
    let kind: ProjectCreateKind
    @State private var keyTouched = false
    @State private var pathTouched = false
    @FocusState private var focus: String?
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(kind.title).font(.system(size: LumiType.md, weight: .semibold))
                if kind != .project, let c = model.current {
                    Text(c.label).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                }
                Spacer()
                Button { model.cancelCreate() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(ramp.ink3).help(L("projects.action.cancel_esc"))
            }
            .padding(LumiSpace.sp3)
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ScrollView {
                fields.padding(LumiSpace.sp3)
            }
            .frame(maxHeight: 460)
            if let e = model.formServerError {
                Text(e).font(.system(size: LumiType.xs)).foregroundStyle(theme.toneText("danger")).padding(.horizontal, LumiSpace.sp3)
            }
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            HStack {
                Spacer()
                Button(L("projects.action.cancel")) { model.cancelCreate() }.buttonStyle(.plain).font(.system(size: LumiType.xs)).keyboardShortcut(.cancelAction)
                PMButton(title: model.busy ? L("projects.action.creating") : L("projects.action.create"), primary: true) { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            }
            .padding(LumiSpace.sp3)
        }
        .frame(width: 540)
        .foregroundStyle(ramp.ink1)
        .lumiGlass(theme: theme, radius: LumiRadius.lg)
        .onAppear { focus = firstField }
        .onChange(of: model.form.name) { _, _ in if kind == .project { model.projectNameChanged(keyTouched: keyTouched, pathTouched: pathTouched) } }
    }

    private var firstField: String {
        switch kind {
        case .project, .milestone, .epic: return "name"
        case .sprint: return "start"
        case .issue: return "title"
        }
    }

    private func submit() {
        model.run { m in
            await m.submitCreate()
            if let first = m.formErrors.keys.sorted().first { focus = first }
        }
    }

    @ViewBuilder
    private var fields: some View {
        let st = model.status
        Grid(alignment: .topLeading, horizontalSpacing: LumiSpace.sp3, verticalSpacing: LumiSpace.sp3) {
            switch kind {
            case .project:
                GridRow { field("name", L("projects.field.name"), $model.form.name, placeholder: "Lumi App").gridCellColumns(2) }
                GridRow {
                    field("key", L("projects.field.key"), Binding(get: { model.form.key }, set: { model.form.key = $0.uppercased(); keyTouched = true }),
                          placeholder: "APP", hint: L("projects.form.key_hint"))
                    choice(L("projects.field.cadence"), $model.form.cadence, ProjectForms.cadences.map { ($0, PMFormat.cadence($0)) })
                }
                GridRow { field("path", L("projects.field.folder"), Binding(get: { model.form.path }, set: { model.form.path = $0; pathTouched = true })).gridCellColumns(2) }
                GridRow { field("owner", L("projects.field.assignee"), $model.form.owner, placeholder: "ana") }
            case .sprint:
                GridRow {
                    field("start", L("projects.field.start"), $model.form.start, placeholder: model.today, hint: L("projects.form.empty_today"))
                    field("end", L("projects.field.end"), $model.form.end, placeholder: L("projects.form.date_placeholder"), hint: L("projects.form.empty_end"))
                }
                GridRow {
                    field("name", L("projects.field.name"), $model.form.name, placeholder: "2026-S49", hint: L("projects.form.empty_name"))
                    field("capacity", L("projects.field.capacity"), $model.form.capacity, placeholder: "18")
                }
                GridRow { field("goal", L("projects.field.goal"), $model.form.goal).gridCellColumns(2) }
            case .milestone:
                GridRow { field("name", L("projects.field.name"), $model.form.name, placeholder: "Beta").gridCellColumns(2) }
                GridRow {
                    field("due", L("projects.field.due"), $model.form.due, placeholder: L("projects.form.date_placeholder"))
                    field("goal", L("projects.field.goal"), $model.form.goal)
                }
                GridRow { field("description", L("projects.field.description"), $model.form.description).gridCellColumns(2) }
            case .epic:
                GridRow { field("name", L("projects.field.name"), $model.form.name, placeholder: "Autenticação").gridCellColumns(2) }
                GridRow {
                    choice(L("projects.field.milestone"), $model.form.milestone, [("", "—")] + (st?.milestones ?? []).map { ($0.title, $0.title) })
                    field("owner", L("projects.field.assignee"), $model.form.owner, placeholder: "ana")
                }
                GridRow {
                    field("start", L("projects.field.start"), $model.form.start, placeholder: L("projects.form.date_placeholder"))
                    field("target", L("projects.field.target"), $model.form.target, placeholder: L("projects.form.date_placeholder"))
                }
                GridRow {
                    choice(L("projects.field.color"), $model.form.color, [("", "—")] + (1...6).map { (String($0), ["red", "orange", "yellow", "green", "cyan", "purple"].map { L("projects.color." + $0) }[$0 - 1]) })
                }
                GridRow { field("description", L("projects.field.description"), $model.form.description).gridCellColumns(2) }
            case .issue:
                GridRow { field("title", L("projects.field.title"), $model.form.title, placeholder: "Exportar para PDF").gridCellColumns(2) }
                GridRow {
                    field("est", L("projects.field.est"), $model.form.est, placeholder: "3")
                    field("assignee", L("projects.field.assignee"), $model.form.assignee, placeholder: "ana")
                }
                GridRow {
                    field("due", L("projects.field.due"), $model.form.due, placeholder: L("projects.form.date_placeholder"))
                    choice(L("projects.field.priority"), $model.form.priority, [("", "—")] + ProjectForms.priorities.map { ($0, $0) })
                }
                GridRow {
                    choice(L("projects.field.epic"), $model.form.epic, [("", "—")] + (st?.epics ?? []).map { ($0.title, $0.title) })
                    choice(L("projects.field.milestone"), $model.form.milestone, [("", "—")] + (st?.milestones ?? []).map { ($0.title, $0.title) })
                }
                GridRow {
                    choice(L("projects.field.sprint"), $model.form.sprint, [("", L("projects.backlog"))] + (st?.sprints ?? []).filter { !$0.isClosed }.map { ($0.path, $0.name) },
                           hint: L("projects.form.no_sprint_hint"))
                }
                GridRow { field("labels", L("projects.field.labels"), $model.form.labels, placeholder: "ui, sync", hint: L("projects.form.comma_separated")).gridCellColumns(2) }
            }
        }
    }

    private func field(_ name: String, _ label: String, _ text: Binding<String>, placeholder: String = "", hint: String? = nil) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: name)
                .onSubmit { submit() }
            if let e = model.formErrors[name] {
                Text(e).font(.system(size: LumiType.xxs)).foregroundStyle(theme.toneText("danger"))
            } else if let hint {
                Text(hint).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func choice(_ label: String, _ value: Binding<String>, _ options: [(String, String)], hint: String? = nil) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2)
            Picker("", selection: value) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden()
            if let hint { Text(hint).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The chart under the keyboard (`h`/`l` in Relatórios): a calm accent ring.
struct ChartFocus: ViewModifier {
    let on: Bool
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous)
                .strokeBorder(theme.accent.opacity(on ? 0.7 : 0), lineWidth: 1.5))
            .animation(motion.animation(.snappy), value: on)
    }
}
