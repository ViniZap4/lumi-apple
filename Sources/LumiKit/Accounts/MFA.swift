import Foundation

/// The signed-in second-factor routes (SPEC-ENTERPRISE §13, server
/// `internal/mfa`): status, TOTP enrolment, recovery codes, factor removal
/// and the step-up that guards the last two. Secrets, codes and recovery
/// codes pass through memory only: never logged, never persisted.
public enum MFA {
    /// One confirmed factor (`{id, kind, name, created_at, last_used_at}`).
    public struct Factor: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let kind: String
        public let name: String
        public let createdAt: String
        public let lastUsedAt: String?

        enum CodingKeys: String, CodingKey {
            case id, kind, name
            case createdAt = "created_at"
            case lastUsedAt = "last_used_at"
        }

        public init(id: String, kind: String, name: String, createdAt: String = "", lastUsedAt: String? = nil) {
            self.id = id
            self.kind = kind
            self.name = name
            self.createdAt = createdAt
            self.lastUsedAt = lastUsedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "totp"
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
            lastUsedAt = try c.decodeIfPresent(String.self, forKey: .lastUsedAt)
        }
    }

    /// `GET /api/auth/mfa`.
    public struct Status: Decodable, Sendable, Equatable {
        public let factors: [Factor]
        public let recoveryRemaining: Int
        /// The organization policy requires a factor for this account.
        public let required: Bool
        public let policy: String
        /// False without `LUMI_SECRET_KEY` on the server: no enrolment.
        public let enrolmentAvailable: Bool
        /// `"mfa_enrolment"` on an enrolment-only session (§13.3).
        public let restricted: String?

        enum CodingKeys: String, CodingKey {
            case factors, required, policy, restricted
            case recoveryRemaining = "recovery_remaining"
            case enrolmentAvailable = "enrolment_available"
        }

        public init(factors: [Factor], recoveryRemaining: Int = 0, required: Bool = false, policy: String = "",
                    enrolmentAvailable: Bool = true, restricted: String? = nil) {
            self.factors = factors
            self.recoveryRemaining = recoveryRemaining
            self.required = required
            self.policy = policy
            self.enrolmentAvailable = enrolmentAvailable
            self.restricted = restricted
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            factors = (try? c.decodeIfPresent([Factor].self, forKey: .factors)) ?? []
            recoveryRemaining = (try? c.decodeIfPresent(Int.self, forKey: .recoveryRemaining)) ?? 0
            required = (try? c.decodeIfPresent(Bool.self, forKey: .required)) ?? false
            policy = (try? c.decodeIfPresent(String.self, forKey: .policy)) ?? ""
            enrolmentAvailable = (try? c.decodeIfPresent(Bool.self, forKey: .enrolmentAvailable)) ?? false
            restricted = try? c.decodeIfPresent(String.self, forKey: .restricted)
        }

        public var hasFactor: Bool { !factors.isEmpty }
        public var isEnrolmentOnly: Bool { restricted == "mfa_enrolment" }
    }

    /// `POST /api/auth/mfa/totp` → the seed, shown once.
    public struct Enrolment: Decodable, Sendable, Equatable {
        public let id: String
        public let secret: String
        public let otpauthURI: String

        enum CodingKeys: String, CodingKey {
            case id, secret
            case otpauthURI = "otpauth_uri"
        }

        public init(id: String, secret: String, otpauthURI: String) {
            self.id = id
            self.secret = secret
            self.otpauthURI = otpauthURI
        }
    }

    /// What a step-up sends: the password plus, when the account has a
    /// factor, the method (`totp|recovery`) and its code.
    public struct StepUpCredentials: Sendable, Equatable {
        public var password: String
        public var method: String?
        public var code: String?

        public init(password: String, method: String? = nil, code: String? = nil) {
            self.password = password
            self.method = method
            self.code = code
        }
    }

    /// The base32 seed in groups of 4 for reading aloud or typing.
    public static func groupSecret(_ secret: String) -> String {
        let s = secret.filter { !$0.isWhitespace }
        var groups: [String] = []
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 4, limitedBy: s.endIndex) ?? s.endIndex
            groups.append(String(s[i..<j]))
            i = j
        }
        return groups.joined(separator: " ")
    }

    /// Only an `otpauth://totp/` URI is ever offered as a link.
    public static func safeOtpauth(_ uri: String) -> URL? {
        guard uri.lowercased().hasPrefix("otpauth://totp/"), let url = URL(string: uri) else { return nil }
        return url
    }

    /// Digits only, at most 6 (codes are typed or pasted with spaces).
    public static func cleanCode(_ v: String) -> String {
        String(v.filter { $0.isASCII && $0.isNumber }.prefix(6))
    }

    /// A recovery code as typed: no spaces, at most 64 characters.
    public static func cleanRecovery(_ v: String) -> String {
        String(v.filter { !$0.isWhitespace }.prefix(64))
    }

    /// The factor methods named by a server (`totp`, `recovery`), known
    /// ones only, in order; `["totp"]` when none is known.
    public static func methods(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        let known = raw.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { ($0 == "totp" || $0 == "recovery") && seen.insert($0).inserted }
        return known.isEmpty ? ["totp"] : known
    }

    /// pt-BR / English copy for an MFA or step-up failure.
    public static func message(_ error: LumiAPIError) -> String {
        if case let .server(_, code, _) = error {
            switch code {
            case "invalid_code", "mfa_invalid_code": return L("account.mfa.error.invalid_code")
            case "invalid_credentials": return L("account.mfa.error.invalid_credentials")
            case "mfa_required": return L("account.mfa.error.code_needed")
            case "invalid_mfa_token", "mfa_token_invalid": return L("account.mfa.error.token")
            case "rate_limited": return L("account.mfa.error.rate_limited")
            case "secret_key_missing": return L("account.mfa.error.unavailable")
            case "mfa_required_by_policy": return L("account.mfa.error.policy")
            default: break
            }
        }
        if case .unauthorized = error { return L("account.mfa.error.invalid_credentials") }
        return error.localizedMessage()
    }
}

