import Foundation

/// Server-side vault (`GET /api/vaults`, `GET /api/vaults/:id`). Mirrors the
/// server's `vaultDTO`. We model `id` and `createdBy` as Foundation UUIDs;
/// the server emits them as canonical strings.
public struct RemoteVault: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public let slug: String
    public let name: String
    public let createdBy: UUID
    public let createdAt: Date?
    /// SPEC-V3 vault ownership: the user who holds the non-removable
    /// Admin-equivalent grant. Optional so DTOs from pre-v3 servers (no
    /// `owner_user_id` column yet) still decode.
    public let ownerUserID: UUID?
    /// SPEC-V3 share-a-copy provenance. Present only on vaults created via
    /// `POST /api/vaults/:vault/copies` — records where the fork came from.
    public let copiedFrom: VaultCopyProvenance?
    /// SPEC-LIVROS §3.5 additions. All optional so pre-feed servers decode.
    /// `head` = current per-vault `seq` on this server.
    public let head: Int64?
    /// Caller's role name in this vault.
    public let role: String?
    public let canEdit: Bool?
    public let federation: VaultFederation?
    /// This server only holds a read-only mirror of the vault (M1+).
    public let mirror: Bool?
    /// SPEC-ENTERPRISE §5.5, sent only once the server has an
    /// organization (absent = "direct membership", §2): the book kind
    /// (`standard|personal|group|org`), its owning group, and the
    /// caller's effective access (`level`, `read_only`, `via`, `ceilings`).
    public var kind: String?
    public var group: BookGroupRef?
    public var access: BookAccessInfo?

    /// Read-only here: a mirror book (the server refuses every write).
    public var isMirror: Bool { mirror == true || federation?.isMirror == true }

    enum CodingKeys: String, CodingKey {
        case id, slug, name, head, role, federation, mirror, kind, group, access
        case createdBy = "created_by"
        case createdAt = "created_at"
        case ownerUserID = "owner_user_id"
        case copiedFrom = "copied_from"
        case canEdit = "can_edit"
    }

    public init(id: UUID, slug: String, name: String, createdBy: UUID, createdAt: Date?,
                ownerUserID: UUID? = nil, copiedFrom: VaultCopyProvenance? = nil,
                head: Int64? = nil, role: String? = nil, canEdit: Bool? = nil,
                federation: VaultFederation? = nil, mirror: Bool? = nil) {
        self.mirror = mirror
        self.id = id
        self.slug = slug
        self.name = name
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.ownerUserID = ownerUserID
        self.copiedFrom = copiedFrom
        self.head = head
        self.role = role
        self.canEdit = canEdit
        self.federation = federation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.slug = try container.decode(String.self, forKey: .slug)
        self.name = try container.decode(String.self, forKey: .name)
        self.createdBy = try container.decode(UUID.self, forKey: .createdBy)
        if let raw = try container.decodeIfPresent(String.self, forKey: .createdAt) {
            self.createdAt = SessionResponse.parseISO8601(raw)
        } else {
            self.createdAt = nil
        }
        self.ownerUserID = try container.decodeIfPresent(UUID.self, forKey: .ownerUserID)
        self.copiedFrom = try container.decodeIfPresent(VaultCopyProvenance.self, forKey: .copiedFrom)
        self.head = try container.decodeIfPresent(Int64.self, forKey: .head)
        self.role = try container.decodeIfPresent(String.self, forKey: .role)
        self.canEdit = try container.decodeIfPresent(Bool.self, forKey: .canEdit)
        self.federation = try container.decodeIfPresent(VaultFederation.self, forKey: .federation)
        self.mirror = try container.decodeIfPresent(Bool.self, forKey: .mirror)
        // Additive and optional: a malformed enterprise field never hides
        // the book.
        self.kind = try? container.decodeIfPresent(String.self, forKey: .kind)
        self.group = try? container.decodeIfPresent(BookGroupRef.self, forKey: .group)
        self.access = try? container.decodeIfPresent(BookAccessInfo.self, forKey: .access)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(slug, forKey: .slug)
        try container.encode(name, forKey: .name)
        try container.encode(createdBy, forKey: .createdBy)
        if let createdAt {
            try container.encode(createdAt.ISO8601Format(.iso8601(timeZone: .gmt)), forKey: .createdAt)
        }
        if let ownerUserID {
            try container.encode(ownerUserID, forKey: .ownerUserID)
        }
        if let copiedFrom {
            try container.encode(copiedFrom, forKey: .copiedFrom)
        }
        try container.encodeIfPresent(head, forKey: .head)
        try container.encodeIfPresent(role, forKey: .role)
        try container.encodeIfPresent(canEdit, forKey: .canEdit)
        try container.encodeIfPresent(federation, forKey: .federation)
        try container.encodeIfPresent(mirror, forKey: .mirror)
        try container.encodeIfPresent(kind, forKey: .kind)
        try container.encodeIfPresent(group, forKey: .group)
        try container.encodeIfPresent(access, forKey: .access)
    }
}

