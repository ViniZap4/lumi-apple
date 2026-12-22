import SwiftUI
import LumiKit

// The project sheet (SPEC-PROJECTS §4; SPEC-KEYMAP §4.3): a floating
// panel over the shell like the agenda — Projeto, Backlog, Sprint,
// Roadmap, Issues, Relatórios — plus the create dialogs. The app routes
// keys into `ProjectSheetModel.handleKey`; the views draw the model.

public struct ProjectSheetView: View {
    @Bindable var model: ProjectSheetModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @Namespace private var tabs

    public init(model: ProjectSheetModel) {
        self.model = model
    }

    public var body: some View {
        let ramp = theme.ramp
        VStack(spacing: 0) {
            header
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ZStack {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .id(model.view)
                    // Shared-axis slide: the next tab comes in from the
                    // side it sits on (DESIGN-LANGUAGE §6, ≤ 220 ms feel
                    // on the snappy spring; Reduce Motion → none).
                    .transition(motion.transition(model.embedded ? Self.slide(model.tabDirection)
                                                  : .opacity.combined(with: .offset(y: 6))))
            }
            .clipped()
            .environment(\.pmHintsHidden, model.embedded)
            .animation(motion.animation(model.embedded ? .snappy : .gentle), value: model.view)
            if model.embedded { legend }
        }
        .background(theme.background)
        .overlay {
            if let kind = model.creating {
                ZStack {
                    Color.black.opacity(theme.isDark ? 0.35 : 0.14)
                        .onTapGesture { model.cancelCreate() }
                    ProjectCreateDialog(model: model, kind: kind)
                        .padding(.vertical, 30)
                        .lumiEnter(.overlay(from: .top), spring: .bouncy)
                }
                .transition(motion.transition(.opacity))
            }
        }
        .animation(motion.animation(.snappy), value: model.creating)
    }

    static func slide(_ dir: Int) -> AnyTransition {
        let d = CGFloat(dir >= 0 ? 1 : -1)
        return .asymmetric(insertion: .offset(x: 28 * d).combined(with: .opacity),
                           removal: .offset(x: -28 * d).combined(with: .opacity))
    }

