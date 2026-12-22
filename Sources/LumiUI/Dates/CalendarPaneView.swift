import SwiftUI
import UniformTypeIdentifiers
import LumiKit

// The calendar redesign (owner 2026-12-03: "resolva o calendário, ele
// está feio e não muito bom"). A pane view, not a sheet: month (generous
// cells, today ring, calm weekend tint, multi-day bars across cells,
// single-line rows with time · icon · title and a lane tint bar, "+n"
// popover), week and day (all-day lane, an hour grid with blocks side by
// side, a now-line), the day view with its daily note. Keyboard first
// (`CalendarCursor`, the host routes keys); the mouse drags to
// reschedule (15-min snap) and resizes a note's end. Theme tokens only;
// Reduce Motion turns every transition off.

/// What the calendar asks its host to do beyond `AgendaActions`.
public struct CalendarActions {
    public var base: AgendaActions
    /// Move an item to a day and (week / day views) a time "HH:MM".
    public var retime: ((AgendaEntry, String, String?) -> Void)?
    /// A note's end time "HH:MM" (drag the block's bottom edge).
    public var resize: ((AgendaEntry, String) -> Void)?
    /// Quick add: day, minute (nil = all day), title.
    public var quickAdd: ((String, Int?, String) -> Void)?

    public init(base: AgendaActions, retime: ((AgendaEntry, String, String?) -> Void)? = nil,
                resize: ((AgendaEntry, String) -> Void)? = nil, quickAdd: ((String, Int?, String) -> Void)? = nil) {
        self.base = base
        self.retime = retime
        self.resize = resize
        self.quickAdd = quickAdd
    }
}

/// A pending quick add (the `a` key or a click on an empty slot).
public struct CalendarQuickAdd: Equatable, Sendable {
    public var day: String
    public var minute: Int?
    public init(day: String, minute: Int?) {
        self.day = day
        self.minute = minute
    }
}

/// The calendar's line icon for an item (no unicode glyphs).
struct CalendarItemIcon: View {
    let entry: AgendaEntry
    var size: CGFloat = 9
    @Environment(\.theme) private var theme

    var body: some View {
        let it = entry.item
        Group {
            if let st = it.status {
                TaskStatusGlyph(symbol: st.symbol.str, modifier: st.modifier.str, size: size)
            } else {
                Image(systemName: Self.symbol(entry)).font(.system(size: size, weight: .medium))
            }
        }
        .frame(width: size + 2)
    }

    static func symbol(_ e: AgendaEntry) -> String {
        let it = e.item
        switch it.kind {
        case "task": return it.done ? "checkmark.circle.fill" : "circle"
        case "card": return it.done ? "checkmark.square.fill" : "rectangle.portrait"
        case "canvas": return "square.on.square"
        case "daily": return "sun.max"
        default: return it.remind.isEmpty ? "doc.text" : "bell"
        }
    }
}

// MARK: - Pane

public struct CalendarPaneView: View {
    let entries: [AgendaEntry]
    let today: String
    let loading: Bool
    @Binding var cursor: CalendarCursor
    @Binding var filter: CalendarFilter
    @Binding var quickAdd: CalendarQuickAdd?
    let actions: CalendarActions
    /// The cursor day's daily note body (the day view's preview).
    let dailyPreview: String?
    let weekNumbers: Bool
    let filterFocusTick: Int
    /// Agenda | Calendário.
    let onAgenda: (() -> Void)?
    /// "Todos os livros" (`b`): items of every book on this device; the
    /// open book's id (other books' items get their book's tint and chip).
    let allBooks: Bool
    let homeBook: String?
    let onToggleBooks: (() -> Void)?
    /// Items that changed at the last re-read (a gentle pulse each tick).
    let pulsed: Set<String>
    let pulseTick: Int

    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @Namespace private var viewPill
    @FocusState private var searchFocused: Bool
    @State private var width: CGFloat = 1000

    /// Below this width the month reads as an agenda-style list per day.
    static let narrowWidth: CGFloat = 600

    public init(entries: [AgendaEntry], today: String, loading: Bool = false, cursor: Binding<CalendarCursor>,
                filter: Binding<CalendarFilter>, quickAdd: Binding<CalendarQuickAdd?>, actions: CalendarActions,
                dailyPreview: String? = nil, weekNumbers: Bool = false, filterFocusTick: Int = 0, onAgenda: (() -> Void)? = nil,
                allBooks: Bool = false, homeBook: String? = nil, onToggleBooks: (() -> Void)? = nil,
                pulsed: Set<String> = [], pulseTick: Int = 0) {
        self.allBooks = allBooks
        self.homeBook = homeBook
        self.onToggleBooks = onToggleBooks
        self.pulsed = pulsed
        self.pulseTick = pulseTick
        self.entries = entries
        self.today = today
        self.loading = loading
        self._cursor = cursor
        self._filter = filter
        self._quickAdd = quickAdd
        self.actions = actions
        self.dailyPreview = dailyPreview
        self.weekNumbers = weekNumbers
        self.filterFocusTick = filterFocusTick
        self.onAgenda = onAgenda
    }

    var shown: [AgendaEntry] { filter.isEmpty ? entries : entries.filter { $0.item.kind == "daily" || filter.matches($0) } }

    public var body: some View {
        // The proposed width decides the layout (the header must not
        // widen the pane past it).
        GeometryReader { g in
            pane.frame(width: g.size.width, height: g.size.height)
                .onAppear { width = g.size.width }
                .onChange(of: g.size.width) { _, w in width = w }
        }
    }

    private var pane: some View {
        let ramp = theme.ramp
        return VStack(spacing: 0) {
            header
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ZStack {
                content
                    .id("\(cursor.view.rawValue)|\(pageKey)")
                    .transition(motion.transition(transition))
            }
            .clipped()
            .animation(motion.animation(.snappy), value: cursor.view)
            .animation(motion.animation(.snappy), value: pageKey)
            .overlay(alignment: .top) {
                if let q = quickAdd {
                    QuickAddField(target: q, onCommit: { title in
                        quickAdd = nil
                        if !title.isEmpty { actions.quickAdd?(q.day, q.minute, title) }
                    }, onCancel: { quickAdd = nil })
                    .padding(.top, 64)
                    .lumiEnter(.overlay(from: .top), spring: .bouncy)
                }
            }
            legend
        }
        .background(theme.background)
        .environment(\.calendarBooks, CalendarBooksContext(homeBook: allBooks ? homeBook : nil, pulsed: pulsed, pulseTick: pulseTick))
    }

    private var narrow: Bool { width < Self.narrowWidth }

