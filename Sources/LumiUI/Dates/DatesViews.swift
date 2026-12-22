import SwiftUI
import UniformTypeIdentifiers
import LumiKit

// Agenda and calendar (SPEC-DATES §7.3, contract §3): pure views over
// `AgendaEntry` lists. Every change is a callback the host turns into an
// op (`date.set`, `task.toggle`, `card.toggle`, `daily.open`); the views
// never touch text. pt-BR copy; Reduce Motion turns animation off.

/// What the agenda / calendar asks its host to do.
public struct AgendaActions {
    public var toggle: (AgendaEntry) -> Void
    /// Reschedule to a day (nil clears the date).
    public var reschedule: (AgendaEntry, String?) -> Void
    /// Open the item's note (`split` = in a vertical split).
    public var open: (AgendaEntry, _ split: Bool) -> Void
    /// A calendar day was clicked: its daily note (created on demand).
    public var openDay: (String) -> Void
    /// L("dates.action.promote") (tasks and cards; SPEC-TEMPLATES §6.2).
    public var promote: ((AgendaEntry) -> Void)?

    public init(toggle: @escaping (AgendaEntry) -> Void = { _ in }, reschedule: @escaping (AgendaEntry, String?) -> Void = { _, _ in },
                open: @escaping (AgendaEntry, Bool) -> Void = { _, _ in }, openDay: @escaping (String) -> Void = { _ in },
                promote: ((AgendaEntry) -> Void)? = nil) {
        self.toggle = toggle
        self.reschedule = reschedule
        self.open = open
        self.openDay = openDay
        self.promote = promote
    }

    /// Whether `e` can become a note here.
    public func canPromote(_ e: AgendaEntry) -> Bool {
        promote != nil && (e.item.kind == "task" || e.item.kind == "card") && e.item.addr != nil
    }
}

/// The item context menu (agenda rows, calendar pills, Início): open,
/// open beside, L("dates.action.promote").
struct AgendaItemMenu: View {
    let entry: AgendaEntry
    let actions: AgendaActions

    var body: some View {
        Button(L("dates.action.open_note")) { actions.open(entry, false) }
        Button(L("dates.action.open_beside")) { actions.open(entry, true) }
        if let linked = entry.linkedEntry {
            // A promoted item: the note it stands for (linked_note).
            Button(L("dates.action.open_linked", linked.title)) { actions.open(linked, false) }
        }
        if actions.canPromote(entry), let promote = actions.promote {
            Divider()
            Button(L("dates.action.promote")) { promote(entry) }
        }
    }
}

/// A small date chip ("hoje", "12 dez 14:00"): a `DateIcon` line glyph
/// and the label, in the chip's tone.
public struct DateChip: View {
    public typealias Kind = DateIcon
    let text: String
    let kind: Kind
    let tone: Color?
    @Environment(\.theme) private var theme

    public init(_ text: String, kind: Kind = .due, tone: Color? = nil) {
        self.text = text
        self.kind = kind
        self.tone = tone
    }

    public var body: some View {
        let c = tone ?? theme.textDim
        HStack(spacing: 3) {
            kind.image()
            if !text.isEmpty { Text(text) }
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(c)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(c.opacity(0.12)))
        .lineLimit(1)
        .help(text.isEmpty ? kind.label : text)
    }

    /// Chips for a typed date view (canvas nodes, cards): due (toned by
    /// closeness; overdue gets its own glyph), scheduled, start,
    /// reminder, recurrence.
    @MainActor @ViewBuilder
    public static func chips(_ d: Ops.Dates, today: String, theme: ThemeTokens) -> some View {
        let due = d.due.isEmpty ? d.primary.str : d.due.str
        if !due.isEmpty {
            let level = KanbanCardMeta.dueLevel(due, today: today)
            let done = !d.done.isEmpty || !d.cancelled.isEmpty
            let label = KanbanCardMeta.dueLabel(due, today: today) + (d.time.isEmpty ? "" : " " + d.time.str)
            DateChip(label, kind: !done && level == .overdue ? .overdue : .due,
                     tone: done ? nil : level == .overdue ? theme.error : level == .soon ? theme.warning : nil)
        }
        if !d.scheduled.isEmpty, d.scheduled.str != due {
            DateChip(KanbanCardMeta.dueLabel(d.scheduled.str, today: today), kind: .scheduled)
        }
        if !d.start.isEmpty, d.start.str != due {
            DateChip(KanbanCardMeta.dueLabel(d.start.str, today: today), kind: .start)
        }
        if !d.remind.isEmpty {
            let r = d.remind.str
            DateChip(KanbanCardMeta.dueLabel(String(r.prefix(10)), today: today) + (r.count > 11 ? " " + r.dropFirst(11) : ""), kind: .remind)
        }
        if !d.recurrence.isEmpty { DateChip(L("dates.icon.recurrence"), kind: .recurrence) }
    }
}

