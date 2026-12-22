import SwiftUI
import LumiKit

/// Kanban Board view (SPEC-PARTE2 §5) over a `KanbanBoardModel`.
///
/// Columns side by side; cards show their title (compact prose, tokens
/// removed), metadata chips and a quiet done box. Keys: h/l j/k, H/L J/K,
/// a/o/O, A, Enter (detail) / i (inline), x, dd (inline confirm), /, r,
/// < >, u / ⌃r. Mouse: click opens the card's detail panel, double-click
/// edits inline, drag moves cards and columns.
///
/// Drag (#21): the BOARD owns the drag gesture and finds the card under
/// the press from the measured frames. A gesture attached to the card
/// died with the card's view the moment the card left its slot, which
/// stranded the drag (the ghost froze, nothing dropped). The pointer
/// lives in `model.pointer`, read by the ghost alone, so a drag frame
/// re-renders the ghost, not the board; the board re-renders only when
/// the drop slot changes, and the move commits once, on drop.
public struct KanbanBoardView: View {
    @Bindable var model: KanbanBoardModel
    let title: String
    let status: String?
    let motion: Bool
    let onSource: (() -> Void)?
    /// The host pane's header shows the title and view switch: no
    /// toolbar row; status, pending keys and the filter float top-right.
    let embedded: Bool

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// Links inside cards (the host follows them).
    @Environment(\.structuredLinks) private var links
    /// The host's issue panel for project cards (click / `md`).
    @Environment(\.kanbanIssuePanel) private var issuePanel
    @FocusState private var focused: Bool
    @FocusState private var fieldFocused: Bool
    @FocusState private var filterFocused: Bool

    static let laneWidth: CGFloat = 272
    /// Lane width: fills the board's width (space pass) between 260 and 400.
    @State private var laneW: CGFloat = 272
    /// The board's width (the card panel takes the issue panel's width, §4.2).
    @State private var boardW: CGFloat = 1000
    /// Cards in their lane's own content space (the column scroller, LUMI-290).
    @State private var cardLocal: [String: CGRect] = [:]
    /// Bumped per card when it lands: the drop bounce.
    @State private var landed: [String: Int] = [:]
    /// The press did not start on a draggable thing: ignore the rest.
    @State private var dragRejected = false
    /// Lanes that refused a dropped card (`lumi-flow` block): each bump shakes it.
    @State private var refusedLane: [String: Int] = [:]
    @State private var scroll = ScrollPosition()
    @State private var scrollGeo = ScrollMetrics()
    @Environment(\.lumiMotionPolicy) private var policy
    static let space = "kanban-board"

    struct ScrollMetrics: Equatable {
        var offset: CGPoint = .zero
        var content: CGSize = .zero
        var container: CGSize = .zero
    }

    public init(model: KanbanBoardModel, title: String = "", status: String? = nil, motion: Bool = true, onSource: (() -> Void)? = nil,
                embedded: Bool = false) {
        self.embedded = embedded
        self.model = model
        self.title = title
        self.status = status
        self.motion = motion
        self.onSource = onSource
    }

    private var animates: Bool { motion && !systemReduceMotion }
    private var today: String { KanbanCardMeta.today() }

