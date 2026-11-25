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

    /// pt-BR label of the scope.
    public var scopeLabel: String {
        switch Scope(wire: scope) {
        case .flagged: return "notas marcadas para publicar"
        case .all: return "o livro inteiro"
        case .folder(let p): return "a pasta \(p)"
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

/// pt-BR presentation of a link for the book settings sheet (pure;
/// unit-tested).
public enum FederationCopy {
    public static func role(_ l: FederationLink) -> String {
        switch (l.isHome, l.isMirror) {
        case (true, true): return l.publish?.allowed == true ? "Espelho de publicação (este servidor é a origem)" : "Espelho (este servidor é a origem)"
        case (true, false): return "Réplica (este servidor é a origem)"
        case (false, true): return l.promoted ? "Espelho promovido" : "Espelho somente leitura deste livro"
        case (false, false): return "Réplica deste livro"
        }
    }

    public static func status(_ l: FederationLink) -> String {
        if l.paused { return "pausado" }
        switch l.status {
        case "active": return "ativo"
        case "revoked": return "revogado"
        case "severed": return "desligado"
        default: return l.status
        }
    }

    /// Lag line (home side of a mirror).
    public static func lag(_ l: FederationLink) -> String? {
        guard l.isHome, l.isMirror, let lag = l.lagSeq else { return nil }
        if lag <= 0 { return "em dia" }
        return lag == 1 ? "1 alteração atrás" : "\(lag) alterações atrás"
    }

    public static func pendingDeletes(_ l: FederationLink) -> String? {
        guard l.isHome, l.isMirror, let n = l.pendingDeletes, n > 0 else { return nil }
        return n == 1 ? "1 exclusão pendente" : "\(n) exclusões pendentes"
    }

    /// LGPD erasure SLA warning (home side).
    public static func erasureWarning(_ l: FederationLink) -> String? {
        guard l.erasureLagging else { return nil }
        return "O espelho não aplicou exclusões dentro do prazo (24 h). Dados apagados aqui ainda podem existir lá."
    }

    public static func integrity(_ l: FederationLink, now: Date = Date()) -> String? {
        guard !l.isHome, l.isMirror else { return nil }
        guard let at = l.lastIntegrityAt else { return "integridade ainda não verificada" }
        return "integridade verificada " + relative(at, now: now)
    }

    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "agora há pouco" }
        if s < 3600 { return "há \(s / 60) min" }
        if s < 86400 { return "há \(s / 3600) h" }
        return "há \(s / 86400) d"
    }

    /// Consent text shown before creating a publish mirror invite.
    public static func publishConsent(_ p: PublishPolicy) -> String {
        "Publicar torna \(p.scopeLabel) legível por qualquer pessoa na internet, sem login, a partir do servidor espelho. "
            + (p.index ? "Mecanismos de busca poderão indexar as páginas. " : "As páginas não serão indexadas por mecanismos de busca. ")
            + "Quando o vínculo for desfeito, o espelho apaga a cópia."
    }
}
