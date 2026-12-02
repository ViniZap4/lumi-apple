import Foundation

// Wire shapes of the AI layer (docs/SPEC-AI.md, server/docs/AI.md): agent
// tokens (`lpk_`), the book policy, the consent ledger, confirmations and
// the two feed events. This is the human control surface for agents; the
// Mac never mints or uses an `lpk_` itself here.

/// RFC 3339 timestamps as the Go server writes them (nanosecond fractions
/// included). Fractions are cut to milliseconds before parsing.
public enum AIDate {
    public static func parse(_ raw: String?) -> Date? {
        guard var s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if let dot = s.firstIndex(of: "."), let tz = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let digits = s[s.index(after: dot)..<tz]
            s = String(s[..<dot]) + "." + String((digits + "000").prefix(3)) + String(s[tz...])
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

extension KeyedDecodingContainer {
    func aiDate(_ key: Key) throws -> Date? {
        AIDate.parse(try decodeIfPresent(String.self, forKey: key))
    }
}

// MARK: - Tokens (§2)

/// Token scope (§3.1). `write` implies `read`; `destructive` implies `write`.
public enum AgentScope: String, Sendable, CaseIterable, Identifiable, Codable {
    case read, write, destructive
    public var id: String { rawValue }

    /// The wire list for this level (the server expands it anyway).
    public var wire: [String] {
        switch self {
        case .read: return ["read"]
        case .write: return ["read", "write"]
        case .destructive: return ["read", "write", "destructive"]
        }
    }

    /// The highest level a wire list grants.
    public static func level(of list: [String]) -> AgentScope {
        if list.contains("destructive") { return .destructive }
        if list.contains("write") { return .write }
        return .read
    }

    public var label: String {
        switch self {
        case .read: return "leitura"
        case .write: return "escrita"
        case .destructive: return "destrutiva"
        }
    }

    public var explanation: String {
        switch self {
        case .read: return "Lê, lista e busca notas. Não escreve nada."
        case .write: return "Também cria e edita notas (cada alteração pode ser desfeita)."
        case .destructive: return "Também apaga e move. Apagar sempre pede a sua aprovação no app."
        }
    }
}

/// `books`: `"*"` (every book the user can read, now and later) or ids.
public enum AgentTokenBooks: Sendable, Equatable, Codable {
    case all
    case some([String])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            guard s == "*" else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "books must be \"*\" or a list") }
            self = .all
        } else {
            self = .some(try c.decode([String].self).map { $0.lowercased() })
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .all: try c.encode("*")
        case .some(let ids): try c.encode(ids)
        }
    }
}

/// One listed agent token (never the secret).
public struct AgentToken: Sendable, Equatable, Identifiable, Decodable {
    public let id: UUID
    /// `lpk_` plus the first 8 characters, for recognition.
    public let prefix: String
    public let name: String
    public let runtime: String
    public let provider: String
    public let books: AgentTokenBooks
    public let scope: [String]
    public let origin: String
    public let createdAt: Date?
    public let expiresAt: Date?
    public let lastUsedAt: Date?
    public let revokedAt: Date?
    public let active: Bool

    public var level: AgentScope { AgentScope.level(of: scope) }

    enum CodingKeys: String, CodingKey {
        case id, prefix, name, runtime, provider, books, scope, origin, active
        case createdAt = "created_at", expiresAt = "expires_at"
        case lastUsedAt = "last_used_at", revokedAt = "revoked_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
        name = try c.decode(String.self, forKey: .name)
        runtime = try c.decodeIfPresent(String.self, forKey: .runtime) ?? "mcp"
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "anthropic"
        books = try c.decodeIfPresent(AgentTokenBooks.self, forKey: .books) ?? .some([])
        scope = try c.decodeIfPresent([String].self, forKey: .scope) ?? []
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        createdAt = try c.aiDate(.createdAt)
        expiresAt = try c.aiDate(.expiresAt)
        lastUsedAt = try c.aiDate(.lastUsedAt)
        revokedAt = try c.aiDate(.revokedAt)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? (revokedAt == nil)
    }
}

