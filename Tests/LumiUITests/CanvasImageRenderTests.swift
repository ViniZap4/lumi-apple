#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Batch 2026-12-02 follow-up #2: image file nodes render the book's
/// attachment (no placeholder), media get a calm card, and the "Imagem"
/// picker offers the book's images plus an upload.
@Suite("Canvas images (render)", .serialized)
@MainActor
struct CanvasImageRenderTests {
    static let canvas = """
    {
    	"nodes":[
    		{"id":"i1","type":"file","file":"attachments/foto.png","x":0,"y":0,"width":420,"height":260},
    		{"id":"i2","type":"file","file":"attachments/sumiu.png","x":460,"y":0,"width":300,"height":120},
    		{"id":"m1","type":"file","file":"attachments/aula.mp4","x":460,"y":150,"width":300,"height":110},
    		{"id":"t1","type":"text","text":"Veja [[Texto e citações#Citações]] e a foto ao lado.","x":0,"y":300,"width":420,"height":80,"color":"4"}
    	],
    	"edges":[{"id":"e1","fromNode":"t1","fromSide":"top","toNode":"i1","toSide":"bottom"}]
    }
    """

    @Test("image node from the source, missing chip, media card; picker with upload, dark + light")
    func render() async throws { try await AttachmentSourceGate.run { try await renderGated() } }

    func renderGated() async throws {
        let data = AttachmentRenderTests.png(NSSize(width: 840, height: 520))
        AttachmentCenter.shared.source = AttachmentSource(root: nil) { written, note in
            #expect(note == nil, "canvas paths are book paths")
            if AttachmentRef.resolve(written, notePath: note, files: ["attachments/foto.png", "attachments/aula.mp4"]) == "attachments/foto.png" {
                return .data(data, ext: "png")
            }
            return .missing(written)
        }
        defer { AttachmentCenter.shared.source = nil }
        for theme in [LumiTheme.tokyoNight, .tokyoDay] {
            let mode = theme.tokens.isDark ? "dark" : "light"
            let m = CanvasBoardModel(doc: MemoryLiveText(Self.canvas))
            m.select(["i1"])
            let links = StructuredLinks()
            links.open = { _ in }
            let view = CanvasBoardView(model: m, title: "Canvas", motion: false, embedded: true)
                .environment(\.structuredLinks, links)
                .environment(\.markdownTrackedLinkHover, links.tracker)
            try await AttachmentRenderTests.windowRender(view, size: CGSize(width: 1100, height: 640), theme: theme, name: "mac2-canvas-image-\(mode)")

            let p = CanvasBoardModel(doc: MemoryLiveText(Self.canvas))
            p.upload = { _, _ in nil }
            p.loadImages = { ["attachments/foto.png", "attachments/diagrama.png", "attachments/aula.mp4"] }
            p.setSize(CGSize(width: 1100, height: 640))
            p.add(.image)
            try await AttachmentRenderTests.windowRender(CanvasBoardView(model: p, title: "Canvas", motion: false, embedded: true),
                                                         size: CGSize(width: 1100, height: 640), theme: theme, name: "mac2-canvas-image-picker-\(mode)")
            #expect(p.images.map(\.path) == ["attachments/diagrama.png", "attachments/foto.png"])
        }
    }
}
#endif
