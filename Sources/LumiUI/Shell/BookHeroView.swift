import SwiftUI
import LumiKit

// HOME2 (owner 2026-12-03, screenshot of the old per-book home): the
// per-book home is gone as a destination, but its look stays where the
// owner liked it: the books level (`gb`) and Início's Livros section put
// the focused book on the left in a large title (name, sync state · note
// count, account) and a dense, monospace list on the right (name ·
// badge · relative time) with the highlighted row. pt-BR throughout.

/// The focused book, as the left column shows it.
public struct BookHeroInfo: Equatable {
    public let name: String
    /// pt-BR 7-state label ("atualizado", "neste Mac", …).
    public let statusLabel: String
    public let statusColor: Color
    public let syncing: Bool
    /// "8 notas" (nil: not known yet).
    public let notes: String?
    /// "ana@lumi.example" or "este Mac · ~/Notas".
    public let account: String
    public init(name: String, statusLabel: String, statusColor: Color, syncing: Bool, notes: String?, account: String) {
        self.name = name
        self.statusLabel = statusLabel
        self.statusColor = statusColor
        self.syncing = syncing
        self.notes = notes
        self.account = account
    }
}

/// Large title column for one book, with key hints underneath.
public struct BookHeroView: View {
    let info: BookHeroInfo
    let hints: [(String, String)]
    let titleSize: CGFloat
    @Environment(\.theme) private var theme

    public init(_ info: BookHeroInfo, hints: [(String, String)], titleSize: CGFloat = LumiType.xxxl) {
        self.info = info
        self.hints = hints
        self.titleSize = titleSize
    }

    public var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 10) {
            Text(info.name)
                .font(.system(size: titleSize, weight: .bold))
                .tracking(LumiType.trackingTight * titleSize)
                .foregroundStyle(LinearGradient(colors: [ramp.ink1, ramp.accentInk], startPoint: .leading, endPoint: .trailing))
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            HStack(spacing: 7) {
                SyncPulseDot(color: info.statusColor, size: 7, syncing: info.syncing, pulse: 0)
                Text(info.statusLabel)
                if let notes = info.notes {
                    Text("·").opacity(0.5)
                    Text(notes)
                }
            }
            .font(ShellFont.chrome)
            .foregroundStyle(ramp.ink3)
            Text(info.account)
                .font(ShellFont.small)
                .foregroundStyle(ramp.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
            if !hints.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(hints.enumerated()), id: \.offset) { _, h in
                        HStack(spacing: 6) {
                            KeyCap(h.0)
                            Text(h.1).font(ShellFont.small).foregroundStyle(theme.textDim)
                        }
                    }
                }
                .padding(.top, 14)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One row of the dense list: icon · name · badge · relative time.
public struct DenseBookRow: View {
    let name: String
    let badge: String
    let when: String
    let symbol: String
    let selected: Bool
    let isOpen: Bool
    let key: String?
    let account: String
    /// The access level word (§2.2; "" = full access) and the seal.
    let access: String
    let sealed: Bool
    @Environment(\.theme) private var theme

    public init(name: String, badge: String, when: String, symbol: String = "book.closed", selected: Bool,
                isOpen: Bool = false, key: String? = nil, account: String = "", access: String = "", sealed: Bool = false) {
        self.access = access
        self.sealed = sealed
        self.account = account
        self.name = name
        self.badge = badge
        self.when = when
        self.symbol = symbol
        self.selected = selected
        self.isOpen = isOpen
        self.key = key
    }

