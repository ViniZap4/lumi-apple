#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// j down a long lane keeps the focused card inside the board's viewport.
@Suite("Kanban focus scroll (offscreen)", .serialized)
@MainActor
struct KanbanScrollTests {
    @Test("j through a 40-card lane keeps the focused card visible; l reveals far lanes", arguments: [(true, false, 0.08), (false, true, 0.0), (false, true, 0.03)])
    func vertical(embedded: Bool, motion: Bool, pace: Double) throws {
        var md = "---\n\nkanban-plugin: board\n\n---\n\n"
        for l in 0..<6 {
            md += "## Lane \(l)\n\n"
            for i in 0..<(l == 0 ? 40 : 3) { md += "- [ ] Card \(l)-\(i)\n" }
            md += "\n"
        }
        let m = KanbanBoardModel(doc: MemoryLiveText(md))
        let size = NSSize(width: 1000, height: 560)
        let h = StructuredRenderTests.host(KanbanBoardView(model: m, motion: motion, embedded: embedded), theme: .tokyoNight, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        StructuredRenderTests.settle(h)
        for step in 1...30 {
            #expect(m.handleViewKey(StructuredKey("j")))
            StructuredRenderTests.settle(h, pace)
            if step == 30 { StructuredRenderTests.settle(h, 0.6) }
            if (step % 5 == 0 && !motion) || step == 30 {
                let id = try #require(m.focusedCard?.id)
                let f = try #require(m.cardFrames[id])
                print("STEP", step, f)
                #expect(f.minY >= (embedded ? -1 : 44) && f.maxY <= size.height - 12, "step \(step) card frame \(f)")
            }
        }
        // horizontal: l across lanes
        m.setCursor(KanbanCursor(lane: 0, card: 0))
        StructuredRenderTests.settle(h)
        for _ in 1...5 { _ = m.handleViewKey(StructuredKey("l")); StructuredRenderTests.settle(h, 0.1) }
        StructuredRenderTests.settle(h, 0.8)
        let id = try #require(m.focusedCard?.id)
        let f = try #require(m.cardFrames[id])
        #expect(f.minX >= -1 && f.maxX <= size.width + 1, "lane frame \(f)")
    }
}
#endif