/// The colour of a lane (cards on the calendar are tinted by lane).
enum AgendaTint {
    static func lane(_ title: String) -> Color {
        guard !title.isEmpty else { return StructuredStyle.preset(5) }
        return StructuredStyle.preset(Int(Ops.fnv1a32(GS(title)) % 6) + 1)
    }

    static func of(_ e: AgendaEntry, _ theme: ThemeTokens) -> Color {
        switch e.item.kind {
        case "card": return lane(e.item.lane.str)
        case "canvas":
            if let n = Int(e.item.color.str), (1...6).contains(n) { return StructuredStyle.preset(n) }
            return StructuredStyle.preset(6)
        case "note", "daily": return theme.info
        default: return theme.accent
        }
    }
}

// MARK: - Agenda

/// The book agenda: Atrasadas / Hoje / Amanhã / Próximos 7 dias / Mais
/// tarde / Sem data (collapsed). Drop an item on a section to reschedule.
public struct AgendaListView: View {
    let entries: [AgendaEntry]
    let today: String
    let actions: AgendaActions
    @Binding var selection: String?
    @State private var undatedOpen = false
    @State private var dropTarget: AgendaSection?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(entries: [AgendaEntry], today: String, selection: Binding<String?>, actions: AgendaActions) {
        self.entries = entries
        self.today = today
        self._selection = selection
        self.actions = actions
    }

    public var body: some View {
        let groups = AgendaSection.group(entries, today: today)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14, pinnedViews: []) {
                    if groups.isEmpty {
                        Text(L("dates.agenda.empty"))
                            .font(.callout)
                            .foregroundStyle(theme.textDim)
                            .padding(.top, 24)
                    }
                    ForEach(groups, id: \.0) { section, items in
                        sectionView(section, items)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
            .onChange(of: selection) { _, id in
                guard let id else { return }
                if reduceMotion { proxy.scrollTo(id) } else { withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(id) } }
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ s: AgendaSection, _ items: [AgendaEntry]) -> some View {
        let collapsed = s == .undated && !undatedOpen
        VStack(alignment: .leading, spacing: 4) {
            Button {
                if s == .undated { undatedOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if s == .undated { Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .bold)) }
                    Text(s.title).font(.system(size: 12, weight: .semibold))
                    Text("\(items.count)").font(.system(size: 11)).foregroundStyle(theme.textDim)
                    Spacer()
                }
                .foregroundStyle(s == .overdue ? theme.toneText("danger") : theme.text)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(dropTarget == s ? theme.accent.opacity(0.14) : .clear))
            if !collapsed {
                ForEach(items) { e in
                    AgendaRow(entry: e, today: today, selected: selection == e.id, actions: actions)
                        .id(e.id)
                        .onTapGesture { selection = e.id }
                        .draggable(e.id)
                }
            }
        }
        .dropDestination(for: String.self) { ids, _ in
            guard case let .some(target) = s.dropDate(today: today) else { return false }
            for id in ids { if let e = entries.first(where: { $0.id == id }) { actions.reschedule(e, target) } }
            return true
        } isTargeted: { dropTarget = $0 ? s : (dropTarget == s ? nil : dropTarget) }
    }
}

