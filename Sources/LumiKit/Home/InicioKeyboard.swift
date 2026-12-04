import Foundation

// Início keyboard pass (owner 2026-12-03: "ainda não está muito bom com
// vim motion e controle só com o keyboard"). Pure pieces the app runs:
//   InicioKeys     one key → an Início command (the web's HomeKeymap)
//   InicioCursor   the cursor kept on its item while sections fill in,
//                  remembered between visits (Space g h comes back to it)
//   InicioMenu     the row menu (`m`, the menu key, right click) and the
//                  status picker (`gS`) as one keyboard list
// Same contract as the web (lib/home/home-keymap.ts, home-cursor.ts,
// home-menu.ts) and SPEC-KEYMAP context `home`.

// MARK: - Keys

/// What a key does on Início.
public enum InicioCommand: Equatable, Sendable {
    /// A motion or a key shared with the explorer (j/k, gg/G, ⌃d/⌃u, /,
    /// n/N, h, Esc, gb, g1–9, Space, `?`, `,`, `[ ]`, F…).
    case shell(ShellAction)
    /// Tab / Shift-Tab.
    case section(Int)
    /// `x`: conclude the Hoje item.
    case toggle
    /// `b`: Recentes by book (on a Livros row: that book).
    case recentsBook
    /// `o`: the note in a vertical split.
    case split
    /// `r`: reload Hoje and Recentes.
    case refresh
    /// `-`: the floating explorer.
    case explore
    /// `m`, the menu key, Shift-F10: the row menu.
    case menu
    /// `gS`: the status picker of a Hoje task / card.
    case statusPick
    /// `f` / `F`: hint mode.
    case hints
    /// `q`: like Esc (clear, then back to the open book).
    case back
    /// A count or a chord prefix: consumed.
    case pending
}

public enum InicioKeys {
    /// Route one key (nil: not Início's, let it through). `shift` is the
    /// Shift modifier (Tab carries no character).
    public static func route(_ k: KeyStroke, shift: Bool, keymap: inout ShellKeymap, now: TimeInterval) -> InicioCommand? {
        if k.command || k.option { return nil }
        if k.special == .tab {
            keymap.reset()
            return .section(shift ? -1 : 1)
        }
        if k.special == .menu {
            keymap.reset()
            return .menu
        }
        if k.special == nil, !k.control, let c = k.chars {
            // `gS`: read before the `g` prefix is dropped.
            if c == "S", keymap.isArmed("g", now: now) {
                keymap.reset()
                return .statusPick
            }
            if keymap.pendingDisplay.isEmpty {
                switch c {
                case "x": return .toggle
                case "b": return .recentsBook
                case "o": return .split
                case "r": return .refresh
                case "-": return .explore
                case "m": return .menu
                case "f", "F": return .hints
                case "q": return .back
                default: break
                }
            }
        }
        guard let a = keymap.feed(k, context: .explorer, now: now) else { return nil }
        switch a {
        case .pending: return .pending
        case .edit: return .shell(.open)
        case .contextMenu: return .menu
        case .hints: return .hints
        case .explore: return .explore
        default: return .shell(a)
        }
    }
}

// MARK: - Cursor

/// Where Início's cursor stands, by item: kept on its item when the lists
/// change (Hoje filling in, a filter), on the same row when the item
/// left, and on the first row until the user moves it.
public struct InicioCursor: Equatable, Sendable {
    public var nav: InicioNav
    /// The item's id (`AgendaEntry.id`, `InicioRecent.id`, the book id,
    /// the action's raw value).
    public var key: String?
    public var touched: Bool

    public init(nav: InicioNav = InicioNav(), key: String? = nil, touched: Bool = false) {
        self.nav = nav
        self.key = key
        self.touched = touched
    }

    /// The cursor after the user put it on `nav` (ids: each section's
    /// item ids in display order).
    public static func at(_ nav: InicioNav, ids: [InicioNav.Section: [String]]) -> InicioCursor {
        let list = ids[nav.section] ?? []
        return InicioCursor(nav: nav, key: list.indices.contains(nav.index) ? list[nav.index] : nil, touched: true)
    }

    /// Where the cursor stands in these lists.
    public func resolve(_ ids: [InicioNav.Section: [String]]) -> InicioNav {
        let counts = ids.mapValues(\.count)
        guard touched else { return InicioNav.start(counts) }
        if let key {
            if let i = ids[nav.section]?.firstIndex(of: key) { return InicioNav(section: nav.section, index: i) }
            for s in InicioNav.Section.allCases {
                if let i = ids[s]?.firstIndex(of: key) { return InicioNav(section: s, index: i) }
            }
        }
        var n = nav
        n.clamp(counts)
        return n
    }
}

// MARK: - Row menu and status picker

public enum InicioMenuAction: Equatable, Sendable {
    case open, split, linked, toggle, status, promote, recentsBook
    /// Reagendar (hoje / amanhã / próxima semana).
    case reschedule(QuickDate)
    /// The status picker: a status symbol, or a modifier ("" clears).
    case setStatus(String)
    case setModifier(String)
}

public struct InicioMenuEntry: Equatable, Sendable, Identifiable {
    public var action: InicioMenuAction
    public var label: String
    /// The accelerator typed while the menu is open (and its hint).
    public var key: String
    public var disabled: Bool
    public var checked: Bool

    public var id: String { label }

    public init(_ action: InicioMenuAction, _ label: String, key: String, disabled: Bool = false, checked: Bool = false) {
        self.action = action
        self.label = label
        self.key = key
        self.disabled = disabled
        self.checked = checked
    }
}

