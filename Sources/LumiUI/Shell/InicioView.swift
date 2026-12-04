import SwiftUI
import LumiKit

// Início (HOME.md, owner 2026-12-03): greeting and date with a sync dot
// per account, quick actions, Hoje across every book, Recentes, Livros.
// A pure view over data: every gesture is a callback the app turns into
// the same command a key runs. pt-BR; the shared springs; nothing moves
// under Reduce Motion (lumiEnter / staggerIn follow the motion policy).

/// One account's sync dot in the header.
public struct InicioAccountDot: Identifiable, Equatable {
    public let id: String
    public let label: String
    public let color: Color
    public init(id: String, label: String, color: Color) {
        self.id = id
        self.label = label
        self.color = color
    }
}

/// One recent note.
public struct InicioRecentRow: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let book: String
    public let when: String
    public let kind: NoteKind
    public init(id: String, title: String, book: String, when: String, kind: NoteKind) {
        self.id = id
        self.title = title
        self.book = book
        self.when = when
        self.kind = kind
    }
}

/// One book card on Início.
public struct InicioBookCard: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let isLocal: Bool
    public let statusLabel: String
    public let statusColor: Color
    /// "128 notas · última: Plano" or the folder.
    public let detail: String
    public let isOpen: Bool
    /// "ana@lumi.example" / "este Mac · ~/Notas" (the hero's account line).
    public let account: String
    /// "8 notas" (nil: unknown).
    public let notes: String?
    /// Last opened on this device, relative ("há 2 h"; "" never).
    public let when: String
    public let syncing: Bool
    public init(id: String, name: String, isLocal: Bool, statusLabel: String, statusColor: Color, detail: String, isOpen: Bool,
                account: String = "", notes: String? = nil, when: String = "", syncing: Bool = false) {
        self.id = id
        self.name = name
        self.isLocal = isLocal
        self.statusLabel = statusLabel
        self.statusColor = statusColor
        self.detail = detail
        self.isOpen = isOpen
        self.account = account
        self.notes = notes
        self.when = when
        self.syncing = syncing
    }
}

/// Books of one account.
public struct InicioBookGroup: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let books: [InicioBookCard]
    public init(id: String, title: String, subtitle: String, books: [InicioBookCard]) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.books = books
    }
}

/// What Início asks the app to do.
public struct InicioCallbacks {
    public var toggle: (AgendaEntry) -> Void
    public var openToday: (AgendaEntry) -> Void
    public var openRecent: (Int) -> Void
    public var openBook: (String) -> Void
    public var action: (InicioAction) -> Void
    public var newBook: () -> Void
    public var linkBook: () -> Void
    /// A click moved the cursor.
    public var select: (InicioNav) -> Void
    /// "Transformar em nota" on a Hoje item (SPEC-TEMPLATES §6.2).
    public var promote: ((AgendaEntry) -> Void)?
    /// A row of the open menu / status picker was clicked.
    public var menuPick: (InicioMenuAction) -> Void

    public init(toggle: @escaping (AgendaEntry) -> Void = { _ in }, openToday: @escaping (AgendaEntry) -> Void = { _ in },
                openRecent: @escaping (Int) -> Void = { _ in }, openBook: @escaping (String) -> Void = { _ in },
                action: @escaping (InicioAction) -> Void = { _ in }, newBook: @escaping () -> Void = {},
                linkBook: @escaping () -> Void = {}, select: @escaping (InicioNav) -> Void = { _ in },
                promote: ((AgendaEntry) -> Void)? = nil, menuPick: @escaping (InicioMenuAction) -> Void = { _ in }) {
        self.promote = promote
        self.menuPick = menuPick
        self.toggle = toggle
        self.openToday = openToday
        self.openRecent = openRecent
        self.openBook = openBook
        self.action = action
        self.newBook = newBook
        self.linkBook = linkBook
        self.select = select
    }
}