    /// Month: the month; week: its Monday; day: the day. A change slides.
    private var pageKey: String {
        switch cursor.view {
        case .month: return String(cursor.day.prefix(7))
        case .week: return AgendaCalendar.weekStart(cursor.day)
        case .day: return cursor.day
        }
    }

    /// Shared axis: pages slide along x; switching m/w/d zooms.
    private var transition: AnyTransition {
        let d = CGFloat(cursor.direction >= 0 ? 1 : -1)
        return .asymmetric(insertion: .offset(x: 36 * d).combined(with: .opacity).combined(with: .scale(scale: 0.985)),
                           removal: .offset(x: -36 * d).combined(with: .opacity))
    }

    @ViewBuilder
    private var content: some View {
        switch cursor.view {
        case .month:
            if narrow {
                CalendarMonthList(entries: shown, today: today, cursor: $cursor, actions: actions)
            } else {
                CalendarMonthGrid(entries: shown, today: today, cursor: $cursor, actions: actions, weekNumbers: weekNumbers,
                                  quickAdd: $quickAdd)
            }
        case .week:
            CalendarTimeGrid(entries: shown, today: today, days: narrow ? [cursor.day] : AgendaCalendar.week(cursor.day), cursor: $cursor,
                             actions: actions, fullDay: $cursor.fullDay, quickAdd: $quickAdd)
        case .day:
            if narrow {
                CalendarDayColumn(entries: shown, today: today, cursor: $cursor, actions: actions, dailyPreview: dailyPreview)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    CalendarDayColumn(entries: shown, today: today, cursor: $cursor, actions: actions, dailyPreview: dailyPreview)
                        .frame(width: 300)
                    Rectangle().fill(theme.ramp.hairlineSoft).frame(width: 1)
                    CalendarTimeGrid(entries: shown, today: today, days: [cursor.day], cursor: $cursor, actions: actions,
                                     fullDay: $cursor.fullDay, quickAdd: $quickAdd)
                }
            }
        }
    }

    // MARK: Header

    private var titleText: (String, String) {
        let d = cursor.day
        let p = d.split(separator: "-")
        let year = p.first.map(String.init) ?? ""
        switch cursor.view {
        case .month:
            let m = AgendaCalendar.monthName(p.count == 3 ? Int(p[1]) ?? 0 : 0)
            return (m.prefix(1).uppercased() + m.dropFirst(), year)
        case .week:
            let s = AgendaCalendar.weekStart(d), e = AgendaCalendar.add(s, 6)
            return ("\(AgendaCalendar.dayMonth(s)) – \(AgendaCalendar.dayMonth(e))",
                    L("dates.cal.week_of", year, CalendarLayout.isoWeek(d)))
        case .day:
            return (AgendaCalendar.shortLabel(d), d == today ? L("dates.cal.today_lower") : year)
        }
    }

    @ViewBuilder
    private var header: some View {
        if narrow {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: LumiSpace.sp2) {
                    titleView
                    Spacer(minLength: 4)
                    navButtons
                }
                HStack(spacing: 4) {
                    viewSwitch
                    Spacer(minLength: 0)
                    booksToggle
                    filterChips
                }
            }
            .padding(.horizontal, LumiSpace.sp3).padding(.vertical, 8)
        } else {
            wideHeader
        }
    }

    private var titleView: some View {
        let ramp = theme.ramp
        let (title, sub) = titleText
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: narrow ? LumiType.lg : LumiType.xl, weight: .semibold)).tracking(-0.2).foregroundStyle(ramp.ink1)
            Text(sub).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink3)
        }
        .lineLimit(1)
        .contentTransition(.numericText())
        .animation(motion.animation(.snappy), value: cursor.day)
    }

    private var navButtons: some View {
        let ramp = theme.ramp
        return HStack(spacing: 2) {
            navButton("chevron.left", L("dates.cal.prev")) { page(-1) }
            Button(L("dates.today")) { cursor.direction = cursor.day <= today ? 1 : -1; cursor.day = today }
                .buttonStyle(.plain)
                .font(.system(size: LumiType.xs, weight: .medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(ramp.surface2))
                .help(L("dates.cal.today_key"))
            navButton("chevron.right", L("dates.cal.next")) { page(1) }
        }
    }

    @ViewBuilder
    private var booksToggle: some View {
        if let onToggleBooks {
            let ramp = theme.ramp
            Button(action: onToggleBooks) {
                HStack(spacing: 4) {
                    Image(systemName: "books.vertical").font(.system(size: 10, weight: .medium))
                    if !narrow { Text(L("dates.cal.all_books")) }
                }
                .font(.system(size: LumiType.xxs, weight: allBooks ? .semibold : .regular))
                .foregroundStyle(allBooks ? theme.toneText("accent") : ramp.ink2)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(allBooks ? theme.accent.opacity(0.12) : ramp.surface1))
            }
            .buttonStyle(.plain)
            .help(L("dates.cal.all_books_help"))
            .accessibilityAddTraits(allBooks ? .isSelected : [])
        }
    }

    private var wideHeader: some View {
        let ramp = theme.ramp
        let (title, sub) = titleText
        return HStack(spacing: LumiSpace.sp3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.system(size: LumiType.xl, weight: .semibold)).tracking(-0.2).foregroundStyle(ramp.ink1)
                Text(sub).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink3)
            }
            .lineLimit(1)
            .contentTransition(.numericText())
            .animation(motion.animation(.snappy), value: cursor.day)
            if loading { ProgressView().controlSize(.small) }
            Spacer(minLength: 8)
            filterChips
            booksToggle
            HStack(spacing: 2) {
                navButton("chevron.left", L("dates.cal.prev")) { page(-1) }
                Button(L("dates.today")) { cursor.direction = cursor.day <= today ? 1 : -1; cursor.day = today }
                    .buttonStyle(.plain)
                    .font(.system(size: LumiType.xs, weight: .medium))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(ramp.surface2))
                    .help(L("dates.cal.today_key"))
                navButton("chevron.right", L("dates.cal.next")) { page(1) }
            }
            viewSwitch
            if let onAgenda {
                Button(action: onAgenda) { Image(systemName: "list.bullet").font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(.plain).foregroundStyle(ramp.ink2).help(L("dates.cal.agenda_key"))
            }
        }
        .padding(.horizontal, LumiSpace.sp4)
        .frame(height: 52)
    }

    private func navButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.ramp.ink2)
        .help(help)
    }

    private func page(_ n: Int) {
        var c = cursor
        _ = c.handle(n < 0 ? "H" : "L", today: today, items: [])
        cursor = c
    }

    private var viewSwitch: some View {
        let ramp = theme.ramp
        return HStack(spacing: 0) {
            ForEach(CalendarViewKind.allCases, id: \.self) { v in
                let on = cursor.view == v
                Button { cursor.view = v } label: {
                    Text(v.title)
                        .lineLimit(1).fixedSize()
                        .font(.system(size: LumiType.xs, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? ramp.ink1 : ramp.ink2)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous).fill(ramp.surface3)
                                    .matchedGeometryEffect(id: "view", in: viewPill)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help("\(v.title) (\(v.key))")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).fill(ramp.surface1))
        .animation(motion.animation(.glide), value: cursor.view)
    }

    private var filterChips: some View {
        let f = CalendarFilter.facets(entries)
        let ramp = theme.ramp
        let books = CalendarFilter.books(entries)
        return HStack(spacing: 4) {
            if allBooks, books.count > 1 {
                chipMenu(L("dates.cal.chip.book"), value: filter.book.flatMap { b in books.first { $0.id == b }?.name },
                         options: books.map { ($0.id, $0.name) }) { filter.book = $0 }
            }
            if !narrow {
            chipMenu(L("dates.cal.chip.kind"), value: filter.kinds.isEmpty ? nil : filter.kinds.sorted().map(CalendarFilter.kindLabel).joined(separator: ", "),
                     options: f.kinds.map { ($0, CalendarFilter.kindLabel($0)) }) { k in
                if let k { if filter.kinds.contains(k) { filter.kinds.remove(k) } else { filter.kinds.insert(k) } } else { filter.kinds = [] }
            }
            if !f.tags.isEmpty {
                chipMenu(L("dates.cal.chip.tag"), value: filter.tag.map { "#" + $0 }, options: f.tags.map { ($0, "#" + $0) }) { filter.tag = $0 }
            }
            if !f.people.isEmpty {
                chipMenu(L("dates.cal.chip.person"), value: filter.person.map { "@" + $0 }, options: f.people.map { ($0, "@" + $0) }) { filter.person = $0 }
            }
            }
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(ramp.ink3)
                TextField(L("dates.cal.filter"), text: $filter.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: LumiType.xs))
                    .frame(width: narrow ? 52 : 96)
                    .focused($searchFocused)
                    .onSubmit { searchFocused = false }
                    .lumiOnExit { searchFocused = false }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(ramp.surface1))
            .onChange(of: filterFocusTick) { _, _ in searchFocused = true }
        }
    }

    private func chipMenu(_ label: String, value: String?, options: [(String, String)], set: @escaping (String?) -> Void) -> some View {
        let ramp = theme.ramp
        return Menu {
            Button(L("dates.cal.all")) { set(nil) }
            Divider()
            ForEach(options, id: \.0) { o in Button(o.1) { set(o.0) } }
        } label: {
            HStack(spacing: 3) {
                Text(value ?? label).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.system(size: LumiType.xxs, weight: value == nil ? .regular : .semibold))
            .foregroundStyle(value == nil ? ramp.ink2 : theme.accent)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(value == nil ? ramp.surface1 : theme.accent.opacity(0.12)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var legend: some View {
        let ramp = theme.ramp
        let keys: [(String, String)] = [("h l", L("dates.cal.key.day")), ("j k", cursor.view == .month ? L("dates.cal.key.week") : L("dates.cal.key.hour")),
                                        ("H L", cursor.view == .month ? L("dates.cal.key.month") : cursor.view == .week ? L("dates.cal.key.week") : L("dates.cal.key.day")),
                                        ("t", L("dates.cal.today_lower")), ("m w d", L("dates.cal.key.view")), ("⇥", L("dates.cal.key.items")), ("↩ o", L("dates.cal.key.open")),
                                        ("a", L("dates.cal.key.new")), ("x", L("dates.cal.key.complete")), ("> <", L("dates.cal.key.pm_day")), ("+ -", "±15 min"), ("/", L("dates.cal.key.filter")),
                                        ("z", cursor.fullDay ? "07–22" : "24 h"), ("b", allBooks ? L("dates.cal.key.this_book") : L("dates.cal.all_books")),
                                        ("q", L("dates.cal.key.close"))]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LumiSpace.sp3) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                    HStack(spacing: 4) {
                        Text(k.0).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(ramp.ink2)
                        Text(k.1).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                    }
                    .fixedSize()
                }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, LumiSpace.sp4)
        .frame(height: 24)
        .background(ramp.surface1.opacity(0.6))
        .overlay(alignment: .top) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
    }
}