/// `POST /api/agent-tokens` body.
public struct MintAgentTokenRequest: Sendable, Equatable, Encodable {
    public var name: String
    public var runtime: String
    public var provider: String?
    public var books: AgentTokenBooks
    public var scope: [String]
    public var expiresInDays: Int?

    public init(name: String, runtime: String = "mcp", provider: String? = nil, books: AgentTokenBooks,
                scope: [String], expiresInDays: Int? = nil) {
        self.name = name
        self.runtime = runtime
        self.provider = provider
        self.books = books
        self.scope = scope
        self.expiresInDays = expiresInDays
    }

    enum CodingKeys: String, CodingKey {
        case name, runtime, provider, books, scope
        case expiresInDays = "expires_in_days"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(runtime, forKey: .runtime)
        try c.encodeIfPresent(provider, forKey: .provider)
        try c.encode(books, forKey: .books)
        try c.encode(scope, forKey: .scope)
        try c.encodeIfPresent(expiresInDays, forKey: .expiresInDays)
    }
}

/// `201 {token, agent_token}`: the secret is shown once.
public struct MintedAgentToken: Sendable, Equatable, Decodable {
    public let token: String
    public let agentToken: AgentToken

    enum CodingKeys: String, CodingKey {
        case token
        case agentToken = "agent_token"
    }
}

struct AgentTokenListResponse: Decodable, Sendable { let agentTokens: [AgentToken]
    enum CodingKeys: String, CodingKey { case agentTokens = "agent_tokens" }
}

// MARK: - Book policy (§4)

public enum AIPolicy: String, Sendable, CaseIterable, Identifiable, Codable {
    case off, read, allowed
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return "Desligada"
        case .read: return "Só leitura"
        case .allowed: return "Leitura e escrita"
        }
    }

    public var explanation: String {
        switch self {
        case .off: return "Nenhum agente de IA acessa este livro."
        case .read: return "Agentes podem ler e buscar notas, mas não alterar nada."
        case .allowed: return "Agentes podem ler e escrever. Apagar sempre pede aprovação de quem criou o agente, e toda alteração pode ser desfeita."
        }
    }
}

/// `GET/PUT /api/vaults/:vault/ai-policy`.
public struct AIPolicyView: Sendable, Equatable, Decodable {
    /// The stored value; nil = the default (personal → allowed, shared → off).
    public let policy: AIPolicy?
    public let effective: AIPolicy
    public let shared: Bool
    public let setBy: String?
    public let setByUsername: String?
    public let setAt: Date?

    public init(policy: AIPolicy?, effective: AIPolicy, shared: Bool, setBy: String? = nil,
                setByUsername: String? = nil, setAt: Date? = nil) {
        self.policy = policy
        self.effective = effective
        self.shared = shared
        self.setBy = setBy
        self.setByUsername = setByUsername
        self.setAt = setAt
    }

    enum CodingKeys: String, CodingKey {
        case policy, effective, shared
        case setBy = "set_by", setByUsername = "set_by_username", setAt = "set_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        policy = try c.decodeIfPresent(String.self, forKey: .policy).flatMap(AIPolicy.init(rawValue:))
        // An unknown future value fails closed (off).
        effective = try c.decodeIfPresent(String.self, forKey: .effective).flatMap(AIPolicy.init(rawValue:)) ?? .off
        shared = try c.decodeIfPresent(Bool.self, forKey: .shared) ?? false
        setBy = try c.decodeIfPresent(String.self, forKey: .setBy)
        setByUsername = try c.decodeIfPresent(String.self, forKey: .setByUsername)
        setAt = try c.aiDate(.setAt)
    }
}

