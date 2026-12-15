import SwiftUI
import LumiKit

// Início (SPEC-PARTE2 §2.1, HOME3, owner 2026-12-06): as quiet as the
// book backdrop. The big title, one status line (sync dot · books ·
// tasks today), ONE list (the books, last opened first; recents only
// under the `/` filter), and the shared ways-out line. A pure view over
// data: every gesture is a callback the app turns into the same command
// a key runs. The shared springs; nothing moves under Reduce Motion.

/// One recent note (shown only under the `/` filter).
public struct InicioRecentRow: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let book: String
    public let when: String
    public let kind: NoteKind
    /// The kind icon and tone (SPEC-CORES-TIPOS §6); nil = by `kind`.
    public var style: KindIconStyle?
    public init(id: String, title: String, book: String, when: String, kind: NoteKind, style: KindIconStyle? = nil) {
        self.style = style
        self.id = id
        self.title = title
        self.book = book
        self.when = when
        self.kind = kind
    }
}

/// One book row on Início.
public struct InicioBookCard: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let isLocal: Bool
    /// Only when it says something (a state other than up to date).
    public let badge: String
    public let isOpen: Bool
    /// "user@server", only with more than one account ("" otherwise).
    public let account: String
    /// Last opened on this device, relative ("há 2 h"; "" never).
    public let when: String
    /// The `g<n>` number (0: none).
    public let number: Int
    /// The account header this row sits under ("" = no headers, §2.2).
    public var group: String
    /// The access level word when it is not full ("edição", "espelho",
    /// "comentários"; "" otherwise) and the read-only seal (§2.2).
    public var access: String
    public var sealed: Bool
    /// SF Symbol for the book kind (group, organization, personal); nil:
    /// the default folder / book glyph.
    public var symbol: String?
    public init(id: String, name: String, isLocal: Bool, badge: String = "", isOpen: Bool = false, account: String = "",
                when: String = "", number: Int = 0, group: String = "", access: String = "", sealed: Bool = false,
                symbol: String? = nil) {
        self.symbol = symbol
        self.group = group
        self.access = access
        self.sealed = sealed
        self.id = id
        self.name = name
        self.isLocal = isLocal
        self.badge = badge
        self.isOpen = isOpen
        self.account = account
        self.when = when
        self.number = number
    }
}

/// The status line: overall sync, the books and today's tasks.
public struct InicioStatus: Equatable {
    public let label: String
    public let color: Color?
    public let syncing: Bool
    public let books: Int
    public let tasks: Int
    public init(label: String = "", color: Color? = nil, syncing: Bool = false, books: Int = 0, tasks: Int = 0) {
        self.label = label
        self.color = color
        self.syncing = syncing
        self.books = books
        self.tasks = tasks
    }
}

/// What Início asks the app to do.
public struct InicioCallbacks {
    public var openRecent: (Int) -> Void
    public var openBook: (String) -> Void
    public var agenda: () -> Void
    public var newBook: () -> Void
    public var linkBook: () -> Void
    /// "Contas e servidores" (`s`, `accounts.open`).
    public var accounts: () -> Void
    /// A click moved the cursor.
    public var select: (InicioNav) -> Void
    /// A row of the open menu was clicked.
    public var menuPick: (InicioMenuAction) -> Void
    public var way: (BookBackdropView.Way) -> Void

    public init(openRecent: @escaping (Int) -> Void = { _ in }, openBook: @escaping (String) -> Void = { _ in },
                agenda: @escaping () -> Void = {}, newBook: @escaping () -> Void = {}, linkBook: @escaping () -> Void = {},
                select: @escaping (InicioNav) -> Void = { _ in }, menuPick: @escaping (InicioMenuAction) -> Void = { _ in },
                way: @escaping (BookBackdropView.Way) -> Void = { _ in }, accounts: @escaping () -> Void = {}) {
        self.accounts = accounts
        self.openRecent = openRecent
        self.openBook = openBook
        self.agenda = agenda
        self.newBook = newBook
        self.linkBook = linkBook
        self.select = select
        self.menuPick = menuPick
        self.way = way
    }
}