public struct InicioView: View {
    let greeting: String
    let date: String
    let accounts: [InicioAccountDot]
    let today: [AgendaEntry]
    let todayTotal: Int
    let day: String
    let todayLoading: Bool
    let recents: [InicioRecentRow]
    let groups: [InicioBookGroup]
    /// nil: no keyboard cursor (an overlay has the keyboard).
    let nav: InicioNav?
    let callbacks: InicioCallbacks
    /// `/` filter (HOME2): the query, and whether it is being typed.
    let filter: String
    let filterTyping: Bool
    /// "Todos os livros" or the book Recentes shows (`f`).
    let recentsScope: String
    /// The open row menu / status picker (under its row).
    let menu: InicioMenuState?
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    public init(greeting: String, date: String, accounts: [InicioAccountDot], today: [AgendaEntry], todayTotal: Int,
                day: String, todayLoading: Bool, recents: [InicioRecentRow], groups: [InicioBookGroup], nav: InicioNav?,
                callbacks: InicioCallbacks, filter: String = "", filterTyping: Bool = false,
                recentsScope: String = L("home.recents.all_books"), menu: InicioMenuState? = nil) {
        self.menu = menu
        self.filter = filter
        self.filterTyping = filterTyping
        self.recentsScope = recentsScope
        self.greeting = greeting
        self.date = date
        self.accounts = accounts
        self.today = today
        self.todayTotal = todayTotal
        self.day = day
        self.todayLoading = todayLoading
        self.recents = recents
        self.groups = groups
        self.nav = nav
        self.callbacks = callbacks
    }

    /// Flat order of the books (the Livros cursor index).
    var flatBooks: [InicioBookCard] { groups.flatMap(\.books) }