    public var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                toolbar
                Divider().overlay(theme.separator)
            }
            if model.showCalendar {
                BoardCalendar(model: model, today: today)
            } else {
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 12) {
                        if model.flow != nil, model.drag?.kind != .lane {
                            // lumi-flow (SPEC-QUADRO-VIVO §2.2): a step stacks its lanes
                            ForEach(Array(model.flowSteps.enumerated()), id: \.offset) { _, step in
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(step, id: \.self) { li in
                                        if model.lanes.indices.contains(li) { laneColumn(model.lanes[li], index: li).id(model.lanes[li].id) }
                                    }
                                }
                            }
                            .padding(.bottom, model.flowArrows.contains { $0.kind == "return" } ? 40 + 24 * CGFloat(model.flowArrows.filter { $0.kind == "return" }.count) : 0)
                        } else {
                        ForEach(Array(model.laneOrder.enumerated()), id: \.element?.id) { _, lane in
                            if let lane, let li = model.lanes.firstIndex(where: { $0.id == lane.id }) {
                                laneColumn(lane, index: li)
                                    .id(lane.id)
                            } else {
                                lanePlaceholder
                            }
                        }
                        }
                        addLaneColumn
                    }
                    .padding(16)
                    .padding(.trailing, model.detailCard != nil ? KanbanCardDetail.width(board: boardW) + 20 : model.issuePanelCard != nil ? KanbanIssuePanelBuilder.width : 0)
                    .animation(StructuredStyle.animation(animates), value: model.laneOrder.map { $0?.id })
                    .contentShape(Rectangle())
                    .simultaneousGesture(boardDrag)
                }
                .scrollPosition($scroll)
                .onScrollGeometryChange(for: ScrollMetrics.self) { g in
                    ScrollMetrics(offset: g.contentOffset, content: g.contentSize, container: g.containerSize)
                } action: { _, m in scrollGeo = m }
                .scrollIndicators(.automatic)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                    boardW = w
                    // Columns fill the width: n lanes + the add column.
                    let n = CGFloat(max(1, model.lanes.count))
                    let room = w - 32 - 12 * n - 140
                    laneW = max(260, min(400, room / n))
                }
                .onChange(of: model.cur) { _, c in
                    guard model.drag == nil, model.lanes.indices.contains(c.lane) else { return }
                    // The card carries the vertical position; its lane the
                    // horizontal one (an empty lane scrolls to the lane).
                    revealFocus(lane: model.lanes[c.lane].id)
                }
            }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: Self.space)
        .overlay(alignment: .topLeading) { KanbanFlowArrows(model: model, animates: animates).allowsHitTesting(false) }
        .overlay(alignment: .top) {
            if !model.flowWarning.isEmpty {
                Text(L("board.flow.invalid")).font(.caption).foregroundStyle(theme.toneText("warning"))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(theme.toneIcon("warning").opacity(0.12)))
                    .padding(.top, embedded ? 6 : 50)
            }
        }
        .overlay(alignment: .topLeading) { KanbanDragGhost(model: model, animates: animates) }
        .overlay(alignment: .trailing) { detailPanel }
        .overlay(alignment: .bottom) { noticeView }
        .overlay(alignment: .top) { if model.pickerKey != nil { KanbanMovePicker(model: model).padding(.top, 60) } }
        .overlay(alignment: .bottomTrailing) { if embedded && model.detailCard == nil && model.issuePanelCard == nil { floatingTools } }
        .background(theme.background)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: .down) { press in
            guard let k = StructuredKey(press: press) else { return .ignored }
            return model.handleViewKey(k) ? .handled : .ignored
        }
        .onAppear { focused = true }
        .onChange(of: model.focusRequest) { _, _ in focused = true }
        .onChange(of: model.filterOpen) { _, open in if open { filterFocused = true } }
        .onChange(of: model.editing) { _, e in if e != nil { fieldFocused = true } }
        .task(id: model.drag != nil) { await autoScroll() }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.3x1")
                .foregroundStyle(theme.accent)
            Text(title.isEmpty ? L("board.title") : title)
                .font(.headline)
                .foregroundStyle(theme.text)
                .lineLimit(1)
            toolItems
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    /// Embedded: the toolbar's controls minus the title, only when there
    /// is something to show.
    @ViewBuilder
    private var floatingTools: some View {
        do {
            HStack(spacing: 10) { toolItems }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.background.opacity(0.92)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
                .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: 8, y: 3)
                .padding(10)
        }
    }

    @ViewBuilder
    private var toolItems: some View {
        Group {
            if let status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(theme.muted.opacity(0.18)))
            }
            if let p = model.pending {
                Text(p)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.toneText("accent"))
            }
            if !embedded { Spacer(minLength: 8) }
            if model.filterOpen || !model.filter.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .foregroundStyle(theme.textDim)
                    TextField(L("board.filter"), text: $model.filter)
                        .textFieldStyle(.plain)
                        .frame(width: 160)
                        .focused($filterFocused)
                        .onSubmit { model.submitFilter() }
                        .onKeyPress(.escape) {
                            model.clearFilter()
                            return .handled
                        }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.overlayBackground))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.border, lineWidth: 0.5))
            }
            dateTools
            boardMenu
            if let onSource {
                ViewToggle(selection: L("board.view.board"), onSource: onSource)
            }
        }
    }

    /// "Vencendo" / "Atrasados" filter and the "Calendário" toggle
    /// (SPEC-DATES §7.3).
    @ViewBuilder
    private var dateTools: some View {
        Menu {
            ForEach(KanbanBoardModel.DueFilter.allCases, id: \.self) { f in
                Button { model.dueFilter = f } label: {
                    if model.dueFilter == f { Label(f.title, systemImage: "checkmark") } else { Text(f.title) }
                }
            }
        } label: {
            Label(model.dueFilter == .all ? L("board.due.label") : model.dueFilter.title, systemImage: "clock.badge.exclamationmark")
                .font(.caption.weight(.medium))
                .foregroundStyle(model.dueFilter == .all ? theme.textDim : model.dueFilter == .overdue ? theme.toneText("danger") : theme.toneText("warning"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(L("board.due.help"))
        Button {
            withAnimation(StructuredStyle.animation(animates)) { model.showCalendar.toggle() }
        } label: {
            Label(L("board.calendar.label"), systemImage: model.showCalendar ? "rectangle.split.3x1" : "calendar")
                .font(.caption.weight(.medium))
                .foregroundStyle(model.showCalendar ? theme.toneText("accent") : theme.textDim)
        }
        .buttonStyle(.plain)
        .help(model.showCalendar ? L("board.calendar.back") : L("board.calendar.show"))
    }

    // MARK: - Lanes

    private func laneColumn(_ lane: KanbanBoardModel.LaneVM, index li: Int) -> some View {
        let focusedLane = model.cur.lane == li
        let slots = model.slots(lane: li)
        return VStack(alignment: .leading, spacing: 8) {
            laneHeader(lane, index: li, focused: focusedLane)
            if model.confirmLane == li { laneDeleteConfirm(lane, index: li) }
            ColumnFitScroll(maxHeight: laneCap(li), space: "kanbanLane." + lane.id,
                            focus: focusedLane ? model.focusedCard.flatMap { cardLocal[$0.id] } : nil,
                            animation: StructuredStyle.animation(animates)) {
            VStack(spacing: 8) {
                ForEach(Array(slots.enumerated()), id: \.element.id) { pos, slot in
                    if case let .new(nl, _, idx) = model.editing, nl == li, idx == pos { newCardField }
                    switch slot {
                    case let .card(vm):
                        cardView(vm, lane: li, index: pos)
                    case let .placeholder(h):
                        // The slot the card will land in breathes.
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(theme.ramp.accentLine, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .background(RoundedRectangle(cornerRadius: 8).fill(theme.ramp.accentWash))
                            .lumiBreathing(low: 0.6, period: LumiDuration.breath, active: animates)
                            .frame(height: h)
                            .transition(.opacity)
                    }
                }
                if case let .new(nl, _, idx) = model.editing, nl == li, idx >= slots.count { newCardField }
                if lane.cards.isEmpty && model.drag == nil && model.editing == nil {
                    Text(model.isFiltering ? L("board.empty.no_match") : L("board.empty.no_cards"))
                        .font(.caption)
                        .foregroundStyle(theme.textDim)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
            }
            .animation(StructuredStyle.animation(animates), value: slots.map(\.id))
            }
            if model.isEditable, !isAddingHere(li) {
                Button {
                    model.startNew(lane: li, index: lane.total)
                } label: {
                    Label(L("board.add_card_label"), systemImage: "plus")
                        .font(.callout)
                        .foregroundStyle(theme.textDim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .help(L("board.add_card"))
            }
        }
        .padding(10)
        .frame(width: laneW, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.overlayBackground.opacity(theme.isDark ? 0.55 : 0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(focusedLane ? theme.accent.opacity(0.35) : theme.border.opacity(0.6), lineWidth: focusedLane ? 1 : 0.5)
        )
        .overlay { flowDropTint(li) }
        .opacity(flowDropVerdict(li) == .blocked ? 0.45 : 1)
        .lumiShake(trigger: refusedLane[lane.id] ?? 0)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { model.laneFrames[lane.id] = $0 }
        .opacity(model.drag?.kind == .lane && model.drag?.key == lane.id ? 0 : 1)
    }

    /// While a card is dragged on a `lumi-flow` board: this lane's verdict
    /// (SPEC-QUADRO-VIVO §3 "while dragging"); nil otherwise.
    private func flowDropVerdict(_ li: Int) -> P2DropVerdict? {
        guard model.flow != nil, let d = model.drag, d.kind == .card else { return nil }
        return model.laneDropVerdict(from: d.fromLane, to: li)
    }

    /// In-flow lanes highlighted, out-of-flow ones a dashed warning edge;
    /// the lane under the card stronger. Theme tones only.
    @ViewBuilder
    private func flowDropTint(_ li: Int) -> some View {
        if let v = flowDropVerdict(li), v == .inFlow || v == .offFlow {
            let tone = v == .inFlow ? theme.accent : theme.toneIcon("warning")
            let over = model.drag?.toLane == li
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tone.opacity(over ? 0.08 : 0.03))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tone.opacity(over ? 0.7 : 0.35), style: StrokeStyle(lineWidth: over ? 1.5 : 1, dash: v == .inFlow ? [] : [5, 3])))
                .allowsHitTesting(false)
                .animation(StructuredStyle.animation(animates), value: over)
        }
    }

    /// The tallest a lane's cards may be (LUMI-290): the visible board
    /// minus its padding, the return-arrow tracks and the lane's chrome;
    /// stacked lanes of a flow step share it.
    private func laneCap(_ li: Int) -> CGFloat {
        let h = scrollGeo.container.height
        guard h > 0 else { return .infinity }
        let returns = model.flowArrows.filter { $0.kind == "return" }.count
        let tracks: CGFloat = returns == 0 ? 0 : 40 + 24 * CGFloat(returns)
        let stack = model.flow != nil ? max(1, model.flowSteps.first { $0.contains(li) }?.count ?? 1) : 1
        let chrome: CGFloat = 20 + 32 + (model.isEditable ? 34 : 0) + (model.confirmLane == li ? 60 : 0)
        let room = (h - 32 - tracks - 12 * CGFloat(stack - 1)) / CGFloat(stack)
        return max(120, room - chrome)
    }

    private func isAddingHere(_ li: Int) -> Bool {
        if case let .new(nl, _, _) = model.editing { return nl == li }
        return false
    }

    private func wipColor(_ level: KanbanBoardModel.WipLevel?) -> Color {
        switch level {
        case .at?: return theme.warning
        case .over?: return theme.error
        default: return theme.textDim
        }
    }

    private func laneHeader(_ lane: KanbanBoardModel.LaneVM, index li: Int, focused: Bool) -> some View {
        let level = KanbanBoardModel.wipLevel(count: lane.total, limit: lane.wip)
        return HStack(spacing: 6) {
            if case let .lane(el, _) = model.editing, el == li {
                TextField(L("board.lane.title_placeholder"), text: $model.draft)
                    .textFieldStyle(.plain)
                    .font(.system(.subheadline, weight: .semibold))
                    .focused($fieldFocused)
                    .onSubmit { model.commitEdit() }
                    .onKeyPress(.escape) { model.cancelEdit(); return .handled }
            } else {
                Text(lane.lane.title.isEmpty ? L("board.lane.untitled") : lane.lane.title)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(focused ? theme.text : theme.text.opacity(0.85))
                    .lineLimit(1)
            }
            if lane.lane.complete {
                Image(systemName: "checkmark.seal.fill")
                    .font(.caption)
                    .foregroundStyle(StructuredStyle.preset(4))
                    .help(L("board.lane.complete_help"))
            }
            Spacer(minLength: 4)
            Group {
                if let wip = lane.wip {
                    Text(model.isFiltering ? "\(lane.cards.count) · \(lane.total)/\(wip)" : "\(lane.total)/\(wip)")
                        .help(level == .over ? L("board.wip.over", wip) : level == .at ? L("board.wip.at", wip) : L("board.wip.limit_n", wip))
                } else {
                    Text(model.isFiltering ? "\(lane.cards.count)/\(lane.total)" : "\(lane.total)")
                }
            }
            .font(.caption.monospacedDigit().weight(level == nil || level == .under ? .regular : .semibold))
            .foregroundStyle(wipColor(level))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill((level == nil || level == .under ? theme.muted : wipColor(level)).opacity(0.18)))
            if model.isEditable { laneMenu(lane, index: li) }
        }
        .padding(.horizontal, 4)
        .frame(height: 24)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.startRename(lane: li) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { model.laneHeaderFrames[lane.id] = $0 }
    }

    /// L("board.options.show_checkbox"): one `board.settings.set` op on the
    /// board's `show-checkboxes` (undoable as one step).
    private var checkboxToggle: some View {
        Toggle(L("board.options.show_checkbox"), isOn: Binding(
            get: { model.showCheckboxes },
            set: { model.setShowCheckboxes($0) }
        ))
    }

    /// The board's own "⋯" (toolbar): board-wide options.
    @ViewBuilder
    private var boardMenu: some View {
        if model.isEditable || (model.project != nil && model.canMoveCards) {
            Menu {
                if model.isEditable { checkboxToggle }
                if model.project?.promote != nil {
                    let n = model.convertibleCount
                    Button(n > 0 ? L("board.options.convert_n", n) : L("board.options.convert")) { model.convertCards() }
                        .disabled(n == 0)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textDim)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("board.options.help"))
        }
    }

    private func laneMenu(_ lane: KanbanBoardModel.LaneVM, index li: Int) -> some View {
        Menu {
            Button(L("board.lane.rename")) { model.startRename(lane: li) }
            Menu(L("board.wip.limit")) {
                Button(lane.wip == nil ? "✓ " + L("board.wip.none") : L("board.wip.none")) { model.setWip(lane: li, limit: nil) }
                Divider()
                ForEach(1...10, id: \.self) { n in
                    Button(lane.wip == n ? "✓ \(n)" : "\(n)") { model.setWip(lane: li, limit: n) }
                }
            }
            Divider()
            Button(L("board.lane.move_left")) { model.moveLane(from: li, toIndex: li - 1) }
                .disabled(li == 0)
            Button(L("board.lane.move_right")) { model.moveLane(from: li, toIndex: li + 1) }
                .disabled(li >= model.lanes.count - 1)
            Button(L("board.lane.new")) { model.startNewLane() }
            Divider()
            checkboxToggle
            Divider()
            Button(L("board.lane.delete"), role: .destructive) { model.requestDeleteLane(li) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.textDim)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("board.lane.actions"))
    }

    private func laneDeleteConfirm(_ lane: KanbanBoardModel.LaneVM, index li: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(lane.total == 0 ? L("board.lane.delete_confirm") : L("board.lane.delete_confirm_cards", lane.total))
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.toneText("danger"))
            HStack(spacing: 8) {
                Button(L("board.delete"), role: .destructive) { model.confirmDeleteLane(true) }
                    .controlSize(.small)
                Button(L("board.cancel")) { model.confirmDeleteLane(false) }
                    .controlSize(.small)
                Text("y / n").font(.caption2.monospaced()).foregroundStyle(theme.textDim)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.error.opacity(0.10)))
    }

    private var lanePlaceholder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(theme.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .frame(width: laneW, height: max(120, model.drag?.size.height ?? 200))
    }

    private var addLaneColumn: some View {
        Group {
            if model.editing == .newLane {
                TextField(L("board.lane.new"), text: $model.draft)
                    .textFieldStyle(.plain)
                    .font(.system(.subheadline, weight: .semibold))
                    .focused($fieldFocused)
                    .onSubmit { model.commitEdit() }
                    .onKeyPress(.escape) { model.cancelEdit(); return .handled }
                    .padding(12)
                    .frame(width: laneW, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(theme.overlayBackground))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.accent, lineWidth: 1))
            } else if model.isEditable {
                Button { model.startNewLane() } label: {
                    Label(L("board.lane.new"), systemImage: "plus")
                        .font(.callout)
                        .foregroundStyle(theme.textDim)
                        .padding(12)
                        .frame(width: 160, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.border.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("board.lane.new_help"))
            }
        }
    }

    // MARK: - Cards

    /// Quick add / inline edit: Enter commits (quick add stays open for
    /// the next card), Shift-Enter is a new line, Esc closes.
    private var newCardField: some View {
        let adding: Bool = { if case .new = model.editing { return true }; return false }()
        return TextField(adding ? L("board.card.title_placeholder") : L("board.card.text_placeholder"), text: $model.draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...8)
            .focused($fieldFocused)
            .onKeyPress(phases: .down) { press in
                switch press.key {
                case .return:
                    if press.modifiers.contains(.shift) {
                        model.draft += "\n"
                    } else {
                        model.commitEdit(keepAdding: adding)
                    }
                    return .handled
                case .escape:
                    if adding && !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        model.commitEdit()
                    } else {
                        model.cancelEdit()
                    }
                    return .handled
                default:
                    return .ignored
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.background))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.accent, lineWidth: 1.5))
    }

    @ViewBuilder
    private func cardView(_ vm: KanbanBoardModel.CardVM, lane li: Int, index ci: Int) -> some View {
        let isFocused = model.focusedCard?.id == vm.id
        if case let .card(key, _) = model.editing, key == vm.id {
            newCardField
        } else {
            KanbanCardView(card: vm.card, meta: vm.meta, today: today, focused: isFocused,
                           selected: model.detailCard?.id == vm.id || model.issuePanelCard?.id == vm.id,
                           confirming: model.confirmKey == vm.id, editable: model.canMoveCards,
                           showCheckbox: model.showCheckboxes,
                           onToggle: { model.setCursor(KanbanCursor(lane: li, card: ci)); model.toggle(vm) },
                           onStatus: { change in model.setCursor(KanbanCursor(lane: li, card: ci)); model.setStatus(vm, change) },
                           progress: model.cardProgress(vm))
                .equatable()
                // The issue note behind the card changed: a gentle pulse
                // (the remote-edit flash; Reduce Motion: none).
                .overlay {
                    if animates, model.pulsedKeys.contains(vm.id) {
                        RoundedRectangle(cornerRadius: 8).stroke(theme.accent, lineWidth: 1.5)
                            .modifier(PulseFade(trigger: model.projectRev))
                            .allowsHitTesting(false)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { model.cardFrames[vm.id] = $0 }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("kanbanLane." + (model.lanes.indices.contains(li) ? model.lanes[li].id : ""))) } action: { cardLocal[vm.id] = $0 }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.setCursor(KanbanCursor(lane: li, card: ci)); model.startEdit(vm) }
                .onTapGesture {
                    model.setCursor(KanbanCursor(lane: li, card: ci))
                    // A click on a link in the card follows it.
                    if links?.click() == true { return }
                    model.cardClicked(vm)
                    focused = true
                }
                .id(vm.id)
                .lumiHintTarget("kanban.\(ObjectIdentifier(model).hashValue).\(vm.id)", action: { [model] in
                    model.setCursor(KanbanCursor(lane: li, card: ci))
                    model.cardClicked(vm)
                })
                .lumiHoverLift(1)
                // Cards pop in on open (a ripple) and bounce when they land.
                .lumiEnter(MotionFrom(scale: 1.04, y: -3, opacity: landed[vm.id] == nil ? 0 : 1), spring: .bouncy,
                           delay: landed[vm.id] == nil ? policy.stagger(ci + li * 2) : 0, trigger: landed[vm.id] ?? 0)
                .transition(.opacity)
        }
    }

    /// One drag gesture for the whole board (see the type comment).
    private var boardDrag: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.space))
            .onChanged { v in
                if model.drag == nil {
                    #if canImport(AppKit)
                    // A press on a note link in a card drags the link, not
                    // the card (SPEC-NAVEGACAO §5.6); the card drag waits
                    // for the next press.
                    if !dragRejected, links?.dragPath() != nil {
                        dragRejected = true
                        links?.beginDrag(ended: { dragRejected = false })
                        return
                    }
                    #endif
                    guard !dragRejected, model.canDrag(), var d = model.dragTarget(at: v.startLocation) else {
                        dragRejected = true
                        return
                    }
                    if d.kind == .card {
                        model.setCursor(KanbanCursor(lane: d.fromLane, card: d.fromIndex))
                    } else {
                        model.setCursor(KanbanCursor(lane: d.fromLane, card: model.cur.lane == d.fromLane ? model.cur.card : 0))
                    }
                    d.location = v.location
                    withAnimation(StructuredStyle.animation(animates)) { model.beginDrag(d) }
                }
                // The ghost follows the pointer with no animation; the
                // board animates only when the drop slot changes.
                model.pointer.location = v.location
                if model.needsRetarget(v.location) {
                    withAnimation(StructuredStyle.animation(animates)) { model.updateDrag(to: v.location) }
                }
                if animates, model.drag?.kind == .card {
                    // Lean with horizontal velocity (≤ 7°), settle upright.
                    let lean = max(-7, min(7, Double(v.velocity.width) / 260))
                    if abs(lean - model.pointer.lean) > 0.25 {
                        withAnimation(policy.animation(.glide)) { model.pointer.lean = lean }
                    }
                }
            }
            .onEnded { _ in
                dragRejected = false
                guard let d = model.drag else { return }
                var refused: Int?
                withAnimation(StructuredStyle.animation(animates)) { refused = model.endFlowDrag() }
                if let li = refused, model.lanes.indices.contains(li) {
                    refusedLane[model.lanes[li].id, default: 0] += 1
                } else if d.kind == .card {
                    landed[d.key, default: 0] += 1
                }
                focused = true
            }
    }

    /// Minimal scroll that brings the focused card (else its lane) into the
    /// viewport with a margin. Works in content space (frame + offset), so
    /// it stays right while an earlier scroll is still animating.
    private func revealFocus(lane: String) {
        let g = scrollGeo
        guard g.container.width > 0, g.container.height > 0 else { return }
        let top = embedded ? 0.0 : 45.0, m = 16.0
        var tx = g.offset.x, ty = g.offset.y
        if let r = model.laneFrames[lane] {
            let minX = r.minX + g.offset.x, maxX = r.maxX + g.offset.x
            if minX - m < tx { tx = minX - m } else if maxX + m > tx + g.container.width { tx = maxX + m - g.container.width }
        }
        if let id = model.focusedCard?.id, let r = model.cardFrames[id] {
            let minY = r.minY - top + g.offset.y, maxY = r.maxY - top + g.offset.y
            if minY - m < ty { ty = minY - m } else if maxY + m > ty + g.container.height { ty = maxY + m - g.container.height }
        }
        let maxOX = max(0, g.content.width - g.container.width), maxOY = max(0, g.content.height - g.container.height)
        tx = max(0, min(maxOX, tx)); ty = max(0, min(maxOY, ty))
        guard abs(tx - g.offset.x) >= 0.5 || abs(ty - g.offset.y) >= 0.5 else { return }
        withAnimation(StructuredStyle.animation(animates)) { scroll.scrollTo(point: CGPoint(x: tx, y: ty)) }
    }

    /// Near an edge of the visible board while dragging: scroll that way,
    /// re-aiming the drop slot as the columns pass under the pointer.
    private func autoScroll() async {
        guard model.drag != nil else { return }
        let edge = 56.0, maxStep = 18.0
        let top = embedded ? 0.0 : 45.0
        while !Task.isCancelled, model.drag != nil {
            try? await Task.sleep(for: .milliseconds(16))
            let p = model.pointer.location
            let g = scrollGeo
            var dx = 0.0, dy = 0.0
            if p.x < edge { dx = -maxStep * (edge - max(0, p.x)) / edge }
            else if p.x > g.container.width - edge { dx = maxStep * (p.x - (g.container.width - edge)) / edge }
            let y = p.y - top
            if y < edge { dy = -maxStep * (edge - max(0, y)) / edge }
            else if y > g.container.height - edge { dy = maxStep * (y - (g.container.height - edge)) / edge }
            let maxX = max(0, g.content.width - g.container.width), maxY = max(0, g.content.height - g.container.height)
            let nx = max(0, min(maxX, g.offset.x + dx)), ny = max(0, min(maxY, g.offset.y + dy))
            if abs(nx - g.offset.x) >= 0.5 || abs(ny - g.offset.y) >= 0.5 {
                scroll.scrollTo(point: CGPoint(x: nx, y: ny))
            }
            if model.needsRetarget(p) {
                withAnimation(StructuredStyle.animation(animates)) { model.updateDrag(to: p) }
            }
        }
    }

    // MARK: - Detail panel + notices

    @ViewBuilder
    private var detailPanel: some View {
        if let vm = model.issuePanelCard, let make = issuePanel {
            make.make(model, vm)
                .frame(width: KanbanIssuePanelBuilder.width)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(animates ? .move(edge: .trailing).combined(with: .opacity) : .identity)
        } else if let vm = model.detailCard {
            KanbanCardDetail(model: model, vm: vm, today: today)
                .id(vm.id)
                .frame(width: KanbanCardDetail.width(board: boardW))
                .padding(10)
                .transition(animates ? .move(edge: .trailing).combined(with: .opacity) : .identity)
        }
    }

    @ViewBuilder
    private var noticeView: some View {
        if let n = model.notice {
            Text(n)
                .font(.callout)
                .foregroundStyle(theme.text)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(theme.overlayBackground))
                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                .padding(.bottom, 16)
                .transition(.opacity)
        }
    }
}

