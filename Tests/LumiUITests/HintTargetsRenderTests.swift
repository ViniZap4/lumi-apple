#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Kanban cards and canvas nodes join hint mode (`f` / `F`): rendering a
/// board registers one target per card / node, and running a target's
/// action performs what a click would (open the card, the file).
@Suite("Hint targets (offscreen)", .serialized)
@MainActor
struct HintTargetsRenderTests {
    final class Bag {
        var actions: [String: @MainActor () -> Void] = [:]
        var elsewhere: [String: @MainActor () -> Void] = [:]
    }

    static func registrar(_ bag: Bag) -> LumiHintRegistrar {
        LumiHintRegistrar(space: "hint.test", set: { id, _, action, other in
            bag.actions[id] = action
            if let other { bag.elsewhere[id] = other }
        }, remove: { bag.actions[$0] = nil })
    }

    @Test("a kanban card registers a target; its action opens the card")
    func kanban() throws {
        let md = "---\n\nkanban-plugin: board\n\n---\n\n## Todo\n\n- [ ] Alpha\n- [ ] Beta\n"
        let m = KanbanBoardModel(doc: MemoryLiveText(md))
        let bag = Bag()
        let view = KanbanBoardView(model: m, motion: false, embedded: false)
            .environment(\.lumiHints, Self.registrar(bag))
            .coordinateSpace(.named("hint.test"))
        let size = NSSize(width: 800, height: 500)
        let h = StructuredRenderTests.host(view, theme: .tokyoNight, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        StructuredRenderTests.settle(h, 0.5)
        let ids = bag.actions.keys.filter { $0.hasPrefix("kanban.") }
        #expect(ids.count == 2, "one target per card, got \(ids)")
        #expect(m.detailCard == nil)
        let first = try #require(ids.sorted().first)
        bag.actions[first]?()
        #expect(m.detailCard != nil, "choosing the label opens the card")
    }

    @Test("a canvas file node registers a target; its action opens the file, F in a split")
    func canvas() throws {
        let json = #"{"nodes":[{"id":"a","type":"file","file":"Notas/a.md","x":0,"y":0,"width":200,"height":80},{"id":"b","type":"text","text":"oi","x":300,"y":0,"width":200,"height":80}],"edges":[]}"#
        let m = CanvasBoardModel(doc: MemoryLiveText(json))
        var opened: [(String, Bool)] = []
        m.onOpenFile = { opened.append(($0, $1)) }
        let bag = Bag()
        let view = CanvasBoardView(model: m, motion: false)
            .environment(\.lumiHints, Self.registrar(bag))
            .coordinateSpace(.named("hint.test"))
        let size = NSSize(width: 900, height: 500)
        let h = StructuredRenderTests.host(view, theme: .tokyoNight, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = h
        StructuredRenderTests.settle(h, 0.5)
        let ids = bag.actions.keys.filter { $0.hasSuffix(".a") && $0.hasPrefix("canvas.") }
        let id = try #require(ids.first, "targets: \(bag.actions.keys)")
        #expect(bag.actions.keys.filter { $0.hasPrefix("canvas.") }.count == 2)
        bag.actions[id]?()
        #expect(opened.map(\.0) == ["Notas/a.md"] && opened.map(\.1) == [false])
        bag.elsewhere[id]?()
        #expect(opened.last?.1 == true, "F opens in a split")
    }
}
#endif
