import Foundation

/// `publish` block of a mirror link / invite (M3, SPEC-ESPELHO-SELADO §A15).
public struct PublishPolicy: Codable, Sendable, Equatable, Hashable {
    public var allowed: Bool
    /// `"flagged"` (notes with `publish: true`), `"all"` or `"folder:<prefix>"`.
    public var scope: String
    /// Let search engines index the pages (off by default).
    public var index: Bool

    public init(allowed: Bool = true, scope: String = "flagged", index: Bool = false) {
        self.allowed = allowed
        self.scope = scope
        self.index = index
    }

    enum CodingKeys: String, CodingKey { case allowed, scope, index }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowed = try c.decodeIfPresent(Bool.self, forKey: .allowed) ?? false
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "flagged"
        index = try c.decodeIfPresent(Bool.self, forKey: .index) ?? false
    }

    /// The scope choices of the invite form.
    public enum Scope: Sendable, Equatable {
        case flagged, all, folder(String)

        public var wire: String {
            switch self {
            case .flagged: return "flagged"
            case .all: return "all"
            case .folder(let p): return "folder:" + p
            }
        }

        public init(wire: String) {
            if wire == "all" { self = .all } else if wire.hasPrefix("folder:") { self = .folder(String(wire.dropFirst(7))) } else { self = .flagged }
        }
    }

    /// Label of the scope, in the UI language.
    public var scopeLabel: String {
        switch Scope(wire: scope) {
        case .flagged: return L("federation.scope.flagged")
        case .all: return L("federation.scope.all")
        case .folder(let p): return L("federation.scope.folder", p)
        }
    }
}

/// One federation link of a vault (`GET /api/vaults/:vault/federations`).
public struct FederationLink: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    /// `"home"` | `"follower"` (this server holds the copy).
    public let role: String
    public let peerURL: String
    /// `"active"` | `"revoked"` | `"severed"` | …
    public let status: String
    /// `"replica"` | `"mirror"`.
    public let mode: String
    public let severPolicy: String?
    public let publish: PublishPolicy?
    public let paused: Bool
    public let lastContactAt: Date?
    public let jurisdiction: String?
    public let revokedAt: Date?
    // Home side of a mirror.
    public let mirrorAckedSeq: Int64?
    public let headSeq: Int64?
    public let lagSeq: Int64?
    public let pendingDeletes: Int64?
    public let oldestPendingDeleteAt: Date?
    public let erasureLagging: Bool
    // Mirror side.
    public let homeSeq: Int64?
    public let promoted: Bool
    public let lastIntegrityAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, role, status, mode, publish, paused, jurisdiction, promoted
        case peerURL = "peer_url"
        case severPolicy = "sever_policy"
        case lastContactAt = "last_contact_at"
        case revokedAt = "revoked_at"
        case mirrorAckedSeq = "mirror_acked_seq"
        case headSeq = "head_seq"
        case lagSeq = "lag_seq"
        case pendingDeletes = "pending_deletes"
        case oldestPendingDeleteAt = "oldest_pending_delete_at"
        case erasureLagging = "erasure_lagging"
        case homeSeq = "home_seq"
        case lastIntegrityAt = "last_integrity_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func date(_ k: CodingKeys) -> Date? {
            (try? c.decodeIfPresent(String.self, forKey: k)).flatMap { $0 }.flatMap(SessionResponse.parseISO8601)
        }
        // ids are UUIDs or ints depending on the table; accept both.
        if let s = try? c.decode(String.self, forKey: .id) { id = s } else { id = String(try c.decode(Int64.self, forKey: .id)) }
        role = try c.decode(String.self, forKey: .role)
        peerURL = try c.decodeIfPresent(String.self, forKey: .peerURL) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "replica"
        severPolicy = try c.decodeIfPresent(String.self, forKey: .severPolicy)
        publish = try? c.decodeIfPresent(PublishPolicy.self, forKey: .publish)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        lastContactAt = date(.lastContactAt)
        jurisdiction = try c.decodeIfPresent(String.self, forKey: .jurisdiction)
        revokedAt = date(.revokedAt)
        mirrorAckedSeq = try c.decodeIfPresent(Int64.self, forKey: .mirrorAckedSeq)
        headSeq = try c.decodeIfPresent(Int64.self, forKey: .headSeq)
        lagSeq = try c.decodeIfPresent(Int64.self, forKey: .lagSeq)
        pendingDeletes = try c.decodeIfPresent(Int64.self, forKey: .pendingDeletes)
        oldestPendingDeleteAt = date(.oldestPendingDeleteAt)
        erasureLagging = try c.decodeIfPresent(Bool.self, forKey: .erasureLagging) ?? false
        homeSeq = try c.decodeIfPresent(Int64.self, forKey: .homeSeq)
        promoted = try c.decodeIfPresent(Bool.self, forKey: .promoted) ?? false
        lastIntegrityAt = date(.lastIntegrityAt)
    }

    public var isMirror: Bool { mode == "mirror" }
    public var isHome: Bool { role == "home" }
}