/// The lifted card / lane under the pointer. Reads `model.pointer`, so a
/// drag frame updates this view alone.
struct KanbanDragGhost: View {
    let model: KanbanBoardModel
    let animates: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        if let d = model.drag {
            let p = model.pointer
            Group {
                if d.kind == .card, let vm = model.lanes.lazy.flatMap(\.cards).first(where: { $0.id == d.key }) {
                    KanbanCardView(card: vm.card, meta: vm.meta, today: KanbanCardMeta.today(), focused: true, selected: false,
                                   confirming: false, editable: false, showCheckbox: model.showCheckboxes, onToggle: {})
                        .frame(width: d.size.width)
                } else if d.kind == .lane, let lane = model.lanes.first(where: { $0.id == d.key }) {
                    Text(lane.lane.title)
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(theme.text)
                        .padding(12)
                        .frame(width: d.size.width, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(theme.overlayBackground))
                }
            }
            // Lifted: scale 1.035, elevation, accent rim, leaning with the
            // pointer's velocity.
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.ramp.accentLine, lineWidth: 1))
            .lumiElevation(.floating, radius: 9, ramp: theme.ramp)
            .rotationEffect(.degrees(animates ? p.lean + 1 : 0), anchor: UnitPoint(x: d.grab.x / max(1, d.size.width), y: 0.2))
            .scaleEffect(animates ? 1.035 : 1)
            .offset(x: p.location.x - d.grab.x, y: p.location.y - d.grab.y)
            .allowsHitTesting(false)
        }
    }
}