    public var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 940
            let pad: CGFloat = geo.size.width < 700 ? 20 : 48
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        header
                            .lumiEnter(MotionFrom(y: 8, opacity: 0), spring: .soft)
                        if filtering {
                            FilterLine(query: filter, typing: filterTyping,
                                       matches: today.count + recents.count + flatBooks.count)
                                .frame(maxWidth: 560)
                        } else {
                            actionsRow
                                .lumiEnter(MotionFrom(y: 6, opacity: 0), spring: .soft, delay: 0.04)
                        }
                        if wide {
                            HStack(alignment: .top, spacing: 40) {
                                todaySection.frame(maxWidth: .infinity, alignment: .topLeading)
                                recentSection.frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        } else {
                            todaySection
                            recentSection
                        }
                        booksSection(wide: wide)
                    }
                    .padding(.horizontal, pad)
                    .padding(.top, wide ? 48 : 28)
                    .padding(.bottom, 40)
                    .frame(maxWidth: 1180, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
                .onChange(of: nav) { _, n in
                    guard let n else { return }
                    let id = Self.anchor(n)
                    if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo(id) } } else { proxy.scrollTo(id) }
                }
            }
        }
        .background(theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("home.title"))
    }

    var filtering: Bool { filterTyping || !filter.isEmpty }

    static func anchor(_ n: InicioNav) -> String { "\(n.section.rawValue)-\(n.index)" }

    private func selected(_ s: InicioNav.Section, _ i: Int) -> Bool { nav?.section == s && nav?.index == i }

    // MARK: Header

    private var header: some View {
        let ramp = theme.ramp
        return HStack(alignment: .lastTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(greeting)
                    .font(.system(size: LumiType.xxxl, weight: .bold))
                    .tracking(LumiType.trackingTight * LumiType.xxxl)
                    .foregroundStyle(LinearGradient(colors: [ramp.ink1, ramp.accentInk], startPoint: .leading, endPoint: .trailing))
                Text(date)
                    .font(.system(size: LumiType.lg))
                    .foregroundStyle(ramp.ink3)
            }
            Spacer(minLength: 12)
            if !accounts.isEmpty {
                HStack(spacing: 12) {
                    ForEach(accounts) { a in
                        HStack(spacing: 5) {
                            Circle().fill(a.color).frame(width: 7, height: 7)
                            Text(a.label).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
                        }
                        .help(a.label)
                    }
                }
            }
        }
    }

    // MARK: Actions

    private var actionsRow: some View {
        // One line: chips never wrap; a narrow window scrolls them sideways.
        ScrollView(.horizontal) { actionChips }
            .scrollIndicators(.never)
    }

    private var actionChips: some View {
        HStack(spacing: 8) {
            ForEach(Array(InicioAction.allCases.enumerated()), id: \.element) { i, a in
                Button { callbacks.action(a) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: a.symbol).font(.system(size: 12))
                        Text(a.title).font(.system(size: 12.5, weight: .medium))
                        Text(a.keys).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.ramp.ink3)
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(selected(.acoes, i) ? theme.primary : theme.ramp.ink2)
                    .padding(.horizontal, 11).frame(height: 30)
                    .background(Capsule().fill(selected(.acoes, i) ? theme.selectionRow : theme.ramp.surface1))
                    .overlay(Capsule().stroke(selected(.acoes, i) ? theme.ramp.accentLine : theme.ramp.hairlineSoft, lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(LiftButtonStyle(enabled: motion.allowed))
                .scaleEffect(selected(.acoes, i) ? 1.03 : 1)
                .id(Self.anchor(InicioNav(section: .acoes, index: i)))
                .lumiHint("inicio.acao.\(a.rawValue)") { callbacks.action(a) }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: Sections

    private func sectionTitle(_ s: InicioNav.Section, count: String = "") -> some View {
        HStack(spacing: 6) {
            Text(s.title.uppercased())
                .font(ShellFont.small)
                .tracking(LumiType.trackingCaps * 10.5)
                .foregroundStyle(nav?.section == s ? theme.ramp.accentInk : theme.ramp.ink3)
            if !count.isEmpty { Text(count).font(ShellFont.small).foregroundStyle(theme.ramp.ink4) }
        }
        .padding(.bottom, 6)
    }

    private var todaySection: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionTitle(.hoje, count: todayTotal > 0 ? "\(todayTotal)" : "")
            if today.isEmpty {
                if todayLoading {
                    ForEach(0..<3, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 4).fill(theme.ramp.surface2)
                            .frame(width: [280, 220, 250][i], height: 12).padding(.vertical, 10)
                    }
                } else {
                    Text(L("home.today.empty"))
                        .font(ShellFont.chrome)
                        .foregroundStyle(theme.ramp.ink3)
                        .padding(.vertical, 6)
                }
            }
            let actions = AgendaActions(toggle: callbacks.toggle, open: { e, _ in callbacks.openToday(e) }, promote: callbacks.promote)
            ForEach(Array(today.enumerated()), id: \.element.id) { i, e in
                let at = InicioNav(section: .hoje, index: i)
                AgendaRow(entry: e, today: day, selected: selected(.hoje, i), actions: actions)
                    .overlay(alignment: .leading) { cursorBar(selected(.hoje, i)) }
                    .id(Self.anchor(at))
                    .onTapGesture(count: 2) { callbacks.openToday(e) }
                    .onTapGesture { callbacks.select(at) }
                    .lumiHint("inicio.hoje.\(e.id)") { callbacks.select(at); callbacks.openToday(e) }
                    .staggerIn(i, active: motion.allowed)
                menuCard(at)
            }
            HStack(spacing: 14) {
                if todayTotal > today.count {
                    Text(L("home.today.more_in_agenda", todayTotal - today.count)).font(ShellFont.small).foregroundStyle(theme.ramp.ink3)
                }
                link(L("home.today.see_agenda"), "␣da") { callbacks.action(.agenda) }
                    .lumiHint("inicio.link.agenda") { callbacks.action(.agenda) }
                link(L("home.today.daily_note"), "␣dh") { callbacks.action(.today) }
                    .lumiHint("inicio.link.hoje") { callbacks.action(.today) }
            }
            .padding(.top, 8)
        }
    }

    private func link(_ title: String, _ key: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(theme.primary)
                Text(key).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.ramp.ink3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func symbol(_ k: NoteKind) -> String {
        switch k {
        case .markdown: return "doc.text"
        case .kanban: return "rectangle.split.3x1"
        case .canvas: return "square.on.square.dashed"
        }
    }

    private var recentSection: some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                sectionTitle(.recentes)
                Text("· " + recentsScope).font(ShellFont.small).foregroundStyle(ramp.ink3).padding(.bottom, 6)
                KeyCap("b").padding(.bottom, 6)
            }
            if recents.isEmpty {
                Text(filtering ? L("home.recents.nothing_found") : recentsScope == L("home.recents.all_books")
                     ? L("home.recents.empty") : L("home.recents.empty_book"))
                    .font(ShellFont.chrome)
                    .foregroundStyle(ramp.ink3)
                    .padding(.vertical, 6)
            }
            ForEach(Array(recents.enumerated()), id: \.element.id) { i, r in
                let on = selected(.recentes, i)
                Button { callbacks.openRecent(i) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: Self.symbol(r.kind))
                            .font(.system(size: 11))
                            .foregroundStyle(on ? theme.primary : ramp.ink3)
                            .frame(width: 14)
                        Text(r.title).font(ShellFont.row).foregroundStyle(ramp.ink1).lineLimit(1)
                        Spacer(minLength: 10)
                        Text(r.book).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
                        Text(r.when).font(ShellFont.small).foregroundStyle(ramp.ink3)
                            .frame(width: 72, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? theme.selectionRow : ramp.surface1.opacity(0.0001)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(LiftButtonStyle(enabled: motion.allowed))
                .overlay(alignment: .leading) { cursorBar(on) }
                .id(Self.anchor(InicioNav(section: .recentes, index: i)))
                .lumiHint("inicio.recente.\(r.id)") { callbacks.openRecent(i) }
                .contextMenu { menuItems(InicioNav(section: .recentes, index: i)) }
                .staggerIn(i, active: motion.allowed)
                menuCard(InicioNav(section: .recentes, index: i))
            }
        }
    }

    /// The focused book (cursor in Livros), else the open one, else the first.
    private var heroBook: InicioBookCard? {
        let flat = flatBooks
        if nav?.section == .livros, let i = nav?.index, flat.indices.contains(i) { return flat[i] }
        return flat.first { $0.isOpen } ?? flat.first
    }

    /// Livros in the owner's screenshot style (HOME2): the focused book
    /// large on the left, a dense list on the right.
    private func booksSection(wide: Bool) -> some View {
        let ramp = theme.ramp
        let flat = flatBooks
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle(.livros, count: flat.isEmpty ? "" : "\(flat.count)")
                Spacer()
                link(L("home.books.new"), "") { callbacks.newBook() }
                    .lumiHint("inicio.link.novo-livro") { callbacks.newBook() }
                link(L("home.books.link_folder"), "") { callbacks.linkBook() }
                    .lumiHint("inicio.link.vincular") { callbacks.linkBook() }
            }
            if flat.isEmpty {
                Text(filtering ? L("home.books.none_named")
                     : L("home.books.empty"))
                    .font(ShellFont.chrome)
                    .foregroundStyle(ramp.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            } else if wide, let hero = heroBook {
                HStack(alignment: .top, spacing: 48) {
                    BookHeroView(BookHeroInfo(name: hero.name, statusLabel: hero.statusLabel, statusColor: hero.statusColor,
                                              syncing: hero.syncing, notes: hero.notes, account: hero.account),
                                 hints: [("⏎", L("home.hint.open")), ("b", L("home.hint.book_recents")), ("gb", L("home.hint.books"))], titleSize: LumiType.xxl + 6)
                        .frame(width: 320, alignment: .leading)
                        .id("hero-\(hero.id)")
                        .lumiEnter(MotionFrom(x: -6, opacity: 0), spring: .gentle)
                    bookList(flat).frame(maxWidth: .infinity)
                }
            } else {
                bookList(flat)
            }
        }
    }

    // MARK: Cursor and the row menu (keyboard pass, owner 2026-12-03)

    /// The cursor's accent bar: grows in on the snappy spring each time the
    /// cursor lands on a row (instant under Reduce Motion).
    @ViewBuilder
    private func cursorBar(_ on: Bool) -> some View {
        if on {
            Capsule()
                .fill(theme.primary)
                .frame(width: 3)
                .padding(.vertical, 5)
                .transition(motion.allowed ? .scale(scale: 0.25, anchor: .center).combined(with: .opacity) : .identity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Right click: the same actions as `m` (InicioMenu), on that row.
    @ViewBuilder
    private func menuItems(_ at: InicioNav) -> some View {
        ForEach(InicioMenu.entries(at.section), id: \.label) { e in
            Button(e.label) {
                callbacks.select(at)
                callbacks.menuPick(e.action)
            }
        }
    }

    /// The open menu / status picker, under its row.
    @ViewBuilder
    private func menuCard(_ at: InicioNav) -> some View {
        if let menu, menu.anchor == at {
            InicioMenuCard(menu: menu, pick: callbacks.menuPick)
                .padding(.leading, 28)
                .padding(.vertical, 4)
                .transition(motion.allowed ? .opacity.combined(with: .offset(y: -4)).combined(with: .scale(scale: 0.98, anchor: .top)) : .identity)
        }
    }

    private func bookList(_ flat: [InicioBookCard]) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(groups) { g in
                if !g.books.isEmpty {
                    HStack(spacing: 6) {
                        Text(g.title).font(ShellFont.chromeBold).foregroundStyle(ramp.ink2)
                        Text(g.subtitle).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
                    }
                    .padding(.top, 6)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)
                    ForEach(g.books) { b in
                        let i = flat.firstIndex(of: b) ?? 0
                        Button { callbacks.openBook(b.id) } label: {
                            DenseBookRow(name: b.name, badge: b.isLocal ? L("home.books.badge_local") : L("home.books.badge_server"), when: b.when,
                                         symbol: b.isLocal ? "folder" : "book.closed", selected: selected(.livros, i), isOpen: b.isOpen)
                        }
                        .buttonStyle(LiftButtonStyle(enabled: motion.allowed))
                        .overlay(alignment: .leading) { cursorBar(selected(.livros, i)) }
                        .simultaneousGesture(TapGesture().onEnded { callbacks.select(InicioNav(section: .livros, index: i)) })
                        .id(Self.anchor(InicioNav(section: .livros, index: i)))
                        .lumiHint("inicio.livro.\(b.id)") { callbacks.openBook(b.id) }
                        .contextMenu { menuItems(InicioNav(section: .livros, index: i)) }
                        .staggerIn(i, active: motion.allowed)
                        menuCard(InicioNav(section: .livros, index: i))
                    }
                }
            }
        }
    }
}