// MARK: - Month

struct CalendarMonthGrid: View {
    let entries: [AgendaEntry]
    let today: String
    @Binding var cursor: CalendarCursor
    let actions: CalendarActions
    let weekNumbers: Bool
    @Binding var quickAdd: CalendarQuickAdd?

    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var dropDay: String?
    @State private var overflowDay: String?

    static let headerH: CGFloat = 28
    static let laneH: CGFloat = 19
    static let rowH: CGFloat = 19

    var body: some View {
        let ramp = theme.ramp
        let days = AgendaCalendar.monthGrid(cursor.day)
        let month = String(AgendaCalendar.monthStart(cursor.day).prefix(7))
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let daily = Set(entries.filter { $0.item.kind == "daily" }.compactMap(\.day))
        GeometryReader { g in
            let gutter: CGFloat = weekNumbers ? 28 : 0
            let rowHeight = max(92, (g.size.height - 26) / 6)
            let colW = (g.size.width - gutter) / 7
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if weekNumbers { Color.clear.frame(width: gutter) }
                    ForEach(Array(AgendaCalendar.weekdayShort.enumerated()), id: \.offset) { i, d in
                        Text(d.uppercased())
                            .font(.system(size: 10, weight: .semibold)).tracking(0.8)
                            .foregroundStyle(i >= 5 ? ramp.ink3.opacity(0.7) : ramp.ink3)
                            .frame(width: colW, alignment: .leading)
                            .padding(.leading, 10)
                    }
                }
                .frame(height: 26)
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(0..<6, id: \.self) { w in
                            let week = Array(days[(w * 7)..<(w * 7 + 7)])
                            HStack(spacing: 0) {
                                if weekNumbers {
                                    Text("\(CalendarLayout.isoWeek(week[0]))")
                                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(ramp.ink3.opacity(0.7))
                                        .frame(width: gutter, height: rowHeight, alignment: .top)
                                        .padding(.top, 8)
                                }
                                weekRow(week, month: month, byID: byID, daily: daily, colW: colW, height: rowHeight)
                            }
                            .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
                        }
                    }
                }
                .scrollDisabled(rowHeight * 6 <= g.size.height - 26)
            }
        }
    }

    @ViewBuilder
    private func weekRow(_ week: [String], month: String, byID: [String: AgendaEntry], daily: Set<String>,
                         colW: CGFloat, height: CGFloat) -> some View {
        let spans = CalendarLayout.spans(entries, week: week)
        let lanes = CalendarLayout.laneCount(spans)
        let top = Self.headerH + CGFloat(lanes) * Self.laneH
        let capacity = max(1, Int((height - top - Self.rowH - 4) / Self.rowH))
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(Array(week.enumerated()), id: \.offset) { i, day in
                    dayCell(day, col: i, inMonth: day.hasPrefix(month), hasDaily: daily.contains(day), top: top,
                            capacity: capacity, width: colW, height: height)
                }
            }
            ForEach(spans) { s in
                if let e = byID[s.entryID] {
                    spanBar(e, s, colW: colW)
                        .offset(x: CGFloat(s.col) * colW + 4, y: Self.headerH + CGFloat(s.lane) * Self.laneH)
                }
            }
        }
        .frame(height: height)
    }

    @ViewBuilder
    private func dayCell(_ day: String, col: Int, inMonth: Bool, hasDaily: Bool, top: CGFloat, capacity: Int,
                         width: CGFloat, height: CGFloat) -> some View {
        let ramp = theme.ramp
        let items = CalendarLayout.singles(entries, on: day)
        let isToday = day == today
        let isCursor = day == cursor.day
        let shownItems = items.count > capacity ? Array(items.prefix(capacity - 1)) : items
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("\(Int(day.suffix(2)) ?? 0)")
                    .font(.system(size: 12, weight: isToday ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(isToday ? theme.toneText("accent") : inMonth ? ramp.ink1 : ramp.ink3.opacity(0.55))
                    .frame(minWidth: 22, minHeight: 22)
                    .background {
                        if isToday { Circle().strokeBorder(theme.accent, lineWidth: 1.5) }
                    }
                if hasDaily {
                    Circle().fill(theme.info.opacity(0.8)).frame(width: 4, height: 4).help(L("dates.daily_note_cap"))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 5).padding(.top, 3)
            .frame(height: Self.headerH, alignment: .top)
            Color.clear.frame(height: max(0, top - Self.headerH))
            ForEach(shownItems) { e in
                itemRow(e, cursorItem: cursor.item == e.id)
                    .opacity(inMonth ? 1 : 0.55)
            }
            if items.count > shownItems.count {
                Button { overflowDay = day } label: {
                    Text("+\(items.count - shownItems.count)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(ramp.ink2)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(ramp.surface2))
                }
                .buttonStyle(.plain)
                .padding(.leading, 6).padding(.top, 1)
                .popover(isPresented: Binding(get: { overflowDay == day }, set: { if !$0 { overflowDay = nil } })) {
                    DayPopoverList(day: day, items: items, today: today, actions: actions)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(col >= 5 ? ramp.surface1.opacity(0.45) : Color.clear)
        .background(dropDay == day ? theme.accent.opacity(0.10) : Color.clear)
        .overlay {
            if isCursor {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(theme.accent.opacity(0.65), lineWidth: 1.5)
                    .padding(1.5)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .trailing) { Rectangle().fill(ramp.hairlineSoft).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { quickAdd = CalendarQuickAdd(day: day, minute: nil) }
        .onTapGesture {
            cursor.direction = day >= cursor.day ? 1 : -1
            cursor.day = day
            cursor.item = nil
        }
        .dropDestination(for: String.self) { ids, _ in drop(ids, on: day) } isTargeted: { t in
            if t { dropDay = day } else if dropDay == day { dropDay = nil }
        }
        .help(L("dates.cal.dbl_new_task", AgendaCalendar.shortLabel(day)))
        .animation(motion.animation(.snappy), value: isCursor)
    }

    private func drop(_ ids: [String], on day: String) -> Bool {
        var any = false
        for id in ids {
            if let e = entries.first(where: { $0.id == id }), e.day != day {
                actions.base.reschedule(e, day)
                any = true
            }
        }
        return any
    }

    @Environment(\.calendarBooks) private var books

    private func itemRow(_ e: AgendaEntry, cursorItem: Bool) -> some View {
        let ramp = theme.ramp
        let tint = AgendaTint.of(e, theme)
        let bar = books.bar(e) ?? tint
        let t = CalendarTiming.of(e)
        return HStack(spacing: 4) {
            if let s = t?.start {
                Text(CalendarTiming.hm(s)).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(ramp.ink3)
            }
            CalendarItemIcon(entry: e, size: 9).foregroundStyle(tint)
            Text(e.title)
                .font(.system(size: 11))
                .foregroundStyle(e.item.done ? ramp.ink3 : ramp.ink1)
                .strikethrough(e.item.done, color: ramp.ink3)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, 7).padding(.trailing, 4)
        .frame(height: Self.rowH - 2)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(cursorItem ? theme.accent.opacity(0.16) : .clear))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(bar).frame(width: 3).padding(.vertical, 2) }
        .modifier(CalendarPulse(on: books.pulsed.contains(e.id), tick: books.pulseTick))
        .padding(.horizontal, 4).padding(.bottom, 2)
        .contentShape(Rectangle())
        .onTapGesture { actions.base.open(e, false) }
        .contextMenu { CalendarItemMenu(entry: e, today: today, actions: actions) }
        .draggable(e.id)
        .help(books.prefix(e) + (e.item.board.isEmpty ? e.noteStem : "\(e.item.board.str) › \(e.item.lane.str)"))
    }

    private func spanBar(_ e: AgendaEntry, _ s: CalendarSpan, colW: CGFloat) -> some View {
        let tint = AgendaTint.of(e, theme)
        let shape = UnevenRoundedRectangle(topLeadingRadius: s.continuesBefore ? 0 : 5, bottomLeadingRadius: s.continuesBefore ? 0 : 5,
                                           bottomTrailingRadius: s.continuesAfter ? 0 : 5, topTrailingRadius: s.continuesAfter ? 0 : 5,
                                           style: .continuous)
        return HStack(spacing: 4) {
            CalendarItemIcon(entry: e, size: 8.5)
            Text(e.title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(theme.ramp.ink1)
        .padding(.leading, s.continuesBefore ? 6 : 8).padding(.trailing, 6)
        .frame(width: max(10, CGFloat(s.length) * colW - (s.continuesAfter ? 4 : 8)), height: Self.laneH - 3, alignment: .leading)
        .background(shape.fill(tint.opacity(theme.isDark ? 0.30 : 0.22)))
        .overlay(alignment: .leading) {
            if !s.continuesBefore { Rectangle().fill(tint).frame(width: 3).clipShape(shape) }
        }
        .opacity(e.item.done ? 0.55 : 1)
        .contentShape(shape)
        .onTapGesture { actions.base.open(e, false) }
        .contextMenu { CalendarItemMenu(entry: e, today: today, actions: actions) }
        .help("\(e.title) · \(AgendaCalendar.shortLabel(CalendarTiming.of(e)?.first ?? "")) – \(AgendaCalendar.shortLabel(CalendarTiming.of(e)?.last ?? ""))")
    }
}

/// The "+n" popover: the whole day.
struct DayPopoverList: View {
    let day: String
    let items: [AgendaEntry]
    let today: String
    let actions: CalendarActions
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AgendaCalendar.shortLabel(day)).font(.system(size: LumiType.xs, weight: .semibold)).padding(.bottom, 4)
            ForEach(items) { e in
                AgendaRow(entry: e, today: today, selected: false, actions: actions.base)
            }
        }
        .padding(10)
        .frame(width: 320)
    }
}

/// Right-click / ⋯ on an item: abrir, abrir ao lado, remarcar, concluir,
/// transformar em nota.
struct CalendarItemMenu: View {
    let entry: AgendaEntry
    let today: String
    let actions: CalendarActions

    var body: some View {
        Button(L("dates.cal.open")) { actions.base.open(entry, false) }
        Button(L("dates.action.open_beside")) { actions.base.open(entry, true) }
        Menu(L("dates.cal.reschedule")) {
            ForEach(QuickDate.allCases) { q in
                Button(q.title) { actions.base.reschedule(entry, q.date(today: today)) }
            }
        }
        if entry.togglable {
            Button(entry.item.done ? L("dates.action.reopen") : L("dates.cal.complete")) { actions.base.toggle(entry) }
        }
        if actions.base.canPromote(entry), let promote = actions.base.promote {
            Divider()
            Button(L("dates.action.promote")) { promote(entry) }
        }
    }
}

// MARK: - Week / day hour grid

struct CalendarTimeGrid: View {
    let entries: [AgendaEntry]
    let today: String
    let days: [String]
    @Binding var cursor: CalendarCursor
    let actions: CalendarActions
    @Binding var fullDay: Bool
    @Binding var quickAdd: CalendarQuickAdd?

    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var drag: (id: String, dx: CGFloat, dy: CGFloat, resize: Bool)?
    @State private var dropDay: String?

    static let hourH: CGFloat = 46
    static let gutter: CGFloat = 48

    @Environment(\.calendarBooks) private var books

    /// 07–22 by default, widened to the items on screen; `z`: 24 h.
    private var firstHour: Int {
        if fullDay { return 0 }
        let earliest = days.flatMap { CalendarLayout.blocks(entries, on: $0) }.map(\.start).min()
        return min(7, earliest.map { $0 / 60 } ?? 7)
    }

    private var lastHour: Int {
        if fullDay { return 24 }
        let latest = days.flatMap { CalendarLayout.blocks(entries, on: $0) }.map(\.end).max()
        return max(22, latest.map { min(24, ($0 + 59) / 60) } ?? 22)
    }

    var body: some View {
        let ramp = theme.ramp
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        GeometryReader { g in
            let colW = (g.size.width - Self.gutter) / CGFloat(days.count)
            VStack(spacing: 0) {
                dayHeaders(colW: colW)
                allDayLane(colW: colW, byID: byID)
                Rectangle().fill(ramp.hairline).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        ZStack(alignment: .topLeading) {
                            hourLines(width: g.size.width)
                            ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                                dayColumn(day, index: i, colW: colW, byID: byID)
                                    .offset(x: Self.gutter + CGFloat(i) * colW)
                            }
                            nowLine(colW: colW)
                        }
                        .frame(height: CGFloat(lastHour - firstHour) * Self.hourH + 8)
                    }
                    .onAppear { proxy.scrollTo("h\(max(firstHour, min(cursor.minute / 60 - 1, lastHour - 1)))", anchor: .top) }
                    .onChange(of: cursor.minute) { _, m in
                        let target = "h\(max(firstHour, m / 60 - 1))"
                        if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo(target, anchor: .top) } }
                        else { proxy.scrollTo(target, anchor: .top) }
                    }
                }
            }
        }
    }

    private func y(_ minute: Int) -> CGFloat { CGFloat(minute - firstHour * 60) / 60 * Self.hourH }

    private func dayHeaders(colW: CGFloat) -> some View {
        let ramp = theme.ramp
        return HStack(spacing: 0) {
            Button { fullDay.toggle() } label: {
                Text(fullDay ? "24 h" : "\(firstHour)–\(lastHour)").font(.system(size: 9.5, weight: .medium)).foregroundStyle(ramp.ink3)
            }
            .buttonStyle(.plain)
            .frame(width: Self.gutter)
            .help(fullDay ? L("dates.cal.workday") : L("dates.cal.full_day"))
            ForEach(days, id: \.self) { day in
                let isToday = day == today
                let n = Ops.dayNumber(GS(day)).map { (Ops.weekday(ofDay: $0) + 6) % 7 } ?? 0
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(AgendaCalendar.weekdayShort[n].uppercased())
                        .font(.system(size: 10, weight: .semibold)).tracking(0.8)
                        .foregroundStyle(isToday ? theme.toneText("accent") : ramp.ink3)
                    Text("\(Int(day.suffix(2)) ?? 0)")
                        .font(.system(size: 15, weight: isToday ? .bold : .medium).monospacedDigit())
                        .foregroundStyle(isToday ? theme.toneText("accent") : ramp.ink1)
                }
                .frame(width: colW, height: 34)
                .background(day == cursor.day ? theme.accent.opacity(0.07) : .clear)
                .contentShape(Rectangle())
                .onTapGesture { cursor.day = day; cursor.item = nil }
                .onTapGesture(count: 2) { actions.base.openDay(day) }
                .help(L("dates.cal.dbl_day_note"))
            }
        }
    }

    private func allDayLane(colW: CGFloat, byID: [String: AgendaEntry]) -> some View {
        let ramp = theme.ramp
        let spans = CalendarLayout.spans(entries, week: days)
        let lanes = CalendarLayout.laneCount(spans)
        let singles = days.map { day in CalendarLayout.singles(entries, on: day).filter { CalendarTiming.of($0)?.start == nil } }
        let maxSingles = min(3, singles.map(\.count).max() ?? 0)
        let h = CGFloat(lanes + maxSingles) * 19 + 6
        return ZStack(alignment: .topLeading) {
            Text(L("dates.cal.all_day")).font(.system(size: 9.5)).foregroundStyle(ramp.ink3)
                .frame(width: Self.gutter, alignment: .center).padding(.top, 4)
            ForEach(spans) { s in
                if let e = byID[s.entryID] {
                    allDayPill(e, width: CGFloat(s.length) * colW - 6, clippedBefore: s.continuesBefore, clippedAfter: s.continuesAfter)
                        .offset(x: Self.gutter + CGFloat(s.col) * colW + 3, y: 3 + CGFloat(s.lane) * 19)
                }
            }
            ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                let list = singles[i]
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(list.prefix(list.count > 3 ? 2 : 3)) { e in
                        allDayPill(e, width: colW - 6, clippedBefore: false, clippedAfter: false)
                    }
                    if list.count > 3 {
                        Text("+\(list.count - 2)").font(.system(size: 10, weight: .semibold)).foregroundStyle(ramp.ink2).padding(.leading, 4)
                    }
                }
                .offset(x: Self.gutter + CGFloat(i) * colW + 3, y: 3 + CGFloat(lanes) * 19)
            }
        }
        .frame(maxWidth: .infinity, minHeight: max(24, h), maxHeight: max(24, h), alignment: .topLeading)
        .background(ramp.surface1.opacity(0.35))
    }

    private func allDayPill(_ e: AgendaEntry, width: CGFloat, clippedBefore: Bool, clippedAfter: Bool) -> some View {
        let tint = AgendaTint.of(e, theme)
        let focused = cursor.item == e.id
        return HStack(spacing: 4) {
            CalendarItemIcon(entry: e, size: 8.5).foregroundStyle(tint)
            Text(e.title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(e.item.done ? theme.ramp.ink3 : theme.ramp.ink1)
        .strikethrough(e.item.done, color: theme.ramp.ink3)
        .padding(.horizontal, 6)
        .frame(width: max(10, width), height: 17, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: clippedBefore || clippedAfter ? 2 : 5, style: .continuous)
            .fill(tint.opacity(focused ? 0.38 : theme.isDark ? 0.24 : 0.18)))
        .overlay(alignment: .leading) { if !clippedBefore { RoundedRectangle(cornerRadius: 1.5).fill(books.bar(e) ?? tint).frame(width: 3) } }
        .modifier(CalendarPulse(on: books.pulsed.contains(e.id), tick: books.pulseTick))
        .contentShape(Rectangle())
        .onTapGesture { actions.base.open(e, false) }
        .contextMenu { CalendarItemMenu(entry: e, today: today, actions: actions) }
        .draggable(e.id)
    }

    private func hourLines(width: CGFloat) -> some View {
        let ramp = theme.ramp
        return VStack(spacing: 0) {
            ForEach(firstHour..<lastHour, id: \.self) { h in
                HStack(alignment: .top, spacing: 0) {
                    Text(String(format: "%02d:00", h))
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(ramp.ink3)
                        .frame(width: Self.gutter - 6, alignment: .trailing)
                        .offset(y: -6)
                        .padding(.trailing, 6)
                    VStack(spacing: 0) {
                        Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
                        Spacer(minLength: 0)
                        Rectangle().fill(ramp.hairlineSoft.opacity(0.45)).frame(height: 1)
                            .padding(.bottom, Self.hourH / 2 - 1)
                    }
                }
                .frame(height: Self.hourH)
                .id("h\(h)")
            }
        }
        .frame(width: width)
        .padding(.top, 4)
    }

    @ViewBuilder
    private func dayColumn(_ day: String, index: Int, colW: CGFloat, byID: [String: AgendaEntry]) -> some View {
        let isToday = day == today
        let blocks = CalendarLayout.blocks(entries, on: day)
        ZStack(alignment: .topLeading) {
            // The column: today tint, the cursor hour, a click to add.
            Rectangle()
                .fill(isToday ? theme.accent.opacity(0.035) : Color.clear)
                .overlay(alignment: .leading) { Rectangle().fill(theme.ramp.hairlineSoft).frame(width: 1) }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture(count: 2).onEnded { v in
                    let m = snap(firstHour * 60 + Int((v.location.y - 4) / Self.hourH * 60))
                    quickAdd = CalendarQuickAdd(day: day, minute: m)
                })
                .simultaneousGesture(SpatialTapGesture().onEnded { v in
                    cursor.day = day
                    cursor.minute = max(0, min(23 * 60, (firstHour + Int((v.location.y - 4) / Self.hourH)) * 60))
                    cursor.item = nil
                })
                .dropDestination(for: String.self) { ids, loc in
                    let m = snap(firstHour * 60 + Int((loc.y - 4) / Self.hourH * 60))
                    var any = false
                    for id in ids { if let e = byID[id] { actions.retime?(e, day, CalendarTiming.hm(m)); any = true } }
                    return any
                } isTargeted: { t in if t { dropDay = day } else if dropDay == day { dropDay = nil } }
                .background(dropDay == day ? theme.accent.opacity(0.08) : .clear)
            if day == cursor.day && cursor.item == nil {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(theme.accent.opacity(0.55), lineWidth: 1.2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(theme.accent.opacity(0.06)))
                    .frame(width: colW - 4, height: Self.hourH - 2)
                    .offset(x: 2, y: 4 + y(cursor.minute / 60 * 60))
                    .allowsHitTesting(false)
                    .animation(motion.animation(.snappy), value: cursor.minute)
            }
            ForEach(Array(blocks.enumerated()), id: \.element.id) { i, b in
                if let e = byID[b.entryID] {
                    block(e, b, day: day, colW: colW)
                        .transition(motion.transition(.opacity.combined(with: .scale(scale: 0.96))))
                }
            }
        }
        .frame(width: colW, height: CGFloat(lastHour - firstHour) * Self.hourH + 8, alignment: .topLeading)
    }

    private func snap(_ m: Int) -> Int { max(0, min(24 * 60 - 15, (m + 7) / 15 * 15)) }

    private func block(_ e: AgendaEntry, _ b: CalendarBlock, day: String, colW: CGFloat) -> some View {
        let ramp = theme.ramp
        let tint = AgendaTint.of(e, theme)
        let w = (colW - 6) / CGFloat(b.columns)
        let dragging = drag?.id == e.id
        let dy = dragging ? drag!.dy : 0
        let dx = dragging && !drag!.resize ? drag!.dx : 0
        let extra = dragging && drag!.resize ? dy : 0
        let h = max(18, y(b.end) - y(b.start) - 2 + extra)
        let focused = cursor.item == e.id
        let canResize = actions.resize != nil && e.item.kind == "note"
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                CalendarItemIcon(entry: e, size: 9).foregroundStyle(tint)
                Text(e.title).font(.system(size: 11, weight: .semibold)).lineLimit(h > 34 ? 2 : 1)
            }
            if h > 30 {
                Text("\(CalendarTiming.hm(b.start + (dragging && !drag!.resize ? minutes(dy) : 0)))–\(CalendarTiming.hm(b.end + (dragging ? minutes(dy) : 0)))")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(ramp.ink2)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(e.item.done ? ramp.ink3 : ramp.ink1)
        .strikethrough(e.item.done, color: ramp.ink3)
        .padding(.leading, 7).padding(.trailing, 4).padding(.vertical, 3)
        .frame(width: max(12, w - 2), height: h, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.opacity(focused || dragging ? 0.40 : theme.isDark ? 0.26 : 0.20)))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(books.bar(e) ?? tint).frame(width: 3).padding(.vertical, 2) }
        .overlay {
            if focused { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.accent, lineWidth: 1.5) }
        }
        .modifier(CalendarPulse(on: books.pulsed.contains(e.id), tick: books.pulseTick))
        .overlay(alignment: .bottom) {
            if canResize {
                Color.clear.frame(height: 6).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { v in drag = (e.id, 0, v.translation.height, true) }
                        .onEnded { v in
                            drag = nil
                            actions.resize?(e, CalendarTiming.hm(snap(b.end + minutes(v.translation.height))))
                        })
                    #if os(macOS)
                    .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                    #endif
            }
        }
        // Lift while dragging (scale + shadow), the kanban's feel.
        .scaleEffect(dragging && !drag!.resize ? 1.03 : 1)
        .shadow(color: .black.opacity(dragging ? 0.22 : 0), radius: dragging ? 8 : 0, y: dragging ? 4 : 0)
        .offset(x: 3 + CGFloat(b.column) * w + dx, y: 4 + y(b.start) + (dragging && !drag!.resize ? dy : 0))
        .zIndex(dragging ? 10 : 0)
        .animation(dragging ? nil : motion.animation(.snappy), value: b)
        .contentShape(Rectangle())
        .onTapGesture { actions.base.open(e, false) }
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { v in drag = (e.id, v.translation.width, v.translation.height, false) }
            .onEnded { v in
                drag = nil
                let dDays = Int((v.translation.width / colW).rounded())
                let target = AgendaCalendar.add(day, dDays)
                let m = snap(b.start + minutes(v.translation.height))
                actions.retime?(e, target, CalendarTiming.hm(m))
            })
        .contextMenu { CalendarItemMenu(entry: e, today: today, actions: actions) }
        .help(books.prefix(e) + L("dates.cal.drag_hint", e.title, "\(CalendarTiming.hm(b.start))–\(CalendarTiming.hm(b.end))")
              + (canResize ? L("dates.cal.resize_hint") : ""))
    }

    private func minutes(_ dy: CGFloat) -> Int { Int((dy / Self.hourH * 60 / 15).rounded()) * 15 }

    @ViewBuilder
    private func nowLine(colW: CGFloat) -> some View {
        if let i = days.firstIndex(of: today) {
            TimelineView(.periodic(from: .now, by: 60)) { ctx in
                let c = Calendar.current.dateComponents([.hour, .minute], from: ctx.date)
                let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                if m >= firstHour * 60, m <= lastHour * 60 {
                    HStack(spacing: 0) {
                        Circle().fill(theme.accent).frame(width: 7, height: 7)
                        Rectangle().fill(theme.accent).frame(height: 1.5)
                    }
                    .frame(width: colW + 3)
                    .offset(x: Self.gutter + CGFloat(i) * colW - 3, y: 4 + y(m) - 3.5)
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

// MARK: - Day column (agenda + daily note)

struct CalendarDayColumn: View {
    let entries: [AgendaEntry]
    let today: String
    @Binding var cursor: CalendarCursor
    let actions: CalendarActions
    let dailyPreview: String?
    @Environment(\.calendarBooks) private var books
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        let ramp = theme.ramp
        let items = CalendarLayout.singles(entries, on: cursor.day)
            + entries.filter { e in CalendarTiming.of(e).map { $0.isSpan && $0.first <= cursor.day && $0.last >= cursor.day } ?? false }
        ScrollView {
            VStack(alignment: .leading, spacing: LumiSpace.sp3) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "sun.max").font(.system(size: 11)).foregroundStyle(theme.info)
                        Text(L("dates.cal.day_note")).font(.system(size: LumiType.xs, weight: .semibold))
                        Spacer()
                        Button(L("dates.cal.open_day_note")) { actions.base.openDay(cursor.day) }
                            .buttonStyle(.plain)
                            .font(.system(size: LumiType.xxs, weight: .medium))
                            .foregroundStyle(theme.toneText("accent"))
                            .help(L("dates.cal.open_day_help", AgendaCalendar.shortLabel(cursor.day)))
                    }
                    if let dailyPreview, !dailyPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(Self.preview(dailyPreview))
                            .font(.system(size: LumiType.xs))
                            .foregroundStyle(ramp.ink2)
                            .lineLimit(8)
                    } else {
                        Text(L("dates.cal.no_day_note")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                    }
                }
                .padding(LumiSpace.sp3)
                .background(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).fill(ramp.surface1))
                Text(items.isEmpty ? L("dates.cal.nothing") : L("dates.cal.items", items.count))
                    .font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink3)
                ForEach(Array(items.enumerated()), id: \.element.id) { i, e in
                    VStack(alignment: .leading, spacing: 2) {
                        if let name = books.chip(e) { CalendarBookChip(name: name, color: books.bar(e) ?? theme.accent) }
                        AgendaRow(entry: e, today: today, selected: cursor.item == e.id, actions: actions.base)
                    }
                    .modifier(CalendarPulse(on: books.pulsed.contains(e.id), tick: books.pulseTick))
                    .transition(motion.transition(.opacity.combined(with: .offset(y: 4))))
                    .onTapGesture { cursor.item = e.id }
                }
            }
            .padding(LumiSpace.sp3)
        }
    }

    /// The first lines of the daily note, frontmatter and heading markup off.
    static func preview(_ text: String) -> String {
        var body = text
        if body.hasPrefix("---"), let r = body.range(of: "\n---", range: body.index(body.startIndex, offsetBy: 3)..<body.endIndex) {
            body = String(body[r.upperBound...])
        }
        return body.split(separator: "\n", omittingEmptySubsequences: true).prefix(8)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }
            .joined(separator: "\n")
    }
}