/// One card: quiet done box, title (tokens removed), metadata chips,
/// body / subtask hints, focus ring, inline delete confirm.
struct KanbanCardView: View, Equatable {
    let card: KanbanCard
    let meta: KanbanCardMeta
    let today: String
    let focused: Bool
    var selected: Bool = false
    let confirming: Bool
    var editable: Bool = true
    /// The board's L("board.options.show_checkbox") (`show-checkboxes`): off
    /// by default, done is the complete lane; `x` / `gt` still toggle.
    var showCheckbox: Bool = false
    let onToggle: () -> Void
    /// Status changes (click on a status icon cycles; the context menu
    /// picks; SPEC-PROJECTS §2.3). nil = read-only.
    var onStatus: ((TaskStatusChange) -> Void)?
    /// The task lines inside the card (SPEC-QUADRO-VIVO §6): late chip +
    /// segmented progress; nil without any.
    var progress: QVProgress? = nil
    @Environment(\.theme) private var theme
    @State private var hovering = false

    nonisolated static func == (l: KanbanCardView, r: KanbanCardView) -> Bool {
        l.card == r.card && l.meta == r.meta && l.today == r.today && l.focused == r.focused && l.selected == r.selected
            && l.confirming == r.confirming && l.editable == r.editable && l.showCheckbox == r.showCheckbox
            && l.progress == r.progress
    }