public struct InicioView: View {
    let status: InicioStatus
    let books: [InicioBookCard]
    let recents: [InicioRecentRow]
    /// nil: no keyboard cursor (an overlay has the keyboard).
    let nav: InicioNav?
    let callbacks: InicioCallbacks
    /// `/` filter: the query, and whether it is being typed.
    let filter: String
    let filterTyping: Bool
    /// The open row menu (under its row).
    let menu: InicioMenuState?
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    public init(status: InicioStatus, books: [InicioBookCard], recents: [InicioRecentRow], nav: InicioNav?,
                callbacks: InicioCallbacks, filter: String = "", filterTyping: Bool = false, menu: InicioMenuState? = nil) {
        self.status = status
        self.books = books
        self.recents = recents
        self.nav = nav
        self.callbacks = callbacks
        self.filter = filter
        self.filterTyping = filterTyping
        self.menu = menu
    }

    var filtering: Bool { filterTyping || !filter.isEmpty }

    static func anchor(_ n: InicioNav) -> String { "\(n.section.rawValue)-\(n.index)" }

    private func selected(_ s: InicioNav.Section, _ i: Int) -> Bool { nav?.section == s && nav?.index == i }

    public var body: some View {
        let ramp = theme.ramp
        ZStack(alignment: .leading) {
            LivingGradient()
            VStack(alignment: .leading, spacing: 12) {
                Text(L("home.title"))
                    .font(.system(size: LumiType.xxxl, weight: .bold))
                    .tracking(LumiType.trackingTight * LumiType.xxxl)
                    .foregroundStyle(LinearGradient(colors: [ramp.ink1, ramp.accentInk], startPoint: .leading, endPoint: .trailing))
                    .lumiEnter(.rise, spring: .gentle)
                statusLine
                    .lumiEnter(.rise, spring: .gentle, delay: 0.04)
                if filtering {
                    FilterLine(query: filter, typing: filterTyping, matches: books.count + recents.count)
                        .padding(.top, 6)
                }
                list
                    .padding(.top, 14)
                    .lumiEnter(.rise, spring: .gentle, delay: 0.06)
                // The book actions (LUMI-144): not cursor rows; the filter
                // never hides them.
                actionsLine
                    .padding(.top, 6)
                    .lumiEnter(.rise, spring: .gentle, delay: 0.07)
                WaysOutLine(ways: BookBackdropView.inicioWays, onWay: callbacks.way)
                    .padding(.top, 10)
                    .lumiEnter(.rise, spring: .gentle, delay: 0.08)
            }
            .padding(.horizontal, 56)
            .padding(.top, 48)
            .padding(.bottom, 40)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("home.title"))
    }

    // MARK: Status line

