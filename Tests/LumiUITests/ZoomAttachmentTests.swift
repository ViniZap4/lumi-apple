#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Batch 2026-12-02 follow-up #5: clicking an image in a server book
/// zooms it through the attachments path (token + cache), not the raw
/// relative URL the system cannot fetch.
@Suite("Image zoom through the attachments path", .serialized)
@MainActor
struct ZoomAttachmentTests {
    final class Calls: @unchecked Sendable {
        let lock = NSLock()
        var list: [(String, String?)] = []
        func add(_ w: String, _ n: String?) { lock.lock(); list.append((w, n)); lock.unlock() }
        var all: [(String, String?)] { lock.lock(); defer { lock.unlock() }; return list }
    }

    @Test("the zoom item keeps the note; book references go through the source, https does not")
    func item() async { await AttachmentSourceGate.run { itemGated() } }

    func itemGated() {
        MarkdownZoom.shared.present(URL(string: "foto.png")!, caption: "Foto", notePath: "Diário/hoje.md")
        defer { MarkdownZoom.shared.dismiss() }
        let it = MarkdownZoom.shared.item
        #expect(it?.notePath == "Diário/hoje.md")
        AttachmentCenter.shared.source = AttachmentSource(root: nil) { w, _ in .missing(w) }
        defer { AttachmentCenter.shared.source = nil }
        #expect(it?.throughAttachments == true)
        #expect(MarkdownZoom.Item(url: URL(string: "https://example.com/a.png")!).throughAttachments == false)
        AttachmentCenter.shared.source = nil
        #expect(it?.throughAttachments == false, "no source (previews): the URL as is")
    }

    @Test("the zoom overlay loads the server image through the source, from the note's folder")
    func overlay() async throws { try await AttachmentSourceGate.run { try await overlayGated() } }

    func overlayGated() async throws {
        let data = AttachmentRenderTests.png(NSSize(width: 900, height: 520))
        let calls = Calls()
        AttachmentCenter.shared.source = AttachmentSource(root: nil) { written, note in
            calls.add(written, note)
            if AttachmentRef.resolve(written, notePath: note, files: ["Diário/anexos/foto.png"]) != nil { return .data(data, ext: "png") }
            return .missing(written)
        }
        defer { AttachmentCenter.shared.source = nil }
        for theme in [LumiTheme.tokyoNight, .tokyoDay] {
            let item = MarkdownZoom.Item(url: URL(string: "anexos/foto.png")!, caption: "Uma foto do livro", notePath: "Diário/hoje.md")
            try await AttachmentRenderTests.windowRender(MarkdownZoomOverlay(item: item), size: CGSize(width: 900, height: 600), theme: theme,
                                                         name: "mac2-zoom-\(theme.tokens.isDark ? "dark" : "light")")
        }
        let c = calls.all
        #expect(!c.isEmpty)
        #expect(c.allSatisfy { $0.0 == "anexos/foto.png" && $0.1 == "Diário/hoje.md" })
    }
}
#endif