private struct MFACodeRequest: Encodable, Sendable { let code: String }
private struct MFABeginRequest: Encodable, Sendable {}
private struct MFACodesResponse: Decodable, Sendable {
    let recoveryCodes: [String]?
    enum CodingKeys: String, CodingKey { case recoveryCodes = "recovery_codes" }
}

private struct MFAStepUpRequest: Encodable, Sendable {
    let password: String
    let method: String?
    let code: String?
}

private struct SSOMFARequest: Encodable, Sendable {
    let mfaToken: String
    let method: String
    let code: String
    enum CodingKeys: String, CodingKey {
        case method, code
        case mfaToken = "mfa_token"
    }
}

private struct MFALoginRequest: Encodable, Sendable {
    let username: String
    let password: String
    var client: String = lumiClientKind
}

private struct MFAVerifyRequest: Encodable, Sendable {
    let mfaToken: String
    let method: String
    let code: String
    var client: String = lumiClientKind
    enum CodingKeys: String, CodingKey {
        case method, code, client
        case mfaToken = "mfa_token"
    }
}

private struct MFARequiredEnvelope: Decodable, Sendable {
    let error: String
    let mfaToken: String?
    let methods: [String]?
    enum CodingKeys: String, CodingKey {
        case error, methods
        case mfaToken = "mfa_token"
    }
}

/// What a password login answered.
public enum LoginOutcome: Sendable, Equatable {
    case session(SessionResponse)
    /// `401 mfa_required`: finish at `POST /api/auth/mfa/verify`.
    case mfa(token: String, methods: [String])
}

private struct SSOMFAResponse: Decodable, Sendable { let sso: String? }
private struct MFAErrorEnvelope: Decodable, Sendable { let error: String }