    public var body: some View {
        let ramp = theme.ramp
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(selected || isOpen ? theme.primary : ramp.ink3)
                .frame(width: 14)
            Text(name)
                .font(isOpen ? ShellFont.rowBold : ShellFont.row)
                .foregroundStyle(ramp.ink1)
                .lineLimit(1)
            if isOpen {
                Text(L("books.hero.open")).font(ShellFont.small).foregroundStyle(theme.primary)
            }
            if sealed {
                // The read-only seal (SPEC-PARTE2 §2.2): one glyph everywhere.
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(ramp.ink3)
                    .accessibilityLabel(L("home.access.seal"))
            }
            Spacer(minLength: 12)
            if !access.isEmpty { Text(access).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1) }
            if !account.isEmpty { Text(account).font(ShellFont.small).foregroundStyle(ramp.ink4).lineLimit(1) }
            if !badge.isEmpty { Text(badge).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1) }
            Text(when).font(ShellFont.small).foregroundStyle(ramp.ink3)
                .frame(width: 76, alignment: .trailing)
            if let key {
                Text(key).font(ShellFont.small).foregroundStyle(ramp.ink4).frame(width: 20, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? theme.selectionRow : ramp.surface1.opacity(0.0001)))
        .contentShape(Rectangle())
    }
}

/// The "/ filtro" line Início and the books level show while filtering.
public struct FilterLine: View {
    let query: String
    let typing: Bool
    let matches: Int
    @Environment(\.theme) private var theme

    public init(query: String, typing: Bool, matches: Int) {
        self.query = query
        self.typing = typing
        self.matches = matches
    }

    public var body: some View {
        let ramp = theme.ramp
        HStack(spacing: 6) {
            Text("/").foregroundStyle(theme.primary)
            Text(query.isEmpty && typing ? "" : query).foregroundStyle(ramp.ink1)
            if typing { Rectangle().fill(theme.primary).frame(width: 1.5, height: 14) }
            Spacer(minLength: 8)
            Text(matches == 0 ? L("books.filter.results_zero") : L("books.filter.results", matches)).foregroundStyle(ramp.ink3)
            Text(typing ? L("books.filter.typing_hint") : L("books.filter.next_hint")).foregroundStyle(ramp.ink4)
        }
        .font(ShellFont.chrome)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(typing ? ramp.accentLine : ramp.hairlineSoft, lineWidth: 0.5))
        .accessibilityLabel(L("books.filter.a11y", query))
    }
}

/// What the quiet backdrop says about the book (SPEC-PARTE2 §2 HOME2:
/// its name, sync dot and note count, and the ways out).
public struct BookBackdropInfo: Equatable {
    public let name: String
    /// pt-BR 7-state label ("atualizado", "neste Mac", …).
    public let statusLabel: String
    public let statusColor: Color?
    public let syncing: Bool
    /// Notes in the book (nil: not known yet).
    public let notes: Int?
    /// A server book's note list is still loading.
    public let loading: Bool
    /// The remote-change ripple of the sync dot.
    public let pulse: Int

    public init(name: String, statusLabel: String = "", statusColor: Color? = nil, syncing: Bool = false,
                notes: Int? = nil, loading: Bool = false, pulse: Int = 0) {
        self.name = name
        self.statusLabel = statusLabel
        self.statusColor = statusColor
        self.syncing = syncing
        self.notes = notes
        self.loading = loading
        self.pulse = pulse
    }

    /// The book is known to have no notes (and is not loading).
    public var isEmptyBook: Bool { !loading && notes == 0 }
}

/// A book with no note open (HOME2): never blank. The book's light, its
/// name, sync dot · note count, and one line of ways out (each a button);
/// an empty book says so. The floating explorer normally floats over it
/// (the book's list); this is what stays when it is closed on purpose.
public struct BookBackdropView: View {
    /// What a way out does (the host wires it).
    public enum Way: String, CaseIterable, Sendable {
        case explorer, inicio, books, create, palette, help, search
    }

    let info: BookBackdropInfo
    let onWay: ((Way) -> Void)?
    @Environment(\.theme) private var theme

    public init(_ info: BookBackdropInfo, onWay: ((Way) -> Void)? = nil) {
        self.info = info
        self.onWay = onWay
    }

    public init(name: String) { self.init(BookBackdropInfo(name: name)) }

