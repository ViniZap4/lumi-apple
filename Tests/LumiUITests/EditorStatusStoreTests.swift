import Testing
import Observation
import LumiKit
@testable import LumiUI

/// The first AppState sub-store: per-pane vim statuses are observed per
/// pane, so typing in one split pane does not invalidate the others.
@Suite("EditorStatusStore — per-pane observation")
@MainActor
struct EditorStatusStoreTests {
    final class Flag: @unchecked Sendable { var fired = false }

    /// Runs `read` under observation tracking; true when `write` notified it.
    func invalidates(_ read: () -> Void, by write: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking(read) { flag.fired = true }
        write()
        return flag.fired
    }

    @Test("a status change in pane A does not invalidate a reader of pane B")
    func perPane() {
        let s = EditorStatusStore()
        let a = PaneLeafID(1), b = PaneLeafID(2)
        s.setPane(a, VimStatus())
        s.setPane(b, VimStatus())
        #expect(!invalidates({ _ = s.pane(b) }, by: { s.setPane(a, VimStatus(mode: .insert)) }))
        #expect(invalidates({ _ = s.pane(a) }, by: { s.setPane(a, VimStatus(mode: .normal)) }))
    }

    @Test("writes through the whole-dictionary forwarder stay per pane, and equal values notify nobody")
    func forwarderPerPane() {
        let s = EditorStatusStore()
        let a = PaneLeafID(1), b = PaneLeafID(2)
        s.allPanes = [a: VimStatus(), b: VimStatus()]
        #expect(!invalidates({ _ = s.pane(b) }, by: { s.allPanes[a] = VimStatus(mode: .insert) }))
        #expect(!invalidates({ _ = s.pane(a) }, by: { s.allPanes[a] = VimStatus(mode: .insert) }))
        #expect(s.pane(a)?.mode == .insert)
    }

    @Test("adding and removing panes, and the whole-dictionary view, behave like the old dictionary")
    func dictionarySemantics() {
        let s = EditorStatusStore()
        let a = PaneLeafID(1), b = PaneLeafID(2)
        s.allPanes[a] = VimStatus(mode: .insert)
        s.setPane(b, VimStatus())
        #expect(Set(s.allPanes.keys) == [a, b])
        s.allPanes[a] = nil
        #expect(s.pane(a) == nil)
        #expect(Set(s.allPanes.keys) == [b])
        s.allPanes = [:]
        #expect(s.allPanes.isEmpty)
        // A reader of a missing pane learns when it appears.
        #expect(invalidates({ _ = s.pane(a) }, by: { s.setPane(a, VimStatus()) }))
    }

    @Test("the primary editor's status and the shell's pending keys are independent")
    func primaryIndependent() {
        let s = EditorStatusStore()
        #expect(!invalidates({ _ = s.shellPending }, by: { s.liveVimStatus = VimStatus(mode: .insert) }))
        #expect(!invalidates({ _ = s.liveVimMode }, by: { s.shellPending = "g" }))
    }
}
