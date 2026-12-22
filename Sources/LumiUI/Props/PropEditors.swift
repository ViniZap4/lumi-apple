import SwiftUI
import LumiKit

// The typed property editors (SPEC-PROPRIEDADES §1, §7, §8, §9): a date
// picker with a typed box, a chip combobox (lists, tags, selects,
// statuses, persons, notes), inline text / number. Each hands back one
// `PropInput` (one write, one undo unit) or cancels (nothing written).
// Popover content, 280–320 pt wide; it opens on the bouncy spring from
// its anchor (Reduce Motion: opacity only).

/// The editor of one row, by its type.
public struct PropEditorView: View {
    let row: PropRow
    let sources: PropSources
    let commit: (PropInput) -> Void
    let cancel: () -> Void

    public init(row: PropRow, sources: PropSources, commit: @escaping (PropInput) -> Void, cancel: @escaping () -> Void) {
        self.row = row
        self.sources = sources
        self.commit = commit
        self.cancel = cancel
    }

    @Environment(\.theme) private var theme

    public var body: some View {
        Group {
            switch row.desc.type {
            case .date, .datetime:
                PropDateEditor(row: row, today: sources.today, commit: commit, cancel: cancel)
            case .list, .tags, .multiselect, .select, .status, .person, .note:
                PropComboEditor(row: row, sources: sources, commit: commit, cancel: cancel)
            default:
                PropTextEditor(row: row, commit: commit, cancel: cancel)
            }
        }
        .frame(width: 300)
        .padding(10)
        .background(theme.ramp.surface1)
        .lumiEnter(MotionFrom(scale: 0.96, opacity: 0, anchor: .top), spring: .bouncy)
    }
}

/// A short horizontal shake for refused input (Reduce Motion: none).
struct PropShake: GeometryEffect {
    var travel: CGFloat
    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(travel * .pi * 4), y: 0))
    }
}

/// The filter / value box every editor starts from.
struct PropBox: View {
    @Binding var text: String
    let placeholder: String
    var invalid = false
    @Environment(\.theme) private var theme

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: LumiType.sm))
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.ramp.surfaceSunk))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(invalid ? theme.toneIcon("warning") : theme.ramp.hairline, lineWidth: 1))
    }
}

// MARK: - text and number

struct PropTextEditor: View {
    let row: PropRow
    let commit: (PropInput) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @State private var invalid = false
    @State private var shake: CGFloat = 0
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PropBox(text: $text, placeholder: row.label, invalid: invalid)
                .focused($focused)
                .onSubmit(submit)
                .lumiOnExit(perform: cancel)
                .modifier(PropShake(travel: shake))
            if invalid {
                Text(L("props.number_invalid")).font(.system(size: 11)).foregroundStyle(theme.toneText("warning"))
            }
        }
        .onAppear {
            text = row.strings.first ?? ""
            DispatchQueue.main.async { focused = true }
        }
    }

    private func submit() {
        if row.desc.type == .number, !text.trimmingCharacters(in: .whitespaces).isEmpty,
           PropValues.write(row.desc, .text(text)) == .invalid {
            invalid = true
            if let a = motion.animation(.snappy) { withAnimation(a) { shake += 1 } }
            return
        }
        commit(.text(text))
    }
}

// MARK: - combobox with chips

/// Lists, tags, selects, statuses, persons and notes: a filter box (the
/// chips of a multi value inside it) over the suggestions. `↓`/`↑`,
/// `Ctrl-n`/`Ctrl-p` move; `Tab` accepts (a multi value stays open);
/// `Enter` accepts and commits; `Backspace` on an empty box drops the
/// last chip; `Esc` cancels.
struct PropComboEditor: View {
    let row: PropRow
    let sources: PropSources
    let commit: (PropInput) -> Void
    let cancel: () -> Void
    @State private var query = ""
    @State private var chips: [String] = []
    @State private var cursor = 0
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    private var multi: Bool { row.desc.isList }

    /// The suggestions, plus "Criar “x”" for a free value.
    private var items: [PropOption] {
        var out = PropOptions.filtered(row, sources, query: query, chosen: multi ? chips : [])
        let q = cleaned(query)
        if !q.isEmpty, PropOptions.acceptsFree(row), !out.contains(where: { $0.value.lowercased() == q.lowercased() }) {
            out.append(PropOption(value: q, label: L("props.new_value", q), icon: "+"))
        }
        return out
    }

    private func cleaned(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if row.desc.type == .tags { while t.hasPrefix("#") { t.removeFirst() } }
        if row.desc.type == .person { while t.hasPrefix("@") { t.removeFirst() } }
        return t
    }