/// The row menu / status picker as a small card: one row per action with
/// its letter; the keyboard cursor lit (j/k, ⏎, Esc, the letters).
struct InicioMenuCard: View {
    let menu: InicioMenuState
    let pick: (InicioMenuAction) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 1) {
            Text(menu.title.uppercased())
                .font(ShellFont.small)
                .tracking(LumiType.trackingCaps * 10.5)
                .foregroundStyle(ramp.ink3)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 3)
            ForEach(Array(menu.entries.enumerated()), id: \.offset) { i, e in
                let on = i == menu.cursor
                Button { pick(e.action) } label: {
                    HStack(spacing: 10) {
                        Text(e.checked ? "✓" : "").font(ShellFont.small).foregroundStyle(theme.primary).frame(width: 10)
                        Text(e.label).font(ShellFont.row).foregroundStyle(e.disabled ? ramp.ink4 : ramp.ink1).lineLimit(1)
                        Spacer(minLength: 16)
                        if !e.key.isEmpty { KeyCap(e.key) }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on && !e.disabled ? theme.selectionRow : .clear))
                    .overlay(alignment: .leading) {
                        if on && !e.disabled { Capsule().fill(theme.primary).frame(width: 2).padding(.vertical, 5) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(e.disabled)
            }
        }
        .padding(4)
        .frame(width: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ramp.accentLine, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(menu.title)
    }
}
