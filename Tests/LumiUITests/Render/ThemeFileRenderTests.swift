#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
@testable import LumiKit
@testable import LumiUI

/// Offscreen renders of the person's themes: in the list, and before one is
/// added. PNGs only with LUMI_RENDER_DIR.
@Suite("Themes by file (render)", .serialized)
@MainActor
struct ThemeFileRenderTests {
    static func text(_ name: String, id: String, bg: String = "#101418", fg: String = "#e8ecf0", extra: String = "") -> String {
        "lumi-theme: 1\nid: \(id)\nname: \(name)\nauthor: \"Ana\"\ncolors:\n  background: \"\(bg)\"\n  text: \"\(fg)\"\n  primary: \"#5f87ff\"\n" + extra
    }

    /// A folder with a good file, one that replaces a built-in, one with a
    /// repeated id and a broken one.
    static func library() async throws -> (ThemeLibrary, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-themes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (f, t) in [("a-mar.yaml", text("Mar aberto", id: "mar")), ("b-mar.yaml", text("Mar fechado", id: "mar")),
                       ("nord.yaml", text("Nord da Ana", id: "nord")), ("quebrado.yaml", text("X", id: "x", bg: "azul")),
                       ("dia.yaml", text("Praia", id: "praia", bg: "#fdf6e3", fg: "#20303a"))] {
            try Data(t.utf8).write(to: dir.appendingPathComponent(f))
        }
        let l = ThemeLibrary(folder: ThemeFolder(dir))
        l.start()
        await l.settle()
        return (l, dir)
    }

    @Test("the list with the person's files", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func list(theme: LumiTheme) async throws {
        let (l, dir) = try await Self.library()
        defer { try? FileManager.default.removeItem(at: dir) }
        try L10n.$override.withValue(.ptBR) {
            let themes = Array(l.themes.filter { $0.appearance == .dark }.prefix(9))
            let v = ThemeListView(themes: themes, current: "mar", files: l.entries, names: l.names, scrolls: false, onAdd: {}) { _ in }
            try PanesRenderTests.render(v, size: CGSize(width: 300, height: 560), theme: theme, name: "tema-arquivos-lista-\(theme.tokens.isDark ? "escuro" : "claro")", settle: 0.2)
        }
    }

    @Test("before adding: a file of another tool, one with corrections, one that cannot be used", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func add(theme: LumiTheme) throws {
        var base = "scheme: \"Praia\"\nauthor: \"Ana\"\n"
        for (i, c) in ["101418", "181c20", "202428", "606870", "808890", "e8ecf0", "f0f4f8", "ffffff", "ff5f5f", "ffaf5f", "ffd75f", "87d787", "5fd7d7",
                       "5fafff", "d787ff", "af875f"].enumerated() { base += "base0\(String(i, radix: 16).uppercased()): \"\(c)\"\n" }
        let faint = Self.text("Neblina", id: "nord", extra: "  muted: \"#20262c\"\n  success: \"#1c2420\"\n  brilho: \"#ffffff\"\n")
        try L10n.$override.withValue(.ptBR) {
            for (name, file, text, h) in [("importado", "praia-noturna.yaml", base, 420), ("corrigido", "neblina.yaml", faint, 400),
                                          ("recusado", "foto.yaml", "oi", 170)] as [(String, String, String, CGFloat)] {
                let d = ThemeDraft.read(Data(text.utf8), filename: file, .ptBR)
                #expect(d.themes.isEmpty == (name == "recusado"))
                let ids = ThemeLibrary(folder: ThemeFolder(URL(fileURLWithPath: "/nada/temas"))).ids(for: d, named: [])
                let v = ThemeAddView(draft: d, ids: ids, scrolls: false, showsSources: true, onAdd: {}, onCancel: {})
                try PanesRenderTests.render(v, size: CGSize(width: 440, height: h), theme: theme, name: "tema-adicionar-\(name)-\(theme.tokens.isDark ? "escuro" : "claro")", settle: 0.2)
            }
        }
    }

    @Test("the theme in use follows the person's file")
    func center() async throws {
        let (l, dir) = try await Self.library()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = ThemeCenter(library: l)
        #expect(c.theme(ThemeChoice(mode: .dark, dark: "mar")).name == "Mar fechado")
        #expect(c.theme(ThemeChoice(mode: .light, light: "praia")).tokens.isDark == false)
        #expect(c.theme(ThemeChoice(mode: .dark, dark: "nord")).info.isPersonal)
        #expect(c.picked(ThemeChoice(dark: "x"), .dark).missing == "x")
        #expect(ThemeCenter(library: ThemeLibrary(folder: ThemeFolder(dir))).theme(ThemeChoice(mode: .dark, dark: "nord")).info.isPersonal == false)
    }
}
#endif
