import SwiftUI
import LumiKit

/// The card detail panel (batch 2026-12-02 DESIGN, Kanban): title,
/// metadata fields, the continuation lines as a markdown body, subtasks
/// and actions. Every committed field is ONE card op (`card.edit`,
/// `card.setMeta`, `card.toggle`, `card.archive`, `card.delete`) planned
/// against the current text and applied as one `lumi:op` transaction, so
/// each change is one undo step. The raw text keeps its tokens: the
/// planners own the format (SPEC-OPS §5.4).
struct KanbanCardDetail: View {
    static let width: CGFloat = 360

    let model: KanbanBoardModel
    let vm: KanbanBoardModel.CardVM
    let today: String
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var title = ""
    @State private var body_ = ""
    @State private var time = ""
    @State private var estimate = ""
    @State private var remindTime = ""
    @State private var customRule = ""
    @State private var newTag = ""
    @State private var newAssignee = ""
    @State private var confirmDelete = false
    @FocusState private var field: Field?

    enum Field: Hashable { case title, body, time, estimate, tag, assignee, remindTime, rule }

    /// The live card (its key changes with every edit; the model follows it).
    private var cur: KanbanBoardModel.CardVM { model.detailCard ?? vm }
    private var meta: KanbanCardMeta { cur.meta }
    private var editable: Bool { model.isEditable }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(theme.separator)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    titleField
                    fields
                    bodyField
                    if meta.subtasks.total > 0 { subtasks }
                    stamps
                    actions
                }
                .padding(16)
                .disabled(!editable)
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.overlayBackground)
        .overlay(alignment: .leading) { Rectangle().fill(theme.border.opacity(0.7)).frame(width: 0.5) }
        .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.10), radius: 14, x: -4)
        .onAppear(perform: load)
        .onChange(of: meta) { _, _ in load(keepFocused: true) }
        .onChange(of: field) { old, _ in commit(old) }
        .onKeyPress(.escape) {
            if field != nil { field = nil; return .handled }
            model.closeDetail()
            return .handled
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 8) {
            // Always offered, box shown or not (the card's done state
            // stays reachable with the checkbox hidden; owner decision
            // 2026-12-03).
            Button { model.toggleDone(cur) } label: {
                Label(cur.card.checked ? L("board.card.reopen") : L("board.card.complete"),
                      systemImage: cur.card.checked ? "arrow.uturn.backward.circle" : "checkmark.circle")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(cur.card.checked ? StructuredStyle.preset(4) : theme.textDim)
            }
            .buttonStyle(.plain)
            .help(cur.card.checked ? L("board.card.reopen_help") : L("board.card.complete_help"))
            Spacer()
            if model.lanes.indices.contains(cur.card.lane) {
                Text(model.lanes[cur.card.lane].lane.title)
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
            }
            Button { model.closeDetail() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.textDim)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("board.close_esc"))
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private var titleField: some View {
        TextField(L("board.card.title"), text: $title, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(theme.text)
            .lineLimit(1...5)
            .focused($field, equals: .title)
            .onSubmit { commit(.title) }
    }

    private var fields: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                label(L("board.card.due"), DateIcon.due.symbol)
                HStack(spacing: 6) {
                    if let due = meta.due, let d = Self.date(due) {
                        DatePicker("", selection: Binding(get: { d }, set: { setDue(Self.iso($0)) }), displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.field)
                            .environment(\.locale, L10n.locale)
                        let level = KanbanCardMeta.dueLevel(due, today: today)
                        Text(KanbanCardMeta.dueLabel(due, today: today))
                            .font(.caption)
                            .foregroundStyle(level == .overdue ? theme.error : level == .soon ? theme.warning : theme.textDim)
                        clearButton { setDue(nil) }
                    } else {
                        quiet(L("board.due.today_button")) { setDue(today) }
                        quiet(L("board.card.tomorrow")) { setDue(Self.iso(Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())) }
                        quiet(L("board.card.pick")) { setDue(Self.iso(Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date())) }
                    }
                }
            }
            GridRow {
                label(L("board.card.time"), DateIcon.time.symbol)
                HStack(spacing: 6) {
                    TextField("14:00", text: $time)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .focused($field, equals: .time)
                        .onSubmit { commit(.time) }
                    if meta.time != nil { clearButton { model.setMeta(cur, KanbanMetaChange(time: .some(nil))) } }
                }
            }
            GridRow {
                label(L("board.card.reminder_label"), DateIcon.remind.symbol)
                reminderRow
            }
            GridRow {
                label(L("board.card.repeat"), DateIcon.recurrence.symbol)
                recurrenceRow
            }
            GridRow {
                label("Prioridade", "flag")
                Picker("", selection: Binding(get: { meta.priority ?? "" }, set: { p in
                    model.setMeta(cur, KanbanMetaChange(priority: .some(p.isEmpty ? nil : p)))
                })) {
                    Text("—").tag("")
                    Text("P1").tag("p1")
                    Text("P2").tag("p2")
                    Text("P3").tag("p3")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            GridRow {
                label("Etiquetas", "number")
                tokenList(meta.tags, prefix: "#", draft: $newTag, field: .tag, placeholder: L("board.card.new_tag")) { t in
                    model.setMeta(cur, KanbanMetaChange(removeTags: [t]))
                }
            }
            GridRow {
                label("Pessoas", "person")
                tokenList(meta.assignees, prefix: "@", draft: $newAssignee, field: .assignee, placeholder: L("board.card.user")) { u in
                    model.setMeta(cur, KanbanMetaChange(removeAssignees: [u]))
                }
            }
            GridRow {
                label(L("board.card.estimate"), "gauge.with.dots.needle.33percent")
                HStack(spacing: 6) {
                    TextField(L("board.card.points_placeholder"), text: $estimate)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .focused($field, equals: .estimate)
                        .onSubmit { commit(.estimate) }
                    if meta.estimate != nil { clearButton { model.setMeta(cur, KanbanMetaChange(estimate: .some(nil))) } }
                }
            }
        }
        .font(.callout)
    }

    private var dates: Ops.Dates { model.dates(cur) }

    /// `(@date time)`: a date picker plus a time; quick "no prazo".
    @ViewBuilder
    private var reminderRow: some View {
        let r = dates.remind.str
        HStack(spacing: 6) {
            if !r.isEmpty, let d = Self.date(String(r.prefix(10))) {
                DatePicker("", selection: Binding(get: { d }, set: { setRemind(Self.iso($0), remindTimeValue) }), displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.field)
                    .environment(\.locale, L10n.locale)
                TextField("09:00", text: $remindTime)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 62)
                    .focused($field, equals: .remindTime)
                    .onSubmit { commit(.remindTime) }
                clearButton { model.setDate(cur, field: "remind", value: nil) }
            } else {
                if let due = meta.due {
                    quiet(L("board.card.at_due")) { setRemind(due, meta.time ?? "09:00") }
                }
                quiet(L("board.due.today_button")) { setRemind(today, "18:00") }
                quiet(L("board.card.tomorrow")) { setRemind(Self.iso(Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()), "09:00") }
            }
        }
    }

    private var remindTimeValue: String? {
        let t = remindTime.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    static var rules: [(String, String)] { [
        ("every day", L("board.rule.every_day")), ("every weekday", L("board.rule.every_weekday")), ("every week", L("board.rule.every_week")),
        ("every 2 weeks", L("board.rule.every_2_weeks")), ("every month", L("board.rule.every_month")), ("every year", L("board.rule.every_year")),
    ] }

    /// `🔁 rule` (Tasks-compatible): common rules, or one typed.
    private var recurrenceRow: some View {
        let rule = dates.recurrence.str
        return VStack(alignment: .leading, spacing: 6) {
            Menu {
                Button(L("board.rule.none")) { if !rule.isEmpty { model.setDate(cur, field: "recurrence", value: nil) } }
                Divider()
                ForEach(Self.rules, id: \.0) { r in
                    Button(r.1) { model.setDate(cur, field: "recurrence", value: r.0) }
                }
            } label: {
                Text(rule.isEmpty ? L("board.rule.none") : Self.ruleLabel(rule))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            TextField(L("board.rule.custom"), text: $customRule)
                .textFieldStyle(.roundedBorder)
                .frame(width: 190)
                .focused($field, equals: .rule)
                .onSubmit { commit(.rule) }
        }
        .help(meta.due == nil && rule.isEmpty ? L("board.rule.needs_due") : L("board.rule.help"))
    }

    /// pt-BR label of a rule ("every 2 weeks when done" → "A cada 2 semanas, após concluir").
    static func ruleLabel(_ rule: String) -> String {
        let lower = rule.lowercased()
        let whenDone = lower.hasSuffix("when done")
        let base = whenDone ? String(lower.dropLast("when done".count)).trimmingCharacters(in: .whitespaces) : lower
        let label = rules.first { $0.0 == base }?.1 ?? rule
        return whenDone && label != rule ? label + L("board.rule.when_done") : label
    }

    private func setRemind(_ day: String, _ time: String?) {
        model.setDate(cur, field: "remind", value: time.map { day + " " + $0 } ?? day)
    }

    private var bodyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            label(L("board.card.description"), "text.alignleft")
            TextEditor(text: $body_)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 72, maxHeight: 220)
                .focused($field, equals: .body)
                .overlay(alignment: .topLeading) {
                    if body_.isEmpty {
                        Text(L("board.card.description_placeholder"))
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textDim.opacity(0.7))
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 7).fill(theme.background))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(field == .body ? theme.accent : theme.border.opacity(0.7),
                                                                  lineWidth: field == .body ? 1.2 : 0.5))
                .onKeyPress(.return, phases: .down) { press in
                    // ⌘↩ saves; plain ↩ is a new line (TextEditor's own).
                    guard press.modifiers.contains(.command) else { return .ignored }
                    commit(.body)
                    return .handled
                }
            Text(L("board.card.save_hint"))
                .font(.caption2)
                .foregroundStyle(theme.textDim)
        }
    }

    private var subtasks: some View {
        VStack(alignment: .leading, spacing: 6) {
            let s = meta.subtasks
            label("Subtarefas \(s.done)/\(s.total)", "checklist")
            ForEach(Array(Self.subtaskLines(meta.body).enumerated()), id: \.offset) { i, t in
                Button { model.toggleSubtask(cur, i) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: t.done ? "checkmark.square.fill" : "square")
                            .foregroundStyle(t.done ? StructuredStyle.preset(4) : theme.textDim)
                        Text(t.text)
                            .foregroundStyle(t.done ? theme.textDim : theme.text)
                            .strikethrough(t.done, color: theme.textDim)
                            .multilineTextAlignment(.leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private var stamps: some View {
        if meta.created != nil || meta.done != nil {
            HStack(spacing: 10) {
                if let c = meta.created { Text(L("board.card.created", KanbanCardMeta.dueLabel(c, today: today))) }
                if let d = meta.done { Text(L("board.card.done", KanbanCardMeta.dueLabel(d, today: today))) }
            }
            .font(.caption)
            .foregroundStyle(theme.textDim)
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(theme.separator)
            if confirmDelete {
                HStack(spacing: 8) {
                    Text(L("board.card.delete_this"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(theme.error)
                    Spacer()
                    Button(L("board.cancel")) { confirmDelete = false }
                        .controlSize(.small)
                    Button(L("board.delete"), role: .destructive) { model.delete(cur) }
                        .controlSize(.small)
                }
            } else {
                HStack(spacing: 14) {
                    Button { model.archive(cur) } label: { Label(L("board.card.archive"), systemImage: "archivebox") }
                        .help(L("board.card.archive_help"))
                    Button { model.requestPromote(cur) } label: { Label(L("board.card.promote"), systemImage: "doc.badge.plus") }
                        .help(L("board.card.promote_help"))
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: { Label(L("board.delete"), systemImage: "trash") }
                        .foregroundStyle(theme.error)
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(theme.textDim)
            }
        }
    }

    // MARK: - Pieces

    private func label(_ s: String, _ icon: String) -> some View {
        Label(s, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(theme.textDim)
            .labelStyle(.titleAndIcon)
            .gridColumnAlignment(.leading)
    }

    private func clearButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(theme.textDim.opacity(0.7))
        }
        .buttonStyle(.plain)
        .help(L("board.card.remove"))
    }

    private func quiet(_ s: String, _ action: @escaping () -> Void) -> some View {
        Button(s, action: action)
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(theme.accent)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(theme.accent.opacity(0.10)))
    }

    private func tokenList(_ items: [String], prefix: String, draft: Binding<String>, field f: Field, placeholder: String,
                           remove: @escaping (String) -> Void) -> some View {
        FlowRow(spacing: 5, lineSpacing: 5) {
            ForEach(items, id: \.self) { t in
                HStack(spacing: 3) {
                    Text(prefix + t)
                    Button { remove(t) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                        .buttonStyle(.plain)
                        .help(L("board.card.remove"))
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(theme.accent.opacity(0.12)))
            }
            TextField(placeholder, text: draft)
                .textFieldStyle(.plain)
                .font(.caption)
                .frame(width: 96)
                .focused($field, equals: f)
                .onSubmit { commit(f) }
        }
    }

    // MARK: - Commit

    private func load() { load(keepFocused: false) }

    /// Drafts follow the card (a peer's edit too), except the field being
    /// typed in.
    private func load(keepFocused: Bool) {
        let m = meta
        if !(keepFocused && field == .title) { title = m.title }
        if !(keepFocused && field == .body) { body_ = m.body }
        if !(keepFocused && field == .time) { time = m.time ?? "" }
        let r = dates.remind.str
        if !(keepFocused && field == .remindTime) { remindTime = r.count > 11 ? String(r.dropFirst(11)) : "" }
        if !(keepFocused && field == .rule) { customRule = "" }
        if !(keepFocused && field == .estimate) { estimate = m.estimate.map { KanbanCardMeta.estimateLabel($0).components(separatedBy: " ")[0] } ?? "" }
    }

    /// Commit one field (on submit or when focus leaves it): one op.
    private func commit(_ f: Field?) {
        guard let f, editable else { return }
        switch f {
        case .title:
            model.setTitle(cur, title)
        case .body:
            model.setBody(cur, body_)
        case .time:
            let t = time.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                if meta.time != nil { model.setMeta(cur, KanbanMetaChange(time: .some(nil))) }
            } else if t != meta.time {
                if t.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil {
                    model.setMeta(cur, KanbanMetaChange(time: .some(t)))
                } else {
                    model.flash(L("board.card.time_format"))
                    time = meta.time ?? ""
                }
            }
        case .estimate:
            let t = estimate.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            if t.isEmpty {
                if meta.estimate != nil { model.setMeta(cur, KanbanMetaChange(estimate: .some(nil))) }
            } else if let v = Double(t), v >= 0 {
                if v != meta.estimate { model.setMeta(cur, KanbanMetaChange(estimate: .some(t))) }
            } else {
                model.flash(L("board.card.est_number"))
                load(keepFocused: false)
            }
        case .remindTime:
            let r = dates.remind.str
            guard !r.isEmpty else { return }
            let t = remindTime.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil {
                let v = String(r.prefix(10)) + (t.isEmpty ? "" : " " + t)
                if v != r { model.setDate(cur, field: "remind", value: v) }
            } else {
                model.flash(L("board.card.time_format_9"))
                load(keepFocused: false)
            }
        case .rule:
            let t = customRule.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return }
            if Ops.parseRecurrence(GS(t)) != nil {
                model.setDate(cur, field: "recurrence", value: t)
                customRule = ""
            } else {
                model.flash(L("board.card.rule_format"))
            }
        case .tag:
            let tags = Self.words(newTag, strip: "#").filter { !meta.tags.contains($0) }
            newTag = ""
            if !tags.isEmpty { model.setMeta(cur, KanbanMetaChange(addTags: tags)) }
        case .assignee:
            let users = Self.words(newAssignee, strip: "@").filter { !meta.assignees.contains($0) }
            newAssignee = ""
            if !users.isEmpty { model.setMeta(cur, KanbanMetaChange(addAssignees: users)) }
        }
    }

    private func setDue(_ iso: String?) {
        model.setMeta(cur, KanbanMetaChange(due: .some(iso)))
    }

    static func words(_ s: String, strip: Character) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "," })
            .map { String($0.drop { $0 == strip }) }
            .filter { !$0.isEmpty }
    }

    static func subtaskLines(_ body: String) -> [(done: Bool, text: String)] {
        body.split(separator: "\n").compactMap { l in
            let t = Array(l.drop { $0 == " " || $0 == "\t" })
            guard t.count >= 5, "-*+".contains(t[0]), t[1] == " ", t[2] == "[", t[4] == "]" else { return nil }
            return (t[3] != " ", String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces))
        }
    }

    static func date(_ iso: String) -> Date? {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }

    static func iso(_ d: Date) -> String { KanbanCardMeta.today(d) }
}
