import SwiftUI
import LumiKit

/// The card panel (SPEC-QUADRO-VIVO §11, second shape: a card without its
/// own note). Same chrome, header, chips and body as the issue panel
/// (`IssuePanelKit`): the card's text is rendered with its tasks as rows in
/// place (no raw markdown, no second task list), the description edits in
/// place (`e` / `i`), then "Notas de apoio" (open, link an existing note,
/// create a new linked note) and the actions ("Promover a nota" with a
/// preview). Every committed field is ONE card op planned against the
/// current text and applied as one `lumi:op` transaction (one undo step).
struct KanbanCardDetail: View {
    /// The issue panel's width (SPEC-NAVEGACAO §4.2) for a board this wide.
    static func width(board w: CGFloat) -> CGFloat {
        if case let .side(v) = PanelLayout.placement(windowWidth: Double(w)) { return CGFloat(v) }
        return max(300, w - 20)
    }

    let model: KanbanBoardModel
    let vm: KanbanBoardModel.CardVM
    let today: String
    @Environment(\.theme) private var theme

    @State private var title = ""
    @State private var body_ = ""
    @State private var editingBody = false
    @State private var time = ""
    @State private var estimate = ""
    @State private var remindTime = ""
    @State private var customRule = ""
    @State private var newTag = ""
    @State private var newAssignee = ""
    @State private var confirmDelete = false
    @State private var pickDue = false
    /// Hora, Lembrete, Repetir and Estimativa without a value fold behind "+N".
    @State private var moreFields = false
    @State private var linkQuery = ""
    @State private var newNoteTitle = ""
    @FocusState private var field: Field?

    enum Field: Hashable { case title, body, time, estimate, tag, assignee, remindTime, rule, link, create }

    /// The live card (its key changes with every edit; the model follows it).
    private var cur: KanbanBoardModel.CardVM { model.detailCard ?? vm }
    private var meta: KanbanCardMeta { cur.meta }
    private var editable: Bool { model.isEditable }

