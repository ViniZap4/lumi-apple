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
    public init(id: String, name: String, isLocal: Bool, statusLabel: String, statusColor: Color, detail: String, isOpen: Bool) {
        self.id = id
        self.name = name
        self.isLocal = isLocal
        self.statusLabel = statusLabel
        self.statusColor = statusColor
        self.detail = detail
        self.isOpen = isOpen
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

    public init(toggle: @escaping (AgendaEntry) -> Void = { _ in }, openToday: @escaping (AgendaEntry) -> Void = { _ in },
                openRecent: @escaping (Int) -> Void = { _ in }, openBook: @escaping (String) -> Void = { _ in },
                action: @escaping (InicioAction) -> Void = { _ in }, newBook: @escaping () -> Void = {},
                linkBook: @escaping () -> Void = {}, select: @escaping (InicioNav) -> Void = { _ in }) {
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
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    public init(greeting: String, date: String, accounts: [InicioAccountDot], today: [AgendaEntry], todayTotal: Int,
                day: String, todayLoading: Bool, recents: [InicioRecentRow], groups: [InicioBookGroup], nav: InicioNav?,
                callbacks: InicioCallbacks) {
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
                        actionsRow
                            .lumiEnter(MotionFrom(y: 6, opacity: 0), spring: .soft, delay: 0.04)
                        if wide {
                            HStack(alignment: .top, spacing: 40) {
                                todaySection.frame(maxWidth: .infinity, alignment: .topLeading)
                                recentSection.frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        } else {
                            todaySection
                            recentSection
                        }
                        booksSection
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
        .accessibilityLabel("Início")
    }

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
                .id(Self.anchor(InicioNav(section: .acoes, index: i)))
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
                    Text("Nada para hoje nem atrasado.")
                        .font(ShellFont.chrome)
                        .foregroundStyle(theme.ramp.ink3)
                        .padding(.vertical, 6)
                }
            }
            let actions = AgendaActions(toggle: callbacks.toggle, open: { e, _ in callbacks.openToday(e) })
            ForEach(Array(today.enumerated()), id: \.element.id) { i, e in
                AgendaRow(entry: e, today: day, selected: selected(.hoje, i), actions: actions)
                    .id(Self.anchor(InicioNav(section: .hoje, index: i)))
                    .onTapGesture(count: 2) { callbacks.openToday(e) }
                    .onTapGesture { callbacks.select(InicioNav(section: .hoje, index: i)) }
                    .staggerIn(i, active: motion.allowed)
            }
            HStack(spacing: 14) {
                if todayTotal > today.count {
                    Text("+\(todayTotal - today.count) na agenda").font(ShellFont.small).foregroundStyle(theme.ramp.ink3)
                }
                link("Ver agenda", "␣da") { callbacks.action(.agenda) }
                link("Nota de hoje", "␣dh") { callbacks.action(.today) }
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
            sectionTitle(.recentes)
            if recents.isEmpty {
                Text("As notas que você abrir aparecem aqui.")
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
                .id(Self.anchor(InicioNav(section: .recentes, index: i)))
                .staggerIn(i, active: motion.allowed)
            }
        }
    }

    private var booksSection: some View {
        let ramp = theme.ramp
        let flat = flatBooks
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle(.livros, count: flat.isEmpty ? "" : "\(flat.count)")
                Spacer()
                link("Novo livro", "") { callbacks.newBook() }
                link("Vincular pasta", "") { callbacks.linkBook() }
            }
            if flat.isEmpty {
                Text("Nenhum livro ainda. Um livro é um espaço de notas: uma pasta neste Mac ou um livro num servidor.")
                    .font(ShellFont.chrome)
                    .foregroundStyle(ramp.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(groups) { g in
                if !g.books.isEmpty {
                    HStack(spacing: 6) {
                        Text(g.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(ramp.ink2)
                        Text(g.subtitle).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
                    }
                    .padding(.top, 4)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 360), spacing: 10, alignment: .top)],
                              alignment: .leading, spacing: 10) {
                        ForEach(g.books) { b in
                            let i = flat.firstIndex(of: b) ?? 0
                            bookCard(b, selected: selected(.livros, i))
                                .id(Self.anchor(InicioNav(section: .livros, index: i)))
                                .staggerIn(i, active: motion.allowed)
                        }
                    }
                }
            }
        }
    }

    private func bookCard(_ b: InicioBookCard, selected on: Bool) -> some View {
        let ramp = theme.ramp
        return Button { callbacks.openBook(b.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: b.isLocal ? "folder" : "book.closed")
                        .font(.system(size: 12))
                        .foregroundStyle(on ? theme.primary : ramp.ink3)
                    Text(b.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(ramp.ink1).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(b.isLocal ? "local" : "servidor")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(ramp.ink3)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(ramp.surface2))
                }
                HStack(spacing: 6) {
                    Circle().fill(b.statusColor).frame(width: 6, height: 6)
                    Text(b.statusLabel).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
                    if b.isOpen { Text("· aberto").font(ShellFont.small).foregroundStyle(ramp.ink3) }
                }
                Text(b.detail).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? theme.selectionRow : ramp.surface1))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(on ? ramp.accentLine : ramp.hairlineSoft, lineWidth: on ? 1 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(LiftButtonStyle(enabled: motion.allowed))
    }
}