    private var statusLine: some View {
        HStack(spacing: 7) {
            if let color = status.color {
                SyncPulseDot(color: color, size: 7, syncing: status.syncing, pulse: 0)
            }
            if !status.label.isEmpty { Text(status.label) }
            if status.books > 0 {
                if !status.label.isEmpty { Text("·").opacity(0.5) }
                Text(BooksShelf.books(status.books))
            }
            if status.tasks > 0 {
                Text("·").opacity(0.5)
                Button { callbacks.agenda() } label: {
                    Text(L("home.status.tasks_today", status.tasks)).foregroundStyle(theme.primary).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lumiHint("inicio.agenda") { callbacks.agenda() }
            }
        }
        .font(ShellFont.chrome)
        .foregroundStyle(theme.ramp.ink3)
    }

    // MARK: The list

    @ViewBuilder
    private var list: some View {
        let ramp = theme.ramp
        if books.isEmpty && recents.isEmpty {
            if filtering {
                Text(L("home.books.none_named")).font(ShellFont.chrome).foregroundStyle(ramp.ink3)
            } else {
                emptyDevice
            }
            Spacer(minLength: 0)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(books.enumerated()), id: \.element.id) { i, b in
                            if !b.group.isEmpty, i == 0 || books[i - 1].group != b.group {
                                groupHeader(b.group, first: i == 0)
                            }
                            bookRow(b, i)
                        }
                        ForEach(Array(recents.enumerated()), id: \.element.id) { i, r in
                            recentRow(r, i)
                        }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: nav) { _, n in
                    guard let n else { return }
                    let id = Self.anchor(n)
                    if let a = motion.animation(.glide) { withAnimation(a) { proxy.scrollTo(id) } } else { proxy.scrollTo(id) }
                }
            }
        }
    }

    /// An account header (§2.2): not a row, the cursor skips it.
    private func groupHeader(_ title: String, first: Bool) -> some View {
        Text(title)
            .font(ShellFont.small)
            .foregroundStyle(theme.ramp.ink3)
            .lineLimit(1)
            .padding(.leading, 10)
            .padding(.top, first ? 0 : 10)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    /// `a` Novo livro · `u` Ligar livro de um servidor · `s` Contas e servidores.
    private var actionsLine: some View {
        HStack(spacing: 14) {
            action("a", L("home.books.actions.new"), hint: "inicio.acao.novo-livro", run: callbacks.newBook)
            action("u", L("home.books.actions.link"), hint: "inicio.acao.ligar-livro", run: callbacks.linkBook)
            action("s", L("home.books.actions.accounts"), hint: "inicio.acao.contas", run: callbacks.accounts)
        }
        .font(ShellFont.chrome)
    }

    private func action(_ key: String, _ label: String, hint: String, run: @escaping @MainActor () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 6) {
                KeyCap(key)
                Text(label).foregroundStyle(theme.ramp.ink2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .lumiHint(hint, action: run)
    }

    private var emptyDevice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("home.books.none_yet")).font(ShellFont.chrome).foregroundStyle(theme.ramp.ink2)
            Button { callbacks.newBook() } label: {
                HStack(spacing: 6) {
                    KeyCap("a")
                    Text(L("home.books.create_tail")).foregroundStyle(theme.ramp.ink2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .lumiHint("inicio.link.novo-livro") { callbacks.newBook() }
            Button { callbacks.linkBook() } label: {
                Text(L("home.books.link_server")).foregroundStyle(theme.primary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .lumiHint("inicio.link.vincular") { callbacks.linkBook() }
        }
        .font(ShellFont.chrome)
    }

    private func bookRow(_ b: InicioBookCard, _ i: Int) -> some View {
        let at = InicioNav(section: .livros, index: i)
        return VStack(alignment: .leading, spacing: 0) {
            Button { callbacks.openBook(b.id) } label: {
                DenseBookRow(name: b.name, badge: b.badge, when: b.when, symbol: b.symbol ?? (b.isLocal ? "folder" : "book.closed"),
                             selected: selected(.livros, i), isOpen: b.isOpen, key: b.number > 0 ? "g\(b.number)" : nil,
                             account: b.account, access: b.access, sealed: b.sealed)
            }
            .buttonStyle(LiftButtonStyle(enabled: motion.allowed))
            .simultaneousGesture(TapGesture().onEnded { callbacks.select(at) })
            .id(Self.anchor(at))
            .lumiHint("inicio.livro.\(b.id)") { callbacks.openBook(b.id) }
            .contextMenu { menuItems(at) }
            .staggerIn(i, active: motion.allowed)
            menuCard(at)
        }
    }

    private static func icon(_ k: NoteKind) -> LumiIcon {
        switch k {
        case .markdown: return .note
        case .kanban: return .board
        case .canvas: return .canvas
        }
    }

    /// A recent note under the filter: indented, kind icon · title · book.
    private func recentRow(_ r: InicioRecentRow, _ i: Int) -> some View {
        let ramp = theme.ramp
        let at = InicioNav(section: .recentes, index: i)
        let on = selected(.recentes, i)
        return VStack(alignment: .leading, spacing: 0) {
            Button { callbacks.select(at); callbacks.openRecent(i) } label: {
                HStack(spacing: 10) {
                    KindIconView(r.style?.icon ?? Self.icon(r.kind), tone: r.style?.tone, size: 11, ink: on ? theme.primary : ramp.ink3)
                        .frame(width: 14)
                    Text(r.title).font(ShellFont.row).foregroundStyle(ramp.ink1).lineLimit(1)
                    Spacer(minLength: 10)
                    Text(r.book).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
                }
                .padding(.leading, 28)
                .padding(.trailing, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(on ? theme.selectionRow : ramp.surface1.opacity(0.0001)))
                .contentShape(Rectangle())
            }
            .buttonStyle(LiftButtonStyle(enabled: motion.allowed))
            .id(Self.anchor(at))
            .lumiHint("inicio.recente.\(r.id)") { callbacks.openRecent(i) }
            .contextMenu { menuItems(at) }
            .staggerIn(i, active: motion.allowed)
            menuCard(at)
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

    /// The open menu, under its row.
    @ViewBuilder
    private func menuCard(_ at: InicioNav) -> some View {
        if let menu, menu.anchor == at {
            InicioMenuCard(menu: menu, pick: callbacks.menuPick)
                .padding(.leading, 28)
                .padding(.vertical, 4)
                .transition(motion.allowed ? .opacity.combined(with: .offset(y: -4)).combined(with: .scale(scale: 0.98, anchor: .top)) : .identity)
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