    var body: some View {
        let tasks = model.panelTasks(cur)
        IPChrome(focused: model.detailFocused) {
            topBar
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header(tasks)
                        properties.padding(.top, 12)
                        Rectangle().fill(theme.ramp.hairlineSoft).frame(height: 1).padding(.vertical, 12)
                        description(tasks)
                        supportNotes
                        stamps
                        actions
                    }
                    .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 14)
                }
                .onChange(of: model.detailRow) { _, _ in
                    switch model.detailCurrentRow {
                    case let .task(i)?: proxy.scrollTo("row-task-\(i)")
                    case let .note(t)?: proxy.scrollTo("row-note-" + t)
                    case let .action(a)?: proxy.scrollTo("row-act-" + a)
                    case nil: break
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear(perform: load)
        .onChange(of: meta) { _, _ in load(keepFocused: true) }
        .onChange(of: field) { old, _ in commit(old) }
        .onChange(of: model.detailEditRequest) { _, _ in startEditing() }
        .onChange(of: model.detailAsk) { _, a in
            if a == .link { linkQuery = ""; field = .link } else if a == .create { newNoteTitle = ""; field = .create }
        }
        .onKeyPress(.escape) {
            if editingBody { editingBody = false; body_ = meta.body; field = nil; return .handled }
            if model.detailAsk != nil { model.detailAsk = nil; field = nil; return .handled }
            if field != nil { field = nil; return .handled }
            model.closeDetail()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("board.cardpanel.title"))
    }

    // MARK: - Header

    private var topBar: some View {
        HStack(spacing: 6) {
            Text(L("projects2.ipanel.kind_card")).font(.system(size: 11))
                .foregroundStyle(theme.ramp.ink3)
            if model.lanes.indices.contains(cur.card.lane) {
                Text("· " + model.lanes[cur.card.lane].lane.title)
                    .font(.system(size: 11)).foregroundStyle(theme.ramp.ink3).lineLimit(1)
            }
            Spacer(minLength: 4)
            // Always offered, box shown or not (owner decision 2026-12-03).
            IPBarButton(symbol: cur.card.checked ? "arrow.uturn.backward.circle" : "checkmark.circle",
                        help: cur.card.checked ? L("board.card.reopen_help") : L("board.card.complete_help")) { model.toggleDone(cur) }
            IPBarButton(symbol: "xmark", help: L("board.close_esc"), size: 10) { model.closeDetail() }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.top, 8)
    }

    private func header(_ tasks: [P2PanelTask]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let target = model.linkedNote(cur) {
                // LUMI-235: the linked note's title, not the raw link
                HStack(spacing: 7) {
                    KindIconView(model.supportPath(target).map { LumiIcon.forPath($0) } ?? .note, tone: "ink", size: 13)
                    Text(noteTitle(target, model.supportPath(target)))
                        .font(.system(size: LumiType.md, weight: .semibold)).foregroundStyle(theme.ramp.ink1).lineLimit(3)
                }
            } else {
            TextField(L("board.card.title"), text: $title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: LumiType.md, weight: .semibold))
                .foregroundStyle(theme.ramp.ink1)
                .lineLimit(1...4)
                .focused($field, equals: .title)
                .onSubmit { commit(.title) }
                .disabled(!editable)
            }
            if let p = model.cardProgress(cur) {
                IPProgressLine(counts: p.counts, late: p.late)
            }
        }
    }

    // MARK: - Properties (compact, localized, dates as chips)

    private var properties: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                label(L("board.card.due"))
                HStack(spacing: 6) {
                    if let due = meta.due {
                        dateMenu(IPDateChip(chip: PanelDateChip(field: "due", value: due,
                                                                late: KanbanCardMeta.dueLevel(due, today: today) == .overdue && !cur.card.checked),
                                            today: today)) {
                            quickDue
                            Divider()
                            Button(L("board.cardpanel.remove_date")) { setDue(nil) }
                        }
                    } else {
                        dateMenu(addChip(L("board.cardpanel.add_due"))) { quickDue }
                    }
                }
            }
            if show(.time) { GridRow {
                label(L("board.card.time"))
                HStack(spacing: 6) {
                    TextField("14:00", text: $time)
                        .textFieldStyle(.plain).font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 52)
                        .padding(.horizontal, 5).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(theme.ramp.surface3))
                        .focused($field, equals: .time)
                        .onSubmit { commit(.time) }
                    if meta.time != nil { clearButton { model.setMeta(cur, KanbanMetaChange(time: .some(nil))) } }
                }
            } }
            if show(.remindTime) { GridRow {
                label(L("board.card.reminder_label"))
                reminderRow
            } }
            if show(.rule) { GridRow {
                label(L("board.card.repeat"))
                recurrenceRow
            } }
            GridRow {
                label(L("board.card.priority"))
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
                .controlSize(.small)
                .frame(width: 180)
            }
            GridRow {
                label(L("board.card.tags"))
                tokenList(meta.tags, prefix: "#", draft: $newTag, field: .tag, placeholder: L("board.card.new_tag")) { t in
                    model.setMeta(cur, KanbanMetaChange(removeTags: [t]))
                }
            }
            GridRow {
                label(L("board.card.people"))
                tokenList(meta.assignees, prefix: "@", draft: $newAssignee, field: .assignee, placeholder: L("board.card.user")) { u in
                    model.setMeta(cur, KanbanMetaChange(removeAssignees: [u]))
                }
            }
            if show(.estimate) { GridRow {
                label(L("board.card.estimate"))
                HStack(spacing: 6) {
                    TextField(L("board.card.points_placeholder"), text: $estimate)
                        .textFieldStyle(.plain).font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 52)
                        .padding(.horizontal, 5).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(theme.ramp.surface3))
                        .focused($field, equals: .estimate)
                        .onSubmit { commit(.estimate) }
                    if meta.estimate != nil { clearButton { model.setMeta(cur, KanbanMetaChange(estimate: .some(nil))) } }
                }
            } }
            if folded > 0 || moreFields {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Button { moreFields.toggle() } label: {
                        Text(moreFields ? L("projects2.ipanel.less") : L("projects2.ipanel.more", folded))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .disabled(!editable)
    }

    /// Whether an optional field row shows: it has a value, or "+N" is open.
    private func show(_ f: Field) -> Bool {
        if moreFields || field == f { return true }
        switch f {
        case .time: return meta.time != nil
        case .remindTime: return !dates.remind.isEmpty
        case .rule: return !dates.recurrence.isEmpty
        case .estimate: return meta.estimate != nil
        default: return true
        }
    }

    private var folded: Int { [Field.time, .remindTime, .rule, .estimate].filter { !show($0) }.count }

    @ViewBuilder
    private var quickDue: some View {
        Button(L("board.due.today_button")) { setDue(today) }
        Button(L("board.card.tomorrow")) { setDue(Self.iso(Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())) }
        Button(L("board.card.pick")) { setDue(Self.iso(Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date())) }
        Button(L("board.cardpanel.pick_date")) { pickDue = true }
    }

    private func dateMenu<Label: View, Items: View>(_ chip: Label, @ViewBuilder items: () -> Items) -> some View {
        Menu { items() } label: { chip }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .popover(isPresented: $pickDue) {
                DatePicker("", selection: Binding(get: { meta.due.flatMap(Self.date) ?? Date() }, set: { setDue(Self.iso($0)); pickDue = false }),
                           displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.graphical)
                    .environment(\.locale, L10n.locale)
                    .padding(10)
            }
    }

    private func addChip(_ s: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "plus").font(.system(size: 8.5, weight: .bold))
            Text(s).font(.system(size: 10.5))
        }
        .foregroundStyle(theme.accent)
        .padding(.horizontal, 6).frame(height: 18)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(theme.accent.opacity(0.10)))
    }

    private var dates: Ops.Dates { model.dates(cur) }

    /// `(@date time)`: a chip with quick choices; the time after it.
    @ViewBuilder
    private var reminderRow: some View {
        let r = dates.remind.str
        HStack(spacing: 6) {
            if !r.isEmpty {
                Menu {
                    remindChoices
                    Divider()
                    Button(L("board.cardpanel.remove_date")) { model.setDate(cur, field: "remind", value: nil) }
                } label: { IPDateChip(chip: PanelDateChip(field: "remind", value: r), today: today) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                TextField("09:00", text: $remindTime)
                    .textFieldStyle(.plain).font(.system(size: 11.5, design: .monospaced))
                    .frame(width: 44)
                    .padding(.horizontal, 5).frame(height: 20)
                    .background(RoundedRectangle(cornerRadius: 4).fill(theme.ramp.surface3))
                    .focused($field, equals: .remindTime)
                    .onSubmit { commit(.remindTime) }
            } else {
                Menu { remindChoices } label: { addChip(L("board.cardpanel.add_reminder")) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
    }

    @ViewBuilder
    private var remindChoices: some View {
        if let due = meta.due {
            Button(L("board.card.at_due")) { setRemind(due, meta.time ?? "09:00") }
        }
        Button(L("board.due.today_button")) { setRemind(today, "18:00") }
        Button(L("board.card.tomorrow")) { setRemind(Self.iso(Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()), "09:00") }
    }

    private var remindTimeValue: String? {
        let t = remindTime.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    static var rules: [(String, String)] { [
        ("every day", L("board.rule.every_day")), ("every weekday", L("board.rule.every_weekday")), ("every week", L("board.rule.every_week")),
        ("every 2 weeks", L("board.rule.every_2_weeks")), ("every month", L("board.rule.every_month")), ("every year", L("board.rule.every_year")),
    ] }

    /// `🔁 rule` (Tasks-compatible) as a chip: common rules, or one typed.
    private var recurrenceRow: some View {
        let rule = dates.recurrence.str
        return HStack(spacing: 6) {
            Menu {
                Button(L("board.rule.none")) { if !rule.isEmpty { model.setDate(cur, field: "recurrence", value: nil) } }
                Divider()
                ForEach(Self.rules, id: \.0) { r in
                    Button(r.1) { model.setDate(cur, field: "recurrence", value: r.0) }
                }
            } label: {
                if rule.isEmpty { addChip(L("board.cardpanel.add_repeat")) } else { IPDateChip(chip: PanelDateChip(field: "recurrence", value: rule), today: today) }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            TextField(L("board.rule.custom"), text: $customRule)
                .textFieldStyle(.plain).font(.system(size: 11))
                .frame(width: 130)
                .padding(.horizontal, 5).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(theme.ramp.surface3))
                .focused($field, equals: .rule)
                .onSubmit { commit(.rule) }
        }
        .help(meta.due == nil && rule.isEmpty ? L("board.rule.needs_due") : L("board.rule.help"))
    }

    /// Localized label of a rule ("every 2 weeks when done" → "A cada 2 semanas, após concluir").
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

    // MARK: - Description: rendered, tasks in place, edit in place

    private func description(_ tasks: [P2PanelTask]) -> AnyView {
        if !editingBody, let target = model.linkedNote(cur) {
            // a card that is only a link / embed: the panel shows that
            // note, rendered and interactive (LUMI-235)
            let path = model.supportPath(target)
            return AnyView(VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(L("board.cardpanel.linked")).font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(theme.ramp.ink3)
                    Spacer(minLength: 0)
                    if model.detailCurrentRow == .note(target) { P2Kbd("↵") }
                    if let path {
                        Button(L("board.cardpanel.open_linked")) { model.onOpenNote?(path, false) }
                            .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(theme.accent)
                            .help(L("board.cardpanel.open_linked") + " (⏎)")
                    }
                }
                // the note's body (its `# Title` is the panel's title above)
                MarkdownView(ProseCache.shared.document("![[" + target + "]]"))
                    .environment(\.markdownScale, 0.94)
                    .environment(\.markdownHeadingsCompact, true)
                    .environment(\.markdownStagger, false)
                    .environment(\.markdownLite, false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            })
        }
        if editingBody {
            return AnyView(VStack(alignment: .leading, spacing: 6) {
                TextEditor(text: $body_)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90, maxHeight: 260)
                    .focused($field, equals: .body)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(theme.ramp.surfaceSunk))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.accent.opacity(0.55), lineWidth: 1))
                    .onKeyPress(.return, phases: .down) { press in
                        // ⌘↩ saves; plain ↩ is a new line (TextEditor's own).
                        guard press.modifiers.contains(.command) else { return .ignored }
                        saveBody()
                        return .handled
                    }
                HStack {
                    Text(L("board.card.save_hint")).font(.caption2).foregroundStyle(theme.ramp.ink3)
                    Spacer()
                    Button(L("board.cancel")) { editingBody = false; body_ = meta.body }.buttonStyle(.plain)
                        .font(.system(size: 11.5)).foregroundStyle(theme.ramp.ink3)
                    Button(L("board.cardpanel.save")) { saveBody() }.buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(theme.accent)
                }
            })
        } else {
            var focused: Int?
            if case let .task(i)? = model.detailCurrentRow { focused = i }
            return AnyView(VStack(alignment: .leading, spacing: 6) {
                IPBody(segments: model.panelSegments(cur, tasks: tasks), tasks: tasks, today: today, focusedTask: focused,
                       editable: model.canMoveCards, hintPrefix: nil, emptyText: L("board.cardpanel.no_description"),
                       cycle: { [model, cur] i in model.panelRowClicked(.task(i)); model.setCardTask(cur, i, .cycle) },
                       pick: { [model, cur] i, ch in model.panelRowClicked(.task(i)); model.setCardTask(cur, i, ch) },
                       focus: { [model] i in model.panelRowClicked(.task(i)) })
                if editable {
                    Button { startEditing() } label: {
                        Label(L("board.cardpanel.edit_description"), systemImage: "square.and.pencil")
                            .font(.system(size: 11)).foregroundStyle(theme.ramp.ink3)
                    }
                    .buttonStyle(.plain)
                }
            })
        }
    }

    private func startEditing() {
        guard editable else { return }
        body_ = meta.body
        editingBody = true
        DispatchQueue.main.async { field = .body }
    }

    private func saveBody() {
        model.setBody(cur, body_)
        editingBody = false
        field = nil
    }

    // MARK: - Supporting notes (docs/briefs/issue-model.md §3.5)

    @ViewBuilder
    private var supportNotes: some View {
        let links = model.supportNotes(cur)
        let row = model.detailCurrentRow
        IPHead(L("board.cardpanel.notes") + (links.isEmpty ? "" : " · \(links.count)"))
        VStack(alignment: .leading, spacing: 2) {
            if links.isEmpty {
                Text(L("board.cardpanel.no_notes")).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
                    .padding(.horizontal, 7).padding(.bottom, 4)
            }
            ForEach(links, id: \.self) { t in
                let path = model.supportPath(t)
                IPActionRow(key: row == .note(t) ? "↵" : nil, title: noteTitle(t, path), focused: row == .note(t),
                            tone: path == nil ? "muted" : nil) {
                    KindIconView(path.map { LumiIcon.forPath($0) } ?? .note, tone: path == nil ? "muted" : "ink", size: 12)
                } action: {
                    model.panelRowClicked(.note(t))
                    if let path { model.onOpenNote?(path, false) }
                }
                .contextMenu {
                    if let path {
                        Button(L("board.cardpanel.open_split")) { model.onOpenNote?(path, true) }
                    }
                }
                .id("row-note-" + t)
            }
            if editable {
                actionRow("link", L("board.cardpanel.link_existing"), "link")
                if model.detailAsk == .link { linkPicker }
                actionRow("create", L("board.cardpanel.create_note"), "doc.badge.plus")
                if model.detailAsk == .create { createField }
            }
        }
    }

    private func noteTitle(_ target: String, _ path: String?) -> String {
        if let path, let ref = model.notes.first(where: { $0.path == path }), let t = ref.title, !t.isEmpty { return t }
        let base = ((path ?? target) as NSString).lastPathComponent
        let stem = base.hasSuffix(".md") ? String(base.dropLast(3)) : base
        return path == nil ? L("board.cardpanel.note_missing", stem) : stem
    }

    private func actionRow(_ id: String, _ title: String, _ symbol: String, tone: String? = nil) -> some View {
        let on = model.detailCurrentRow == .action(id)
        return IPActionRow(key: on ? "↵" : nil, title: title, focused: on, tone: tone ?? "accent") {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(theme.toneIcon(tone ?? "accent")).frame(width: 14)
        } action: {
            model.runPanelAction(cur, id)
        }
        .id("row-act-" + id)
    }

    private var linkMatches: [CanvasNoteRef] {
        let q = linkQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let linked = Set(model.supportNotes(cur).compactMap { model.supportPath($0) })
        let all = model.notes.filter { !linked.contains($0.path) && !$0.path.hasSuffix(".canvas") }
        let hits = q.isEmpty ? all : all.filter { ($0.title ?? "").lowercased().contains(q) || $0.path.lowercased().contains(q) }
        return Array(hits.prefix(8))
    }

    private var linkPicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(L("board.cardpanel.link_filter"), text: $linkQuery)
                .textFieldStyle(.plain).font(.system(size: LumiType.xs))
                .padding(.horizontal, 7).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.ramp.surfaceSunk))
                .focused($field, equals: .link)
                .onSubmit { if let first = linkMatches.first { pickLink(first.path) } }
            ForEach(linkMatches, id: \.path) { n in
                Button { pickLink(n.path) } label: {
                    HStack(spacing: 6) {
                        KindIconView(LumiIcon.forPath(n.path), tone: "ink", size: 11)
                        Text(n.title ?? (n.path as NSString).lastPathComponent).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink1)
                        Text(n.path).font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.ramp.ink3).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7).frame(height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if linkMatches.isEmpty {
                Text(L("board.cardpanel.link_none")).font(.system(size: 11)).foregroundStyle(theme.ramp.ink3).padding(.horizontal, 7)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.ramp.hairline, lineWidth: 1))
    }

    private func pickLink(_ path: String) {
        model.detailAsk = nil
        field = nil
        model.linkNote(cur, path: path)
    }

    private var createField: some View {
        HStack(spacing: 6) {
            TextField(L("board.cardpanel.create_title"), text: $newNoteTitle)
                .textFieldStyle(.plain).font(.system(size: LumiType.xs))
                .padding(.horizontal, 7).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.ramp.surfaceSunk))
                .focused($field, equals: .create)
                .onSubmit(createNote)
            Button(L("board.cardpanel.create"), action: createNote).buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(theme.accent)
        }
        .padding(.leading, 7)
    }

    private func createNote() {
        let t = newNoteTitle
        model.detailAsk = nil
        field = nil
        model.createLinkedNote(cur, title: t)
    }

    // MARK: - Stamps and actions

    @ViewBuilder
    private var stamps: some View {
        if meta.created != nil || meta.done != nil {
            HStack(spacing: 10) {
                if let c = meta.created { Text(L("board.card.created", KanbanCardMeta.dueLabel(c, today: today))) }
                if let d = meta.done { Text(L("board.card.done", KanbanCardMeta.dueLabel(d, today: today))) }
            }
            .font(.system(size: 11))
            .foregroundStyle(theme.ramp.ink3)
            .padding(.top, 12)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if editable {
            IPHead(L("board.cardpanel.actions"))
            VStack(alignment: .leading, spacing: 2) {
                actionRow("promote", L("board.cardpanel.promote"), "arrow.up.doc")
                if model.detailAsk == .promote { promotePreview }
                HStack(spacing: 14) {
                    Button { model.archive(cur) } label: { Label(L("board.card.archive"), systemImage: "archivebox") }
                        .help(L("board.card.archive_help"))
                    Spacer()
                    if confirmDelete {
                        Text(L("board.card.delete_this")).foregroundStyle(theme.toneIcon("danger"))
                        Button(L("board.cancel")) { confirmDelete = false }
                        Button(L("board.delete")) { model.delete(cur) }.foregroundStyle(theme.toneIcon("danger"))
                    } else {
                        Button { confirmDelete = true } label: { Label(L("board.delete"), systemImage: "trash") }
                            .foregroundStyle(theme.toneIcon("danger"))
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(theme.ramp.ink3)
                .padding(.horizontal, 7).padding(.top, 8)
            }
        }
    }

    /// The preview of "Promover a nota": what happens, before it does.
    private var promotePreview: some View {
        let t = meta.title.isEmpty ? L("board.card.title") : meta.title
        let links = model.supportNotes(cur).count
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("board.cardpanel.promote_preview", t)).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink1)
                .fixedSize(horizontal: false, vertical: true)
            Text(L("board.cardpanel.promote_keeps", PanelText.wikilink(t))).font(.system(size: 11)).foregroundStyle(theme.ramp.ink3)
                .fixedSize(horizontal: false, vertical: true)
            if links > 0 {
                Text(L("board.cardpanel.promote_notes", links)).font(.system(size: 11)).foregroundStyle(theme.ramp.ink3)
            }
            HStack(spacing: 12) {
                Spacer()
                Button { model.detailAsk = nil } label: { HStack(spacing: 4) { Text(L("board.cancel")); P2Kbd("Esc") } }
                    .foregroundStyle(theme.ramp.ink3)
                Button { model.detailAsk = nil; model.requestPromote(cur) } label: {
                    HStack(spacing: 4) { Text(L("board.cardpanel.promote_confirm")); P2Kbd("y") }
                }
                .foregroundStyle(theme.accent)
            }
            .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.accent.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.accent.opacity(0.35), lineWidth: 1))
    }

    // MARK: - Pieces

    private func label(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 11))
            .foregroundStyle(theme.ramp.ink3)
            .gridColumnAlignment(.leading)
    }

    private func clearButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(theme.ramp.ink3.opacity(0.7))
        }
        .buttonStyle(.plain)
        .help(L("board.card.remove"))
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
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 7).frame(height: 20)
                .background(Capsule().fill(theme.accent.opacity(0.12)))
            }
            TextField(placeholder, text: draft)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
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
        if !editingBody { body_ = m.body }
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
        case .body, .link, .create:
            break   // the description saves on ⌘↩ / Salvar; the asks act on submit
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