extension LumiAPIClient {
    /// `GET /api/auth/mfa`; nil when the server has no MFA routes (404):
    /// the settings section stays hidden.
    public func mfaStatus() async throws(LumiAPIError) -> MFA.Status? {
        do {
            let s: MFA.Status = try await request(method: "GET", path: "/api/auth/mfa", body: EmptyBody(),
                                                  requireToken: true)
            return s
        } catch {
            if case .server(404, _, _) = error { return nil }
            if case .invalidResponse(404) = error { return nil }
            throw error
        }
    }

    /// `POST /api/auth/mfa/totp` (428 `step_up_required` when the account
    /// already has a factor).
    public func beginTOTP() async throws(LumiAPIError) -> MFA.Enrolment {
        try await request(method: "POST", path: "/api/auth/mfa/totp", body: MFABeginRequest(), requireToken: true)
    }

    /// `POST /api/auth/mfa/totp/:id/confirm {code}` → recovery codes on the
    /// first factor (nil otherwise).
    public func confirmTOTP(id: String, code: String) async throws(LumiAPIError) -> [String]? {
        let r: MFACodesResponse = try await request(method: "POST", path: "/api/auth/mfa/totp/\(Self.pathID(id))/confirm",
                                                    body: MFACodeRequest(code: MFA.cleanCode(code)), requireToken: true)
        return r.recoveryCodes
    }

