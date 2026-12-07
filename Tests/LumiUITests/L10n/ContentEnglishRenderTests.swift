#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The project sheet, a board and an empty canvas rendered offscreen in
/// English (`L10n.$override`). PNGs land in LUMI_RENDER_DIR when set
/// (`en-*.png`); the assertions check the English copy the views read.
@Suite("English renders: projects, board, canvas (offscreen)", .serialized)
@MainActor
struct ContentEnglishRenderTests {
    static let today = "2026-12-03"

    @Test func projectSheetInEnglish() async throws {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        let m = ProjectSheetModel(backend: b)
        await m.start(want: nil, view: .home, plan: false)
        try L10n.$override.withValue(.en) {
            #expect(m.keyLegend.contains { $0.label == "new issue" })
            #expect(ProjectViewKind.allCases.map(\.label) == ["Project", "Backlog", "Sprint", "Roadmap", "Issues", "Reports"])
            let h = StructuredRenderTests.host(ProjectSheetView(model: m).lumiMotion(.reduced), theme: .tokyoNight,
                                               size: NSSize(width: 1280, height: 800))
            StructuredRenderTests.settle(h, 0.6)
            #expect(h.fittingSize.width > 0)
            try StructuredRenderTests.png(h, "en-project-home")
        }
    }

    @Test func issuesInEnglish() async throws {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        let m = ProjectSheetModel(backend: b)
        await m.start(want: nil, view: .issues, plan: false)
        try L10n.$override.withValue(.en) {
            m.groupBy = .sprint
            let h = StructuredRenderTests.host(ProjectSheetView(model: m).lumiMotion(.reduced), theme: .tokyoDay,
                                               size: NSSize(width: 1280, height: 800))
            StructuredRenderTests.settle(h, 0.6)
            try StructuredRenderTests.png(h, "en-project-issues")
        }
    }

    @Test func boardInEnglish() throws {
        let md = "---\nkanban-plugin: board\n---\n\n## To do\n\n- [ ] Write the spec @{2026-12-04}\n- [ ] Review\n\n## Done\n\n- [x] Ship\n"
        let m = KanbanBoardModel(doc: MemoryLiveText(md))
        try L10n.$override.withValue(.en) {
            #expect(KanbanBoardModel.DueFilter.overdue.title == "Overdue")
            let h = StructuredRenderTests.host(KanbanBoardView(model: m, title: "", status: L("board.status.editing", 2), motion: false, onSource: {}),
                                               theme: .tokyoNight, size: NSSize(width: 900, height: 480))
            StructuredRenderTests.settle(h)
            #expect(m.laneFrames.count == 2)
            try StructuredRenderTests.png(h, "en-board")
        }
    }

    @Test func emptyCanvasInEnglish() throws {
        let m = CanvasBoardModel(doc: MemoryLiveText("{\"nodes\":[],\"edges\":[]}"))
        try L10n.$override.withValue(.en) {
            #expect(CanvasEmptyState.title == "Empty canvas")
            #expect(CanvasEmptyState.editing.hint?.map(\.0).joined() == "at or double-click creates a card · af adds a note")
            let h = StructuredRenderTests.host(CanvasBoardView(model: m, title: "", motion: false, onSource: {}),
                                               theme: .tokyoDay, size: NSSize(width: 800, height: 480))
            StructuredRenderTests.settle(h)
            try StructuredRenderTests.png(h, "en-canvas-empty")
        }
    }
}
#endif
