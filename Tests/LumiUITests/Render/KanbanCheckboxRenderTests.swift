#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The card done box (owner decision 2026-12-03): hidden unless the
/// board's `%% kanban:settings` says `"show-checkboxes": true`; checked
/// cards keep the dim + strike. PNGs only with LUMI_RENDER_DIR.
@Suite("Kanban checkbox renders (offscreen PNGs when LUMI_RENDER_DIR is set)", .serialized)
@MainActor
struct KanbanCheckboxRenderTests {
    static func board(settings: String) -> String {
        """
        ---

        kanban-plugin: board

        ---

        ## A fazer

        - [ ] Roteiro do vídeo #p1
        - [ ] Landing page

        ## Fazendo

        - [ ] Revisar contrato @ana

        ## Feito

        **Complete**
        - [x] Enviar proposta
        - [x] Kickoff com o time


        %% kanban:settings
        ```
        \(settings)
        ```
        %%
        """
    }

    /// The snapshot path: the test-only motion clock renders the cards'
    /// rest frame (entrances never advance without a window).
    static func board(_ m: KanbanBoardModel, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["LUMI_RENDER_DIR"] else { return }
        let h = StructuredRenderTests.host(KanbanBoardView(model: m, title: "Quadro", status: nil, motion: false, onSource: {})
                                               .environment(\.lumiMotionClock, SnapshotTests.restClock),
                                           theme: .tokyoNight, size: NSSize(width: 980, height: 420))
        StructuredRenderTests.settle(h, 1.0)
        let rep = try #require(h.bitmapImageRepForCachingDisplay(in: h.bounds))
        h.cacheDisplay(in: h.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    @Test("hidden by default, shown when the board opts in")
    func hiddenAndShown() throws {
        let hidden = KanbanBoardModel(doc: MemoryLiveText(Self.board(settings: #"{"kanban-plugin":"board"}"#)))
        #expect(!hidden.showCheckboxes)
        hidden.setCursor(KanbanCursor(lane: 0, card: 0))
        try Self.board(hidden, "mac-board-checkbox-hidden")

        let shown = KanbanBoardModel(doc: MemoryLiveText(Self.board(settings: #"{"kanban-plugin":"board","show-checkboxes":true}"#)))
        #expect(shown.showCheckboxes)
        shown.setCursor(KanbanCursor(lane: 0, card: 0))
        try Self.board(shown, "mac-board-checkbox-shown")

        let vm = try #require(hidden.lanes.last?.cards.first)
        hidden.openDetail(vm)
        try PanesRenderTests.render(KanbanCardDetail(model: hidden, vm: vm, today: "2026-12-03"), size: CGSize(width: 360, height: 420),
                                    theme: .tokyoNight, name: "mac-card-detail-reabrir")
    }
}
#endif