    /// The tab's keys, one calm line (the shell's legend style); `dd`
    /// turns it into its inline y / n question.
    @ViewBuilder
    private var legend: some View {
        if let c = model.confirm {
            HStack(spacing: LumiSpace.sp3) {
                Image(systemName: "archivebox").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.warning)
                Text(c.prompt).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(theme.ramp.ink1)
                Text(L("projects.confirm.hint")).font(.system(size: LumiType.xxs)).foregroundStyle(theme.ramp.ink3)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, LumiSpace.sp4)
            .frame(height: 24)
            .background(theme.warning.opacity(0.12))
            .overlay(alignment: .top) { Rectangle().fill(theme.warning.opacity(0.5)).frame(height: 1) }
            .lumiEnter(MotionFrom(y: 6, opacity: 0), spring: .snappy)
        } else {
            keyLine
        }
    }

    private var keyLine: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp3) {
            ForEach(Array(model.keyLegend.enumerated()), id: \.offset) { _, k in
                HStack(spacing: 4) {
                    Text(k.keys).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(ramp.ink2)
                    Text(k.label).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                }
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, LumiSpace.sp4)
        .frame(height: 24)
        .background(ramp.surface1.opacity(0.6))
        .overlay(alignment: .top) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
        .animation(motion.animation(.snappy), value: model.view)
    }

    private var header: some View {
        model.embedded ? AnyView(tabHeader) : AnyView(sheetHeader)
    }

    /// The note view's header: the project's name and its six tabs (an
    /// underline that glides between them), no close — it is a pane.
    private var tabHeader: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp4) {
            if let c = model.current {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 11, weight: .medium)).foregroundStyle(theme.accent)
                    Text(c.label).font(.system(size: LumiType.sm, weight: .semibold)).foregroundStyle(ramp.ink1).lineLimit(1)
                }
            }
            HStack(spacing: LumiSpace.sp3) {
                ForEach(Array(ProjectViewKind.allCases.enumerated()), id: \.offset) { i, v in
                    let on = model.view == v
                    Button { model.selectTab(v) } label: {
                        VStack(spacing: 5) {
                            HStack(spacing: 4) {
                                Text("\(i + 1)").font(.system(size: LumiType.xxs, weight: .medium, design: .monospaced))
                                    .foregroundStyle(on ? theme.toneText("accent") : ramp.ink3)
                                Text(v.label).font(.system(size: LumiType.xs, weight: on ? .semibold : .regular))
                                    .foregroundStyle(on ? ramp.ink1 : ramp.ink2)
                            }
                            ZStack {
                                Capsule().fill(Color.clear).frame(height: 2)
                                if on {
                                    Capsule().fill(theme.accent).frame(height: 2)
                                        .matchedGeometryEffect(id: "tab", in: tabs)
                                }
                            }
                        }
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(v.label) (\(i + 1) · ]v [v · ␣P\(v.leaderKey))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .animation(motion.animation(.glide), value: model.view)
            if model.loading || model.busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LumiSpace.sp4)
        .padding(.top, 10)
        .frame(height: 42)
    }

    private var sheetHeader: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp3) {
            if model.projects.count > 1 {
                Menu {
                    ForEach(model.projects) { p in
                        Button(p.label) { model.run { await $0.select(p.path) } }
                    }
                } label: {
                    Text(model.current?.label ?? L("projects.view.home")).font(.system(size: LumiType.sm, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            } else if let c = model.current {
                Text(c.label).font(.system(size: LumiType.sm, weight: .semibold)).foregroundStyle(ramp.ink1).lineLimit(1)
            }
            HStack(spacing: 2) {
                ForEach(Array(ProjectViewKind.allCases.enumerated()), id: \.offset) { i, v in
                    Button { model.run { await $0.show(v) } } label: {
                        Text(v.label)
                            .font(.system(size: LumiType.xs, weight: model.view == v ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .foregroundStyle(model.view == v ? ramp.ink1 : ramp.ink2)
                            .background {
                                if model.view == v {
                                    RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous).fill(ramp.surface3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help("\(v.label) (\(i + 1) · ␣P\(v.leaderKey))")
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).fill(ramp.surface1))
            .overlay(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).strokeBorder(ramp.hairlineSoft, lineWidth: 1))
            if model.loading || model.busy { ProgressView().controlSize(.small) }
            Spacer()
            Button(action: model.onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                .buttonStyle(.plain)
                .foregroundStyle(ramp.ink3)
                .help(L("projects.action.close_esc"))
        }
        .padding(.horizontal, LumiSpace.sp4)
        .frame(height: 46)
    }

    @ViewBuilder
    private var content: some View {
        if let e = model.error, model.status == nil {
            Text(e).foregroundStyle(theme.toneText("warning")).padding(LumiSpace.sp5)
        } else if !model.loading, model.projects.isEmpty {
            VStack(spacing: LumiSpace.sp3) {
                Text(L("projects.empty")).foregroundStyle(theme.ramp.ink3)
                if !model.readOnly { PMButton(title: L("projects.new.project"), primary: true) { model.beginCreate(.project) } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.path != nil {
            switch model.view {
            case .home: ProjectHomeView(model: model)
            case .backlog: ProjectBacklogView(model: model)
            case .sprint: ProjectSprintView(model: model)
            case .roadmap: ProjectRoadmapView(model: model)
            case .issues: ProjectIssuesView(model: model)
            case .reports: ProjectReportsView(model: model)
            }
        }
    }
}

/// Only the create dialog (Space n p/s/m/e/i with no project pane in
/// focus): a small prompt over the shell.
public struct ProjectCreateOverlay: View {
    @Bindable var model: ProjectSheetModel
    @Environment(\.theme) private var theme

    public init(model: ProjectSheetModel) {
        self.model = model
    }

    public var body: some View {
        if let kind = model.creating {
            ProjectCreateDialog(model: model, kind: kind)
                .lumiEnter(.overlay(from: .top), spring: .bouncy)
        }
    }
}

// MARK: - Projeto (home)

struct ProjectHomeView: View {
    @Bindable var model: ProjectSheetModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        let ramp = theme.ramp
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: LumiSpace.sp4) {
                    if let st = model.status {
                        summary(st)
                        actions(st)
                        HStack(alignment: .top, spacing: LumiSpace.sp3) {
                            sprintCard(st).lumiEnter(.rise, delay: motion.stagger(0))
                            milestones(st).lumiEnter(.rise, delay: motion.stagger(1))
                            epics(st).lumiEnter(.rise, delay: motion.stagger(2))
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        recent(st).lumiEnter(.rise, delay: motion.stagger(3))
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                .padding(LumiSpace.sp4)
            }
            .onChange(of: model.cursor) { _, c in
                if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo("recent-\(c)") } } else { proxy.scrollTo("recent-\(c)") }
            }
        }
        .foregroundStyle(ramp.ink1)
    }

    private func summary(_ st: ProjectStatus) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: LumiSpace.sp2) {
                Text(st.title ?? model.current?.title ?? model.dir).font(.system(size: LumiType.lg, weight: .semibold))
                if let k = st.key {
                    Text(k).font(.system(size: LumiType.xxs, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ramp.hairline))
                        .foregroundStyle(ramp.ink2)
                }
                if let s = st.status {
                    HStack(spacing: 4) {
                        Circle().fill(s == "active" ? theme.primary : ramp.ink3).frame(width: 6, height: 6)
                        Text(s == "active" ? L("projects.status.active") : s).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2)
                    }
                }
                Spacer()
                Button(L("projects.action.open_project_md")) { if let p = model.path { model.onOpen(p, false) } }
                    .buttonStyle(.plain).font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(ramp.ink1)
            }
            let parts: [String] = [
                st.cadence.map { L("projects.summary.cadence", PMFormat.cadence($0)) },
                L("projects.summary.issues", st.issuesOpen, st.issuesClosed),
                L("projects.summary.backlog", st.backlogCards),
                st.velocity.isEmpty ? nil : L("projects.summary.velocity", PMFormat.est(st.velocityAverage)),
                st.owner.map { "@\($0)" },
            ].compactMap { $0 }
            Text(parts.joined(separator: "   ")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
        }
    }

    private func actions(_ st: ProjectStatus) -> some View {
        HStack(spacing: 6) {
            if !model.readOnly {
                PMButton(title: L("projects.new.issue"), primary: true, help: L("projects.new.issue") + " (␣ni)") { model.beginCreate(.issue) }
                PMButton(title: L("projects.new.sprint"), help: L("projects.new.sprint") + " (␣ns)") { model.beginCreate(.sprint) }
                PMButton(title: L("projects.action.plan_sprint"), help: L("projects.action.plan_sprint") + " (␣Pl)") { model.run { await $0.quickPlan() } }
                if st.current != nil { PMButton(title: L("projects.action.close_sprint")) { model.run { await $0.quickClose() } } }
                PMButton(title: L("projects.new.milestone"), help: L("projects.new.milestone") + " (␣nm)") { model.beginCreate(.milestone) }
                PMButton(title: L("projects.new.epic"), help: L("projects.new.epic") + " (␣ne)") { model.beginCreate(.epic) }
                Rectangle().fill(theme.ramp.hairline).frame(width: 1, height: 16).padding(.horizontal, 4)
                linkButton(L("projects.ceremony.daily")) { model.run { await $0.openDaily() } }
                linkButton(L("projects.ceremony.review")) { model.run { await $0.openReview() } }
                linkButton(L("projects.action.create_templates")) { model.run { await $0.createTemplates() } }
            }
        }
    }

    private func linkButton(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(t, action: a).buttonStyle(.plain).font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(theme.ramp.ink1)
            .padding(.horizontal, 6)
    }

    private func sprintCard(_ st: ProjectStatus) -> some View {
        let ramp = theme.ramp
        return PMPanel(title: L("projects.panel.current_sprint")) {
            if let sp = st.currentSprint {
                VStack(alignment: .leading, spacing: LumiSpace.sp2) {
                    HStack(spacing: 6) {
                        Text(sp.name).font(.system(size: LumiType.sm, weight: .bold))
                        if let g = sp.goal { Text(g).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink2).lineLimit(1) }
                    }
                    HStack(spacing: 6) {
                        Text("\(PMDate.ddmm(sp.start)) – \(PMDate.ddmm(sp.end))" + (st.health.map { " · " + L("projects.days_left", $0.daysLeft) } ?? ""))
                            .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                        if let h = st.health {
                            Circle().fill(PMStyle.health(h.state, theme)).frame(width: 7, height: 7)
                            Text(PMFormat.health(h.state)).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink2)
                        }
                    }
                    PMSparkline(points: model.homeBurndown, today: model.today).frame(height: 44)
                    HStack(spacing: 0) {
                        CountUpText(sp.doneEst)
                        Text(L("projects.progress.of"))
                        CountUpText(sp.totalEst)
                        Text(L("projects.progress.points_done"))
                    }
                    .font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink2)
                    HStack {
                        PMBar(value: sp.totalEst > 0 ? sp.doneEst / sp.totalEst : 0)
                        CountUpText(sp.totalEst > 0 ? floor(100 * sp.doneEst / sp.totalEst) : 0) { "\(Int($0))%" }
                            .font(.system(size: LumiType.xs).monospacedDigit())
                            .foregroundStyle(ramp.ink2)
                    }
                    if let h = st.health, h.scopeAdded > 0 {
                        Text(L("projects.scope_added_after_start", PMFormat.est(h.scopeAdded))).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("projects.panel.no_current_sprint")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                    if !model.readOnly { PMButton(title: L("projects.new.sprint")) { model.beginCreate(.sprint) } }
                }
            }
        }
    }

    private func milestones(_ st: ProjectStatus) -> some View {
        let ramp = theme.ramp
        return PMPanel(title: L("projects.panel.milestones")) {
            if st.milestones.isEmpty {
                Text(L("projects.panel.no_milestones")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            }
            ForEach(st.milestones) { m in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "diamond.fill").font(.system(size: 8)).foregroundStyle(PMStyle.state(m.state, theme))
                        Text(m.title).font(.system(size: LumiType.sm)).lineLimit(1)
                        Spacer()
                        Text(PMFormat.state(m.state)).font(.system(size: LumiType.xs)).foregroundStyle(m.state == "atrasado" ? theme.toneText("danger") : ramp.ink2)
                        if m.due != nil { Text(PMDate.ddmm(m.due)).font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink3) }
                    }
                    HStack {
                        PMBar(value: Double(m.progress.percent) / 100, tint: PMStyle.state(m.state, theme))
                        Text("\(m.progress.percent)%").font(.system(size: LumiType.xxs).monospacedDigit()).foregroundStyle(ramp.ink3)
                            .frame(width: 32, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.onOpen(m.path, false) }
                .help(m.goal ?? m.title)
            }
        }
    }

    private func epics(_ st: ProjectStatus) -> some View {
        let ramp = theme.ramp
        return PMPanel(title: L("projects.panel.epics")) {
            if st.epics.isEmpty {
                Text(L("projects.panel.no_epics")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            }
            ForEach(st.epics) { e in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(PMStyle.epic(e.color, theme)).frame(width: 8, height: 8)
                        Text(e.title).font(.system(size: LumiType.sm)).lineLimit(1)
                        Spacer()
                        Text(PMFormat.state(e.state)).font(.system(size: LumiType.xs)).foregroundStyle(e.state == "atrasado" ? theme.toneText("danger") : ramp.ink2)
                        Text("\(e.progress.done)/\(e.progress.issues)").font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink3)
                    }
                    HStack {
                        PMBar(value: Double(e.progress.percent) / 100, tint: PMStyle.epic(e.color, theme))
                        Text("\(e.progress.percent)%").font(.system(size: LumiType.xxs).monospacedDigit()).foregroundStyle(ramp.ink3)
                            .frame(width: 32, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.onOpen(e.path, false) }
            }
        }
    }

    private func recent(_ st: ProjectStatus) -> some View {
        let ramp = theme.ramp
        return PMPanel(title: L("projects.panel.recent_issues")) {
            if st.recentIssues.isEmpty {
                Text(L("projects.panel.no_issues")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            }
            VStack(spacing: 0) {
                ForEach(Array(st.recentIssues.enumerated()), id: \.element.id) { i, issue in
                    PMRow(selected: model.cursor == i, onTap: { model.cursor = i }, onOpen: { model.onOpen(issue.path, $0) }) {
                        HStack(spacing: LumiSpace.sp3) {
                            Text(issue.key ?? "").font(LumiType.mono(LumiType.xs)).foregroundStyle(ramp.ink3).frame(width: 64, alignment: .leading)
                            Text(issue.title).font(.system(size: LumiType.sm)).strikethrough(issue.done).foregroundStyle(issue.done ? ramp.ink3 : ramp.ink1)
                            Spacer()
                            Text(issueMeta(issue)).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                        }
                    }
                    .id("recent-\(i)")
                }
            }
        }
    }

    private func issueMeta(_ i: PMIssue) -> String {
        var parts: [String] = []
        if let s = i.status ?? i.lane { parts.append(s) }
        if let a = i.assignee { parts.append("@" + a) }
        parts.append("\(PMFormat.est(i.est)) pt")
        if let d = i.due { parts.append(L("projects.date.due") + " " + PMDate.ddmm(d)) }
        return parts.joined(separator: " · ")
    }
}
