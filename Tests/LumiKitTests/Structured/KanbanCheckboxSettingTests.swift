import Testing
import Foundation
@testable import LumiKit

/// Owner decision 2026-12-03: the card done box is hidden unless the
/// board's `%% kanban:settings` JSON says `"show-checkboxes": true`; the
/// toggle is one `board.settings.set` op (one undo step) that touches only
/// that key; `x` / `gt` still toggle a card with the box hidden.
@Suite("Kanban: show-checkboxes board setting")
@MainActor
struct KanbanCheckboxSettingTests {
    static let body = """
    ## A fazer

    - [ ] Revisar tokens

    ## Feito

    **Complete**
    - [x] Kanban parser


    %% kanban:settings
    ```
    {"kanban-plugin":"board","lane-width":300,"x-unknown":{"a":[1,2]}}
    ```
    %%
    """

    @Test("hidden by default; the toggle writes only the key, and undo restores the bytes")
    func toggleRoundTrip() {
        let lt = MemoryLiveText(Self.body)
        let m = KanbanBoardModel(doc: lt)
        #expect(!m.showCheckboxes)
        m.setShowCheckboxes(true)
        #expect(m.showCheckboxes)
        #expect(lt.text == Self.body.replacingOccurrences(of: #""x-unknown":{"a":[1,2]}}"#,
                                                          with: #""x-unknown":{"a":[1,2]},"show-checkboxes":true}"#))
        m.setShowCheckboxes(false)
        #expect(!m.showCheckboxes)
        // The key existed: it is written explicitly false (never removed).
        #expect(lt.text.contains(#""show-checkboxes":false}"#))
        lt.undo()
        #expect(m.showCheckboxes)
        lt.undo()
        #expect(lt.text == Self.body)
        #expect(!m.showCheckboxes)
    }

    @Test("off on a board without the key is a no-op; a missing block is created")
    func missingBlock() {
        let text = "## A fazer\n\n- [ ] Um\n"
        let lt = MemoryLiveText(text)
        let m = KanbanBoardModel(doc: lt)
        m.setShowCheckboxes(false)
        #expect(lt.text == text)
        m.setShowCheckboxes(true)
        #expect(m.showCheckboxes)
        #expect(lt.text.hasPrefix(text))
        #expect(lt.text.contains("%% kanban:settings\n```\n{\"kanban-plugin\":\"board\",\"show-checkboxes\":true}\n```\n%%"))
    }

    @Test("x toggles a card's done state with the box hidden")
    func toggleHidden() throws {
        let lt = MemoryLiveText(Self.body)
        let m = KanbanBoardModel(doc: lt)
        let vm = try #require(m.lanes.first?.cards.first)
        #expect(m.toggleDone(vm))
        #expect(lt.text.contains("- [x] Revisar tokens"))
    }
}