/// Body of `POST /api/vaults/:vault/federation-invites`.
public struct FederationInviteRequest: Encodable, Sendable, Equatable {
    public var mode: String
    public var serverURLHint: String?
    public var publish: PublishPolicy?
    public var severPolicy: String?

    public init(mode: String = "mirror", serverURLHint: String? = nil, publish: PublishPolicy? = nil, severPolicy: String? = nil) {
        self.mode = mode
        self.serverURLHint = serverURLHint
        self.publish = publish
        self.severPolicy = severPolicy
    }

    enum CodingKeys: String, CodingKey {
        case mode, publish
        case serverURLHint = "server_url_hint"
        case severPolicy = "sever_policy"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        if let h = serverURLHint, !h.isEmpty { try c.encode(h, forKey: .serverURLHint) }
        if let publish { try c.encode(publish, forKey: .publish) }
        if let severPolicy { try c.encode(severPolicy, forKey: .severPolicy) }
    }
}

/// A federation invite (`toInviteDTO`).
public struct FederationInvite: Decodable, Sendable, Equatable {
    public let token: String
    public let mode: String?
    public let severPolicy: String?
    public let publish: PublishPolicy?
    public let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case token, mode, publish
        case severPolicy = "sever_policy"
        case expiresAt = "expires_at"
    }
}

/// Presentation of a link (UI language) for the book settings sheet (pure;
/// unit-tested).
public enum FederationCopy {
    public static func role(_ l: FederationLink) -> String {
        switch (l.isHome, l.isMirror) {
        case (true, true): return l.publish?.allowed == true ? L("federation.role.home_publish") : L("federation.role.home_mirror")
        case (true, false): return L("federation.role.home_replica")
        case (false, true): return l.promoted ? L("federation.role.promoted") : L("federation.role.mirror")
        case (false, false): return L("federation.role.replica")
        }
    }

    public static func status(_ l: FederationLink) -> String {
        if l.paused { return L("federation.status.paused") }
        switch l.status {
        case "active": return L("federation.status.active")
        case "revoked": return L("federation.status.revoked")
        case "severed": return L("federation.status.severed")
        default: return l.status
        }
    }

    /// Lag line (home side of a mirror).
    public static func lag(_ l: FederationLink) -> String? {
        guard l.isHome, l.isMirror, let lag = l.lagSeq else { return nil }
        if lag <= 0 { return L("federation.lag.none") }
        return L("federation.lag.behind", lag)
    }

    public static func pendingDeletes(_ l: FederationLink) -> String? {
        guard l.isHome, l.isMirror, let n = l.pendingDeletes, n > 0 else { return nil }
        return L("federation.pending_deletes", n)
    }

    /// LGPD erasure SLA warning (home side).
    public static func erasureWarning(_ l: FederationLink) -> String? {
        guard l.erasureLagging else { return nil }
        return L("federation.erasure_warning")
    }

    public static func integrity(_ l: FederationLink, now: Date = Date()) -> String? {
        guard !l.isHome, l.isMirror else { return nil }
        guard let at = l.lastIntegrityAt else { return L("federation.integrity.never") }
        return L("federation.integrity.checked", relative(at, now: now))
    }

    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return L("federation.ago.now") }
        if s < 3600 { return L("federation.ago.minutes", s / 60) }
        if s < 86400 { return L("federation.ago.hours", s / 3600) }
        return L("federation.ago.days", s / 86400)
    }

    /// Consent text shown before creating a publish mirror invite.
    public static func publishConsent(_ p: PublishPolicy) -> String {
        L("federation.consent", p.scopeLabel,
          p.index ? L("federation.consent.indexed") : L("federation.consent.not_indexed"))
    }
}
