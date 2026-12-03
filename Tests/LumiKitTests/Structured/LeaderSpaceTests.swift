import Testing
@testable import LumiKit

/// The leader (Space …) must reach the shell from every pane view: a
/// board or canvas (Reading and Edit), the project view and the calendar
/// never take a bare Space (owner/lead check 2026-12-03; the web had
/// Space swallowed in canvas Reading).
@Suite("Space reaches the shell in every pane view")
@MainActor
struct LeaderSpaceTests {
    static let board = "---\nkanban-plugin: board\n---\n\n## A\n\n- [ ] x\n"
    static let canvas = #"{"nodes":[{"id":"a","type":"text","text":"x","x":0,"y":0,"width":100,"height":60}],"edges":[]}"#

    @Test func structuredViews() {
        for readOnly in [true, false] {
            let k = KanbanBoardModel(doc: MemoryLiveText(Self.board))
            k.readOnly = readOnly
            #expect(!k.handleKey(StructuredKey(" ")), "board readOnly=\(readOnly)")
            let c = CanvasBoardModel(doc: MemoryLiveText(Self.canvas))
            c.readOnly = readOnly
            #expect(!c.handleKey(StructuredKey(" ")), "canvas readOnly=\(readOnly)")
            #expect(StructuredModeKeys.before(StructuredKey(" "), reading: readOnly) == nil)
            #expect(StructuredModeKeys.after(StructuredKey(" "), reading: readOnly, handled: false) == nil)
        }
        var cal = CalendarCursor(day: "2026-12-03")
        #expect(cal.handle(" ", today: "2026-12-03", items: []) == nil)
    }
}