    /// The done box shows when it means something: checked, or the card
    /// is under the pointer / focused (it was noise on every card, #20).
    private var showBox: Bool { card.checked || ((hovering || focused) && editable) }
    /// The box takes room only when the board opted in.
    private var hasBox: Bool { card.hasCheckbox && (showCheckbox || card.hasStatus) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                if card.hasStatus {
                    // Non-plain markers always show (the status is content).
                    Button { onStatus?(.cycle) } label: {
                        TaskStatusGlyph(symbol: card.checkChar, modifier: card.modifier, size: 13)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 1)
                    .allowsHitTesting(editable && onStatus != nil)
                    .help(TaskStatusLook.resolve(card.checkChar, modifier: card.modifier).label + L("board.card.status_help"))
                } else if hasBox {
                    Button(action: onToggle) {
                        Image(systemName: card.checked ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13))
                            .foregroundStyle(card.checked ? StructuredStyle.preset(4) : theme.textDim.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 1)
                    .opacity(showBox ? 1 : 0)
                    .allowsHitTesting(showBox && editable)
                    .help(card.checked ? L("board.card.reopen_x") : L("board.card.complete_x"))
                    .accessibilityLabel(card.checked ? L("board.card.done_a11y") : L("board.card.complete"))
                }
                CompactProse(text: meta.title.isEmpty ? card.text.components(separatedBy: "\n").first ?? "" : meta.title)
                    .opacity(card.checked ? 0.55 : 1)
                    .strikethrough(card.checked, color: theme.textDim)
            }
            .contextMenu {
                if editable, let onStatus {
                    TaskStatusPickerItems(symbol: card.hasCheckbox ? card.checkChar : " ", modifier: card.modifier, pick: onStatus)
                }
            }
            if meta.hasChips || !meta.body.isEmpty {
                KanbanChips(meta: meta, today: today, done: card.checked, hideSubtasks: progress != nil)
                    .padding(.leading, hasBox ? 19 : 0)
            }
            if let p = progress {
                if p.late > 0 { P2FlowChip(text: "⚠ " + P2FlowText.late(p.late), tone: "warning") }
                P2ProgressBar(counts: p.counts)
            }
            if confirming {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                    Text(L("board.card.delete_confirm"))
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(theme.toneText("danger"))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.error.opacity(0.12)))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.background)
                .lumiElevation(focused ? .hovered : .raised, radius: 8, ramp: theme.ramp)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(confirming ? theme.error : focused || selected ? theme.accent : theme.border.opacity(0.7),
                        lineWidth: focused || selected || confirming ? 1.5 : 0.5)
        )
        .onHover { hovering = $0 }
    }
}