    var body: some View {
        let list = items
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if multi {
                    P2FlowWrap(spacing: 4) {
                        ForEach(chips, id: \.self) { c in chip(c) }
                    }
                }
            }
            PropBox(text: $query, placeholder: L("props.filter"))
                .focused($focused)
                .onSubmit { accept(list, close: true) }
                .lumiOnExit(perform: cancel)
                .onKeyPress(phases: .down) { press in key(press, list) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if list.isEmpty {
                            Text(L("props.no_match")).font(.system(size: 11.5)).foregroundStyle(theme.ramp.ink3)
                                .padding(.vertical, 6).padding(.horizontal, 8)
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, o in
                            option(o, on: i == min(cursor, list.count - 1))
                                .id(i)
                                .onTapGesture { cursor = i; accept(list, close: !multi) }
                        }
                    }
                }
                .frame(maxHeight: 240)
                .onChange(of: cursor) { _, c in proxy.scrollTo(c) }
            }
        }
        .onChange(of: query) { _, _ in cursor = 0 }
        .onAppear {
            chips = multi ? row.strings.map { row.desc.type == .note ? (Props.noteRef($0, sources.notePaths) ?? $0) : $0 } : []
            DispatchQueue.main.async { focused = true }
        }
    }

    private func key(_ press: KeyPress, _ list: [PropOption]) -> KeyPress.Result {
        let ctrl = press.modifiers.contains(.control)
        switch press.key {
        case .downArrow: cursor = min(cursor + 1, max(0, list.count - 1)); return .handled
        case .upArrow: cursor = max(0, cursor - 1); return .handled
        case .tab: accept(list, close: !multi); return .handled
        case .delete:
            if query.isEmpty, multi, !chips.isEmpty { chips.removeLast(); return .handled }
            return .ignored
        default: break
        }
        if ctrl, press.characters == "n" { cursor = min(cursor + 1, max(0, list.count - 1)); return .handled }
        if ctrl, press.characters == "p" { cursor = max(0, cursor - 1); return .handled }
        return .ignored
    }

    /// Accept the suggestion under the cursor; `close` commits.
    private func accept(_ list: [PropOption], close: Bool) {
        let pick = list.indices.contains(cursor) ? list[cursor].value : nil
        if multi {
            if let pick, !chips.contains(where: { $0.lowercased() == pick.lowercased() }) { chips.append(pick) }
            query = ""
            if close { commit(chips.isEmpty ? .clear : .list(chips)) }
            return
        }
        guard let pick else {
            if cleaned(query).isEmpty { commit(.clear) }
            return
        }
        commit(.text(pick))
    }

    private func chip(_ c: String) -> some View {
        let label = row.desc.type == .tags ? "#" + c : row.desc.type == .person ? (c.hasPrefix("@") ? c : "@" + c)
            : row.desc.type == .note ? PropDisplay.noteName(c, sources.notePaths) : c
        return HStack(spacing: 3) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(theme.ramp.ink1).lineLimit(1)
            Button { chips.removeAll { $0 == c } } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(theme.ramp.ink3)
        }
        .padding(.horizontal, 6).frame(height: 20)
        .background(Capsule().fill(theme.ramp.surface3))
    }

    @ViewBuilder
    private func option(_ o: PropOption, on: Bool) -> some View {
        let ramp = theme.ramp
        HStack(spacing: 7) {
            optionIcon(o)
            Text(o.label).font(.system(size: LumiType.xs)).foregroundStyle(o.tone.isEmpty ? ramp.ink1 : theme.toneText(o.tone)).lineLimit(1)
            if !o.detail.isEmpty, o.detail != o.label {
                Text(o.detail).font(.system(size: 10.5)).foregroundStyle(ramp.ink3).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? ramp.accentWash : .clear))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func optionIcon(_ o: PropOption) -> some View {
        let ramp = theme.ramp
        switch row.desc.registry {
        case "issue_statuses":
            Image(systemName: P2StatusIcon.symbol(o.icon, category: o.icon)).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.toneIcon(o.tone)).frame(width: 14)
        case "issue_types":
            if let reg = sources.registry { P2TypeIcon(type: o.value, registry: reg, size: 11).frame(width: 14) }
        case "priority":
            Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(theme.toneIcon(o.tone)).frame(width: 14)
        default:
            switch row.desc.type {
            case .note:
                Image(systemName: PropValueView.kindSymbol(o.icon)).font(.system(size: 10)).foregroundStyle(ramp.ink3).frame(width: 14)
            case .person:
                PropAvatar(name: o.value, size: 14)
            default:
                if o.icon == "+" { Image(systemName: "plus").font(.system(size: 9, weight: .semibold)).foregroundStyle(ramp.ink3).frame(width: 14) }
            }
        }
    }
}

