#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Folder styles (SPEC-CORES-TIPOS §7): an explorer column with styled
/// folders, the `s` picker open under a row (live preview) and the
/// styled crumbs render offscreen into `LUMI_RENDER_DIR` (ct3-mac-*.png).
@Suite("Folder style renders", .serialized)
@MainActor
struct FolderStyleRenderTests {
    static let stored: [KindStyle.FolderEntry] = [
        .init(path: "Projetos", tone: "primary", icon: "folder.star"),
        .init(path: "Arquivo", icon: "folder.archive"),
        .init(path: "Diário", tone: "info", inherit: false),
        .init(path: "Pessoas", tone: "accent", icon: "folder.people"),
    ]

    func render<V: View>(_ view: V, theme: LumiTheme, size: CGSize, name: String) throws {
        let root = view
            .environment(\.theme, theme.tokens)
            .environment(\.lumiMotion, false)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.tokens.background)
        let r = ImageRenderer(content: root)
        r.scale = 2
        let image = try #require(r.nsImage)
        #expect(image.size.width == size.width)
        if let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("ct3-mac-\(name)-\(theme.tokens.isDark ? "dark" : "light").png")
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        }
    }

    @Test("explorer with styled folders and the picker open", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func explorer(theme: LumiTheme) throws {
        var pick = FolderStylePick(path: "Projetos/Web", folders: Self.stored)
        _ = pick.key("l"); _ = pick.key("l"); _ = pick.key("l"); _ = pick.key("l")
        _ = pick.key("j"); _ = pick.key("l"); _ = pick.key("l"); _ = pick.key("l"); _ = pick.key("l"); _ = pick.key("l")
        let live = pick.list
        let rows: [(String, Bool)] = [("Arquivo", true), ("Diário", true), ("Diário/2026", true), ("Pessoas", true),
                                      ("Projetos", true), ("Projetos/Web", true), ("Projetos/Mac", true), ("Rascunhos", true),
                                      ("Ideia.md", false)]
        let view = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                let k = KindStyle.kindOf(path: r.0, isDir: r.1, book: KindStyle.Book(folders: live))
                ExplorerRowLabel(name: (r.0 as NSString).lastPathComponent, isFolder: r.1, count: r.1 ? 4 : 0,
                                 isCursor: i == 5, active: true, isOpen: false, hidden: false,
                                 icon: k.lumiIcon.symbolName, tone: k.tone)
                if r.0 == pick.path {
                    FolderStylePickerView(pick: pick, readOnly: false)
                }
            }
        }
        .padding(8)
        try render(view, theme: theme, size: CGSize(width: 460, height: 440), name: "explorer")
    }

    @Test("read-only picker and crumbs", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func readOnly(theme: LumiTheme) throws {
        let pick = FolderStylePick(path: "Diário", folders: Self.stored)
        func crumbs(_ dir: String) -> [FolderCrumbsView.Crumb] {
            let segs = dir.split(separator: "/").map(String.init)
            return segs.indices.map { i in
                let s = FolderStyles.crumb(segs[0...i].joined(separator: "/"), Self.stored)
                return .init(name: segs[i], icon: s.flatMap { LumiIcon(rawValue: $0.icon) }, tone: s?.tone ?? "muted")
            }
        }
        let view = VStack(alignment: .leading, spacing: 12) {
            FolderCrumbsView(crumbs("Projetos/Web/Notas"))
            FolderCrumbsView(crumbs("Diário/2026"))
            FolderCrumbsView(crumbs("Rascunhos/Velhos"))
            FolderStylePickerView(pick: pick, readOnly: true)
        }
        .padding(10)
        try render(view, theme: theme, size: CGSize(width: 460, height: 230), name: "crumbs")
    }

    @Test("tone names cover every pick tone")
    func names() {
        for t in FolderStyles.pickTones { #expect(!FolderStylePickerView.toneName(t).hasPrefix("folderstyle.")) }
        #expect(FolderStylePickerView.toneName("danger-strong") == "Perigo forte")
        #expect(FolderStylePickerView.toneName("3") == "Paleta 3")
    }
}
#endif
