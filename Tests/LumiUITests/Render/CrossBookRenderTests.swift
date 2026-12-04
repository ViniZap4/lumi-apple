#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Offscreen renders of a cross-book pane (SPEC-PARTE2 §3.1): the other
/// book's chip in the pane header, beside the open book's note. PNGs only
/// when LUMI_RENDER_DIR is set; nothing opens a window.
@Suite("Cross-book pane chip (renders)", .serialized)
@MainActor
struct CrossBookRenderTests {
    typealias R = PanesRenderTests

    static let root: PaneNode = .split(.vertical, [
        .leaf(PaneLeafID(1), .note(path: "plans/q3.md", view: .reading)),
        .leaf(PaneLeafID(2), .note(path: "pessoal/ideias.md", view: .reading)),
    ], [0.5, 0.5])

    static func layout(focused: PaneLeafID) -> some View {
        PaneLayoutView(root: root, focused: focused, showsFocus: true, zoomed: nil, onResize: { _, _, _ in }) { id, _ in
            VStack(spacing: 0) {
                PaneHeaderBar(title: id.raw == 1 ? "Q3 plan" : "Ideias", folder: id.raw == 1 ? "plans" : "pessoal",
                              views: [.reading, .live, .source], selection: .reading, canEdit: true,
                              focused: id == focused, onZoom: {}, book: id.raw == 2 ? "Pessoal" : nil,
                              onSelect: { _ in }, onClose: {})
                R.reader(id.raw == 1 ? R.plan : R.routing, title: id.raw == 1 ? "Q3 plan" : "Ideias")
            }
        }
    }

    @Test("the chip names the other book; the open book's pane has none (dark + light)")
    func chip() throws {
        for (theme, n) in R.themes {
            let view = VStack(spacing: 0) {
                R.TopLine(crumbs: "Trabalho")
                Self.layout(focused: PaneLeafID(2))
            }
            try R.render(view, size: CGSize(width: 1280, height: 720), theme: theme, name: "cross-book-pane-\(n)", settle: 1.2)
        }
    }

    @Test("a long book name truncates inside the chip")
    func longName() throws {
        let view = PaneHeaderBar(title: "Ideias", folder: "", views: [.reading, .live, .source], selection: .reading,
                                 canEdit: false, focused: true, book: "Um livro com um nome muito comprido demais",
                                 onSelect: { _ in }, onClose: {})
            .frame(width: 420)
        try R.render(view, size: CGSize(width: 420, height: 40), theme: .tokyoNight, name: "cross-book-chip-long")
    }
}
#endif