// MARK: - Quick add

struct QuickAddField: View {
    let target: CalendarQuickAdd
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    @Environment(\.theme) private var theme
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 6) {
            Text(L("dates.cal.new_task", AgendaCalendar.shortLabel(target.day)) + (target.minute.map { " · " + CalendarTiming.hm($0) } ?? ""))
                .font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink3)
            TextField(L("dates.cal.what"), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: LumiType.md))
                .focused($focused)
                .onSubmit { onCommit(text.trimmingCharacters(in: .whitespaces)) }
                .lumiOnExit(perform: onCancel)
            Text(L("dates.cal.quick_hint")).font(.system(size: 10)).foregroundStyle(ramp.ink3)
        }
        .padding(12)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
        .shadow(color: .black.opacity(theme.isDark ? 0.4 : 0.16), radius: 18, y: 6)
        .onAppear { focused = true }
    }
}


// MARK: - Books ("todos os livros") and the re-read pulse

/// What the calendar's rows need to know about books: the open book (nil
/// when "todos os livros" is off) and the items that just changed.
public struct CalendarBooksContext: Sendable {
    public var homeBook: String?
    public var pulsed: Set<String> = []
    public var pulseTick = 0

    public init(homeBook: String? = nil, pulsed: Set<String> = [], pulseTick: Int = 0) {
        self.homeBook = homeBook
        self.pulsed = pulsed
        self.pulseTick = pulseTick
    }

