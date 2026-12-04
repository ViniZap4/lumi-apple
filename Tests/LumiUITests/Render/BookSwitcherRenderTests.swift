#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of the book chip and the switcher dropdown (owner
/// 2026-12-04): dark and light, filtered, out of the input. PNGs only
/// with LUMI_RENDER_DIR.
@Suite("Book switcher renders (offscreen PNGs when LUMI_RENDER_DIR is set)", .serialized)
@MainActor
struct BookSwitcherRenderTests {
    typealias S = BookSwitcher

    static let groups: [S.Group] = [
        S.Group(id: "local", title: S.localTitle, isLocal: true, entries: [
            S.Entry(id: "ex", name: "Exemplos", number: 1),
            S.Entry(id: "casa", name: "Casa", number: 2),
        ]),
        S.Group(id: "ana@lumi.example", title: "ana@lumi.example", entries: [
            S.Entry(id: "time", name: "Time", number: 3, isOpen: true),
            S.Entry(id: "pesq", name: "Pesquisa e Ação", number: 4),
            S.Entry(id: "arq", name: "Arquivo morto de 2024", number: 5),
        ]),
        S.Group(id: "vini@casa.ts.net", title: "vini@casa.ts.net", entries: [
            S.Entry(id: "fin", name: "Finanças", number: 6),
        ]),
    ]

    static func rows(_ t: ThemeTokens) -> [String: BookSwitcherRowInfo] {
        [
            "ex": .init(isLocal: true, badge: nil, badgeColor: t.ramp.ink3, notes: "42 notas", when: "há 5 min"),
            "casa": .init(isLocal: true, badge: nil, badgeColor: t.ramp.ink3, notes: "7 notas", when: "há 3 dias"),
            "time": .init(isLocal: false, badge: "aberto", badgeColor: t.primary, notes: "318 notas", when: "agora"),
            "pesq": .init(isLocal: false, badge: "sincronizando", badgeColor: t.info, notes: "57 notas", when: "ontem"),
            "arq": .init(isLocal: false, badge: "offline", badgeColor: t.ramp.ink3, notes: nil, when: "12 nov"),
            "fin": .init(isLocal: false, badge: "entrar", badgeColor: t.warning, notes: "19 notas", when: ""),
        ]
    }

    /// The window's top band with the chip leading, and the dropdown
    /// under it when `model` is set.
    struct Scene: View {
        let model: S?
        let rows: [String: BookSwitcherRowInfo]
        let chipName: String?
        let chipAccount: String
        var chipOnly = false
        @Environment(\.theme) private var theme

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    HStack(spacing: 7) {
                        ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                                 Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { c in
                            Circle().fill(c).frame(width: 12, height: 12)
                        }
                    }
                    .padding(.trailing, 14)
                    BookChip(name: chipName, account: chipAccount, open: model != nil, action: {}) {
                        SyncPulseDot(color: .green.opacity(0.85), size: 7, syncing: false, pulse: 0)
                    }
                    Image(systemName: "sidebar.squares.left").font(.system(size: 13)).foregroundStyle(theme.textDim)
                        .padding(.horizontal, 4)
                    Text("Retrospectiva").font(ShellFont.chromeBold).foregroundStyle(theme.text)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                Rectangle().fill(theme.ramp.hairlineSoft).frame(height: 1)
                if chipOnly { Spacer(minLength: 0) } else {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Retrospectiva").font(.system(size: 26, weight: .bold)).foregroundStyle(theme.text)
                        ForEach(0..<6) { _ in
                            RoundedRectangle(cornerRadius: 3).fill(theme.textDim.opacity(0.18)).frame(height: 9)
                        }
                    }
                    .padding(48)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if let model {
                        BookSwitcherView(model: model, rows: rows, onHover: { _ in }, onActivate: { _ in })
                            .padding(.leading, 92)
                            .padding(.top, 4)
                            .modifier(BookSwitcherDrop())
                    }
                }
                }
            }
        }
    }

    func scene(_ theme: LumiTheme, model: S?, name: String? = "Time", account: String = "ana@lumi.example") -> some View {
        Scene(model: model, rows: Self.rows(theme.tokens), chipName: name, chipAccount: account, chipOnly: model == nil)
            .environment(\.lumiMotionPolicy, .reduced)
    }

    @Test("chip and dropdown, dark and light")
    func renders() throws {
        let size = CGSize(width: 760, height: 560)
        for (theme, tag) in [(LumiTheme.tokyoNight, "dark"), (LumiTheme.defaultLight, "light")] {
            try PanesRenderTests.render(scene(theme, model: nil), size: CGSize(width: 520, height: 39), theme: theme,
                                        name: "switcher-chip-\(tag)")
            try PanesRenderTests.render(scene(theme, model: nil, name: "Exemplos", account: "este aparelho"),
                                        size: CGSize(width: 520, height: 39), theme: theme, name: "switcher-chip-local-\(tag)")
            try PanesRenderTests.render(scene(theme, model: nil, name: nil, account: ""),
                                        size: CGSize(width: 520, height: 39), theme: theme, name: "switcher-chip-none-\(tag)")
            let open = S(groups: Self.groups, openBookID: "time")
            try PanesRenderTests.render(scene(theme, model: open), size: size, theme: theme, name: "switcher-open-\(tag)")
            var filtered = open
            for c in "acao" { _ = filtered.press(.char(String(c))) }
            try PanesRenderTests.render(scene(theme, model: filtered), size: size, theme: theme, name: "switcher-filter-\(tag)")
            var list = open
            _ = list.press(.char("p"))
            _ = list.press(.tab)
            _ = list.press(.char("G"))
            try PanesRenderTests.render(scene(theme, model: list), size: size, theme: theme, name: "switcher-list-\(tag)")
        }
        var s = S(groups: Self.groups, openBookID: "time")
        for c in "acao" { _ = s.press(.char(String(c))) }
        #expect(s.items.first == .book("pesq"))
    }
}
#endif