/// One agenda row: checkbox, title, chips, breadcrumb, quick actions.
struct AgendaRow: View {
    let entry: AgendaEntry
    let today: String
    let selected: Bool
    let actions: AgendaActions
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        let it = entry.item
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if entry.togglable {
                Button { actions.toggle(entry) } label: {
                    if let st = it.status {
                        // A non-plain marker (SPEC-PROJECTS §2.3): its icon and tone.
                        TaskStatusGlyph(symbol: st.symbol.str, modifier: st.modifier.str, size: 13)
                    } else {
                        Image(systemName: it.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(it.done ? StructuredStyle.preset(4) : theme.textDim)
                    }
                }
                .buttonStyle(.plain)
                .help(it.done ? L("dates.action.reopen") : L("dates.action.complete"))
            } else {
                Image(systemName: it.kind == "daily" ? "sun.max" : it.kind == "canvas" ? "square.on.square" : "doc.text")
                    .foregroundStyle(AgendaTint.of(entry, theme))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.system(size: 13))
                    .foregroundStyle(it.done ? theme.textDim : theme.text)
                    .strikethrough(it.done, color: theme.textDim)
                    .lineLimit(2)
                HStack(spacing: 5) {
                    if it.status?.type == TaskStatus.inProgress {
                        Text(L("dates.status.in_progress"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.toneText("accent"))
                    }
                    if !it.date.isEmpty {
                        let level = KanbanCardMeta.dueLevel(it.date.str, today: today)
                        DateChip(KanbanCardMeta.dueLabel(it.date.str, today: today),
                                 kind: it.overdue ? .overdue : .due,
                                 tone: it.overdue ? theme.error : level == .soon ? theme.warning : nil)
                    }
                    if !it.time.isEmpty { DateChip(it.time.str, kind: .time) }
                    if !it.remind.isEmpty {
                        let rt = String(it.remind.str.dropFirst(11))
                        DateChip(rt.isEmpty || rt == it.time.str ? L("dates.icon.remind") : rt, kind: .remind)
                    }
                    if !it.recurrence.isEmpty { DateChip(L("dates.icon.recurrence"), kind: .recurrence) }
                    if !it.priority.isEmpty {
                        Text(it.priority.str.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(it.priority == "p1" ? theme.toneText("danger") : theme.toneText("warning"))
                    }
                    ForEach(it.tags.prefix(3).map(\.str), id: \.self) { t in
                        Text("#" + t).font(.system(size: 10.5)).foregroundStyle(theme.toneText("accent"))
                    }
                    Text(it.kind == "daily" ? L("dates.daily_note") : breadcrumb)
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.textDim)
                        .lineLimit(1)
                    if let linked = entry.linkedEntry {
                        Button { actions.open(linked, false) } label: {
                            Text(L("dates.action.open_note_link")).font(.system(size: 10.5, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.toneText("accent"))
                        .help(L("dates.action.open_note_path", linked.item.note.str))
                    }
                }
            }
            Spacer(minLength: 8)
            if hovering || selected {
                HStack(spacing: 4) {
                    Menu {
                        ForEach(QuickDate.allCases) { q in
                            Button(q.title) { actions.reschedule(entry, q.date(today: today)) }
                        }
                    } label: { Image(systemName: "calendar.badge.clock") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help(L("dates.action.reschedule"))
                    Button { actions.open(entry, false) } label: { Image(systemName: "arrow.up.forward.square") }
                        .buttonStyle(.plain)
                        .help(L("dates.action.open_enter"))
                    Button { actions.open(entry, true) } label: { Image(systemName: "rectangle.split.2x1") }
                        .buttonStyle(.plain)
                        .help(L("dates.action.open_beside_key"))
                }
                .foregroundStyle(theme.textDim)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? theme.accent.opacity(0.12) : hovering ? theme.text.opacity(0.04) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { AgendaItemMenu(entry: entry, actions: actions) }
    }

    private var breadcrumb: String {
        let it = entry.item
        var parts: [String] = []
        if !entry.bookName.isEmpty { parts.append(entry.bookName) }
        parts.append(it.board.isEmpty ? entry.noteStem : it.board.str)
        if !it.lane.isEmpty { parts.append(it.lane.str) }
        return parts.joined(separator: " › ")
    }
}

// MARK: - Calendar

public enum CalendarMode: String, Sendable, CaseIterable {
    case month, week
    public var title: String { self == .month ? L("dates.view.month") : L("dates.view.week") }
}

/// Month / week calendar: items on their days (spans across days), a dot
/// on days with a daily note, drag an item to another day to reschedule,
/// click a day for its daily note; week view places timed items by hour.
public struct CalendarGridView: View {
    let entries: [AgendaEntry]
    let today: String
    let mode: CalendarMode
    /// Any day of the month / week shown.
    let anchor: String
    let selectedDay: String?
    let actions: AgendaActions
    @State private var dropDay: String?
    @Environment(\.theme) private var theme

    public init(entries: [AgendaEntry], today: String, mode: CalendarMode, anchor: String, selectedDay: String? = nil,
                actions: AgendaActions) {
        self.entries = entries
        self.today = today
        self.mode = mode
        self.anchor = anchor
        self.selectedDay = selectedDay
        self.actions = actions
    }

    private var dailyDays: Set<String> { Set(entries.filter { $0.item.kind == "daily" }.compactMap(\.day)) }

    private func items(on day: String) -> [AgendaEntry] {
        entries.filter { $0.item.kind != "daily" && AgendaCalendar.covers($0, day) }
            .sorted { ($0.item.time.str, $0.item.order) < ($1.item.time.str, $1.item.order) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(AgendaCalendar.weekdayShort, id: \.self) { d in
                    Text(d).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.textDim)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 6)
            if mode == .month { month } else { week }
        }
    }

    private var month: some View {
        let days = AgendaCalendar.monthGrid(anchor)
        let monthPrefix = String(AgendaCalendar.monthStart(anchor).prefix(7))
        return Grid(horizontalSpacing: 1, verticalSpacing: 1) {
            ForEach(0..<6, id: \.self) { w in
                GridRow {
                    ForEach(0..<7, id: \.self) { d in
                        let day = days[w * 7 + d]
                        dayCell(day, inMonth: day.hasPrefix(monthPrefix), maxItems: 3)
                    }
                }
            }
        }
        .background(theme.border.opacity(0.35))
    }

    private var week: some View {
        let days = AgendaCalendar.week(anchor)
        return HStack(alignment: .top, spacing: 1) {
            ForEach(days, id: \.self) { day in
                VStack(alignment: .leading, spacing: 0) {
                    dayCell(day, inMonth: true, maxItems: 0)
                        .frame(height: 30)
                    let list = items(on: day)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(list.filter { $0.item.time.isEmpty }) { pill($0) }
                        if list.contains(where: { !$0.item.time.isEmpty }) { Divider().overlay(theme.separator) }
                        ForEach(list.filter { !$0.item.time.isEmpty }) { e in
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(e.item.time.str).font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.textDim)
                                pill(e)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(dropDay == day ? theme.accent.opacity(0.10) : theme.background)
                    .dropDestination(for: String.self) { ids, _ in drop(ids, on: day) } isTargeted: { dropDay = $0 ? day : nil }
                }
                .frame(maxWidth: .infinity, minHeight: 320, alignment: .top)
            }
        }
        .background(theme.border.opacity(0.35))
    }

    @ViewBuilder
    private func dayCell(_ day: String, inMonth: Bool, maxItems: Int) -> some View {
        let list = maxItems > 0 ? items(on: day) : []
        let isToday = day == today
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(String(Int(day.suffix(2)) ?? 0))
                    .font(.system(size: 11, weight: isToday ? .bold : .regular))
                    .foregroundStyle(isToday ? theme.background : inMonth ? theme.text : theme.textDim.opacity(0.6))
                    .padding(.horizontal, isToday ? 5 : 0).padding(.vertical, isToday ? 1 : 0)
                    .background(Capsule().fill(isToday ? theme.accent : .clear))
                if dailyDays.contains(day) {
                    Circle().fill(theme.info).frame(width: 5, height: 5).help(L("dates.daily_note_cap"))
                }
                Spacer(minLength: 0)
            }
            ForEach(list.prefix(maxItems)) { pill($0) }
            if list.count > maxItems && maxItems > 0 {
                Text("+\(list.count - maxItems)").font(.system(size: 10)).foregroundStyle(theme.textDim)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, minHeight: maxItems > 0 ? 84 : 0, alignment: .topLeading)
        .background(dropDay == day ? theme.accent.opacity(0.10) : selectedDay == day ? theme.accent.opacity(0.06) : theme.background)
        .contentShape(Rectangle())
        .onTapGesture { actions.openDay(day) }
        .help(L("dates.action.open_daily_of", AgendaCalendar.shortLabel(day)))
        .dropDestination(for: String.self) { ids, _ in drop(ids, on: day) } isTargeted: { t in
            if t { dropDay = day } else if dropDay == day { dropDay = nil }
        }
    }

    private func drop(_ ids: [String], on day: String) -> Bool {
        var any = false
        for id in ids { if let e = entries.first(where: { $0.id == id }), e.day != day { actions.reschedule(e, day); any = true } }
        return any
    }

    private func pill(_ e: AgendaEntry) -> some View {
        let tint = AgendaTint.of(e, theme)
        return HStack(spacing: 3) {
            if !e.item.remind.isEmpty { DateIcon.remind.image(size: 9) }
            if let st = e.item.status {
                TaskStatusGlyph(symbol: st.symbol.str, modifier: st.modifier.str, size: 8)
            } else if e.item.kind == "task" || e.item.kind == "card" {
                Image(systemName: e.item.done ? "checkmark.circle.fill" : "circle").font(.system(size: 8))
            }
            Text(e.title).lineLimit(1)
            if e.linkedEntry != nil { Text("↗").foregroundStyle(theme.textDim) }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(e.item.done ? theme.textDim : theme.text)
        .strikethrough(e.item.done, color: theme.textDim)
        .padding(.horizontal, 4).padding(.vertical, 1.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.16)))
        .overlay(alignment: .leading) { Rectangle().fill(tint).frame(width: 2) }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { actions.open(e, false) }
        .contextMenu { AgendaItemMenu(entry: e, actions: actions) }
        .draggable(e.id)
        .help(e.item.board.isEmpty ? e.noteStem : "\(e.item.board.str) › \(e.item.lane.str)")
    }
}

// MARK: - The dates surface (agenda | calendar)

/// The book's dates surface: a header (Agenda | Calendário, month/week,
/// navigation, Hoje) over the agenda list or the calendar grid.
public struct DatesSurfaceView: View {
    public enum Tab: String, Sendable { case agenda, calendar }

