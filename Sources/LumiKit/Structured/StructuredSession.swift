import Foundation

/// What a structured view (board, canvas) needs from a live note session
/// (CRDT-CLIENT-PROTOCOL §2): the document plus its join state. Read-only
/// until the first SyncStep2 (`hasSynced`); `emptyAtSync` with a non-empty
/// REST body is the legacy uninitialised note (§2.2.5).
@MainActor
public protocol StructuredSession: CollaborativeDocument {
    var phase: EditorSnapshot.Phase { get }
    var hasSynced: Bool { get }
    var emptyAtSync: Bool { get }
    var termination: SessionTermination? { get }
    var peers: [PeerPresence] { get }
    var isDestroyed: Bool { get }
    /// `.read` (M2): a Viewer / mirror-book socket — live, never editable.
    var mode: SyncMode { get }
    /// "Load file contents" (§2.2.5), explicit user action.
    func initialiseFromFile(_ body: String) -> Bool
}

extension OpenNoteSession: StructuredSession {}

public extension StructuredSession {
    /// Toolbar status (web `StructuredNoteView` parity), nil when live
    /// and alone.
    var structuredStatus: String? {
        if mode == .read {
            if termination != nil { return L("board.status.read_live_unavailable") }
            if !hasSynced { return L("board.status.connecting_read_only") }
            return phase == .live ? L("board.status.read_only_live") : L("board.status.read_only_offline")
        }
        if termination == .lineageChanged { return L("board.status.conflict_copy") }
        if termination != nil { return L("board.status.live_unavailable") }
        if !isEditable { return L("board.status.connecting_read_only") }
        if phase != .live { return L("board.status.offline") }
        return peers.isEmpty ? nil : L("board.status.editing", peers.count + 1)
    }
}
