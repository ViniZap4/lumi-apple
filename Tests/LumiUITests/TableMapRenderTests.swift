#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// #13 "essa tabela está meio estranha": a two-column table whose left
/// cells (short wikilinks) and right cells (wrapping prose) must share
/// row borders, and whose measured height must hold every row (no
/// header clipped at the top). Offscreen; PNGs in `LUMI_RENDER_DIR`.
@Suite("Table map (offscreen)", .serialized)
@MainActor
struct TableMapRenderTests {
    static let note = """
    | Nota | O que mostra |
    |:--|:--|
    | [[Texto e citações]] | títulos, ênfase, citações, callouts, toggles, tarefas, tabelas, código, matemática |
    | [[Alinhamento e mídia]] | tamanho e alinhamento de embeds, vídeo, alinhamento de tabela |
    | [[Blocos reutilizáveis]] | seções e blocos `^id` feitos para serem reaproveitados |
    | [[Usando componentes]] | transclusão `![[nota#Título]]`, `![[nota#^id]]`, `![[#Título]]` |
    | [[Quadro do projeto]] | kanban (Obsidian Kanban) |
    | [[Mapa.canvas]] | canvas (JSON Canvas) |
    """

    static func render(editable: Bool, width: CGFloat, theme: LumiTheme) throws -> (NSHostingView<MarkdownAttachmentContent>, CGFloat, CGFloat) {
        let src = MarkdownParser.preprocessWikilinks(note)
        guard case let .table(table)? = MarkdownParser.parse(src).blocks.first(where: { if case .table = $0 { return true }; return false }) else {
            throw CancellationError()
        }
        let host = TableGridHost()
        host.text = { note }
        host.canEdit = { editable }
        var reported: CGFloat = 0
        let env = MarkdownHostedEnvironment(style: MarkdownRenderStyle(theme: theme.tokens, scale: 1.15), linkAction: .systemDefault,
                                            vaultRoot: nil, embedDepth: 0, tableHost: editable ? host : nil)
        let content = MarkdownAttachmentContent(payload: .table(table), width: width, environment: env,
                                                tableAnchor: .ordinal(0)) { reported = $0 }
        let h = NSHostingView(rootView: content)
        h.frame = NSRect(x: 0, y: 0, width: width, height: 40)
        let measured = h.fittingSize.height
        h.frame.size.height = measured
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        h.layoutSubtreeIfNeeded()
        return (h, measured, reported)
    }

    static func png(_ v: NSView, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] else { return }
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    @Test("rows share borders and the measured height holds the whole table", arguments: [true, false])
    func map(editable: Bool) throws {
        let (h, measured, reported) = try Self.render(editable: editable, width: 780, theme: .tokyoNight)
        try Self.png(h, "mac-table-map-\(editable ? "grid" : "static")")
        // The content's own reported height equals the measurement the
        // overlay uses: nothing clipped, no scroll inside the box.
        #expect(abs(measured - reported) < 1.5, "measured \(measured) reported \(reported)")
        // Narrow column: wraps more, still consistent.
        let (n, nm, nr) = try Self.render(editable: editable, width: 420, theme: .tokyoDay)
        try Self.png(n, "mac-table-map-\(editable ? "grid" : "static")-narrow")
        #expect(abs(nm - nr) < 1.5, "narrow measured \(nm) reported \(nr)")
    }
}
#endif
