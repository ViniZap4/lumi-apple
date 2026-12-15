import SwiftUI
import LumiKit

/// The book chip at the leading edge of the window's top bar: the open
/// book's name, its account dimmed (`user@server` or "este aparelho") and
/// the sync dot. No book open: "Livros". One compact line; a click opens
/// the switcher under it.
public struct BookChip<Dot: View>: View {
    let name: String?
    let account: String
    let open: Bool
    let action: () -> Void
    let dot: Dot
    /// The access chip ("leitura · via grupo Engenharia", SPEC-ENTERPRISE
    /// §5.5/§6.6; "" = full access, nothing to say) and the read-only seal.
    let access: String
    let sealed: Bool
    let sealHelp: String?
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var hover = false

    public init(name: String?, account: String, open: Bool, access: String = "", sealed: Bool = false,
                sealHelp: String? = nil, action: @escaping () -> Void, @ViewBuilder dot: () -> Dot) {
        self.access = access
        self.sealed = sealed
        self.sealHelp = sealHelp
        self.name = name
        self.account = account
        self.open = open
        self.action = action
        self.dot = dot()
    }

    public var body: some View {
        let ramp = theme.ramp
        Button(action: action) {
            HStack(spacing: 7) {
                if name != nil {
                    dot
                } else {
                    Image(systemName: "books.vertical").font(.system(size: 11)).foregroundStyle(ramp.ink3)
                }
                Text(name ?? L("books.shelf.books"))
                    .font(ShellFont.chromeBold)
                    .foregroundStyle(ramp.ink1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(2)
                if name != nil, !account.isEmpty {
                    Text(account)
                        .font(ShellFont.small)
                        .foregroundStyle(ramp.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if name != nil, sealed {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(ramp.ink3)
                        .accessibilityLabel(L("home.access.seal"))
                        .help(sealHelp ?? L("home.access.seal"))
                }
                if name != nil, !access.isEmpty {
                    Text(access)
                        .font(ShellFont.small)
                        .foregroundStyle(ramp.ink3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(open || hover ? ramp.ink2 : ramp.ink4)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(open ? theme.selectionRow : hover ? theme.text.opacity(0.07) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            if let a = motion.fade { withAnimation(a) { hover = h } } else { hover = h }
        }
        .animation(motion.animation(.snappy), value: open)
        .help(name.map { L("books.chip.help", $0) } ?? L("books.chip.help_none"))
        .accessibilityLabel(name.map { L("books.chip.a11y", $0, account) } ?? L("books.shelf.books"))
    }
}

/// What a switcher row shows besides the name (the app fills it from the
/// registry, the sync reducer and Início's recents).
public struct BookSwitcherRowInfo: Equatable {
    public let isLocal: Bool
    /// Only when it says something: "aberto", or a sync state other
    /// than up to date.
    public let badge: String?
    public let badgeColor: Color
    /// "42 notas" (nil: unknown).
    public let notes: String?
    /// Last opened here, relative ("há 2 h"; "" never).
    public let when: String

    public init(isLocal: Bool, badge: String?, badgeColor: Color, notes: String?, when: String) {
        self.isLocal = isLocal
        self.badge = badge
        self.badgeColor = badgeColor
        self.notes = notes
        self.when = when
    }
}

/// The switcher dropdown (owner 2026-12-04): the filter on top, the
/// books grouped under their accounts, the footer actions. Keys live in
/// `BookSwitcher`; this view draws it and reports pointer picks.
public struct BookSwitcherView: View {
    public static let width: CGFloat = 448

    let model: BookSwitcher
    let rows: [String: BookSwitcherRowInfo]
    let maxListHeight: CGFloat
    let onHover: (BookSwitcher.Item) -> Void
    let onActivate: (BookSwitcher.Item) -> Void
    let onFilter: () -> Void
    @Environment(\.theme) private var theme

    public init(model: BookSwitcher, rows: [String: BookSwitcherRowInfo], maxListHeight: CGFloat = 420,
                onHover: @escaping (BookSwitcher.Item) -> Void, onActivate: @escaping (BookSwitcher.Item) -> Void,
                onFilter: @escaping () -> Void = {}) {
        self.onFilter = onFilter
        self.model = model
        self.rows = rows
        self.maxListHeight = maxListHeight
        self.onHover = onHover
        self.onActivate = onActivate
    }

    public var body: some View {
        let ramp = theme.ramp
        let groups = model.visibleGroups
        let selected = model.cursorItem
        VStack(alignment: .leading, spacing: 0) {
            filterField
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if groups.isEmpty {
                            Text(model.filter.isEmpty ? L("books.switcher.empty") : L("books.switcher.no_match"))
                                .font(ShellFont.chrome)
                                .foregroundStyle(ramp.ink3)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                        }
                        ForEach(groups) { g in
                            header(g)
                            ForEach(g.entries) { e in
                                bookRow(e, info: rows[e.id], selected: selected == .book(e.id))
                                    .id(BookSwitcher.Item.book(e.id))
                            }
                        }
                        Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                        ForEach(BookSwitcher.Action.allCases) { a in
                            actionRow(a, selected: selected == .action(a))
                                .id(BookSwitcher.Item.action(a))
                        }
                    }
                    .padding(6)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: maxListHeight)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: model.cursor) { _, _ in
                    if let item = model.cursorItem { proxy.scrollTo(item) }
                }
            }
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            legend
        }
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        .clipShape(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous))
        .lumiElevation(.menu, radius: LumiRadius.lg, ramp: ramp)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("books.switcher.title"))
    }

    // MARK: Pieces

    private var filterField: some View {
        let ramp = theme.ramp
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(model.inputFocused ? theme.primary : ramp.ink3)
            ZStack(alignment: .leading) {
                if model.filter.isEmpty {
                    Text(L("books.switcher.filter_placeholder"))
                        .foregroundStyle(ramp.ink4)
                        .padding(.leading, model.inputFocused ? 3 : 0)
                }
                HStack(spacing: 0) {
                    Text(model.filter).foregroundStyle(ramp.ink1)
                    if model.inputFocused {
                        Rectangle().fill(theme.primary).frame(width: 1.5, height: 15)
                    }
                }
            }
            .font(ShellFont.prompt)
            .lineLimit(1)
            Spacer(minLength: 8)
            Text(BooksShelf.books(model.bookCount))
                .font(ShellFont.small)
                .foregroundStyle(ramp.ink3)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .contentShape(Rectangle())
        .onTapGesture { onFilter() }
        .lumiHint("switcher.filter") { onFilter() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.filter.isEmpty ? L("books.filter.empty_a11y") : L("books.filter.a11y", model.filter))
    }

    private func header(_ g: BookSwitcher.Group) -> some View {
        HStack(spacing: 6) {
            Image(systemName: g.isLocal ? "laptopcomputer" : "person.crop.circle")
                .font(.system(size: 10))
            Text(g.title)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(ShellFont.small)
        .foregroundStyle(theme.ramp.ink3)
        .padding(.horizontal, 8)
        .padding(.top, 7)
        .padding(.bottom, 3)
        .accessibilityAddTraits(.isHeader)
    }

    private func bookRow(_ e: BookSwitcher.Entry, info: BookSwitcherRowInfo?, selected: Bool) -> some View {
        let ramp = theme.ramp
        let item = BookSwitcher.Item.book(e.id)
        return HStack(spacing: 8) {
            Image(systemName: (info?.isLocal == true ? LumiIcon.book : LumiIcon.bookBound).symbolName)
                .font(.system(size: 11))
                .foregroundStyle(selected || e.isOpen ? theme.primary : ramp.ink3)
                .frame(width: 15)
            Text(e.name)
                .font(e.isOpen ? ShellFont.rowBold : ShellFont.row)
                .foregroundStyle(ramp.ink1)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let badge = info?.badge {
                Text(badge)
                    .font(ShellFont.small)
                    .foregroundStyle(info?.badgeColor ?? theme.primary)
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(Capsule().fill((info?.badgeColor ?? theme.primary).opacity(0.13)))
                    .fixedSize()
            }
            Spacer(minLength: 8)
            if let notes = info?.notes {
                Text(notes).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1).fixedSize()
            }
            Text(info?.when ?? "")
                .font(ShellFont.small)
                .foregroundStyle(ramp.ink3)
                .lineLimit(1)
                .frame(width: 64, alignment: .trailing)
            Text(e.number.map { "g\($0)" } ?? "")
                .font(ShellFont.small)
                .foregroundStyle(ramp.ink4)
                .frame(width: 18, alignment: .trailing)
        }
        .modifier(SwitcherRowChrome(selected: selected, item: item, onHover: onHover, onActivate: onActivate))
        .lumiHint("switcher.book.\(e.id)") { onActivate(item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func actionRow(_ a: BookSwitcher.Action, selected: Bool) -> some View {
        let ramp = theme.ramp
        let item = BookSwitcher.Item.action(a)
        return HStack(spacing: 8) {
            Image(systemName: a.symbol)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(selected ? theme.primary : ramp.ink3)
                .frame(width: 15)
            Text(a.title)
                .font(ShellFont.row)
                .foregroundStyle(selected ? ramp.ink1 : ramp.ink2)
            Spacer(minLength: 8)
        }
        .modifier(SwitcherRowChrome(selected: selected, item: item, onHover: onHover, onActivate: onActivate))
        .lumiHint("switcher.action.\(a.rawValue)") { onActivate(item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var legend: some View {
        let ramp = theme.ramp
        let keys: [(String, String)] = model.inputFocused
            ? (model.filter.isEmpty
                ? [("⏎", L("books.keys.open")), ("j k ↑↓", L("books.keys.move")), ("Tab", L("books.keys.list")), ("g1–9", L("books.keys.book")), ("esc", L("books.keys.close"))]
                : [("⏎", L("books.keys.open")), ("↑↓", L("books.keys.move")), ("Tab", L("books.keys.list")), ("esc", L("books.keys.clear"))])
            : [("⏎ l", L("books.keys.open")), ("o", L("books.keys.beside")), ("j k", L("books.keys.move")), ("a", L("books.keys.new")), ("/", L("books.keys.filter")), ("q", L("books.keys.close"))]
        return HStack(spacing: 12) {
            ForEach(keys, id: \.0) { k, label in
                HStack(spacing: 4) {
                    Text(k).foregroundStyle(ramp.ink2)
                    Text(label).foregroundStyle(ramp.ink3)
                }
            }
            Spacer(minLength: 0)
            if !model.pending.isEmpty {
                Text(model.pending).foregroundStyle(theme.primary)
            }
        }
        .font(ShellFont.small)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 24)
    }
}

/// Row height, the selection wash with its leading bar, hover and click.
private struct SwitcherRowChrome: ViewModifier {
    let selected: Bool
    let item: BookSwitcher.Item
    let onHover: (BookSwitcher.Item) -> Void
    let onActivate: (BookSwitcher.Item) -> Void
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.selectionRow)
                        .overlay(alignment: .leading) {
                            Capsule().fill(theme.primary).frame(width: 2.5).padding(.vertical, 6)
                        }
                }
            }
            .contentShape(Rectangle())
            .onHover { if $0 { onHover(item) } }
            .onTapGesture { onActivate(item) }
    }
}

/// The dropdown's entrance: a short drop from under the chip (≤ 160 ms,
/// ease-out), instant under Reduce Motion.
public struct BookSwitcherDrop: ViewModifier {
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var shown = false

    public init() {}

    public func body(content: Content) -> some View {
        let p: Double = motion.allowed ? (shown ? 1 : 0) : 1
        content
            .offset(y: -6 * (1 - p))
            .scaleEffect(0.98 + 0.02 * p, anchor: .top)
            .opacity(p)
            .onAppear {
                guard motion.allowed else { return }
                withAnimation(.easeOut(duration: 0.14)) { shown = true }
            }
    }
}
