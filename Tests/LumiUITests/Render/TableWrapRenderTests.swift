#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// A table whose last row wraps inline-code cells (owner report
/// 2026-12-03, "Agenda e datas"): the box must be as tall as its drawn
/// rows, so the next paragraph never overlaps the last row — in the
/// reader, the split preview and Live, at several widths.
@Suite("Table with wrapping code cells (offscreen)", .serialized)
@MainActor
struct TableWrapRenderTests {
    static let note = """
    ## Todos os formatos de data

    | Escrito | Significa | De onde vem |
    |:--|:--|:--|
    | `📅 2026-12-10` | prazo | Tasks |
    | `➕` `✅` `❌` + data | criada / concluída / cancelada | Tasks |
    | `🔺` `⏫` `🔼` `🔽` `⏬` | prioridade | Tasks |
    | `[due:: 2026-12-10]`, `due:: 2026-12-10` no fim da linha | prazo (e `scheduled`, `start`, `remind`…) | Dataview |
    | `(@2026-12-10 09:00)` | lembrete (sem hora = 09:00) | Reminder |
    | frontmatter `due`, `scheduled`, `start`, `end`, `date`, `remind`, `recurrence` | datas da nota inteira | lumi |

    Ao escrever, o lumi usa uma forma canônica por lugar (emoji nas notas, `@{}` nos cartões) e **mantém a forma** de um token que já existe.
    """

    static func table() throws -> MarkdownTable {
        for b in MarkdownParser.parse(note).blocks { if case let .table(t) = b { return t } }
        throw CancellationError()
    }

    static func natural(_ t: MarkdownTable, width: CGFloat, theme: LumiTheme) -> CGFloat {
        let env = MarkdownHostedEnvironment(style: MarkdownRenderStyle(theme: theme.tokens, tasksInteractive: true), linkAction: .systemDefault,
                                            vaultRoot: nil, embedDepth: 0)
        let h = NSHostingView(rootView: MarkdownAttachmentContent(payload: .table(t), width: width, environment: env) { _ in })
        return ceil(h.fittingSize.height)
    }

    /// Every table slot in a reader equals the table's natural height at
    /// that slot's width.
    static func checkSlots(_ c: MarkdownDocumentController, theme: LumiTheme, _ label: String) throws {
        let tlm = try #require(c.textView.textLayoutManager)
        // The overlay's coalesced invalidation is a main-queue block, which
        // cannot run while this test (itself on the main queue) waits: do
        // its work here.
        tlm.invalidateLayout(for: tlm.documentRange)
        tlm.ensureLayout(for: tlm.documentRange)
        c.overlays.layout()
        let t = try table()
        var n = 0
        for (a, r) in markdownAttachments(in: tlm, rect: CGRect(x: 0, y: 0, width: 4000, height: 4000)) {
            guard case .table = a.payload else { continue }
            n += 1
            let want = natural(t, width: r.width, theme: theme)
            #expect(abs(r.height - want) <= 2, "\(label): slot \(r.height) natural \(want) at width \(r.width)")
        }
        #expect(n == 1)
    }

    @Test("reader slots match the natural height; one shared attachment at two widths (reader + split preview)")
    func sharedAttachmentTwoWidths() throws {
        MarkdownFragmentCache.shared.removeAll()
        let theme = LumiTheme.tokyoNight
        // Wide first (short table), then narrow (tall), then the wide one
        // re-laid out: each view keeps its own slot.
        let wide = ParityRenderTests.readerView(Self.note, theme: theme, size: NSSize(width: 1000, height: 900), title: "", tags: [])
        let narrow = ParityRenderTests.readerView(Self.note, theme: theme, size: NSSize(width: 480, height: 900), title: "", tags: [])
        wide.overlays.layout()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        try Self.checkSlots(narrow, theme: theme, "narrow")
        try Self.checkSlots(wide, theme: theme, "wide")
    }

    @Test("reader + Live renders, dark + light, several widths")
    func renders() throws {
        for theme in [LumiTheme.tokyoNight, .catppuccinLatte] {
            let mode = theme.tokens.isDark ? "dark" : "light"
            for width in [1000.0, 520.0, 760.0, 400.0] {
                let c = ParityRenderTests.readerView(Self.note, theme: theme, size: NSSize(width: width, height: 900), title: "", tags: [])
                try Self.checkSlots(c, theme: theme, "reader \(width)")
                try ParityRenderTests.png(c.scrollView, "table-wrap-reader-\(Int(width))-\(mode)", background: MarkdownPalette.concrete(theme.tokens.background))
            }
            for width in [640.0, 420.0] {
                let (_, _, scroll) = LivePreviewEditorTests.editor(Self.note, theme: theme, size: NSSize(width: width, height: 800))
                try ParityRenderTests.png(scroll, "table-wrap-live-\(Int(width))-\(mode)", background: MarkdownPalette.concrete(theme.tokens.background))
            }
        }
    }
}
#endif
