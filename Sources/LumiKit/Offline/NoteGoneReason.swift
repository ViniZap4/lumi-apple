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
    /// The server says nothing about it: no tombstone newer than what was
    /// seen of the note, or a refusal to answer. Never a copy (it could
    /// publish restricted text outside its folder; residual R9), and never
    /// a reason to erase: what is here stays in its replica, out of sight.
    case unknown
    /// The question got no answer (the network, a server error): asked
    /// again later, and nothing changes until then.
    case unanswered
    /// `/changes` lists the note, newer than any tombstone: it is not gone.
    case listed
    /// The server is behind what this device saw of the book: it went back
    /// to a backup, and what it lacks may be only here.
    case restored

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
    /// What `/changes` says of a note that answered 404 (SPEC-ENTERPRISE
    /// §8.8 "Before a conflict copy"). `seen`: the book's `change_seq` when
    /// the note was last known to be there; only an entry after it explains.
    /// Without one, an entry may be from an earlier life of the note, so it
    /// says nothing, but for a new id, which loses no text. `bookAt`: how far
    /// the book was read here. The id of a note that was hidden or got another
    /// id may be given to another note: the first such entry stands against a
    /// later `deleted`, whatever was listed in between.
    public func noteGoneReason(vaultID: UUID, noteID: String, newerThan seen: Int64? = nil, bookAt: Int64? = nil,
                               pageLimit: Int = 1000, maxPages: Int = 200) async -> NoteGoneReason {
        await noteGoneReasons(vaultID: vaultID, [noteID: seen], bookAt: bookAt, pageLimit: pageLimit, maxPages: maxPages)[noteID] ?? .unknown
    }

    /// The same for many notes, by when each was seen, in one reading.
    public func noteGoneReasons(vaultID: UUID, _ notes: [String: Int64?], bookAt: Int64? = nil,
                                pageLimit: Int = 1000, maxPages: Int = 200) async -> [String: NoteGoneReason] {
        guard !notes.isEmpty else { return [:] }
        func all(_ r: NoteGoneReason) -> [String: NoteGoneReason] { notes.mapValues { _ in r } }
        // The server went back, and the book followed it since.
        let since = notes.mapValues { seen in seen.map { s in bookAt.map { min(s, $0) } ?? s } }
        var after = since.values.map { $0 ?? 0 }.min() ?? 0, isFromStart = after == 0
        var found: [String: NoteGoneReason] = [:], first: [String: VaultChangesResponse.Deleted] = [:], restored = Set<String>()
        for _ in 0..<maxPages {
            let page: VaultChangesResponse
            do {
                page = try await vaultChanges(vaultID: vaultID, after: after, limit: pageLimit)
            } catch {
                // Older than what the server keeps: from the start there is
                // always an answer.
                guard error.isResyncRequired else { return all(Self.isRefusal(error) ? .unknown : .unanswered) }
                guard !isFromStart else { return all(.unknown) }
                (after, isFromStart, found, first) = (0, true, [:], [:])
                continue
            }
            for (id, s) in since { if let mark = s ?? bookAt, page.head < mark { restored.insert(id) } }
            if restored.count == notes.count { break }
            for d in page.deleted where d.goneReason != .deleted {
                guard let seen = since[d.id] ?? nil, d.seq > seen, d.seq < first[d.id]?.seq ?? .max else { continue }
                first[d.id] = d
            }
            // In the order of the pages: a later one is newer.
            for d in page.left.sorted(by: { $0.seq < $1.seq }) {
                guard let since = since[d.id] else { continue }
                if found[d.id] == .listed { found[d.id] = nil }
                if let since { if d.seq > since { found[d.id] = d.goneReason == .deleted ? first[d.id].flatMap { $0.seq < d.seq ? $0.goneReason : nil } ?? .deleted : d.goneReason } } else if case .rekeyed = d.goneReason { found[d.id] = d.goneReason }
            }
            for n in page.live where since[n.id] != nil { found[n.id] = .listed }
            let next = page.nextCursor(after: after)
            if !page.more || next <= after { break }
            after = next
        }
        return Dictionary(uniqueKeysWithValues: notes.keys.map { ($0, restored.contains($0) ? .restored : found[$0] ?? .unknown) })
    }

    /// The server read the question and will not say: asking again is no use.
    private static func isRefusal(_ e: LumiAPIError) -> Bool {
        switch e {
        case let .server(status, _, _), let .invalidResponse(status): [400, 403, 404, 405, 422, 501].contains(status)
        default: false
        }
    }
}
