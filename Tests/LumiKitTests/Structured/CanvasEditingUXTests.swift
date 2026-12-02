import Testing
import Foundation
import CoreGraphics
@testable import LumiKit

/// Batch 2026-12-02: canvas creation / editing / moving — every gesture
/// one transaction, one undo step.
@Suite("Canvas editing UX (batch 1202)")
@MainActor
struct CanvasEditingUXTests {
    let obsidian = (try? Fixtures.text("canvas/obsidian.canvas")) ?? ""

    func model() -> (CanvasBoardModel, MemoryLiveText, () -> Int) {
        let lt = MemoryLiveText(obsidian)
        let m = CanvasBoardModel(doc: lt)
        var n = 0
        m.newID = { n += 1; return "new\(n)" }
        m.setSize(CGSize(width: 1000, height: 700))
        m.setViewport(CanvasViewport(x: 500, y: 350, zoom: 1))
        m.emptyDragSelects = true
        final class Box: @unchecked Sendable { var n = 0 }
        let writes = Box()
        let sub = lt.subscribe { if !$0 { writes.n += 1 } }
        _ = Unmanaged.passRetained(sub) // kept for the test's life
        return (m, lt, { writes.n })
    }

    func screen(_ m: CanvasBoardModel, _ x: Double, _ y: Double) -> CGPoint { CanvasGeometry.toScreen(m.viewport, CGPoint(x: x, y: y)) }

    @Test("a move snaps to the 20 grid; Alt (snap off) lands exactly; one commit each")
    func snapMove() throws {
        let (m, lt, writes) = model()
        let p = screen(m, 70, 90) // inside e4f5… (60, 80)
        m.pointerDown(at: p)
        m.pointerMove(to: CGPoint(x: p.x + 13, y: p.y + 27), snap: true)
        m.pointerUp()
        var n = try #require(Canvas.parse(lt.read()).parsed?.nodes.first { $0.id == "e4f5a6b7c8d9e0f1" })
        #expect(n.x == 80 && n.y == 100)
        #expect(writes() == 1)
        let q = screen(m, 90, 110)
        m.pointerDown(at: q)
        m.pointerMove(to: CGPoint(x: q.x + 7, y: q.y + 3), snap: false)
        m.pointerUp()
        n = try #require(Canvas.parse(lt.read()).parsed?.nodes.first { $0.id == "e4f5a6b7c8d9e0f1" })
        #expect(n.x == 87 && n.y == 103)
        #expect(writes() == 2)
    }

    @Test("resize snaps its far corner and keeps a minimum size")
    func snapResize() throws {
        let (m, lt, _) = model()
        m.select(["e4f5a6b7c8d9e0f1"])
        let corner = screen(m, 60 + 250 - 4, 80 + 60 - 4)
        #expect(m.hitTest(corner) == .resize(id: "e4f5a6b7c8d9e0f1"))
        m.pointerDown(at: corner)
        m.pointerMove(to: CGPoint(x: corner.x + 33, y: corner.y + 19), snap: true)
        m.pointerUp()
        var n = try #require(Canvas.parse(lt.read()).parsed?.nodes.first { $0.id == "e4f5a6b7c8d9e0f1" })
        #expect(n.width == 280 && n.height == 80) // right edge 340, bottom 160
        let c2 = screen(m, 60 + 280 - 4, 80 + 80 - 4)
        m.pointerDown(at: c2)
        m.pointerMove(to: CGPoint(x: c2.x - 600, y: c2.y - 600), snap: true)
        m.pointerUp()
        n = try #require(Canvas.parse(lt.read()).parsed?.nodes.first { $0.id == "e4f5a6b7c8d9e0f1" })
        #expect(n.width == CanvasBoardModel.minNodeSize.width && n.height == CanvasBoardModel.minNodeSize.height)
    }

    @Test("a drag on empty space draws a marquee that selects what it touches; nothing is written")
    func marquee() {
        let (m, _, writes) = model()
        let empty = screen(m, 460, -280)
        #expect(m.hitTest(empty) == .empty)
        m.pointerDown(at: empty)
        #expect(m.marqueeRect != nil)
        m.pointerMove(to: screen(m, 300, 150))
        #expect(Set(m.selection) == ["c2d3e4f5a6b7c8d9", "e4f5a6b7c8d9e0f1"])
        m.pointerUp()
        #expect(m.marqueeRect == nil)
        #expect(writes() == 0)
        // Space-drag still pans.
        let v0 = m.viewport
        m.pointerDown(at: empty, panning: true)
        m.pointerMove(to: CGPoint(x: empty.x + 50, y: empty.y))
        m.pointerUp()
        #expect(m.viewport.x == v0.x + 50)
    }