/// A person's initial in the accent.
struct PropAvatar: View {
    let name: String
    var size: CGFloat = 16
    @Environment(\.theme) private var theme
    var body: some View {
        let n = String(name.drop(while: { $0 == "@" }))
        Text(String(n.prefix(1)).uppercased())
            .font(.system(size: size * 0.56, weight: .bold)).foregroundStyle(theme.toneText("accent"))
            .frame(width: size, height: size)
            .background(Circle().fill(theme.accent.opacity(0.16)))
    }
}

// MARK: - the date picker (§8, §9)

/// A typed box over a month grid. Typed text goes to the box and `Enter`
/// accepts it (`hoje`, `amanhã`, `+3`, `24/12`, `seg`, ISO); `↓` (or `Tab`
/// on an empty box) moves into the grid: `h`/`l` a day, `j`/`k` a week,
/// `H`/`L` a month, `t` today, `Enter` picks, `x` clears, `i` / `/` back to
/// the box. Refused text shakes the box once; nothing is written.
struct PropDateEditor: View {
    let row: PropRow
    let today: String
    let commit: (PropInput) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @State private var grid: PropDateGrid
    @State private var inGrid = false
    @State private var invalid = false
    @State private var shake: CGFloat = 0
    @FocusState private var focus: Field?
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    enum Field: Hashable { case box, grid }

    init(row: PropRow, today: String, commit: @escaping (PropInput) -> Void, cancel: @escaping () -> Void, startInGrid: Bool = false) {
        self.row = row
        self.today = today
        self.commit = commit
        self.cancel = cancel
        _grid = State(initialValue: PropDateGrid(value: row.strings.first, today: today))
        _inGrid = State(initialValue: startInGrid)
    }

    private var withTime: Bool { row.desc.type == .datetime }
    /// The time a datetime keeps when a day is picked in the grid.
    private var time: String {
        guard let v = row.strings.first, v.count >= 16 else { return "" }
        return String(v.dropFirst(11).prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PropBox(text: $text, placeholder: L(withTime ? "props.datetime_box" : "props.date_box"), invalid: invalid)
                .focused($focus, equals: .box)
                .onSubmit(submitBox)
                .lumiOnExit(perform: cancel)
                .onKeyPress(phases: .down) { press in
                    if press.key == .downArrow || (press.key == .tab && text.isEmpty) { enterGrid(); return .handled }
                    return .ignored
                }
                .modifier(PropShake(travel: shake))
                .onChange(of: text) { _, _ in invalid = false }
            gridView
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .grid)
                .onKeyPress(phases: .down) { press in gridKey(press) }
            HStack(spacing: 10) {
                Button(L("props.today")) { pick(today) }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(theme.toneText("accent"))
                Button(L("props.clear")) { commit(.clear) }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(theme.ramp.ink3)
                Spacer(minLength: 0)
            }
            Text(L("props.hint_grid")).font(.system(size: 10.5)).foregroundStyle(theme.ramp.ink3).lineLimit(2)
        }
        .onAppear { DispatchQueue.main.async { focus = inGrid ? .grid : .box } }
    }

    private func enterGrid() {
        inGrid = true
        focus = .grid
    }

    private func submitBox() {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { pick(grid.cursorString); return }
        if let v = Props.parseDateInput(t, today: today, withTime: withTime) {
            commit(.text(v))
            return
        }
        invalid = true
        if let a = motion.animation(.snappy) { withAnimation(a) { shake += 1 } }
    }

    private func pick(_ day: String) {
        commit(.text(withTime && !time.isEmpty ? day + "T" + time : day))
    }

    private func gridKey(_ press: KeyPress) -> KeyPress.Result {
        let tok: String
        switch press.key {
        case .leftArrow: tok = "<Left>"
        case .rightArrow: tok = "<Right>"
        case .upArrow: tok = "<Up>"
        case .downArrow: tok = "<Down>"
        case .return: tok = "<CR>"
        case .escape: cancel(); return .handled
        default: tok = press.characters
        }
        if tok == "i" || tok == "/" {
            inGrid = false
            focus = .box
            return .handled
        }
        switch grid.key(tok) {
        case .moved: return .handled
        case let .pick(d): pick(d); return .handled
        case .clear: commit(.clear); return .handled
        case .ignored: return .ignored
        }
    }

    private var monthTitle: String {
        let (y, m) = grid.month
        var c = DateComponents()
        c.year = y
        c.month = m
        c.day = 1
        let cal = Calendar(identifier: .gregorian)
        guard let d = cal.date(from: c) else { return "" }
        let f = DateFormatter()
        f.locale = L10n.locale
        f.setLocalizedDateFormatFromTemplate("LLLL yyyy")
        return f.string(from: d)
    }

    private var weekdayInitials: [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = L10n.locale
        return cal.veryShortStandaloneWeekdaySymbols
    }

    private var gridView: some View {
        let ramp = theme.ramp
        let value = row.strings.first.map { String($0.prefix(10)) }
        let gridFocused = focus == .grid
        return VStack(spacing: 2) {
            HStack {
                Button { _ = grid.key("H") } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(ramp.ink3)
                Spacer()
                Text(monthTitle.prefix(1).uppercased() + monthTitle.dropFirst())
                    .font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                Spacer()
                Button { _ = grid.key("L") } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(ramp.ink3)
            }
            .padding(.bottom, 4)
            HStack(spacing: 0) {
                ForEach(Array(weekdayInitials.enumerated()), id: \.offset) { _, w in
                    Text(w).font(.system(size: 10)).foregroundStyle(ramp.ink3).frame(maxWidth: .infinity)
                }
            }
            ForEach(Array(grid.weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { i in
                        if let n = week[i] {
                            let s = Ops.dayString(n).str
                            let isCursor = n == grid.cursor
                            let isValue = s == value
                            let isToday = n == grid.today
                            Text(String(PropDateGrid.dayOfMonth(n)))
                                .font(.system(size: 11.5, weight: isValue || isToday ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(isCursor && gridFocused ? ramp.accentInk : isValue ? theme.toneText("accent") : ramp.ink1)
                                .frame(maxWidth: .infinity).frame(height: 26)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isCursor ? (gridFocused ? theme.accent : ramp.accentWash) : .clear))
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(isToday && !isCursor ? ramp.hairlineStrong : .clear, lineWidth: 1))
                                .contentShape(Rectangle())
                                .onTapGesture { pick(s) }
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: 26)
                        }
                    }
                }
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(gridFocused ? ramp.accentLine : ramp.hairlineSoft, lineWidth: 1))
    }
}