    /// Keys and labels of the ways out, in order (spec order). An empty
    /// book's `a` has its own line above.
    public static var inicioWays: [(Way, String, String)] {
        [
            (.explorer, "-", L("books.ways.explorer")), (.books, "gb", L("books.ways.books")), (.palette, "␣", L("books.keys.commands")),
            (.search, "/", L("books.ways.search")), (.help, "?", L("books.keys.shortcuts")),
        ]
    }

    public static var ways: [(Way, String, String)] {
        [
            (.explorer, "-", L("books.ways.explorer")), (.inicio, "Esc", L("books.ways.home")), (.books, "gb", L("books.ways.books")),
            (.palette, "␣", L("books.keys.commands")), (.help, "?", L("books.keys.shortcuts")),
        ]
    }

    public var body: some View {
        let ramp = theme.ramp
        ZStack(alignment: .leading) {
            LivingGradient()
            VStack(alignment: .leading, spacing: 12) {
                Text(info.name)
                    .font(.system(size: LumiType.xxxl, weight: .bold))
                    .tracking(LumiType.trackingTight * LumiType.xxxl)
                    .foregroundStyle(LinearGradient(colors: [ramp.ink1, ramp.accentInk], startPoint: .leading, endPoint: .trailing))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .lumiEnter(.rise, spring: .gentle, trigger: info.name)
                statusLine
                    .lumiEnter(.rise, spring: .gentle, delay: 0.04, trigger: info.name)
                if info.isEmptyBook {
                    Button { onWay?(.create) } label: {
                        HStack(spacing: 6) {
                            Text(L("books.hero.empty_lead")).foregroundStyle(ramp.ink3)
                            KeyCap("a")
                            Text(L("books.hero.empty_tail")).foregroundStyle(ramp.ink2)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(onWay == nil)
                    .font(ShellFont.chrome)
                    .lumiEnter(.rise, spring: .gentle, delay: 0.06, trigger: info.name)
                }
                waysLine
                    .padding(.top, 10)
                    .lumiEnter(.rise, spring: .gentle, delay: 0.08, trigger: info.name)
            }
            .padding(.horizontal, 56)
            .padding(.bottom, 40)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("books.hero.a11y", info.name))
    }

    @ViewBuilder
    private var statusLine: some View {
        let ramp = theme.ramp
        HStack(spacing: 7) {
            if let color = info.statusColor {
                SyncPulseDot(color: color, size: 7, syncing: info.syncing || info.loading, pulse: info.pulse)
            }
            if !info.statusLabel.isEmpty { Text(info.statusLabel) }
            if info.loading {
                if !info.statusLabel.isEmpty { Text("·").opacity(0.5) }
                Text(L("books.hero.loading")).lumiBreathing(low: 0.45, period: 1.6, active: true)
            } else if let n = info.notes, n > 0 {
                if !info.statusLabel.isEmpty { Text("·").opacity(0.5) }
                Text(BooksShelf.notes(n))
            }
        }
        .font(ShellFont.chrome)
        .foregroundStyle(ramp.ink3)
    }

    private var waysLine: some View { WaysOutLine(ways: Self.ways, onWay: onWay) }
}

/// The one line of ways out, shared by the book backdrop and Início
/// (SPEC-PARTE2 §2.1 HOME3): a key cap and a label per way, each a button.
public struct WaysOutLine: View {
    let ways: [(BookBackdropView.Way, String, String)]
    let onWay: ((BookBackdropView.Way) -> Void)?
    @Environment(\.theme) private var theme

    public init(ways: [(BookBackdropView.Way, String, String)], onWay: ((BookBackdropView.Way) -> Void)? = nil) {
        self.ways = ways
        self.onWay = onWay
    }

    public var body: some View {
        HStack(spacing: 14) {
            ForEach(ways, id: \.0) { way, key, label in
                Button { onWay?(way) } label: {
                    HStack(spacing: 5) {
                        KeyCap(key)
                        Text(label)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onWay == nil)
                .accessibilityLabel(Text(verbatim: "\(label) (\(key))"))
            }
        }
        .font(ShellFont.small)
        .foregroundStyle(theme.ramp.ink3)
    }
}