/// The metadata row: due (+ time), priority flag, tags, estimate,
/// assignees, body / subtask hints. Never raw tokens (#20).
struct KanbanChips: View {
    let meta: KanbanCardMeta
    let today: String
    var done = false
    /// The card draws its task progress itself (lumi status registry).
    var hideSubtasks = false
    @Environment(\.theme) private var theme

    static func priorityColor(_ p: String) -> Color {
        switch p {
        case "p1": return StructuredStyle.preset(1)
        case "p2": return StructuredStyle.preset(2)
        default: return Color(hex: "#4f8ff7")
        }
    }

    static func avatarColor(_ user: String) -> Color {
        let h = user.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return StructuredStyle.preset(Int(h % 6) + 1)
    }

    var body: some View {
        FlowRow(spacing: 5, lineSpacing: 5) {
            if let due = meta.due {
                let level = done ? KanbanCardMeta.DueLevel.later : KanbanCardMeta.dueLevel(due, today: today)
                let tint: Color = level == .overdue ? theme.error : level == .soon ? theme.warning : theme.textDim
                chip(tint: tint, strong: level != .later) {
                    (level == .overdue ? DateIcon.overdue : DateIcon.due).image()
                    Text(KanbanCardMeta.dueLabel(due, today: today) + (meta.time.map { " · \($0)" } ?? ""))
                }
                .help(due + (meta.time.map { " \($0)" } ?? ""))
            } else if let time = meta.time {
                chip(tint: theme.textDim) { DateIcon.time.image(); Text(time) }
            }
            if let p = meta.priority {
                chip(tint: Self.priorityColor(p), strong: true) {
                    Image(systemName: "flag.fill")
                    Text(p.uppercased())
                }
                .help(L("board.card.priority", String(p.dropFirst())))
            }
            ForEach(meta.tags, id: \.self) { t in
                Text("#" + t)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.toneText("accent"))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(theme.accent.opacity(0.13)))
            }
            if let e = meta.estimate {
                chip(tint: theme.textDim) { Text(KanbanCardMeta.estimateLabel(e)) }
                    .help(L("board.card.estimate"))
            }
            if let r = meta.remind {
                chip(tint: theme.textDim) { DateIcon.remind.image(); Text(r.count > 11 ? String(r.dropFirst(11)) : KanbanCardMeta.dueLabel(r, today: today)) }
                    .help(L("board.card.reminder", r))
            }
            if meta.recurrence != nil {
                chip(tint: theme.textDim) { DateIcon.recurrence.image() }
                    .help(L("board.card.repeats", meta.recurrence ?? ""))
            }
            let sub = meta.subtasks
            if sub.total > 0, !hideSubtasks {
                chip(tint: sub.done == sub.total ? StructuredStyle.preset(4) : theme.textDim) {
                    Image(systemName: "checklist")
                    Text("\(sub.done)/\(sub.total)")
                }
            } else if !meta.body.isEmpty, sub.total == 0 {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 10))
                    .foregroundStyle(theme.textDim)
                    .help(L("board.card.has_description"))
            }
            if !meta.assignees.isEmpty {
                HStack(spacing: -5) {
                    ForEach(meta.assignees.prefix(4), id: \.self) { u in
                        Text(KanbanCardMeta.initials(u))
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Self.avatarColor(u)))
                            .overlay(Circle().stroke(theme.background, lineWidth: 1.5))
                            .help("@" + u)
                    }
                }
            }
        }
        .opacity(done ? 0.6 : 1)
    }

    private func chip<C: View>(tint: Color, strong: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 3) { content() }
            .font(.system(size: 10.5, weight: strong ? .semibold : .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(strong ? 0.16 : 0.10)))
    }
}

