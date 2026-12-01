#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The empty canvas (owner report, 2026-12-01: "como que interage
/// aqui"): a centred message and the way in, per mode and role. Offscreen;
/// PNGs land in `LUMI_RENDER_DIR` when set.
@Suite("Empty canvas (offscreen)", .serialized)
@MainActor
struct CanvasEmptyStateTests {
    /// Every text the hosted view draws (accessibility-free: the SwiftUI
    /// texts are found by rendering, so the check is on the model plus a
    /// render that is not blank in the middle).
    private func render(_ m: CanvasBoardModel, _ name: String) throws -> NSView {
        let h = StructuredRenderTests.host(CanvasBoardView(model: m, title: "test", motion: false, embedded: true),
                                           theme: .tokyoNight, size: NSSize(width: 900, height: 560))
        StructuredRenderTests.settle(h)
        try StructuredRenderTests.png(h, name)
        return h
    }

    /// Pixels in the centre band that differ from the background.
    private func centreInk(_ v: NSView) -> Int {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return -1 }
        v.cacheDisplay(in: v.bounds, to: rep)
        let sx = Double(rep.pixelsWide) / v.bounds.width, sy = Double(rep.pixelsHigh) / v.bounds.height
        func lum(_ x: Double, _ y: Double) -> Double {
            guard let c = rep.colorAt(x: Int(x * sx), y: Int(y * sy))?.usingColorSpace(.deviceRGB) else { return 0 }
            return 0.3 * c.redComponent + 0.59 * c.greenComponent + 0.11 * c.blueComponent
        }
        let bg = lum(5, 5)
        var n = 0
        for x in stride(from: 300.0, to: 600.0, by: 2) {
            for y in stride(from: 230.0, to: 330.0, by: 2) where abs(lum(x, y) - bg) > 0.15 { n += 1 }
        }
        return n
    }

    @Test("Reading (writable), Edit and read-only each draw their message in the centre")
    func states() throws {
        let lt = MemoryLiveText("{}")
        let m = CanvasBoardModel(doc: lt)
        m.readOnly = true
        m.onRequestEdit = {}
        m.canRequestEdit = true
        #expect(m.emptyState == .readingWritable)
        let reading = try render(m, "canvas-empty-reading")
        #expect(centreInk(reading) > 40)

        m.readOnly = false
        #expect(m.emptyState == .editing)
        let edit = try render(m, "canvas-empty-edit")
        #expect(centreInk(edit) > 40)

        let ro = CanvasBoardModel(doc: MemoryLiveText("{}", editable: false))
        ro.readOnly = true
        #expect(ro.emptyState == .readOnly)
        let readOnly = try render(ro, "canvas-empty-readonly")
        #expect(centreInk(readOnly) > 10)

        // A canvas with nodes: no message.
        let full = CanvasBoardModel(doc: MemoryLiveText(StructuredRenderTests.fixture("canvas/obsidian.canvas")))
        #expect(full.emptyState == nil)
    }
}
#endif
