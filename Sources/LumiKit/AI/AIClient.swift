import Foundation

/// REST of the AI layer (docs/SPEC-AI.md §2.2, §4.1, §5, §6.3). Every
/// route here is for a session (`X-Lumi-Token`), and approving or denying
/// a confirmation needs a session whose client kind is `apple` — which
/// every sign-in of this app declares (`lumiClientKind`).
extension LumiAPIClient {
    // MARK: Agent tokens

    /// `GET /api/agent-tokens` — the user's tokens (never the secret).
    public func listAgentTokens() async throws(LumiAPIError) -> [AgentToken] {
        let r: AgentTokenListResponse = try await request(method: "GET", path: "/api/agent-tokens", body: nil as EmptyBody?, requireToken: true)
        return r.agentTokens
    }

    /// `POST /api/agent-tokens` — the `lpk_` secret comes back once.
    public func mintAgentToken(_ body: MintAgentTokenRequest) async throws(LumiAPIError) -> MintedAgentToken {
        try await request(method: "POST", path: "/api/agent-tokens", body: body, requireToken: true)
    }

    /// `DELETE /api/agent-tokens/:id` — immediate revocation (204).
    public func revokeAgentToken(id: UUID) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(method: "DELETE", path: "/api/agent-tokens/\(id.uuidString.lowercased())",
                                                 body: nil as EmptyBody?, requireToken: true)
    }

    // MARK: Book policy

    /// `GET /api/vaults/:vault/ai-policy` (any member).
    public func aiPolicy(vaultID: UUID) async throws(LumiAPIError) -> AIPolicyView {
        try await request(method: "GET", path: "/api/vaults/\(vaultID.uuidString.lowercased())/ai-policy",
                          body: nil as EmptyBody?, requireToken: true)
    }

    /// `PUT /api/vaults/:vault/ai-policy` (`vault.manage`); nil = default.
    public func setAIPolicy(vaultID: UUID, policy: AIPolicy?) async throws(LumiAPIError) -> AIPolicyView {
        try await request(method: "PUT", path: "/api/vaults/\(vaultID.uuidString.lowercased())/ai-policy",
                          body: SetAIPolicyRequest(policy: policy), requireToken: true)
    }

    // MARK: Consents

    /// `GET /api/ai/consents`.
    public func listAIConsents() async throws(LumiAPIError) -> [AIConsent] {
        let r: AIConsentListResponse = try await request(method: "GET", path: "/api/ai/consents", body: nil as EmptyBody?, requireToken: true)
        return r.aiConsents
    }

    /// `PUT /api/ai/consents` — `vaultID` nil = "todos os meus livros".
    public func setAIConsent(provider: String, vaultID: UUID?, scope: AIConsentScope) async throws(LumiAPIError) -> AIConsent {
        try await request(method: "PUT", path: "/api/ai/consents",
                          body: SetAIConsentRequest(provider: provider, vaultID: vaultID?.uuidString.lowercased(), scope: scope.rawValue),
                          requireToken: true)
    }

    /// `DELETE /api/ai/consents/:id` (revoke one row).
    public func deleteAIConsent(id: UUID) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(method: "DELETE", path: "/api/ai/consents/\(id.uuidString.lowercased())",
                                                 body: nil as EmptyBody?, requireToken: true)
    }

    /// `DELETE /api/ai/consents` — "Apagar tudo" (LGPD). Returns how many
    /// rows were erased.
    @discardableResult
    public func eraseAIConsents() async throws(LumiAPIError) -> Int {
        let r: AIConsentEraseResponse = try await request(method: "DELETE", path: "/api/ai/consents", body: nil as EmptyBody?, requireToken: true)
        return r.erased
    }

    /// `GET /api/ai/consents/export` — the JSON attachment, byte for byte
    /// (saved as `lumi-ai.json`).
    public func exportAIConsents() async throws(LumiAPIError) -> Data {
        let raw = try await rawJSON(method: "GET", path: "/api/ai/consents/export", body: nil)
        guard (200..<300).contains(raw.status) else {
            throw LumiAPIError.fromResponse(status: raw.status, body: raw.body, retryAfterHeader: raw.headers["retry-after"])
        }
        return raw.body
    }

    // MARK: Confirmations

    /// `GET /api/ai/confirmations` — the user's pending ones.
    public func pendingAIConfirmations() async throws(LumiAPIError) -> [AIConfirmation] {
        let r: AIConfirmationListResponse = try await request(method: "GET", path: "/api/ai/confirmations", body: nil as EmptyBody?, requireToken: true)
        return r.confirmations
    }

    /// `GET /api/ai/confirmations/:id` — current status.
    public func aiConfirmation(id: String) async throws(LumiAPIError) -> AIConfirmation {
        try await request(method: "GET", path: "/api/ai/confirmations/\(Self.pathSegment(id))", body: nil as EmptyBody?, requireToken: true)
    }

    /// `POST /api/ai/confirmations/:id/approve|deny` — a person decides.
    public func decideAIConfirmation(id: String, approve: Bool) async throws(LumiAPIError) -> AIConfirmation {
        try await request(method: "POST", path: "/api/ai/confirmations/\(Self.pathSegment(id))/\(approve ? "approve" : "deny")",
                          body: EmptyBody(), requireToken: true)
    }

    static func pathSegment(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
