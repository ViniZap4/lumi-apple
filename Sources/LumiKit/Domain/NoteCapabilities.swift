import Foundation

/// Per-book capability names the server enforces (server
/// `internal/domain/capability.go`). The seed Editor role is
/// `[note.read, note.create, note.edit, note.delete, note.move]`; there is
/// no `note.write` — checking it left every non-Admin Editor on read
/// sockets (batch 2026-12-02 live-sync investigation).
public enum NoteCapability {
    public static let read = "note.read"
    public static let create = "note.create"
    public static let edit = "note.edit"
    public static let delete = "note.delete"
    public static let move = "note.move"

    /// Does a role's capability list grant `capability`? `*`, the
    /// namespace wildcard (`note.*`) and `vault.*` grant everything in
    /// it; the legacy name `note.write` is read as `note.edit`.
    public static func grants(_ caps: [String], _ capability: String) -> Bool {
        let wanted = capability == "note.write" ? edit : capability
        let ns = wanted.split(separator: ".").first.map { String($0) + ".*" } ?? ""
        return caps.contains { c in
            c == "*" || c == wanted || c == ns || c == "vault.*" || (wanted == edit && c == "note.write")
        }
    }

    /// The live socket mode for a member: edit when they may edit notes
    /// and the book is not a mirror, read otherwise.
    public static func socketMode(_ caps: [String], mirror: Bool) -> SyncMode {
        !mirror && grants(caps, edit) ? .edit : .read
    }
}
