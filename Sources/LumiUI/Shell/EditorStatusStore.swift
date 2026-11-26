import Foundation
import Observation
import LumiKit

/// The editors' live status (vim mode, pending keys, recording) and the
/// shell's pending keys: the AppState values that change while you type.
/// First sub-store split out of `AppState` (Phase 3 WP 0.9).
///
/// Secondary panes get one observable box each, so a mode change in one
/// split pane invalidates only the views reading *that* pane (its mode
/// edge, its editor host), not every pane that read the shared
/// `[PaneLeafID: VimStatus]` dictionary. `AppState` keeps forwarding
/// properties, so existing call sites read and write exactly as before.
@Observable
@MainActor
public final class EditorStatusStore {
    /// Vim mode of the primary pane's editor.
    public var liveVimMode: VimMode = .normal
    /// Live status of the primary pane's editor (legend, status line).
    public var liveVimStatus = VimStatus()
    /// Keys pending in the explorer / reader keymap (`g`, `z`, a count).
    public var shellPending = ""

    @Observable
    @MainActor
    final class PaneBox {
        var status: VimStatus
        init(_ status: VimStatus) { self.status = status }
    }

    /// Changes only when a pane gains or loses a status, not per update.
    private var panes: [PaneLeafID: PaneBox] = [:]

    public init() {}

    /// One pane's status; tracks that pane only (plus its presence).
    public func pane(_ leaf: PaneLeafID) -> VimStatus? { panes[leaf]?.status }

    /// Set (or, with nil, forget) one pane's status, notifying only the
    /// readers of that pane when it already had one.
    public func setPane(_ leaf: PaneLeafID, _ status: VimStatus?) {
        guard let status else {
            if panes[leaf] != nil { panes[leaf] = nil }
            return
        }
        if let box = panes[leaf] {
            box.status = status
        } else {
            panes[leaf] = PaneBox(status)
        }
    }

    /// Every pane's status (reads all of them: prefer `pane(_:)`).
    public var allPanes: [PaneLeafID: VimStatus] {
        get { panes.mapValues(\.status) }
        set {
            for leaf in panes.keys where newValue[leaf] == nil { panes[leaf] = nil }
            for (leaf, status) in newValue { setPane(leaf, status) }
        }
    }
}
