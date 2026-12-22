import SwiftUI
import LumiKit

// Issues (SPEC-PROJECTS §4.5): a table over `issue.list` — KEY, título,
// status, responsável, est, sprint, épico, marco, prazo — with sorting,
// filters, grouping and inline edits through `issue.set`. A grid of our
// own rather than `Table`: the keyboard moves a cell cursor (h/j/k/l like
// the explorer), `e` edits the cell in place, `s`/`S` sort by it.

struct ProjectIssuesView: View {
    @Bindable var model: ProjectSheetModel
    @FocusState private var editFocused: Bool
    @FocusState private var filterFocused: Bool
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    static let widths: [IssueColumn: CGFloat] = [.key: 74, .title: 220, .status: 110, .assignee: 110, .est: 44, .sprint: 90,
                                                  .epic: 120, .milestone: 90, .due: 92]

    var body: some View {
        let ramp = theme.ramp
        let groups = model.issueGroups
        let rows = groups.flatMap(\.issues)
        let rowIndex = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.path, $0) })
        VStack(spacing: 0) {
            filters(count: rows.count, est: PMFormat.round2(rows.reduce(0) { $0 + $1.est }))
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    ForEach(groups) { g in
                        if model.groupBy != .none {
                            HStack(spacing: 8) {
                                Text(g.label).font(.system(size: LumiType.xs, weight: .semibold))
                                Text("\(g.issues.count) · \(PMFormat.est(g.est)) pts · " + L("projects.count.closed", g.done))
                                    .font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                            }
                            .padding(.horizontal, LumiSpace.sp2).padding(.top, 10).padding(.bottom, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
                        }
                        ForEach(g.issues) { issue in
                            row(issue, index: rowIndex[issue.path] ?? 0)
                        }
                    }
                    if rows.isEmpty {
                        Text(model.issues.isEmpty ? L("projects.issues.empty") : L("projects.issues.empty_filtered"))
                            .font(.callout).foregroundStyle(ramp.ink3).padding(LumiSpace.sp5)
                    }
                }
                .frame(minWidth: Self.widths.values.reduce(0, +) + 20, alignment: .topLeading)
            }
            PMHints(text: L("projects.hints.issues"))
        }
        .foregroundStyle(ramp.ink1)
        .onChange(of: model.editing?.path) { _, p in editFocused = p != nil }
        .onChange(of: model.filterFocusTick) { _, _ in filterFocused = true }
    }

    private func filters(count: Int, est: Double) -> some View {
        let ramp = theme.ramp
        let f = IssuesTable.facets(model.issues)
        let epics = model.status?.epics ?? []
        let milestones = model.status?.milestones ?? []
        return HStack(spacing: LumiSpace.sp2) {
            Picker("", selection: $model.query.state) {
                Text(L("projects.issues.open")).tag(IssueQuery.State.open)
                Text(L("projects.issues.closed")).tag(IssueQuery.State.closed)
                Text(L("projects.issues.all")).tag(IssueQuery.State.all)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            TextField(L("projects.issues.filter"), text: $model.query.text)
                .textFieldStyle(.roundedBorder).frame(width: 130)
                .focused($filterFocused)
                // ↩ / Esc hand the keys back to the table (n/N, j/k).
                .onSubmit { filterFocused = false }
                .lumiOnExit { filterFocused = false }
            menu(L("projects.field.assignee"), value: model.query.assignee.map { "@" + $0 }, options: f.assignees.map { ($0, "@" + $0) }) { model.query.assignee = $0 }
            menu(L("projects.field.epic"), value: model.query.epic.map(ProjectPaths.name), options: epics.map { ($0.path, $0.title) }) { model.query.epic = $0 }
            menu(L("projects.field.milestone"), value: model.query.milestone.map(ProjectPaths.name), options: milestones.map { ($0.path, $0.title) }) { model.query.milestone = $0 }
            menu(L("projects.field.label"), value: model.query.label, options: f.labels.map { ($0, $0) }) { model.query.label = $0 }
            Text(L("projects.issues.group")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
            Picker("", selection: $model.groupBy) {
                ForEach(IssueGroupBy.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden().fixedSize()
            Spacer()
            Text("\(count) · \(PMFormat.est(est)) pts").font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink3)
            if !model.readOnly { PMButton(title: L("projects.new.issue"), primary: true, help: L("projects.new.issue_help_n")) { model.beginCreate(.issue) } }
        }
        .padding(.horizontal, LumiSpace.sp4).padding(.vertical, LumiSpace.sp2)
    }

    private func menu(_ title: String, value: String?, options: [(String, String)], set: @escaping (String?) -> Void) -> some View {
        Menu {
            Button(L("projects.issues.any")) { set(nil) }
            Divider()
            ForEach(options, id: \.0) { o in Button(o.1) { set(o.0) } }
        } label: {
            Text(value ?? title).font(.system(size: LumiType.xs))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: LumiRadius.sm).strokeBorder(theme.ramp.hairline))
    }

    private var header: some View {
        let ramp = theme.ramp
        return HStack(spacing: 0) {
            ForEach(IssueColumn.allCases) { c in
                Button { model.sort(by: c) } label: {
                    HStack(spacing: 3) {
                        Text(c.label.uppercased()).font(.system(size: LumiType.xxs, weight: .semibold)).tracking(0.6)
                        if model.sortColumn == c { Image(systemName: model.sortAscending ? "arrow.up" : "arrow.down").font(.system(size: 8, weight: .bold)) }
                    }
                    .foregroundStyle(model.sortColumn == c ? ramp.ink1 : ramp.ink3)
                    .frame(width: Self.widths[c], alignment: c == .est ? .trailing : .leading)
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .help(L("projects.issues.sort_by", c.label))
            }
        }
        .padding(.horizontal, LumiSpace.sp2).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
    }

    private func row(_ i: PMIssue, index: Int) -> some View {
        let ramp = theme.ramp
        let isRow = model.issueRow == index
        return HStack(spacing: 0) {
            ForEach(Array(IssueColumn.allCases.enumerated()), id: \.element) { ci, c in
                cell(i, c, cursor: isRow && model.issueCol == ci)
                    .frame(width: Self.widths[c], alignment: c == .est ? .trailing : .leading)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        model.issueRow = index
                        model.issueCol = ci
                        if c == .key { model.onOpen(i.path, false) } else { model.beginEdit(i, c) }
                    }
                    .onTapGesture {
                        model.issueRow = index
                        model.issueCol = ci
                    }
            }
        }
        .padding(.horizontal, LumiSpace.sp2).padding(.vertical, 5)
        .background(isRow ? theme.selectedBackground : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
        .opacity(i.done && model.query.state != .closed ? 0.62 : 1)
        .lumiHintTarget("issues.\(ObjectIdentifier(model).hashValue).\(i.path)", action: { [model] in
            model.issueRow = index
            model.onOpen(i.path, false)
        }, elsewhere: { [model] in
            model.issueRow = index
            model.onOpen(i.path, true)
        })
        .contextMenu {
            Button(L("projects.action.open")) { model.onOpen(i.path, false) }
            Button(L("projects.action.open_beside")) { model.onOpen(i.path, true) }
        }
    }

    @ViewBuilder
    private func cell(_ i: PMIssue, _ c: IssueColumn, cursor: Bool) -> some View {
        let ramp = theme.ramp
        let editingHere = model.editing.map { $0.path == i.path && $0.column == c } ?? false
        Group {
            if editingHere {
                editor(c)
            } else {
                switch c {
                case .key:
                    Text(i.key ?? "").font(LumiType.mono(LumiType.xs)).foregroundStyle(ramp.ink3)
                case .status:
                    let s = IssuesTable.cell(i, c)
                    if s.isEmpty { Text("") } else { PMPill(text: s, tint: i.done ? theme.primary : theme.info) }
                case .title:
                    Text(i.title).font(.system(size: LumiType.sm)).strikethrough(i.done).lineLimit(1)
                default:
                    Text(IssuesTable.cell(i, c)).font(.system(size: LumiType.sm).monospacedDigit()).lineLimit(1)
                        .foregroundStyle(c == .due && (i.due.map { $0 < model.today } ?? false) && !i.done ? theme.toneText("danger") : ramp.ink1)
                }
            }
        }
        .padding(.vertical, 2).padding(.horizontal, 3)
        .overlay {
            if cursor, !editingHere {
                RoundedRectangle(cornerRadius: 4).strokeBorder(theme.accent.opacity(0.8), lineWidth: 1.2)
            }
        }
    }

    @ViewBuilder
    private func editor(_ c: IssueColumn) -> some View {
        let options = editOptions(c)
        if let options {
            Picker("", selection: Binding(get: { model.editText }, set: { v in model.editText = v; model.run { await $0.commitEdit() } })) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden()
            .focused($editFocused)
        } else {
            TextField("", text: $model.editText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: LumiType.sm))
                .focused($editFocused)
                .onSubmit { model.run { await $0.commitEdit() } }
                .lumiOnExit { model.cancelEdit() }
        }
    }

    /// Choice cells: status (the board's lanes + common), sprint, épico, marco.
    private func editOptions(_ c: IssueColumn) -> [(String, String)]? {
        switch c {
        case .status:
            var seen = Set<String>()
            let all = (IssuesTable.facets(model.issues).statuses + IssuesTable.commonStatuses).filter { seen.insert($0).inserted }
            return [("", "—")] + all.map { ($0, $0) }
        case .sprint:
            return [("", L("projects.backlog"))] + (model.status?.sprints ?? []).filter { !$0.isClosed }.map { ($0.path, $0.name) }
        case .epic:
            return [("", "—")] + (model.status?.epics ?? []).map { ($0.path, $0.title) }
        case .milestone:
            return [("", "—")] + (model.status?.milestones ?? []).map { ($0.path, $0.title) }
        default:
            return nil
        }
    }
}
