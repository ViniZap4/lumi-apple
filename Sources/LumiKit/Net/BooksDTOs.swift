import Foundation

/// `GET /api/info` (public, SPEC-LIVROS §3.5). Used by "Add server" to show
/// the name/version and to detect two URLs pointing at the same server
/// (same `public_key`).
public struct ServerInfo: Codable, Sendable, Equatable {
    public let name: String?
    public let version: String?
    public let protocolVersion: Int?
    public let publicKey: String?
    public let registration: String?

    enum CodingKeys: String, CodingKey {
        case name, version, registration
        case protocolVersion = "protocol"
        case publicKey = "public_key"
    }

    public init(name: String?, version: String?, protocolVersion: Int?, publicKey: String?, registration: String?) {
        self.name = name
        self.version = version
        self.protocolVersion = protocolVersion
        self.publicKey = publicKey
        self.registration = registration
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion)
        publicKey = try c.decodeIfPresent(String.self, forKey: .publicKey)
        // `true` / `false` count too, and a form this version does not know
        // must not hide the rest.
        registration = (try? c.decodeIfPresent(String.self, forKey: .registration))
            ?? (try? c.decodeIfPresent(Bool.self, forKey: .registration)).map { $0 ? "open" : "closed" }
    }
}

/// `federation` block on a vault row (SPEC-LIVROS §3.5).
public struct VaultFederation: Codable, Sendable, Equatable, Hashable {
    /// `"home"`, `"follower"` or nil (not federated).
    public let role: String?
    public let homeURL: String?
    public let status: String?
    /// This server's follower link: `"replica"` | `"mirror"` | nil (M1+).
    public let mode: String?

    enum CodingKeys: String, CodingKey {
        case role, status, mode
        case homeURL = "home_url"
    }

    public init(role: String?, homeURL: String?, status: String?, mode: String? = nil) {
        self.role = role
        self.homeURL = homeURL
        self.status = status
        self.mode = mode
    }

    public var isHome: Bool { role == "home" }
    /// A read-only mirror on this server.
    public var isMirror: Bool { role == "mirror" || mode == "mirror" }
}

/// `GET /api/vaults/:vault/changes` envelope.
public struct VaultChangesResponse: Decodable, Sendable, Equatable {
    public struct Deleted: Decodable, Sendable, Equatable {
        public let id: String
        public let seq: Int64
        /// Why the note left this caller's view (SPEC-ENTERPRISE §8.8):
        /// `deleted`, `hidden` (moved into a restricted folder) or
        /// `rekeyed` (with `new_id`). Servers without restricted folders
        /// may omit it, which means `deleted`.
        public let reason: String?
        /// The note's new id for `reason: "rekeyed"`.
        public let newID: String?

        enum CodingKeys: String, CodingKey { case id, seq, reason, newID = "new_id" }

        public init(id: String, seq: Int64, reason: String? = nil, newID: String? = nil) {
            self.id = id
            self.seq = seq
            self.reason = reason
            self.newID = newID
        }

        /// The tombstone's reason, read safely (`NoteGoneReason`).
        public var goneReason: NoteGoneReason { NoteGoneReason(tombstoneReason: reason, newID: newID) }
    }

    /// An attachment change (`{"kind":"file","path","op","sha256","size","seq"}`).
    public struct FileChange: Decodable, Sendable, Equatable {
        public enum Op: String, Decodable, Sendable { case put, delete }
        public let path: String
        public let op: Op
        public let sha256: String?
        public let size: Int64?
        public let seq: Int64

        public init(path: String, op: Op, sha256: String? = nil, size: Int64? = nil, seq: Int64) {
            self.path = path
            self.op = op
            self.sha256 = sha256
            self.size = size
            self.seq = seq
        }
    }

    private struct SeqOnly: Decodable {
        let id: String?
        let changeSeq: Int64?
        enum CodingKeys: String, CodingKey { case id, changeSeq = "change_seq" }
    }

    public let notes: [RemoteNote]
    public let deleted: [Deleted]
    public let files: [FileChange]
    public let head: Int64
    public let more: Bool
    /// The highest entry seq on this page (notes' `change_seq`, tombstones,
    /// files); nil on an empty page.
    public let maxSeq: Int64?
    /// Each listed note's `change_seq`, from servers that send it.
    public let noteSeqs: [String: Int64]

    enum CodingKeys: String, CodingKey { case notes, deleted, files, head, more }

    public init(notes: [RemoteNote], deleted: [Deleted], files: [FileChange] = [], head: Int64, more: Bool, maxSeq: Int64? = nil,
                noteSeqs: [String: Int64] = [:]) {
        self.notes = notes
        self.deleted = deleted
        self.files = files
        self.head = head
        self.more = more
        self.maxSeq = maxSeq ?? (deleted.map(\.seq) + files.map(\.seq) + noteSeqs.values).max()
        self.noteSeqs = noteSeqs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notes = try c.decodeIfPresent([RemoteNote].self, forKey: .notes) ?? []
        let seqs = (try? c.decodeIfPresent([SeqOnly].self, forKey: .notes))??.map { $0 } ?? []
        deleted = try c.decodeIfPresent([Deleted].self, forKey: .deleted) ?? []
        files = try c.decodeIfPresent([FileChange].self, forKey: .files) ?? []
        head = try c.decode(Int64.self, forKey: .head)
        more = try c.decodeIfPresent(Bool.self, forKey: .more) ?? false
        maxSeq = (seqs.compactMap(\.changeSeq) + deleted.map(\.seq) + files.map(\.seq)).max()
        noteSeqs = Dictionary(seqs.compactMap { s in s.id.flatMap { id in s.changeSeq.map { (id, $0) } } }, uniquingKeysWith: { Swift.max($0, $1) })
    }

    /// The entries that still say something: a note listed on the same page
    /// is there again, unless its entry is the newer of the two.
    public var left: [Deleted] {
        let listed = Set(notes.map(\.id))
        return deleted.filter { d in !listed.contains(d.id) || (noteSeqs[d.id].map { $0 < d.seq } ?? false) }
    }

    /// The listed notes that none of `left` is about.
    public var live: [RemoteNote] {
        let gone = Set(left.map(\.id))
        return notes.filter { !gone.contains($0.id) }
    }

    /// Where the next page starts: the highest seq received while
    /// `more`, else the head (SPEC-LIVROS §3.5; a page holding only file
    /// entries must still move the cursor).
    public func nextCursor(after: Int64) -> Int64 {
        if more { return max(after, maxSeq ?? after) }
        return max(after, head)
    }
}

extension LumiAPIError {
    /// `410 {"error":"resync_required","head":N}` from `GET …/changes`.
    public var isResyncRequired: Bool {
        if case let .server(status, _, _) = self, status == 410 { return true }
        if case let .invalidResponse(status) = self, status == 410 { return true }
        return false
    }

    /// True for "this server doesn't have the endpoint" (pre-feed servers).
    public var isEndpointMissing: Bool {
        switch self {
        case let .server(status, _, _), let .invalidResponse(status):
            return status == 404 || status == 405 || status == 501
        default:
            return false
        }
    }

    /// Non-transient failures count toward the "3 strikes → Error" rule
    /// (SPEC-LIVROS §4.1): 5xx, invalid JSON.
    public var isNonTransient: Bool {
        switch self {
        case .decoding: return true
        case let .server(status, _, _), let .invalidResponse(status): return status >= 500
        default: return false
        }
    }
}
