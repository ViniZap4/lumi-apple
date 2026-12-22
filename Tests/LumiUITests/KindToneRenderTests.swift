#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Kind tones (SPEC-CORES-TIPOS §2, §6, §9): every tone resolves through
/// the theme, icons hold 3:1 on the background in every theme, and
/// `success` is the theme's success slot, not primary (C3). An explorer
/// column renders offscreen into `LUMI_RENDER_DIR`.
@Suite("Kind tones", .serialized)
@MainActor
struct KindToneRenderTests {
    static let tones = KindStyle.tones + ["danger-strong", "1", "2", "3", "4", "5", "6"]

    @Test("icon tones hold 3:1 on the background in every theme")
    func contrast() {
        for theme in LumiTheme.allCases {
            let t = theme.tokens
            let bg = RGB.of(t.background)
            for tone in Self.tones where tone != "ink" {
                let c = RGB.of(t.toneIcon(tone))
                #expect(OKLab.contrast(c, bg) >= 2.95, "\(t.name) \(tone)")
            }
        }
    }

    @Test("success is the theme's success slot, never a fallback (C3)")
    func success() {
        for theme in LumiTheme.allCases {
            let t = theme.tokens
            #expect(t.toneSlot("success") == t.success)
            #expect(TaskStatusLook.color("success", theme: t) == t.success)
            // Aro and Everforest are green themes: there the slot equals primary.
            #expect(t.success == Color(theme.info.colors[.success]), "\(t.name)")
        }
    }

    @Test("an explorer column with toned kind icons renders", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func explorer(theme: LumiTheme) throws {
        let book = KindStyle.Book(dailyFolder: "Diário", issueTypes: P2Registry.defaultTypes + [P2Type(id: "hotfix", name: "Hotfix", level: 2)])
        let rows: [(String, Bool, KindStyle.Meta?)] = [
            ("Projetos", true, nil), ("Diário", true, nil),
            ("Ideia.md", false, nil), ("Diário/2026-12-10.md", false, nil), ("Modelos/Reunião.md", false, nil),
            ("Web.md", false, .init(lumi: "project")), ("Visão geral.md", false, .init(lumi: "project", scope: "all")),
            ("LUMI-12 Login quebra.md", false, .init(lumi: "issue", type: "bug")),
            ("LUMI-13 Hotfix.md", false, .init(lumi: "issue", type: "hotfix")),
            ("LUMI-14 Busca.md", false, .init(lumi: "issue", type: "feature")),
            ("LUMI-15 Spike.md", false, .init(lumi: "issue", type: "spike")),
            ("2026-12.md", false, .init(lumi: "cycle")), ("v1.md", false, .init(lumi: "release")),
            ("Casa.md", false, .init(kanbanPlugin: "board")), ("Arquitetura.canvas", false, nil),
            ("foto.png", false, nil), ("manual.pdf", false, nil),
        ]
        let view = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                let k = KindStyle.kindOf(path: r.0, isDir: r.1, meta: r.2, book: book)
                ExplorerRowLabel(name: (r.0 as NSString).lastPathComponent, isFolder: r.1, count: r.1 ? 3 : 0,
                                 isCursor: i == 7, active: true, isOpen: false, hidden: false,
                                 icon: r.1 ? nil : k.lumiIcon.symbolName, tone: k.tone)
            }
        }
        .padding(8)
        let size = CGSize(width: 300, height: 500)
        let root = view
            .environment(\.theme, theme.tokens)
            .environment(\.lumiMotion, false)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(theme.tokens.background)
        let r = ImageRenderer(content: root)
        r.scale = 2
        let image = try #require(r.nsImage)
        #expect(image.size.width == size.width)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("ct2-explorer-\(theme.tokens.isDark ? "dark" : "light").png")
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        }
    }

    /// LUMI-273: a bound book's explorer before the server sends `meta`:
    /// the kinds come from the projects index, fetched frontmatter and a
    /// board body (the app's learned sources), never from a file read.
    @Test("a bound book's explorer learns kinds without meta", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func boundExplorer(theme: LumiTheme) throws {
        let p2 = P2Loader.synthesize(
            rows: [.obj(["path": .str("Issues/LUMI-271 Painel.md"), "key": .str("LUMI-271"), "title": .str("Painel"), "type": .str("feature"),
                         "status": .str("doing")]),
                   .obj(["path": .str("Issues/LUMI-273 Ícones.md"), "key": .str("LUMI-273"), "title": .str("Ícones"), "type": .str("bug"),
                         "status": .str("todo")])],
            projects: [.obj(["path": .str("Meus testes.md"), "title": .str("Meus testes"), "overview": .bool(true)]),
                       .obj(["path": .str("Projetos/lumi-mac.md"), "title": .str("lumi-mac")])],
            config: P2Config(), today: "2026-12-10", me: "")
        let board = "## A fazer\n\n- [ ] um\n\n%% kanban:settings\n```\n{\"kanban-plugin\":\"board\"}\n```\n%%\n"
        let list: [(path: String, meta: KindStyle.Meta?)] = [
            ("Meus testes.md", nil), ("Kanban de exemplo.md", nil), ("Projetos/lumi-mac.md", nil),
            ("Issues/LUMI-271 Painel.md", nil), ("Issues/LUMI-273 Ícones.md", nil), ("Ciclo 2026-12.md", nil), ("Ideias.md", nil),
        ]
        let fm = KindLearning.meta(frontmatter: .object(["lumi": .string("cycle")]))
        let idx = KindLearning.merge(list: list, learned: [KindLearning.metas(book: p2), ["Ciclo 2026-12.md": fm!],
                                                           ["Kanban de exemplo.md": KindLearning.meta(text: board)!]])
        #expect(KindStyle.kindOf(path: "Meus testes.md", meta: idx["Meus testes.md"]).lumiIcon == .projectOverview)
        #expect(KindStyle.kindOf(path: "Kanban de exemplo.md", meta: idx["Kanban de exemplo.md"]).lumiIcon == .board)
        let view = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, r in
                let k = KindStyle.kindOf(path: r.path, meta: idx[r.path])
                ExplorerRowLabel(name: (r.path as NSString).lastPathComponent, isFolder: false, count: 0,
                                 isCursor: i == 1, active: true, isOpen: false, hidden: false,
                                 icon: k.lumiIcon.symbolName, tone: k.tone)
            }
        }
        .padding(8)
        let size = CGSize(width: 300, height: 260)
        let root = view
            .environment(\.theme, theme.tokens)
            .environment(\.lumiMotion, false)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(theme.tokens.background)
        let r = ImageRenderer(content: root)
        r.scale = 2
        let image = try #require(r.nsImage)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("fb-explorer-bound-\(theme.tokens.isDark ? "dark" : "light").png")
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
#endif
