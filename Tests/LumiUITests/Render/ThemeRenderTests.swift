#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of the catalogue: a note and a flow board in themes
/// of every family, and the settings' theme list. PNGs only with
/// LUMI_RENDER_DIR; nothing opens a window.
@Suite("Theme renders (offscreen)", .serialized)
@MainActor
struct ThemeRenderTests {
    nonisolated static let sample = ["lumi-noite", "lumi-dia", "lumi-lamparina", "contraste-noite", "contraste-dia", "cores-seguras-noite",
                         "bi-dark", "nonbinary-light", "gruvbox-dark", "solarized-light", "nord", "github-light"]

    @Test("a note reads in themes of every family", arguments: sample)
    func note(id: String) throws {
        let t = try #require(LumiTheme.builtin(id))
        let v = VStack(spacing: 0) {
            PanesRenderTests.TopLine(crumbs: t.name)
            PanesRenderTests.reader(PanesRenderTests.plan + "\n\n" + PanesRenderTests.routing, title: "Q3 plan")
            PanesRenderTests.StatusLine(mode: "NORMAL", context: "Q3 plan.md")
        }
        try PanesRenderTests.render(v, size: CGSize(width: 760, height: 820), theme: t, name: "tema-nota-\(id)", settle: 0.4)
    }

    @Test("a flow board: chips, returns, types and bars", arguments: ["lumi-noite", "lumi-dia", "contraste-dia", "bi-dark", "nonbinary-light", "gruvbox-dark"])
    func board(id: String) async throws {
        let t = try #require(LumiTheme.builtin(id))
        let vm = try await P2FlowRenderTests.model()
        vm.click("Issues/LUMI-251.md")
        let h = P2FlowRenderTests.host(vm, theme: t)
        P2ProjectRenderTests.settle(h)
        try P2ProjectRenderTests.png(h, "tema-quadro-\(id)")
    }

    @Test("the theme list: every theme by family; a filter; none", arguments: ["lumi-noite", "lumi-dia"])
    func list(id: String) throws {
        let t = try #require(LumiTheme.builtin(id))
        for (slot, name) in [(ThemeInfo.Appearance.dark, "escuros"), (.light, "claros")] {
            let l = ThemeCatalog.all.filter { $0.appearance == slot }
            let v = ThemeListView(themes: l, current: ThemeCatalog.defaultID(slot), scrolls: false) { _ in }
            try PanesRenderTests.render(v, size: CGSize(width: 300, height: CGFloat(l.count * 28 + 4 * 32 + 60)), theme: t,
                                        name: "tema-lista-\(name)-\(id)", settle: 0.2)
        }
        for (q, n) in [("alto contraste", "filtro"), ("zzz", "vazio")] {
            let v = ThemeListView(themes: ThemeCatalog.all, current: "", query: q, scrolls: false) { _ in }
            try PanesRenderTests.render(v, size: CGSize(width: 300, height: 220), theme: t, name: "tema-lista-\(n)-\(id)", settle: 0.2)
        }
    }

    /// Every theme in one sheet: page, inks, tones and strong tones.
    @Test("all 73 side by side")
    func sheet() throws {
        struct Cell: View {
            let t: LumiTheme
            var body: some View {
                let k = t.tokens
                VStack(alignment: .leading, spacing: 5) {
                    HStack { ThemeSwatch(t.info); Text(t.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(k.text) }
                    HStack(spacing: 6) {
                        Text("ink1").foregroundStyle(k.ramp.ink1); Text("ink2").foregroundStyle(k.ramp.ink2)
                        Text("ink3").foregroundStyle(k.ramp.ink3); Text("ink4").foregroundStyle(k.ramp.ink4)
                    }.font(.system(size: 11))
                    HStack(spacing: 4) {
                        ForEach(ThemeTone.allCases, id: \.self) { x in
                            VStack(spacing: 3) {
                                Text("Aa").font(.system(size: 11)).foregroundStyle(k.toneText(x.rawValue))
                                RoundedRectangle(cornerRadius: 3).fill(k.toneIcon(x.rawValue)).frame(width: 20, height: 9)
                                RoundedRectangle(cornerRadius: 3).fill(k.toneSlot(x.rawValue + "-strong")).frame(width: 20, height: 9)
                            }
                        }
                    }
                }
                .padding(10).frame(width: 220, height: 104, alignment: .topLeading)
                .background(k.background)
            }
        }
        let cols = 7, all = LumiTheme.allCases
        let v = VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<(all.count + cols - 1) / cols, id: \.self) { r in
                HStack(spacing: 0) { ForEach(all[(r * cols)..<min(all.count, (r + 1) * cols)]) { Cell(t: $0) } }
            }
        }
        try PanesRenderTests.render(v, size: CGSize(width: 1540, height: 1144), theme: .defaultDark, name: "temas-todos", settle: 0.3)
    }
}
#endif
