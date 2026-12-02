#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Note transclusion in the reader (LFM 1.2 §3.16): a section, a block, a
/// missing target and a cycle, through a fake book source. PNGs only
/// when LUMI_RENDER_DIR is set; nothing ever opens a window.
@Suite("Transclusion renders (offscreen PNGs when LUMI_RENDER_DIR is set)", .serialized)
@MainActor
struct TransclusionRenderTests {
    static let book: [String: String] = [
        "plano.md": """
        # Plano

        ## Riscos

        Atraso de fornecedor. ^risco-1

        - dois fornecedores
        - contrato com multa

        ## Prazos

        Março.
        """,
        "ciclo.md": "# Ciclo\n\n![[hub]]",
        "hub.md": """
        # Hub

        Antes do trecho.

        ![[plano#Riscos]]

        Um bloco: ![[plano#^risco-1]] fica como link no meio da linha.

        ![[plano#^risco-1]]

        ![[plano#Inexistente]]

        ![[ciclo]]
        """,
    ]

    static func install() {
        TransclusionCenter.shared.source = TransclusionSource(
            resolve: { name, host in
                let key = name.isEmpty ? (host ?? "") : (name.lowercased().hasSuffix(".md") ? name : name + ".md")
                guard book[key] != nil else { return nil }
                return .init(key: key, title: String(key.dropLast(3)), version: "1")
            },
            load: { note in book[note.key] },
            open: { _, _ in }
        )
    }

    @Test("section, block, missing and cycle in the reader")
    func reader() throws {
        Self.install()
        defer { TransclusionCenter.shared.source = nil }
        #expect(TransclusionCenter.shared.source?.resolve("plano", "hub.md")?.key == "plano.md")
        #expect(TransclusionCenter.shared.source?.resolve("", "hub.md")?.key == "hub.md")
        for (theme, name) in PanesRenderTests.themes {
            let size = NSSize(width: 760, height: 900)
            let controller = MarkdownDocumentController()
            controller.scrollView.frame = NSRect(origin: .zero, size: size)
            let tv = controller.textView
            tv.frame = NSRect(origin: .zero, size: size)
            controller.update(
                header: nil, document: MarkdownParser.parse(Self.book["hub.md"]!),
                style: MarkdownRenderStyle(theme: theme.tokens), readingWidth: 640,
                linkAction: .systemDefault, vaultRoot: nil, embedDepth: 0,
                embedHost: "hub.md", transclusionBudget: TransclusionBudget()
            )
            for _ in 0..<20 {
                if let tlm = tv.textLayoutManager, let tcm = tlm.textContentManager { tlm.ensureLayout(for: tcm.documentRange) }
                tv.sizeToFit()
                tv.layoutSubtreeIfNeeded()
                controller.overlays.layout()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            }
            tv.frame.size.height = max(tv.frame.height, size.height)
            try ParityRenderTests.png(tv, "transclusion-reader-\(name)", background: NSColor(theme.tokens.background))
        }
    }
}
#endif
