import SwiftUI
import LumiKit

/// The card panel (SPEC-QUADRO-VIVO §11, second shape: a card without its
/// own note). It is the issue panel with a card as its data source
/// (`IssuePanelScaffold`): the same header (kind icon, the lane as the
/// status pill, title edited in place, progress), the same compact
/// property chips (`Enter` / a click edits one in place, empty ones fold
/// behind "+N"), "Daqui vai para" (the lane's `lumi-flow` targets), the
/// description as the live editor (the app's editor, `Esc` hands the keys
/// back), then "Notas de apoio", the actions and the card's activity.
/// Every committed field is ONE card op planned against the current text
/// and applied as one `lumi:op` transaction (one undo step).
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
    @Environment(\.panelEditorConfig) private var editorConfig
    @Environment(\.panelNoteEditor) private var noteEditor
    /// The board's link routing (a click in Reading follows, PANELREAD).
    @Environment(\.markdownLinkAction) private var linkAction

    @State private var title = ""
    /// The description as the editor holds it (committed when the editor
    /// gives the keyboard back: one `card.edit`).
    @State private var body_ = ""
    @State private var time = ""
    @State private var dueText = ""
    @State private var estimate = ""
    @State private var remindTime = ""
    @State private var customRule = ""
    @State private var newTag = ""
    @State private var newAssignee = ""
    @State private var confirmDelete = false
    @State private var pickDue = false
    @State private var linkQuery = ""
    @State private var newNoteTitle = ""
    /// A link-only card's note text (its comments in the activity).
    @State private var linkedText = ""
    @FocusState private var field: Field?

    enum Field: Hashable { case title, due, time, estimate, tag, assignee, remindTime, rule, link, create }

    /// The live card (its key changes with every edit; the model follows it).
    private var cur: KanbanBoardModel.CardVM { model.detailCard ?? vm }
    private var meta: KanbanCardMeta { cur.meta }
    private var editable: Bool { model.isEditable }
    private var linkedPath: String? { model.linkedNote(cur).flatMap { model.supportPath($0) } }
    /// The body is a live editor: the card's description, or a link-only
    /// card's note when the host can mount it.
    private var liveBody: Bool {
        guard editable else { return false }
        if model.linkedNote(cur) != nil { return noteEditor != nil && linkedPath != nil }
        return true
    }

    var body: some View {
        let row = model.detailCurrentRow
        IPChrome(focused: model.detailFocused) {
            topBar
            ScrollViewReader { proxy in
                IPPanelLayout(zoomed: false, liveBody: liveBody) {
                    header
                    IPChips(fields: model.cardFields(cur), focused: fieldIndex(row), hidden: model.cardHiddenFields(cur),
                            expanded: model.detailPropsExpanded,
                            tap: { [model, cur] i in
                                let f = model.cardFields(cur)
                                if f.indices.contains(i) { model.editCardField(cur, f[i].key) }
                            },
                            toggle: { [model] in model.toggleCardProps() })
                        .padding(.top, 10)
                    fieldEditor
                    flowStrip(row)
                } content: {
                    description(row)
                } footer: {
                    supportNotes
                    actions
                    activity
                }
                .onChange(of: model.detailRow) { _, _ in
                    switch model.detailCurrentRow {
                    case let .task(i)?: proxy.scrollTo("row-task-\(i)")
                    case let .note(t)?: proxy.scrollTo("row-note-" + t)
                    case let .action(a)?: proxy.scrollTo("row-act-" + a)
                    case let .flow(t)?: proxy.scrollTo("row-flow-" + t)
                    case .field?, .body?, nil: break
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        // a link-only card shows its note: that note's links (body,
        // comments) resolve, hover and drag from it (SPEC-QUADRO-VIVO §11)
        .markdownLinks(from: linkedPath, text: linkedText)
        .onAppear(perform: load)
        .onChange(of: meta) { _, _ in load(keepFocused: true) }
        .onChange(of: field) { old, _ in commit(old) }
        .onChange(of: model.detailAsk) { _, a in
            switch a {
            case .link?: linkQuery = ""; field = .link
            case .create?: newNoteTitle = ""; field = .create
            case let .field(k)?: load(keepFocused: false); field = Self.focusField(k)
            default: break
            }
        }
        .onKeyPress(.escape) {
            if model.detailAsk != nil { model.detailAsk = nil; field = nil; return .handled }
            if field != nil { field = nil; return .handled }
            model.closeDetail()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("board.cardpanel.title"))
    }

    static func focusField(_ key: String) -> Field? {
        switch key {
        case "due": return .due
        case "time": return .time
        case "remind": return .remindTime
        case "recurrence": return .rule
        case "labels": return .tag
        case "assignee": return .assignee
        case "est": return .estimate
        default: return nil
        }
    }

    private func fieldIndex(_ row: CardPanelRow?) -> Int? {
        guard case let .field(k)? = row else { return nil }
        return model.cardFields(cur).firstIndex { $0.key == k }
    }

    // MARK: - Header (the issue panel's)

    private var topBar: some View {
        HStack(spacing: 6) {
            Text(L("projects2.ipanel.kind_card")).font(.system(size: 11))
                .foregroundStyle(theme.ramp.ink3)
            Spacer(minLength: 4)
            // Always offered, box shown or not (owner decision 2026-12-03).
            IPBarButton(symbol: cur.card.checked ? "arrow.uturn.backward.circle" : "checkmark.circle",
                        help: cur.card.checked ? L("board.card.reopen_help") : L("board.card.complete_help")) { model.toggleDone(cur) }
            if let p = linkedPath {
                IPBarButton(symbol: "arrow.up.forward.square", help: L("board.cardpanel.open_linked")) { model.onOpenNote?(p, false) }
            }
            IPBarButton(symbol: "xmark", help: L("board.close_esc"), size: 10) { model.closeDetail() }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.top, 8)
    }

    /// The lane as the status: its stage's icon and tone with a flow,
    /// else done / open.
    private var status: (name: String, symbol: String, tone: String) {
        let lane = model.lanes.indices.contains(cur.card.lane) ? model.lanes[cur.card.lane].lane.title : ""
        if model.flow != nil, let st = model.flowStages.first(where: { $0.id == lane }) {
            return (lane, P2StatusIcon.symbol(st.icon, category: st.category), model.flowTone(lane))
        }
        return cur.card.checked ? (lane, "checkmark.circle.fill", "success") : (lane, "circle", "muted")
    }

    private var header: some View {
        IPHeaderBlock(status: status, progress: model.cardProgress(cur)) {
            KindIconView(linkedPath.map { LumiIcon.forPath($0) } ?? .issueTask,
                         tone: linkedPath == nil ? LumiIcon.issueTask.tone : "ink", size: 13)
        } title: {
            if let target = model.linkedNote(cur) {
                // LUMI-235: the linked note's title, not the raw link
                Text(noteTitle(target, linkedPath))
                    .font(.system(size: LumiType.md, weight: .semibold)).foregroundStyle(theme.ramp.ink1).lineLimit(3)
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
        }
    }

    @ViewBuilder
    private func flowStrip(_ row: CardPanelRow?) -> some View {
        if model.canMoveCards, let t = model.cardFlowTargets(cur), !(t.forward + t.branch + t.ret).isEmpty || t.start {
            let on: String? = { if case let .flow(id)? = row { return id }; return nil }()
            IPFlowStrip(targets: IPFlowTargets(forward: t.forward, branch: t.branch, ret: t.ret, start: t.start),
                        focused: on, label: { $0 },
                        tone: { [model] id in model.flow != nil ? model.flowTone(id) : "muted" },
                        go: { [model, cur] id in model.moveCardToStage(cur, id) })
        }
    }

    // MARK: - A property edited in place (Enter on its chip)

    @ViewBuilder
    private var fieldEditor: some View {
        if case let .field(key)? = model.detailAsk {
            VStack(alignment: .leading, spacing: 6) {
                switch key {
                case "due": dueEditor
                case "time": textEditorRow($time, "14:00", .time, width: 64)
                case "remind": reminderRow
                case "recurrence": recurrenceRow
                case "priority": priorityEditor
                case "labels":
                    tokenList(meta.tags, prefix: "#", draft: $newTag, field: .tag, placeholder: L("board.card.new_tag")) { t in
                        model.setMeta(cur, KanbanMetaChange(removeTags: [t]))
                    }
                case "assignee":
                    tokenList(meta.assignees, prefix: "@", draft: $newAssignee, field: .assignee, placeholder: L("board.card.user")) { u in
                        model.setMeta(cur, KanbanMetaChange(removeAssignees: [u]))
                    }
                case "est": textEditorRow($estimate, L("board.card.points_placeholder"), .estimate, width: 64)
                default: EmptyView()
                }
                Text(L("board.cardpanel.field_hint")).font(.system(size: 10.5)).foregroundStyle(theme.ramp.ink3)
            }
            .padding(.top, 8)
            .transition(.opacity)
        }
    }

    private var dueEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            textEditorRow($dueText, L("board.cardpanel.due_placeholder"), .due, width: 200)
            HStack(spacing: 6) {
                quickButton(L("board.due.today_button")) { setDue(today) }
                quickButton(L("board.card.tomorrow")) { setDue(CardFieldInput.day("+1", today: today) ?? today) }
                quickButton(L("board.cardpanel.next_week")) { setDue(CardFieldInput.day("+7", today: today) ?? today) }
                dateMenu(addChip(L("board.cardpanel.pick_date"))) { Button(L("board.cardpanel.pick_date")) { pickDue = true } }
                if meta.due != nil { quickButton(L("board.cardpanel.remove_date")) { setDue(nil) } }
            }
        }
    }

    private var priorityEditor: some View {
        HStack(spacing: 6) {
            ForEach([("0", "—", ""), ("1", "P1", "p1"), ("2", "P2", "p2"), ("3", "P3", "p3")], id: \.0) { k, label, v in
                let on = (meta.priority ?? "") == v
                Button {
                    model.detailAsk = nil
                    model.setMeta(cur, KanbanMetaChange(priority: .some(v.isEmpty ? nil : v)))
                } label: {
                    HStack(spacing: 4) {
                        P2Kbd(k)
                        Text(label).font(.system(size: LumiType.xs, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? theme.toneText("accent") : theme.ramp.ink1)
                    }
                    .padding(.horizontal, 5).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(on ? theme.accent.opacity(0.10) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func quickButton(_ s: String, _ action: @escaping () -> Void) -> some View {
        Button(action: { action(); model.detailAsk = nil }) {
            Text(s).font(.system(size: 11)).foregroundStyle(theme.ramp.ink2)
                .padding(.horizontal, 6).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(theme.ramp.surface3))
        }
        .buttonStyle(.plain)
    }

    private func textEditorRow(_ text: Binding<String>, _ placeholder: String, _ f: Field, width: CGFloat) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain).font(.system(size: 11.5, design: .monospaced))
            .frame(width: width)
            .padding(.horizontal, 6).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(theme.ramp.surface3))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(field == f ? theme.accent.opacity(0.5) : .clear, lineWidth: 1))
            .focused($field, equals: f)
            .onSubmit { commit(f); model.detailAsk = nil; field = nil }
    }

    // MARK: - The description: the live editor (§11)

    @ViewBuilder
    private func description(_ row: CardPanelRow?) -> some View {
        let on = row == .body && !model.detailEditing && model.detailFocused
        if let target = model.linkedNote(cur) {
            linkedBody(target, on: on || row == .note(target))
        } else if editable {
            // Reading over the description's editor (PANELREAD): `e` / `i` /
            // `Enter` on this row / a double-click edit, `Esc` reads again
            let editing = model.detailBodyMode == .editing
            // the editor has the text while it is open: Reading's is not built
            let reading = editing ? (text: "", cut: 0) : PanelReading.text(body_, title: meta.title)
            PanelReadingBody(editing: editing, text: reading.text, scale: 0.94,
                             emptyText: L("board.cardpanel.no_description"),
                             onLink: { [linkAction] url in linkAction.handle(url) },
                             onToggleTask: model.canMoveCards ? { [model, cur] t in model.setCardTask(cur, drawn: t, .cycle) } : nil,
                             onDoubleClick: { [model] spot in model.cardBodyDoubleClicked(spot, text: reading.text, cut: reading.cut) },
                             onEnter: { [model] in model.editCardBody(caret: reading.cut) },
                             onClick: { [model] in model.panelRowClicked(.body) }) {
                if model.detailBodyMode == .editing {
                    PanelBodyEditorView(text: $body_, config: editorConfig, hooks: bodyHooks)
                }
            }
            .frame(minHeight: 120)
            .padding(.vertical, 4)
            .modifier(IPBodyFocus(on: on))
        } else {
            let tasks = model.panelTasks(cur)
            IPBody(segments: model.panelSegments(cur, tasks: tasks), tasks: tasks, today: today, focusedTask: Self.taskIndex(row),
                   editable: model.canMoveCards, hintPrefix: nil, emptyText: L("board.cardpanel.no_description"),
                   cycle: { [model, cur] i in model.panelRowClicked(.task(i)); model.setCardTask(cur, i, .cycle) },
                   pick: { [model, cur] i, ch in model.panelRowClicked(.task(i)); model.setCardTask(cur, i, ch) },
                   focus: { [model] i in model.panelRowClicked(.task(i)) })
        }
    }

    static func taskIndex(_ row: CardPanelRow?) -> Int? {
        if case let .task(i)? = row { return i }
        return nil
    }

    private var bodyHooks: PanelEditorHooks {
        let model = model
        var h = PanelEditorHooks(
            focused: { model.panelRowClicked(.body); model.cardBodyFocused() },
            blurred: { model.cardBodyBlurred(cur, body_) },
            leave: { model.cardBodyLeave(cur, body_) },
            paneCommand: { cmd in
                switch cmd {
                case .panelToggle: commitBody(); model.closeDetail(); return true
                case .move: model.cardBodyLeave(cur, body_); return true
                default: return false
                }
            },
            text: { _ in },
            focusToken: model.detailEditRequest,
            caretRequest: model.detailCaretRequest,
            caret: { model.cardBodyCaret($0) })
        h.active = model.detailBodyMode == .editing && model.detailEditing
        return h
    }

    /// One `card.edit` of the description when the editor lets go.
    private func commitBody() {
        guard editable else { return }
        model.commitCardBody(cur, body_)
    }

    /// A card that is only a link / embed: the panel shows that note —
    /// its live editor when the host can mount it, else rendered (LUMI-235).
    @ViewBuilder
    private func linkedBody(_ target: String, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L("board.cardpanel.linked")).font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(theme.ramp.ink3)
                Spacer(minLength: 0)
                if on { P2Kbd("↵") }
                if let path = linkedPath {
                    Button(L("board.cardpanel.open_linked")) { model.onOpenNote?(path, false) }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(theme.toneText("accent"))
                        .help(L("board.cardpanel.open_linked") + " (⏎)")
                }
            }
            .padding(.horizontal, 12)
            if liveBody, let make = noteEditor, let path = linkedPath {
                // Reading over the linked note's editor (PANELREAD)
                let editing = model.detailBodyMode == .editing
                let reading = editing ? (text: "", cut: 0) : PanelReading.text(P2BodyEdit.shown(linkedText), title: noteTitle(target, linkedPath))
                PanelReadingBody(editing: editing, text: reading.text, scale: 0.94,
                                 emptyText: L("nav.panel.empty"),
                                 onLink: { [linkAction] url in linkAction.handle(url) },
                                 onToggleTask: nil,
                                 onDoubleClick: { [model] spot in model.cardBodyDoubleClicked(spot, text: reading.text, cut: reading.cut) },
                                 onEnter: { [model] in model.editCardBody(caret: reading.cut) },
                             onClick: { [model] in model.panelRowClicked(.body) }) {
                    make.make(PanelNoteEditorRequest(path: path, hooks: linkedHooks(path), config: editorConfig,
                                                     editing: model.detailBodyMode == .editing))
                        .id(path)
                }
                .modifier(IPBodyFocus(on: false))
                .onAppear { model.detailLinkedLive = true; model.detailLinkedLanding = PanelReading.landing(P2BodyEdit.shown(linkedText), title: noteTitle(target, linkedPath)) }
                .onChange(of: linkedText) { _, t in
                    // the landing only matters for the next entry: not per keystroke
                    guard !editing else { return }
                    model.detailLinkedLanding = PanelReading.landing(P2BodyEdit.shown(t), title: noteTitle(target, linkedPath))
                }
                .onChange(of: editing) { _, now in
                    if !now { model.detailLinkedLanding = PanelReading.landing(P2BodyEdit.shown(linkedText), title: noteTitle(target, linkedPath)) }
                }
                .onDisappear { model.detailLinkedLive = false }
            } else {
                ScrollView {
                    // the note's body (its `# Title` is the panel's title above)
                    MarkdownView(ProseCache.shared.document("![[" + target + "]]"))
                        .environment(\.markdownScale, 0.94)
                        .environment(\.markdownHeadingsCompact, true)
                        .environment(\.markdownStagger, false)
                        .environment(\.markdownLite, false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                }
            }
        }
    }

    private func linkedHooks(_ path: String) -> PanelEditorHooks {
        let model = model
        var h = PanelEditorHooks(
            focused: { model.cardBodyFocused() },
            blurred: { model.detailEditing = false },
            leave: { model.leaveCardBody() },
            paneCommand: { cmd in
                switch cmd {
                case .panelToggle: model.closeDetail(); return true
                case .move: model.leaveCardBody(); return true
                default: return false
                }
            },
            text: { linkedText = $0 },
            focusToken: model.detailEditRequest,
            caretRequest: model.detailCaretRequest,
            caret: { model.cardBodyCaret($0) })
        h.active = model.detailBodyMode == .editing && model.detailEditing
        return h
    }

    // MARK: - Activity (the card's stamps; a linked note's comments)

    @ViewBuilder
    private var activity: some View {
        let ramp = theme.ramp
        let comments = linkedText.isEmpty ? [] : QVComments.parse(linkedText).comments.filter { !$0.malformed }
        IPHead(L("projects2.panel.activity"))
        VStack(alignment: .leading, spacing: 0) {
            if let c = meta.created {
                P2TimelineRow(marker: .dot(theme.toneIcon("muted"))) {
                    Text(L("board.card.created", KanbanCardMeta.dueLabel(c, today: today)))
                        .font(.system(size: 11.5)).foregroundStyle(ramp.ink2).padding(.vertical, 5)
                }
            }
            if let d = meta.done {
                P2TimelineRow(marker: .dot(theme.toneIcon("success"))) {
                    Text(L("board.card.done", KanbanCardMeta.dueLabel(d, today: today)))
                        .font(.system(size: 11.5)).foregroundStyle(ramp.ink2).padding(.vertical, 5)
                }
            }
            ForEach(comments, id: \.id) { c in
                P2TimelineRow(marker: .avatar(c.author, agent: c.agent, size: 20)) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("@" + c.author).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                            Text("· " + P2CommentTime.relative(c.at)).font(.system(size: 11.5)).foregroundStyle(ramp.ink3)
                        }
                        CompactProse(text: c.body, scale: 0.88)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                }
            }
            P2TimelineRow(marker: .dot(ramp.hairline), last: true) {
                Text(model.linkedNote(cur) != nil ? L("board.cardpanel.comments_in_note") : L("board.cardpanel.comments_need_note"))
                    .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).padding(.vertical, 6)
            }
        }
    }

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
        .foregroundStyle(theme.toneText("accent"))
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

    static var rules: [(String, String)] { CardFieldInput.rules }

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
    static func ruleLabel(_ rule: String) -> String { CardFieldInput.ruleLabel(rule) }

    private func setRemind(_ day: String, _ time: String?) {
        model.setDate(cur, field: "remind", value: time.map { day + " " + $0 } ?? day)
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
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(theme.toneText("accent"))
        }
        .padding(.leading, 7)
    }

    private func createNote() {
        let t = newNoteTitle
        model.detailAsk = nil
        field = nil
        model.createLinkedNote(cur, title: t)
    }

    // MARK: - Actions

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
                        Text(L("board.card.delete_this")).foregroundStyle(theme.toneText("danger"))
                        Button(L("board.cancel")) { confirmDelete = false }
                        Button(L("board.delete")) { model.delete(cur) }.foregroundStyle(theme.toneText("danger"))
                    } else {
                        Button { confirmDelete = true } label: { Label(L("board.delete"), systemImage: "trash") }
                            .foregroundStyle(theme.toneText("danger"))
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
                .foregroundStyle(theme.toneText("accent"))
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
        if !model.detailEditing { body_ = m.body }
        if !(keepFocused && field == .due) { dueText = m.due ?? "" }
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
        case .link, .create:
            break   // the asks act on submit
        case .due:
            let t = dueText.trimmingCharacters(in: .whitespaces)
            guard t != (meta.due ?? "") else { return }
            if let day = CardFieldInput.day(t, today: today) {
                if day != meta.due { setDue(day) }
            } else {
                model.flash(L("board.cardpanel.due_format"))
                dueText = meta.due ?? ""
            }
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