    /// Another book's item: its book's stable hue (the 3 px bar).
    func bar(_ e: AgendaEntry) -> Color? {
        guard let homeBook, e.bookID != homeBook else { return nil }
        return Self.hue(e.bookID)
    }

    /// Another book's item: its book's name (the chip).
    func chip(_ e: AgendaEntry) -> String? {
        guard let homeBook, e.bookID != homeBook, !e.bookName.isEmpty else { return nil }
        return e.bookName
    }

    func prefix(_ e: AgendaEntry) -> String { chip(e).map { "\($0) · " } ?? "" }

    /// A stable hue per book (web `bookHue`).
    static func hue(_ id: String) -> Color {
        var h = 7
        for u in id.unicodeScalars { h = (h * 33 + Int(u.value)) % 360 }
        return Color(hue: Double(h) / 360, saturation: 0.55, brightness: 0.78)
    }
}

public extension EnvironmentValues {
    @Entry var calendarBooks = CalendarBooksContext()
}

/// The small book chip of an item from another book.
struct CalendarBookChip: View {
    let name: String
    let color: Color
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name).lineLimit(1)
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(theme.ramp.ink2)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(Capsule().fill(color.opacity(0.14)))
    }
}

/// A gentle accent pulse when an item changed at a re-read (the
/// remote-edit flash); off under Reduce Motion.
struct CalendarPulse: ViewModifier {
    let on: Bool
    let tick: Int
    @Environment(\.lumiMotionPolicy) private var motion
    @Environment(\.theme) private var theme
    @State private var glow = 0.0

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(theme.accent.opacity(0.22 * glow)))
            .onChange(of: tick) { _, _ in
                guard on, motion.animation(.snappy) != nil else { return }
                glow = 1
                withAnimation(.easeOut(duration: 1.1).delay(0.1)) { glow = 0 }
            }
    }
}

