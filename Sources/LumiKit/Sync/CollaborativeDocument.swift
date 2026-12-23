import Foundation

/// A change the replica asks the editor to replay.
public enum DocumentChange: Sendable, Equatable {
    /// A peer's update (or a merged REST snapshot): sequential ranged
    /// edits. Map the caret/selection through them; not undoable.
    case remote([TextEdit])
    /// This user's undo/redo, already applied to the replica. Move the
    /// caret to the first edit.
    case undo([TextEdit])
    /// The editor and the replica disagreed (should never happen):
    /// replace the editor text wholesale.
    case resync(String)
}

/// What an editor binds to when it edits a collaborative note. The
/// editor is the single owner of its text buffer; it pushes every local
/// edit here as ranged ops and replays `changeHandler` changes in place.
@MainActor
public protocol CollaborativeDocument: AnyObject {
    /// Replica text, read once when the editor mounts (§2.2.4: an editor
    /// must start from the Y.Text, never empty).
    var text: String { get }
    /// False before the first SyncStep2 (§2.2.3) and for read-only
    /// sessions. Editors must refuse input while false.
    var isEditable: Bool { get }
    /// Set by the mounted editor. Called synchronously on the main actor
    /// for every non-local change.
    var changeHandler: ((DocumentChange) -> Void)? { get set }
    /// Apply local ranged edits (UTF-16, sequential) in one transaction.
    func applyLocal(_ edits: [TextEdit])
    /// Apply a planned structured op (SPEC-OPS §11): sequential edits in
    /// ONE transaction with the tracked local origin `lumi:op`, so undo
    /// reverts the whole op as one step. Documents without an op origin
    /// fall back to `applyLocal`.
    func applyOp(_ edits: [TextEdit])
    /// Apply an AI proposal the person accepted (SPEC-AI R2): sequential
    /// edits in ONE transaction with the tracked local origin `ai:mac`
    /// (one undo step). Documents without it fall back to `applyOp`.
    func applyAI(_ edits: [TextEdit])
    /// CRDT undo/redo of this user's own change groups (§8). The edits
    /// come back through `changeHandler` as `.undo`.
    @discardableResult func undo() -> Bool
    @discardableResult func redo() -> Bool
    /// Close the current undo group (vim change boundary).
    func breakUndoGroup()
}

public extension CollaborativeDocument {
    func applyOp(_ edits: [TextEdit]) { applyLocal(edits) }
    func applyAI(_ edits: [TextEdit]) { applyOp(edits) }
}

/// A one-off notice about a remote update (CRDT protocol §15.3).
public struct RemoteUpdateNotice: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A peer cut inside an emoji (surrogate pair): both halves now
        /// read U+FFFD, as on every Yjs peer.
        case splitPairRepaired
        /// An update could not be applied safely and was set aside.
        case quarantined
    }
    public let kind: Kind
    public let serial: Int

    public init(kind: Kind, serial: Int) {
        self.kind = kind
        self.serial = serial
    }

    /// Toast copy, in the UI language.
    public var message: String {
        switch kind {
        case .splitPairRepaired:
            return L("sync.notice.split_pair")
        case .quarantined:
            return L("sync.notice.quarantined")
        }
    }
}

/// Why a session stopped for good (§5 fatal closes).
public enum SessionTermination: Sendable, Equatable {
    /// 4401 / probe 401 / ticket 401: token dead → sign in again.
    case unauthorized
    /// 4403 / auth permission-denied: no `note.edit` → read-only.
    case forbidden
    /// 4404: note deleted.
    case notFound
    /// 1008: per-user concurrent socket cap.
    case policy
    /// No server URL / token configured.
    case notConfigured
    /// The persisted replica belongs to another CRDT lineage than the
    /// server's doc (note recreated, CRDT reset): it was not merged. The
    /// store replaces the session with a fresh one (`ReplicaConflict`).
    case lineageChanged
    /// 4410 `access_lost` (SPEC-ENTERPRISE §8.8), or a 404 whose
    /// tombstone says `hidden`: the note is no longer visible to this
    /// user. Terminal: the doc and its replica are gone, no conflict copy,
    /// nothing offered for export, no reconnect.
    case accessLost
    /// A 404 with no newer reason for it, or from a server that went back to
    /// a backup: closed for editing, and the replica stays on this device.
    case unexplained
}