public enum InicioMenu {
    /// The menu of a row (same list as the web's home-menu.ts). Ações has
    /// none (⏎ runs them).
    public static func entries(_ section: InicioNav.Section, entry: AgendaEntry? = nil, readOnly: Bool = false,
                               today: String = "") -> [InicioMenuEntry] {
        switch section {
        case .hoje:
            guard let e = entry else { return [] }
            let it = e.item
            let marker = (it.kind == "task" || it.kind == "card") && it.addr != nil
            var out = [InicioMenuEntry(.open, L("home.menu.open"), key: "⏎"), InicioMenuEntry(.split, L("home.menu.open_beside"), key: "o")]
            if e.linkedEntry != nil { out.append(InicioMenuEntry(.linked, L("home.menu.open_note"), key: "n")) }
            if e.togglable { out.append(InicioMenuEntry(.toggle, it.done ? L("home.menu.reopen") : L("home.menu.complete"), key: "x", disabled: readOnly)) }
            if marker { out.append(InicioMenuEntry(.status, L("home.menu.change_status"), key: "s", disabled: readOnly)) }
            if it.kind != "daily" {
                let overdue = it.overdue || (!today.isEmpty && (e.day.map { $0 < today } ?? false))
                if overdue { out.append(InicioMenuEntry(.reschedule(.today), L("home.menu.reschedule_today"), key: "h", disabled: readOnly)) }
                out.append(InicioMenuEntry(.reschedule(.tomorrow), L("home.menu.reschedule_tomorrow"), key: "a", disabled: readOnly))
                out.append(InicioMenuEntry(.reschedule(.nextWeek), L("home.menu.reschedule_next_week"), key: "w", disabled: readOnly))
            }
            out.append(InicioMenuEntry(.promote, L("home.menu.promote"), key: "t", disabled: readOnly || !marker))
            return out
        case .recentes:
            return [InicioMenuEntry(.open, L("home.menu.open"), key: "⏎"), InicioMenuEntry(.split, L("home.menu.open_beside"), key: "o"),
                    InicioMenuEntry(.recentsBook, L("home.menu.recents_only_book"), key: "b")]
        case .livros:
            return [InicioMenuEntry(.open, L("home.menu.open_book"), key: "⏎"), InicioMenuEntry(.recentsBook, L("home.menu.recents_book"), key: "b")]
        case .acoes:
            return []
        }
    }

    /// The status picker (`gS`): the book's statuses (the symbol picks
    /// it), then the modifiers (`!` `?` `*` toggle, `0` clears).
    public static func statuses(_ set: StatusSet, symbol: String, modifier: String) -> [InicioMenuEntry] {
        // `!` `?` `*` are the modifiers' letters (web status picker): a
        // status with one of those symbols is picked with j/k ⏎ instead.
        let mods = Set(TaskModifier.all.map(\.symbol.str))
        var out = set.list.map { st in
            let sym = st.symbol.str
            return InicioMenuEntry(.setStatus(sym), "\(st.name.str)  [\(sym)]", key: mods.contains(sym) ? "" : sym == " " ? "␣" : sym,
                                   checked: sym == symbol)
        }
        for m in TaskModifier.all {
            let on = m.symbol.str == modifier
            out.append(InicioMenuEntry(.setModifier(on ? "" : m.symbol.str), m.name.str, key: m.symbol.str, checked: on))
        }
        if !modifier.isEmpty { out.append(InicioMenuEntry(.setModifier(""), L("home.menu.no_modifier"), key: "0")) }
        return out
    }
}

/// An open row menu / status picker: a keyboard list under the cursor row.
public struct InicioMenuState: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case actions, status }
    public enum Outcome: Equatable, Sendable {
        case none
        case close
        case run(InicioMenuAction)
    }

    public var kind: Kind
    public var title: String
    public var entries: [InicioMenuEntry]
    /// The row it belongs to.
    public var anchor: InicioNav
    public var cursor: Int

    public init(kind: Kind = .actions, title: String, entries: [InicioMenuEntry], anchor: InicioNav) {
        self.kind = kind
        self.title = title
        self.entries = entries
        self.anchor = anchor
        self.cursor = entries.firstIndex { !$0.disabled } ?? 0
    }

    /// j/k ↓/↑ Tab move over the enabled rows (wrapping), ⏎ runs, Esc / q
    /// closes, a row's letter runs it (web ItemMenu). Every key is the menu's.
    public mutating func key(_ k: KeyStroke, shift: Bool = false) -> Outcome {
        if k.command { return .close }
        switch k.special {
        case .escape?: return .close
        case .down?: step(1); return .none
        case .up?: step(-1); return .none
        case .tab?: step(shift ? -1 : 1); return .none
        case .enter?: return runCursor()
        case nil: break
        default: return .none
        }
        guard let c = k.chars, !k.control else {
            if k.control, k.chars == "n" { step(1) }
            if k.control, k.chars == "p" { step(-1) }
            return .none
        }
        switch c {
        case "j": step(1); return .none
        case "k": step(-1); return .none
        case "q": return .close
        default: break
        }
        let typed = c == " " ? "␣" : c
        if let e = entries.first(where: { !$0.key.isEmpty && $0.key == typed && !$0.disabled }) { return .run(e.action) }
        return .none
    }

    private func enabled() -> [Int] { entries.indices.filter { !entries[$0].disabled } }

    private mutating func step(_ d: Int) {
        let on = enabled()
        guard !on.isEmpty else { return }
        let at = on.firstIndex(of: cursor) ?? 0
        cursor = on[((at + d) % on.count + on.count) % on.count]
    }

    private func runCursor() -> Outcome {
        guard entries.indices.contains(cursor), !entries[cursor].disabled else { return .none }
        return .run(entries[cursor].action)
    }
}