/// `PUT` body: `{"policy": "off"|"read"|"allowed"|null}` (null is sent
/// explicitly: back to the default).
struct SetAIPolicyRequest: Encodable, Sendable {
    let policy: AIPolicy?
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let policy { try c.encode(policy.rawValue, forKey: .policy) } else { try c.encodeNil(forKey: .policy) }
    }
    enum CodingKeys: String, CodingKey { case policy }
}

// MARK: - Consents (§5)

public enum AIConsentScope: String, Sendable, CaseIterable, Codable {
    case always, once, never
    public var label: String {
        switch self {
        case .always: return "Sempre"
        case .once: return "Só desta vez"
        case .never: return "Não"
        }
    }
}

public struct AIConsent: Sendable, Equatable, Identifiable, Decodable {
    public let id: UUID
    public let provider: String
    /// nil = "todos os meus livros".
    public let vaultID: String?
    public let scope: String
    public let createdAt: Date?
    public let updatedAt: Date?
    public let expiresAt: Date?

    public var scopeLabel: String { AIConsentScope(rawValue: scope)?.label ?? scope }

    enum CodingKeys: String, CodingKey {
        case id, provider, scope
        case vaultID = "vault_id", createdAt = "created_at", updatedAt = "updated_at", expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        vaultID = try c.decodeIfPresent(String.self, forKey: .vaultID)?.lowercased()
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? ""
        createdAt = try c.aiDate(.createdAt)
        updatedAt = try c.aiDate(.updatedAt)
        expiresAt = try c.aiDate(.expiresAt)
    }
}

struct AIConsentListResponse: Decodable, Sendable { let aiConsents: [AIConsent]
    enum CodingKeys: String, CodingKey { case aiConsents = "ai_consents" }
}

struct SetAIConsentRequest: Encodable, Sendable {
    let provider: String
    let vaultID: String?
    let scope: String
    enum CodingKeys: String, CodingKey { case provider, scope, vaultID = "vault_id" }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        if let vaultID { try c.encode(vaultID, forKey: .vaultID) } else { try c.encodeNil(forKey: .vaultID) }
        try c.encode(scope, forKey: .scope)
    }
}

struct AIConsentEraseResponse: Decodable, Sendable { let erased: Int }

// MARK: - Confirmations (§6.3)

/// A confirmation as `GET /api/ai/confirmations[/:id]` and the decide
/// routes return it.
public struct AIConfirmation: Sendable, Equatable, Identifiable, Decodable {
    public let id: String
    public let vaultID: String
    public let tokenID: String?
    public let runID: String?
    public let reasons: [String]
    public let ops: [String]
    public let notes: [String]
    public let addsRemoteURLs: Bool
    /// pending | approved | denied | expired | used
    public let status: String
    public let createdAt: Date?
    public let expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, reasons, summary, status
        case vaultID = "vault_id", tokenID = "token_id", runID = "run_id"
        case createdAt = "created_at", expiresAt = "expires_at"
    }

    struct Summary: Decodable {
        var ops: [String]?
        var notes: [String]?
        var addsRemoteURLs: Bool?
        enum CodingKeys: String, CodingKey { case ops, notes, addsRemoteURLs = "adds_remote_urls" }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        vaultID = (try c.decodeIfPresent(String.self, forKey: .vaultID) ?? "").lowercased()
        tokenID = try c.decodeIfPresent(String.self, forKey: .tokenID)?.lowercased()
        runID = try c.decodeIfPresent(String.self, forKey: .runID)
        reasons = try c.decodeIfPresent([String].self, forKey: .reasons) ?? []
        let s = try? c.decodeIfPresent(Summary.self, forKey: .summary)
        ops = s?.ops ?? []
        notes = s?.notes ?? []
        addsRemoteURLs = s?.addsRemoteURLs ?? false
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        createdAt = try c.aiDate(.createdAt)
        expiresAt = try c.aiDate(.expiresAt)
    }
}