// MARK: - Narrow month: an agenda-style list per day

/// The month at phone-like widths (a narrow split): each day with items
/// as a section, today and the cursor day always shown.
struct CalendarMonthList: View {
    let entries: [AgendaEntry]
    let today: String
    @Binding var cursor: CalendarCursor
    let actions: CalendarActions
    @Environment(\.theme) private var theme
    @Environment(\.calendarBooks) private var books
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        let ramp = theme.ramp
        let month = String(AgendaCalendar.monthStart(cursor.day).prefix(7))
        let days = AgendaCalendar.monthGrid(cursor.day).filter { $0.hasPrefix(month) }
        let sections: [(String, [AgendaEntry])] = days.compactMap { d in
            let items = CalendarLayout.singles(entries, on: d)
                + entries.filter { e in CalendarTiming.of(e).map { $0.isSpan && $0.first <= d && $0.last >= d } ?? false }
            return items.isEmpty && d != today && d != cursor.day ? nil : (d, items)
        }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections, id: \.0) { day, items in
                        let isToday = day == today, isCursor = day == cursor.day
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("\(Int(day.suffix(2)) ?? 0)")
                                    .font(.system(size: 15, weight: isToday ? .bold : .semibold).monospacedDigit())
                                    .foregroundStyle(isToday ? theme.toneText("accent") : ramp.ink1)
                                    .frame(minWidth: 26, minHeight: 26)
                                    .background { if isToday { Circle().strokeBorder(theme.accent, lineWidth: 1.5) } }
                                Text(AgendaCalendar.weekdayLabel(day))
                                    .font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(ramp.ink3)
                                Spacer(minLength: 0)
                            }
                            if items.isEmpty {
                                Text(L("dates.cal.nothing")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).padding(.leading, 32)
                            }
                            ForEach(items) { e in row(e) }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(theme.accent.opacity(isCursor ? 0.6 : 0), lineWidth: 1.5))
                        .contentShape(Rectangle())
                        .onTapGesture { cursor.day = day; cursor.item = nil }
                        .id(day)
                    }
                }
                .padding(.vertical, 6)
            }
            .onAppear { proxy.scrollTo(cursor.day, anchor: .top) }
            .onChange(of: cursor.day) { _, d in
                if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo(d, anchor: .top) } } else { proxy.scrollTo(d, anchor: .top) }
            }
        }
    }

    private func row(_ e: AgendaEntry) -> some View {
        let ramp = theme.ramp
        let tint = AgendaTint.of(e, theme)
        let t = CalendarTiming.of(e)
        return HStack(spacing: 6) {
            Text(t?.start.map(CalendarTiming.hm) ?? (t?.isSpan == true ? "↔" : L("dates.cal.key.day")))
                .font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(ramp.ink3)
                .frame(width: 34, alignment: .trailing)
            CalendarItemIcon(entry: e, size: 10).foregroundStyle(tint)
            Text(e.title).font(.system(size: LumiType.sm))
                .foregroundStyle(e.item.done ? ramp.ink3 : ramp.ink1)
                .strikethrough(e.item.done, color: ramp.ink3)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let name = books.chip(e) { CalendarBookChip(name: name, color: books.bar(e) ?? tint) }
        }
        .padding(.vertical, 3).padding(.leading, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(cursor.item == e.id ? theme.accent.opacity(0.14) : .clear))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(books.bar(e) ?? tint).frame(width: 3).padding(.vertical, 2) }
        .modifier(CalendarPulse(on: books.pulsed.contains(e.id), tick: books.pulseTick))
        .contentShape(Rectangle())
        .onTapGesture { actions.base.open(e, false) }
        .contextMenu { CalendarItemMenu(entry: e, today: today, actions: actions) }
    }
}