    @Test("a side handle dropped on empty space creates a node and its edge in one transaction")
    func connectToEmpty() throws {
        let (m, lt, writes) = model()
        m.select(["e4f5a6b7c8d9e0f1"])
        let n = try #require(m.node("e4f5a6b7c8d9e0f1"))
        let right = CanvasGeometry.toScreen(m.viewport, CanvasGeometry.sidePoint(n.rect, .right))
        m.pointerDown(at: right)
        m.pointerMove(to: CGPoint(x: right.x + 160, y: right.y))
        m.pointerUp()
        #expect(writes() == 1)
        let parsed = try #require(Canvas.parse(lt.read()).parsed)
        let node = try #require(parsed.nodes.first { $0.id == "new1" })
        #expect(node.type == .text && node.x == 470 && node.y == 80)
        let e = try #require(parsed.edges.first { $0.id == "new2" })
        #expect(e.fromNode == n.id && e.toNode == "new1" && e.fromSide == .right && e.toSide == .left)
        #expect(m.editing == .text(id: "new1", isNew: true))
        m.draft = "Próximo passo"
        m.finishEdit()
        #expect(writes() == 2)
        lt.undo(); lt.undo()
        #expect(lt.read() == obsidian)
    }

    @Test("typing in a node writes nothing until Esc / click-out, then one transaction")
    func typingOneCommit() async throws {
        let (m, lt, writes) = model()
        let n = try #require(m.node("e4f5a6b7c8d9e0f1"))
        m.startEdit(n)
        for s in ["a", "ab", "abc"] { m.draft = s; m.draftChanged() }
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(writes() == 0)
        m.finishEdit()
        #expect(writes() == 1)
        #expect(m.node("e4f5a6b7c8d9e0f1")?.text == "abc")
        lt.undo()
        #expect(lt.read() == obsidian)
    }

    @Test("the add bar: group and link at the viewport centre")
    func addBar() throws {
        let (m, lt, _) = model()
        m.add(.group)
        #expect(m.editing == .label(id: "new1"))
        m.draft = "Fase 2"
        m.finishEdit()
        #expect(Canvas.parse(lt.read()).parsed?.nodes.first { $0.id == "new1" }?.label == "Fase 2")
        m.add(.link)
        #expect(m.picker?.kind == .link)
        m.picker?.query = "javascript:alert(1)"
        _ = m.pickerKey(StructuredKey("Enter"))
        #expect(m.picker != nil && m.notice == "Cole um link http(s)")
        m.picker?.query = "https://lumi.example/docs"
        _ = m.pickerKey(StructuredKey("Enter"))
        let link = try #require(Canvas.parse(lt.read()).parsed?.nodes.first { $0.id == "new2" })
        #expect(link.type == .link && link.url == "https://lumi.example/docs")
        m.add(.image)
        m.picker?.query = "anexos/foto.png"
        _ = m.pickerKey(StructuredKey("Enter"))
        #expect(Canvas.parse(lt.read()).parsed?.nodes.first { $0.id == "new3" }?.file == "anexos/foto.png")
    }

    @Test("the wheel scrolls an overflowing selected node; elsewhere it pans")
    func wheelScrollsNode() {
        let (m, _, _) = model()
        let inside = screen(m, -300, -100) // b1c2… (text, 300×180)
        m.nodeOverflow["b1c2d3e4f5a6b7c8"] = 120
        let v0 = m.viewport
        m.wheel(CanvasGeometry.Wheel(deltaX: 0, deltaY: 50), at: inside)
        #expect(m.viewport != v0) // an unselected node pans the board
        #expect(m.nodeScroll["b1c2d3e4f5a6b7c8"] == nil)
        m.select(["b1c2d3e4f5a6b7c8"])
        let v1 = m.viewport
        m.wheel(CanvasGeometry.Wheel(deltaX: 0, deltaY: 50), at: inside)
        #expect(m.nodeScroll["b1c2d3e4f5a6b7c8"] == 50 && m.viewport == v1)
        m.wheel(CanvasGeometry.Wheel(deltaX: 0, deltaY: 500), at: inside)
        #expect(m.nodeScroll["b1c2d3e4f5a6b7c8"] == 120)
        m.wheel(CanvasGeometry.Wheel(deltaX: 0, deltaY: 50, meta: true), at: inside)
        #expect(m.viewport.zoom != v1.zoom) // ⌘ still zooms
    }
}