struct AIConfirmationListResponse: Decodable, Sendable { let confirmations: [AIConfirmation] }

// MARK: - Feed events (§7)

/// `ai.confirm` (to the token owner's streams only).
public struct AIConfirmEvent: Sendable, Equatable, Decodable {
    public let confirmationID: String
    public let vaultID: String
    public let tokenName: String
    public let runtime: String
    public let ops: [String]
    public let notes: [String]
    public let reasons: [String]
    public let addsRemoteURLs: Bool
    public let expiresAt: Date?

    public init(confirmationID: String, vaultID: String, tokenName: String, runtime: String = "mcp",
                ops: [String], notes: [String], reasons: [String], addsRemoteURLs: Bool = false, expiresAt: Date?) {
        self.confirmationID = confirmationID
        self.vaultID = vaultID.lowercased()
        self.tokenName = tokenName
        self.runtime = runtime
        self.ops = ops
        self.notes = notes
        self.reasons = reasons
        self.addsRemoteURLs = addsRemoteURLs
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case runtime, ops, notes, reasons
        case confirmationID = "confirmation_id", vaultID = "vault_id", tokenName = "token_name"
        case addsRemoteURLs = "adds_remote_urls", expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(confirmationID: try c.decode(String.self, forKey: .confirmationID),
                  vaultID: try c.decode(String.self, forKey: .vaultID),
                  tokenName: try c.decodeIfPresent(String.self, forKey: .tokenName) ?? "",
                  runtime: try c.decodeIfPresent(String.self, forKey: .runtime) ?? "",
                  ops: try c.decodeIfPresent([String].self, forKey: .ops) ?? [],
                  notes: try c.decodeIfPresent([String].self, forKey: .notes) ?? [],
                  reasons: try c.decodeIfPresent([String].self, forKey: .reasons) ?? [],
                  addsRemoteURLs: try c.decodeIfPresent(Bool.self, forKey: .addsRemoteURLs) ?? false,
                  expiresAt: try c.aiDate(.expiresAt))
    }
}

/// `ai.changeset` (to every stream that can read the book).
public struct AIChangesetEvent: Sendable, Equatable, Decodable {
    public let vaultID: String
    public let changesetID: String
    public let origin: String
    public let userID: String
    public let tokenName: String
    public let ops: [String]
    public let notes: [String]
    /// Set when this changeset is the revert of another.
    public let reverts: String?
    public let createdAt: Date?

    public init(vaultID: String, changesetID: String, origin: String, userID: String, tokenName: String,
                ops: [String], notes: [String], reverts: String? = nil, createdAt: Date? = nil) {
        self.vaultID = vaultID.lowercased()
        self.changesetID = changesetID
        self.origin = origin
        self.userID = userID.lowercased()
        self.tokenName = tokenName
        self.ops = ops
        self.notes = notes
        self.reverts = reverts
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case origin, ops, notes, reverts
        case vaultID = "vault_id", changesetID = "changeset_id", userID = "user_id"
        case tokenName = "token_name", createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let reverts = try c.decodeIfPresent(String.self, forKey: .reverts)
        self.init(vaultID: try c.decode(String.self, forKey: .vaultID),
                  changesetID: try c.decodeIfPresent(String.self, forKey: .changesetID) ?? "",
                  origin: try c.decodeIfPresent(String.self, forKey: .origin) ?? "",
                  userID: try c.decodeIfPresent(String.self, forKey: .userID) ?? "",
                  tokenName: try c.decodeIfPresent(String.self, forKey: .tokenName) ?? "",
                  ops: try c.decodeIfPresent([String].self, forKey: .ops) ?? [],
                  notes: try c.decodeIfPresent([String].self, forKey: .notes) ?? [],
                  reverts: reverts?.isEmpty == true ? nil : reverts,
                  createdAt: try c.aiDate(.createdAt))
    }
}