    let entries: [AgendaEntry]
    let today: String
    let title: String
    let loading: Bool
    @Binding var tab: Tab
    @Binding var mode: CalendarMode
    @Binding var anchor: String
    @Binding var selection: String?
    let actions: AgendaActions
    let onToday: () -> Void
    let onClose: () -> Void
    @Environment(\.theme) private var theme

    public init(entries: [AgendaEntry], today: String, title: String, loading: Bool = false, tab: Binding<Tab>,
                mode: Binding<CalendarMode>, anchor: Binding<String>, selection: Binding<String?>, actions: AgendaActions,
                onToday: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.entries = entries
        self.today = today
        self.title = title
        self.loading = loading
        self._tab = tab
        self._mode = mode
        self._anchor = anchor
        self._selection = selection
        self.actions = actions
        self.onToday = onToday
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(theme.separator)
            Group {
                if tab == .agenda {
                    AgendaListView(entries: entries, today: today, selection: $selection, actions: actions)
                } else {
                    ScrollView { CalendarGridView(entries: entries, today: today, mode: mode, anchor: anchor, actions: actions).padding(12) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.background)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Picker("", selection: $tab) {
                Text(L("dates.tab.agenda")).tag(Tab.agenda)
                Text(L("dates.tab.calendar")).tag(Tab.calendar)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)
            if tab == .calendar {
                Picker("", selection: $mode) {
                    ForEach(CalendarMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 120)
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain).help(L("dates.nav.prev_help"))
                Text(mode == .month ? AgendaCalendar.monthTitle(anchor)
                     : "\(AgendaCalendar.shortLabel(AgendaCalendar.weekStart(anchor))) – \(AgendaCalendar.shortLabel(AgendaCalendar.add(AgendaCalendar.weekStart(anchor), 6)))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.text)
                    .frame(minWidth: 150)
                Button { step(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain).help(L("dates.nav.next_help"))
            } else {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text).lineLimit(1)
            }
            if loading { ProgressView().controlSize(.small) }
            Spacer()
            Button(L("dates.today"), action: onToday)
                .buttonStyle(.plain)
                .font(.callout.weight(.medium))
                .foregroundStyle(theme.toneText("accent"))
                .help(L("dates.action.open_today"))
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                .buttonStyle(.plain)
                .foregroundStyle(theme.textDim)
                .help(L("dates.action.close_esc"))
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .foregroundStyle(theme.textDim)
    }

    func step(_ n: Int) {
        anchor = mode == .month ? AgendaCalendar.addMonths(anchor, n) : AgendaCalendar.add(anchor, 7 * n)
    }
}