/// Wraps its children onto as many lines as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > 0 && x + z.width > w { y += line + lineSpacing; x = 0; line = 0 }
            x += z.width + spacing
            line = max(line, z.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + z.width > bounds.maxX { y += line + lineSpacing; x = bounds.minX; line = 0 }
            s.place(at: CGPoint(x: x, y: y + 0), anchor: .topLeading, proposal: ProposedViewSize(z))
            x += z.width + spacing
            line = max(line, z.height)
        }
    }
}

/// Board/Canvas ⇄ Source switch.
struct ViewToggle: View {
    let selection: String
    let onSource: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            segment(selection, active: true) {}
            segment(L("board.view.source"), active: false, action: onSource)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.muted.opacity(0.16)))
    }

    private func segment(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? theme.text : theme.textDim)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(active ? theme.background : .clear))
        }
        .buttonStyle(.plain)
    }
}


/// The board's cards on the calendar (the board's "Calendário" toggle):
/// drag a card to another day = `date.set` due on the card (Reading too,
/// like a card move).
struct BoardCalendar: View {
    let model: KanbanBoardModel
    let today: String
    @State private var mode: CalendarMode = .month
    @State private var anchor = ""
    @Environment(\.theme) private var theme

    var body: some View {
        let entries = model.agendaItems().filter { !$0.date.isEmpty }.map { AgendaEntry(item: $0, bookID: "board") }
        let a = anchor.isEmpty ? today : anchor
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Picker("", selection: $mode) { ForEach(CalendarMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 120)
                Button { anchor = mode == .month ? AgendaCalendar.addMonths(a, -1) : AgendaCalendar.add(a, -7) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                Text(AgendaCalendar.monthTitle(a)).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text)
                Button { anchor = mode == .month ? AgendaCalendar.addMonths(a, 1) : AgendaCalendar.add(a, 7) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain)
                Button(L("board.due.today_button")) { anchor = today }.buttonStyle(.plain).foregroundStyle(theme.toneText("accent"))
                Spacer()
                Text(entries.isEmpty ? L("board.calendar.none") : L("board.calendar.count", entries.count))
                    .font(.caption).foregroundStyle(theme.textDim)
            }
            .foregroundStyle(theme.textDim)
            ScrollView {
                CalendarGridView(entries: entries, today: today, mode: mode, anchor: a, actions: AgendaActions(
                    toggle: { _ in },
                    reschedule: { e, day in model.run(AgendaOps.reschedule(e.item, to: day), reading: true) },
                    open: { _, _ in },
                    openDay: { _ in }
                ))
            }
        }
        .padding(16)
    }
}


