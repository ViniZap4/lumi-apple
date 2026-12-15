import Foundation
import Testing
@testable import LumiKit

/// The docked panel as a window (SPEC-NAVEGACAO-PROJETOS §3.2, §4, N2).
@MainActor
@Suite("Projects v2: the panel as a window (N2)")
struct P2WindowTests {
    @Test("the window rule: toward the panel, back to the body, else a pane; zoom refuses h/l")
    func rule() {
        func cmd(_ d: PaneDirection, panel: Bool = true, inPanel: Bool = false, dock: P2DockSide = .right, zoom: Bool = false) -> String {
            P2Keymap.window(d, panel: panel, inPanel: inPanel, dock: dock, zoom: zoom).command
        }
        #expect(cmd(.right) == "panel.focus")
        #expect(cmd(.left) == "pane.focus")
        #expect(cmd(.right, panel: false) == "pane.focus")
        #expect(cmd(.left, dock: .left) == "panel.focus")
        #expect(cmd(.down, dock: .bottom) == "panel.focus")
        #expect(cmd(.left, inPanel: true) == "panel.focus")
        #expect(cmd(.right, inPanel: true) == "pane.focus")
        #expect(cmd(.up, inPanel: true, dock: .bottom) == "panel.focus")
        #expect(cmd(.left, inPanel: true, zoom: true) == "refuse")
        #expect(cmd(.right, inPanel: true, zoom: true) == "refuse")
        #expect(cmd(.down, inPanel: true, zoom: true) == "pane.focus")
        #expect(P2Keymap.windowDirection(["<C-w>", "k"]) == .up)
        #expect(P2Keymap.windowDirection(["<C-l>"]) == .right)
        #expect(P2Keymap.windowDirection(["<C-w>", "v"]) == nil)
    }

    @Test("S-Tab is Tab in the body and in the panel")
    func shiftTab() {
        let km = P2Keymap()
        #expect(km.feed("<S-Tab>", panel: false)?.command == "panel.toggle")
        #expect(km.feed("<S-Tab>", panel: true)?.command == "panel.focus")
        #expect(km.feed("<S-Tab>", panel: true, inPanel: true)?.command == "panel.focus")
        #expect(km.feed("<S-Tab>", tab: .reports, panel: false)?.command == "refuse")
    }

    @Test("the body insets beside the panel only while the pane keeps 320 pt for it (§4)")
    func inset() {
        #expect(PanelLayout.bodyInset(paneWidth: 1200, open: false) == 0)
        let w = 1200 * 0.38
        #expect(PanelLayout.bodyInset(paneWidth: 1200, open: true) == w + 20)
        // 660 pt: the panel takes 360 + 20, the body would keep 280 → overlay
        #expect(PanelLayout.bodyInset(paneWidth: 660, open: true) == 0)
        // narrow: a bottom sheet never insets
        #expect(PanelLayout.bodyInset(paneWidth: 600, open: true) == 0)
    }

    @Test("a sheet docks at the bottom: Ctrl-w j reaches it, k comes back")
    func bottomSheet() {
        let vm = P2ViewModel(memory: MemoryProjectBackend(texts: [:], today: "2026-12-15"), scope: "", config: P2Config())
        vm.panelSheet = true
        #expect(vm.panelSide == .bottom)
        vm.panelDock = .left
        #expect(vm.panelSide == .bottom)
        vm.panelSheet = false
        #expect(vm.panelSide == .left)
    }

    @Test("the panel editor's Ctrl-w toward a pane asks the host; with no pane there the keyboard stays in the panel")
    func editorToPane() {
        let vm = P2ViewModel(memory: MemoryProjectBackend(texts: [:], today: "2026-12-15"), scope: "", config: P2Config())
        vm.panelOpen = true
        vm.panelFocused = true
        var asked: [PaneDirection] = []
        var resigned = 0
        vm.onPaneMove = { asked.append($0); return false }
        #expect(vm.editorWindowMove(.right) { resigned += 1 } == .leave)
        #expect(asked == [.right] && resigned == 1 && vm.panelFocused)
        #expect(vm.editorWindowMove(.left) { resigned += 1 } == .leave)
        #expect(!vm.panelFocused && resigned == 2)
        vm.panelFocused = true
        vm.panelZoomed = true
        #expect(vm.editorWindowMove(.left) { resigned += 1 } == .stay)
        #expect(resigned == 2 && vm.notice == L("projects2.notice.no_window"))
    }
}
