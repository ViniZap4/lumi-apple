import Foundation

/// Why a note answered `404` / `4404` to a client that still holds its
/// replica (SPEC-ENTERPRISE §8.8, threat T24). Read from the `/changes`
/// tombstone's `reason` before any "conflito offline" copy is made: only
/// a real deletion may turn unsent edits into a visible copy. A note that
/// was *hidden* (moved into a restricted folder this user cannot read)
/// must leave no trace on this device.
public enum NoteGoneReason: Sendable, Equatable {
    /// The note was deleted (also: a tombstone without `reason`, from a
    /// server that predates restricted folders). Pending edits may become
    /// a conflict copy.
    case deleted
    /// The note became invisible to this user. Drop, never copy, never
    /// offer for export.
    case hidden
    /// The note now lives under another id (opaque id assigned when it
    /// moved into a restricted folder the user can read). The replica
    /// moves to `newID`.
    case rekeyed(newID: String)
    /// No answer: no tombstone for the note, `410 resync_required`, or the
    /// network failed. Treated like `hidden` (the safe reading: a copy
    /// could publish restricted text outside its folder; residual R9).
    case unknown

    /// A tombstone's `reason` field. An unrecognised value is treated as
    /// `hidden` (never copy what we do not understand); `rekeyed` without
    /// a usable `new_id` likewise.
    public init(tombstoneReason reason: String?, newID: String?) {
        switch reason {
        case nil, "", "deleted": self = .deleted
        case "rekeyed":
            if let newID, !newID.isEmpty { self = .rekeyed(newID: newID) } else { self = .hidden }
        default: self = .hidden
        }
    }

    /// Only a real deletion may produce a "conflito offline" copy.
    public var allowsConflictCopy: Bool { self == .deleted }

    /// The newest tombstone for `noteID` among `deleted` entries, nil when
    /// there is none.
    public static func latest(for noteID: String, in deleted: [VaultChangesResponse.Deleted]) -> NoteGoneReason? {
        deleted.filter { $0.id == noteID }.max { $0.seq < $1.seq }?.goneReason
    }
}

extension LumiAPIClient {
    /// Read `/changes` from the start until a tombstone for `noteID`
    /// turns up (SPEC-ENTERPRISE §8.8 "Before a conflict copy"). Only
    /// called for a note that answered 404 while it held unsent edits, so
    /// the scan is rare. `410`, a network failure or no tombstone at all
    /// answer `.unknown`.
    public func noteGoneReason(vaultID: UUID, noteID: String, pageLimit: Int = 1000,
                               maxPages: Int = 200) async -> NoteGoneReason {
        var after: Int64 = 0
        var found: (seq: Int64, reason: NoteGoneReason)?
        for _ in 0..<maxPages {
            guard let page = try? await vaultChanges(vaultID: vaultID, after: after, limit: pageLimit) else {
                return .unknown
            }
            for d in page.deleted where d.id == noteID && d.seq >= (found?.seq ?? Int64.min) {
                found = (d.seq, d.goneReason)
            }
            let next = page.nextCursor(after: after)
            if !page.more || next <= after { break }
            after = next
        }
        return found?.reason ?? .unknown
    }
}