/// The `a` key box (§9): schema keys missing on the note, then the
/// book's keys; `Tab` / `Enter` accepts the key, then its typed editor opens.
public struct PropAddKeyEditor: View {
    let present: Set<String>
    let sources: PropSources
    /// An issue: `links` is offered first (its paste box).
    let issue: Bool
    let accept: (String) -> Void
    let cancel: () -> Void
    @State private var query = ""
    @State private var cursor = 0
    @State private var invalid = false
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    public init(present: Set<String>, sources: PropSources, issue: Bool = false,
                accept: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.present = present
        self.sources = sources
        self.issue = issue
        self.accept = accept
        self.cancel = cancel
    }

    private var items: [String] {
        let all = PropRows.addSuggestions(present: present, schema: sources.schema, bookKeys: sources.bookKeys, issue: issue)
        let q = query.trimmingCharacters(in: .whitespaces)
        return Array((q.isEmpty ? all : FuzzyMatch.rank(all, query: q) { $0 }).prefix(PropOptions.limit))
    }

    public var body: some View {
        let list = items
        VStack(alignment: .leading, spacing: 6) {
            Text(L("props.add")).font(.system(size: 11, weight: .medium)).foregroundStyle(theme.ramp.ink3)
            PropBox(text: $query, placeholder: L("props.add_key"), invalid: invalid)
                .focused($focused)
                .onSubmit { take(list) }
                .lumiOnExit(perform: cancel)
                .onKeyPress(phases: .down) { press in
                    switch press.key {
                    case .downArrow: cursor = min(cursor + 1, max(0, list.count - 1)); return .handled
                    case .upArrow: cursor = max(0, cursor - 1); return .handled
                    case .tab: take(list); return .handled
                    default: return .ignored
                    }
                }
            if invalid {
                Text(L("props.add_invalid")).font(.system(size: 11)).foregroundStyle(theme.toneText("warning"))
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, k in
                    Text(k).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink1)
                        .padding(.horizontal, 8).frame(height: 24).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 5).fill(i == cursor ? theme.ramp.accentWash : .clear))
                        .contentShape(Rectangle())
                        .onTapGesture { accept(k) }
                }
            }
        }
        .frame(width: 300)
        .padding(10)
        .background(theme.ramp.surface1)
        .onChange(of: query) { _, _ in cursor = 0; invalid = false }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func take(_ list: [String]) {
        let typed = query.trimmingCharacters(in: .whitespaces)
        let k = list.indices.contains(cursor) && (typed.isEmpty || list[cursor].lowercased().hasPrefix(typed.lowercased())) ? list[cursor] : typed
        guard !k.isEmpty, PropRows.canAdd(k) else { invalid = true; return }
        accept(k)
    }
}
