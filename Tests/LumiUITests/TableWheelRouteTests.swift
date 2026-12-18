#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-197, "still happening" (owner 2026-12-18): a real table inside a
/// note's scroll view, fed synthetic wheel events. A vertical delta over
/// the table must reach the note; a horizontal one at the table's edge
/// must pass through too.
@Suite("Table wheel: synthetic events reach the note", .serialized)
@MainActor
struct TableWheelRouteTests {
    static func wheel(dx: Int32, dy: Int32, at p: CGPoint) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        // global coordinates (top-left origin); the window sits at the
        // screen's bottom-left corner, so flip with the main screen height
        let h = NSScreen.screens.first?.frame.height ?? 900
        cg.location = CGPoint(x: p.x, y: h - p.y)
        return try #require(NSEvent(cgEvent: cg))
    }

    static func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }

    @Test("a vertical wheel over a wide table goes to the note; a horizontal one at its left edge too")
    func routes() throws {
        _ = NSApplication.shared
        let cols = (1...12).map { "Coluna \($0) larga" }
        let md = "| " + cols.joined(separator: " | ") + " |\n|" + String(repeating: " --- |", count: 12) + "\n| "
            + cols.map { "valor \($0)" }.joined(separator: " | ") + " |\n"
        guard case let .table(table)? = MarkdownParser.parse(md).blocks.first else { Issue.record("no table"); return }
        let root = MarkdownTableView(table: table)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.markdownAttachmentWidth, 560)
            .frame(width: 560)
            .padding(.top, 200)
            .frame(width: 600, height: 1600, alignment: .top)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 1600)
        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
        outer.hasVerticalScroller = true
        outer.documentView = host
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(.zero)
        window.contentView = outer
        defer { window.close() }
        host.scroll(NSPoint(x: 0, y: 0))
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let router = try #require(Self.all(host).compactMap { $0 as? TableWheelRouter.RouterView }.first)
        let frame = router.convert(router.bounds, to: nil)
        let mid = CGPoint(x: frame.midX, y: frame.midY)
        #expect(router.route(try Self.wheel(dx: 0, dy: -12, at: mid)) == nil, "vertical: the note scrolls")
        // the table rests at its left edge: content moving right has no room
        #expect(router.route(try Self.wheel(dx: 12, dy: 0, at: mid)) == nil, "at the edge: passes through")
        // a clearly horizontal wheel the table can take stays with it
        #expect(router.route(try Self.wheel(dx: -12, dy: 0, at: mid)) != nil, "horizontal with room: the table")
    }
}
#endif
