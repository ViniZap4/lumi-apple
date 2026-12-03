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
    @Environment(\.theme) private var theme

    public init(name: String, badge: String, when: String, symbol: String = "book.closed", selected: Bool,
                isOpen: Bool = false, key: String? = nil) {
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
                Text("aberto").font(ShellFont.small).foregroundStyle(theme.primary)
            }
            Spacer(minLength: 12)
            Text(badge).font(ShellFont.small).foregroundStyle(ramp.ink3).lineLimit(1)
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
            Text(matches == 1 ? "1 resultado" : "\(matches) resultados").foregroundStyle(ramp.ink3)
            Text(typing ? "⏎ aplicar · Esc limpar" : "n N próximo · Esc limpar").foregroundStyle(ramp.ink4)
        }
        .font(ShellFont.chrome)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(typing ? ramp.accentLine : ramp.hairlineSoft, lineWidth: 0.5))
        .accessibilityLabel("Filtro: \(query)")
    }
}

/// A book with no note open (HOME2): quiet — the book's light behind the
/// floating explorer and one faint line. No list: recents are on Início.
public struct BookBackdropView: View {
    let name: String
    @Environment(\.theme) private var theme

    public init(name: String) { self.name = name }

    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            LivingGradient()
            HStack(spacing: 8) {
                Text(name).font(ShellFont.chromeBold).foregroundStyle(theme.ramp.ink3)
                Text("·").foregroundStyle(theme.ramp.ink4)
                KeyCap("-")
                Text("explorador")
                KeyCap("Esc")
                Text("início")
                KeyCap("␣")
                Text("comandos")
            }
            .font(ShellFont.small)
            .foregroundStyle(theme.ramp.ink4)
            .padding(.horizontal, 28)
            .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name): sem nota aberta")
    }
}