/// Provenance stamp on a vault that was created as a share-a-copy fork
/// (`copied_from` JSONB on the server). A copy shares nothing after
/// creation — this is a historical record only, no live link.
public struct VaultCopyProvenance: Codable, Sendable, Equatable, Hashable {
    public let vaultID: UUID
    public let slug: String
    public let copiedBy: UUID
    public let copiedAt: Date?

    enum CodingKeys: String, CodingKey {
        case vaultID = "vault_id"
        case slug
        case copiedBy = "copied_by"
        case copiedAt = "copied_at"
    }

    public init(vaultID: UUID, slug: String, copiedBy: UUID, copiedAt: Date?) {
        self.vaultID = vaultID
        self.slug = slug
        self.copiedBy = copiedBy
        self.copiedAt = copiedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.vaultID = try c.decode(UUID.self, forKey: .vaultID)
        self.slug = try c.decode(String.self, forKey: .slug)
        self.copiedBy = try c.decode(UUID.self, forKey: .copiedBy)
        if let raw = try c.decodeIfPresent(String.self, forKey: .copiedAt) {
            self.copiedAt = SessionResponse.parseISO8601(raw)
        } else {
            self.copiedAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vaultID, forKey: .vaultID)
        try c.encode(slug, forKey: .slug)
        try c.encode(copiedBy, forKey: .copiedBy)
        if let copiedAt {
            try c.encode(copiedAt.ISO8601Format(.iso8601(timeZone: .gmt)), forKey: .copiedAt)
        }
    }
}

/// One member of a vault. Mirrors the server's `memberDTO` from
/// `GET /api/vaults/:vault/members`.
public struct RemoteMember: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let vaultID: UUID
    public let userID: UUID
    public let username: String
    public let displayName: String
    public let roleID: UUID
    public let roleName: String
    public let capabilities: [String]
    public let isSeedRole: Bool
    public let joinedAt: Date?

    /// `userID` is unique within a vault — good enough for SwiftUI list IDs.
    public var id: UUID { userID }

    enum CodingKeys: String, CodingKey {
        case vaultID = "vault_id"
        case userID = "user_id"
        case username
        case displayName = "display_name"
        case roleID = "role_id"
        case roleName = "role_name"
        case capabilities
        case isSeedRole = "is_seed_role"
        case joinedAt = "joined_at"
    }

    public init(vaultID: UUID, userID: UUID, username: String, displayName: String,
                roleID: UUID, roleName: String, capabilities: [String],
                isSeedRole: Bool, joinedAt: Date?) {
        self.vaultID = vaultID
        self.userID = userID
        self.username = username
        self.displayName = displayName
        self.roleID = roleID
        self.roleName = roleName
        self.capabilities = capabilities
        self.isSeedRole = isSeedRole
        self.joinedAt = joinedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.vaultID = try c.decode(UUID.self, forKey: .vaultID)
        self.userID = try c.decode(UUID.self, forKey: .userID)
        self.username = try c.decode(String.self, forKey: .username)
        self.displayName = try c.decode(String.self, forKey: .displayName)
        self.roleID = try c.decode(UUID.self, forKey: .roleID)
        self.roleName = try c.decode(String.self, forKey: .roleName)
        self.capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        self.isSeedRole = try c.decode(Bool.self, forKey: .isSeedRole)
        if let raw = try c.decodeIfPresent(String.self, forKey: .joinedAt) {
            self.joinedAt = SessionResponse.parseISO8601(raw)
        } else {
            self.joinedAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vaultID, forKey: .vaultID)
        try c.encode(userID, forKey: .userID)
        try c.encode(username, forKey: .username)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(roleID, forKey: .roleID)
        try c.encode(roleName, forKey: .roleName)
        try c.encode(capabilities, forKey: .capabilities)
        try c.encode(isSeedRole, forKey: .isSeedRole)
        if let joinedAt {
            try c.encode(joinedAt.ISO8601Format(.iso8601(timeZone: .gmt)), forKey: .joinedAt)
        }
    }
}

/// A role defined on a vault (`GET /api/vaults/:vault/roles`). Capabilities
/// are stored as raw strings — the apple-client doesn't (yet) parse them into
/// the server's typed `Capability` enum; we treat them as opaque labels.
public struct RemoteRole: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public let vaultID: UUID
    public let name: String
    public let capabilities: [String]
    public let isSeed: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case vaultID = "vault_id"
        case name
        case capabilities
        case isSeed = "is_seed"
    }

    public init(id: UUID, vaultID: UUID, name: String, capabilities: [String], isSeed: Bool) {
        self.id = id
        self.vaultID = vaultID
        self.name = name
        self.capabilities = capabilities
        self.isSeed = isSeed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.vaultID = try c.decode(UUID.self, forKey: .vaultID)
        self.name = try c.decode(String.self, forKey: .name)
        self.capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        self.isSeed = try c.decode(Bool.self, forKey: .isSeed)
    }
}