    /// `DELETE /api/auth/mfa/factors/:id` (step-up).
    public func removeMFAFactor(id: String) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(method: "DELETE", path: "/api/auth/mfa/factors/\(Self.pathID(id))",
                                                 body: EmptyBody(), requireToken: true)
    }

    /// `POST /api/auth/mfa/recovery-codes` (step-up): voids the old set.
    public func regenerateRecoveryCodes() async throws(LumiAPIError) -> [String] {
        let r: MFACodesResponse = try await request(method: "POST", path: "/api/auth/mfa/recovery-codes",
                                                    body: MFABeginRequest(), requireToken: true)
        return r.recoveryCodes ?? []
    }

    /// `POST /api/auth/step-up {password, method?, code?}`. Sent without
    /// the outcome observer: a 401 here (wrong password or code) must not
    /// mark the account as signed out. 401 answers keep their code
    /// (`invalid_credentials`, `mfa_required`, `invalid_code`).
    public func stepUp(_ creds: MFA.StepUpCredentials) async throws(LumiAPIError) {
        guard token != nil else { throw .unauthorized }
        let method = creds.method ?? "totp"
        let code = creds.code.map { method == "recovery" ? MFA.cleanRecovery($0) : MFA.cleanCode($0) }
        let body = MFAStepUpRequest(password: creds.password, method: code == nil ? nil : method, code: code)
        _ = try await rawCoded(path: "/api/auth/step-up", body: body, sendToken: true)
    }

    /// `POST /api/auth/sso/mfa {mfa_token, method, code}` (public) → the
    /// SSO handoff code, redeemed with the PKCE verifier like `#sso=`.
    public func ssoMFA(token mfaToken: String, method: String, code: String) async throws(LumiAPIError) -> String {
        let clean = method == "recovery" ? MFA.cleanRecovery(code) : MFA.cleanCode(code)
        let data = try await rawCoded(path: "/api/auth/sso/mfa",
                                      body: SSOMFARequest(mfaToken: mfaToken, method: method, code: clean),
                                      sendToken: false)
        guard let r = try? JSONDecoder().decode(SSOMFAResponse.self, from: data), let sso = r.sso, !sso.isEmpty,
              sso.count <= 512
        else { throw .server(status: 502, code: "sso_token_invalid", detail: nil) }
        return sso
    }

    /// `POST /api/auth/login` that keeps a `401 mfa_required` challenge
    /// (any other 401 is `invalid_credentials`, as `login`).
    public func loginOutcome(username: String, password: String) async throws(LumiAPIError) -> LoginOutcome {
        let (status, data, retry) = try await rawPost(path: "/api/auth/login",
                                                      body: MFALoginRequest(username: username, password: password),
                                                      sendToken: false)
        if (200..<300).contains(status) {
            do { return .session(try JSONDecoder().decode(SessionResponse.self, from: data)) } catch {
                throw .decoding(message: error.localizedDescription)
            }
        }
        if status == 401 {
            if let env = try? JSONDecoder().decode(MFARequiredEnvelope.self, from: data), env.error == "mfa_required",
               let token = env.mfaToken, !token.isEmpty, token.count <= 512 {
                return .mfa(token: token, methods: MFA.methods(env.methods ?? []))
            }
            throw .unauthorized
        }
        throw LumiAPIError.fromResponse(status: status, body: data, retryAfterHeader: retry)
    }

    /// `POST /api/auth/mfa/verify {mfa_token, method, code}` → the session.
    /// 401 `invalid_code` (attempt spent) or `invalid_mfa_token` (expired,
    /// used up) keep their code.
    public func verifyMFALogin(token mfaToken: String, method: String, code: String) async throws(LumiAPIError) -> SessionResponse {
        let clean = method == "recovery" ? MFA.cleanRecovery(code) : MFA.cleanCode(code)
        let data = try await rawCoded(path: "/api/auth/mfa/verify",
                                      body: MFAVerifyRequest(mfaToken: mfaToken, method: method, code: clean), sendToken: false)
        do { return try JSONDecoder().decode(SessionResponse.self, from: data) } catch {
            throw .decoding(message: error.localizedDescription)
        }
    }

    /// A POST whose 401 answers carry a code the caller needs. Never
    /// reports to the outcome observer.
    private func rawCoded<B: Encodable & Sendable>(path: String, body: B, sendToken: Bool) async throws(LumiAPIError) -> Data {
        let (status, data, retry) = try await rawPost(path: path, body: body, sendToken: sendToken)
        if (200..<300).contains(status) { return data }
        if status == 401 {
            let code = (try? JSONDecoder().decode(MFAErrorEnvelope.self, from: data))?.error ?? "unauthorized"
            throw .server(status: 401, code: code, detail: nil)
        }
        throw LumiAPIError.fromResponse(status: status, body: data, retryAfterHeader: retry)
    }

    private func rawPost<B: Encodable & Sendable>(path: String, body: B, sendToken: Bool)
        async throws(LumiAPIError) -> (Int, Data, String?) {
        guard let baseURL, let url = Self.endpoint(baseURL, path) else { throw .network(message: "no server configured") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if sendToken, let token { req.setValue(token, forHTTPHeaderField: "X-Lumi-Token") }
        do { req.httpBody = try JSONEncoder().encode(body) } catch { throw .decoding(message: "encode") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw .network(message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw .invalidResponse(status: -1) }
        return (http.statusCode, data, http.value(forHTTPHeaderField: "Retry-After"))
    }

    static func pathID(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? id
    }
}

extension StepUpGate {
    /// Retry-once wrapper with a second factor (§13.4): on `428
    /// step_up_required` ask for the password and, when `needsCode`, a
    /// code; step up; run the action again. nil from `ask` cancels (the
    /// 428 is rethrown). A failed step-up throws its own error (a coded
    /// 401 the prompt can show).
    public static func run<T: Sendable>(
        client: LumiAPIClient,
        ask: @MainActor () async -> MFA.StepUpCredentials?,
        _ action: () async throws(LumiAPIError) -> T
    ) async throws(LumiAPIError) -> T {
        do {
            return try await action()
        } catch where error.isStepUpRequired {
            guard let creds = await ask(), !creds.password.isEmpty else { throw error }
            try await client.stepUp(creds)
            return try await action()
        }
    }
}