/// The host's issue panel on a project board (projects v2 §2): the app
/// builds it (it edits the issue note through `issue.set`).
public struct KanbanIssuePanelBuilder: @unchecked Sendable {
    public static let width: CGFloat = 380
    public let make: @MainActor (KanbanBoardModel, KanbanBoardModel.CardVM) -> AnyView

    public init(_ make: @escaping @MainActor (KanbanBoardModel, KanbanBoardModel.CardVM) -> AnyView) {
        self.make = make
    }
}

public extension EnvironmentValues {
    @Entry var kanbanIssuePanel: KanbanIssuePanelBuilder? = nil
}

/// A one-shot fade-out flash each time `trigger` changes.
struct PulseFade: ViewModifier {
    let trigger: Int
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .onAppear(perform: flash)
            .onChange(of: trigger) { _, _ in flash() }
    }

    private func flash() {
        on = true
        withAnimation(.easeOut(duration: 0.9).delay(0.12)) { on = false }
    }
}

/// `m` on a note board: move the card to a lane; with `lumi-flow` the
/// in-flow targets come first and the rest are tagged "fora do fluxo".
struct KanbanMovePicker: View {
    @Bindable var model: KanbanBoardModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L("projects2.flow.move_to")).font(.caption.weight(.semibold)).foregroundStyle(theme.textDim)
                .padding(.horizontal, 8).padding(.bottom, 4)
            ForEach(Array(model.pickerRows.enumerated()), id: \.offset) { i, r in
                HStack(spacing: 8) {
                    if i < 9 { P2Kbd(String(i + 1)) }
                    Circle().fill(theme.toneIcon(model.flow == nil ? "muted" : model.flowTone(r.title))).frame(width: 7, height: 7)
                    Text(r.title).foregroundStyle(theme.text)
                    Spacer(minLength: 12)
                    if model.flow != nil {
                        Text(r.inFlow ? L("projects2.flow.in") : L("projects2.flow.off")).font(.caption)
                            .foregroundStyle(r.inFlow ? theme.textDim : theme.toneIcon("warning"))
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(i == model.pickerIndex ? theme.accent.opacity(0.14) : .clear))
                .contentShape(Rectangle())
                .onTapGesture { if let k = model.pickerKey { model.pickLane(k, i) } }
            }
        }
        .padding(8)
        .frame(width: 280)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.border, lineWidth: 0.5))
        .lumiElevation(.raised, radius: 10, ramp: theme.ramp)
    }
}
