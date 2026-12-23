import Foundation

/// Single sign-on for the Apple app (SPEC-ENTERPRISE §9.2–§9.3): the app
/// makes a PKCE verifier, opens `GET /api/auth/sso/:id/start` in an
/// `ASWebAuthenticationSession` with `return_to = lumi://sso`, and the
/// server redirects back with a one-time handoff code in the URL
/// **fragment**; the code plus the verifier (which never left the app)
/// redeem an ordinary session at `POST /api/auth/device-links/redeem`.
///
/// Feature-detected: `GET /api/auth/sso/providers` lists the enabled
/// providers; a server without SSO (404) or with none lists nothing and
/// the sign-in sheet shows no SSO button.
public enum SSO {
    /// The only `return_to` the server accepts for this client (§9.3).
    public static let returnTo = "lumi://sso"
    public static let callbackScheme = "lumi"

    /// Which drawing goes beside a provider's name. The server says it by
    /// name, never by an address, and each app draws its own.
    public enum ProviderMark: String, Sendable, CaseIterable {
        case microsoft, google, github, gitlab, okta, generic
    }

    /// One enabled provider (`{id, slug, display_name, kind, icon}`).
    public struct Provider: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let slug: String
        public let displayName: String
        /// `oidc|github`.
        public let kind: String
        /// A word for its mark. nil on a server from before it was sent.
        public let icon: String?

        /// A word this app does not know says no more than the kind does.
        public var mark: ProviderMark {
            icon.flatMap(ProviderMark.init) ?? (kind == "github" ? .github : .generic)
        }

        enum CodingKeys: String, CodingKey {
            case id, slug, kind, icon
            case displayName = "display_name"
        }

        public init(id: String, slug: String, displayName: String, kind: String, icon: String? = nil) {
            self.id = id
            self.slug = slug
            self.displayName = displayName
            self.kind = kind
            self.icon = icon
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
            displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? slug
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "oidc"
            icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        }

        /// Safe to put in a URL path (ids are UUIDs or slugs).
        var pathSafe: Bool {
            !id.isEmpty && id.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
            }
        }
    }

    /// What came back to `lumi://sso`.
    public enum Callback: Sendable, Equatable {
        /// `#sso=<code>`: redeem with the verifier.
        case code(String)
        /// `#sso_error=<code>` (§9.11).
        case error(String)
        /// `#sso_pending=<pending>`: the server needs a password to link
        /// the identity or a lumi second factor (§9.3 step 5). Not handled
        /// by this client yet: the person finishes on the web.
        case pending(String)
        /// `#sso_mfa=<token>&sso_methods=<m,…>`: the account has a lumi
        /// second factor; `POST /api/auth/sso/mfa` with a code returns the
        /// handoff, redeemed like `.code` (§9.3, §13.3).
        case mfa(token: String, methods: [String])
    }

    /// The start URL for one provider. nil for a provider id that is not
    /// path-safe or a server URL that is not http(s).
    public static func startURL(serverURL: URL, provider: Provider, challenge: String) -> URL? {
        guard provider.pathSafe, DeviceLink.isValidChallenge(challenge),
              var c = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return nil }
        var base = c.percentEncodedPath
        while base.hasSuffix("/") { base.removeLast() }
        c.percentEncodedPath = base + "/api/auth/sso/\(provider.id)/start"
        c.queryItems = [
            URLQueryItem(name: "client", value: "apple"),
            URLQueryItem(name: "challenge", value: challenge),
            URLQueryItem(name: "return_to", value: returnTo),
        ]
        c.fragment = nil
        return c.url
    }

    /// Parse the callback. Only `lumi://sso` with exactly one known
    /// fragment parameter is accepted; the query is ignored (§9.3: the
    /// code rides in the fragment, never the query).
    public static func parseCallback(_ url: URL) -> Callback? {
        guard url.scheme?.lowercased() == callbackScheme, url.host?.lowercased() == "sso",
              url.path.isEmpty || url.path == "/",
              let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment,
              !fragment.isEmpty
        else { return nil }
        let pairs = fragment.split(separator: "&", omittingEmptySubsequences: true)
        if pairs.count == 2 { return parseMFA(pairs) ?? parseLink(pairs) }
        guard pairs.count == 1 else { return nil }
        let kv = pairs[0].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard kv.count == 2, let value = String(kv[1]).removingPercentEncoding, !value.isEmpty,
              value.count <= 512
        else { return nil }
        switch kv[0] {
        case "sso": return .code(value)
        case "sso_error": return .error(value)
        case "sso_pending": return .pending(value)
        case "sso_mfa": return .mfa(token: value, methods: ["totp"])
        default: return nil
        }
    }

    /// `sso_error=link_confirm_required` with its `sso_pending` ticket.
    private static func parseLink(_ pairs: [Substring]) -> Callback? {
        guard pairs.contains("sso_error=link_confirm_required"),
              let ticket = pairs.first(where: { $0.hasPrefix("sso_pending=") })?.dropFirst("sso_pending=".count),
              let value = String(ticket).removingPercentEncoding, !value.isEmpty, value.count <= 512 else { return nil }
        return .pending(value)
    }

    /// How a sign-in that made no session is told (§9.11, §10.7).
    public enum Outcome: Equatable, Sendable {
        /// Nothing went wrong: the administrators have the request, and the
        /// person comes back later.
        case requested
        case failed(String)
    }

    /// `code`: the server's, never translated; shown only when this app does
    /// not know it.
    public static func outcome(_ code: String) -> Outcome {
        switch code {
        case "sso_request_pending": .requested
        case "sso_cancelled": .failed(L("account.sso.code.cancelled"))
        case "sso_not_provisioned", "tenant_not_allowed", "hd_mismatch", "org_not_allowed": .failed(L("account.sso.code.no_access"))
        case "sso_state_invalid": .failed(L("account.sso.code.expired"))
        case "sso_token_invalid": .failed(L("account.sso.code.invalid_answer"))
        case "sso_provider_unavailable": .failed(L("account.sso.code.unavailable"))
        case "identity_in_use": .failed(L("account.sso.code.identity_in_use"))
        case "link_confirm_required": .failed(L("account.sso.code.confirm_link"))
        case "step_up_required": .failed(L("account.sso.code.confirm_password"))
        case "mfa_enrolment_required": .failed(L("account.sso.code.needs_factor"))
        default: .failed(L("account.sso.error", code))
        }
    }

    /// Exactly `sso_mfa` and `sso_methods`, once each, in either order.
    private static func parseMFA(_ pairs: [Substring]) -> Callback? {
        var fields: [String: String] = [:]
        for p in pairs {
            let kv = p.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard kv.count == 2, let value = String(kv[1]).removingPercentEncoding, value.count <= 512 else { return nil }
            let key = String(kv[0])
            guard key == "sso_mfa" || key == "sso_methods", fields[key] == nil else { return nil }
            fields[key] = value
        }
        guard let token = fields["sso_mfa"], !token.isEmpty, let methods = fields["sso_methods"] else { return nil }
        return .mfa(token: token, methods: MFA.methods(methods.split(separator: ",").map(String.init)))
    }
}

/// The request of a lookup nobody signed in for yet.
enum SSOLookup {
    static let maxBytes = 64 << 10

    /// Like another session only in what carries its requests (tests).
    static func configuration(like session: URLSession) -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = session.configuration.protocolClasses
        (c.httpCookieStorage, c.urlCredentialStorage, c.urlCache) = (nil, nil, nil)
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 10
        c.timeoutIntervalForResource = 15
        return c
    }

    /// nil: no answer, not a 200, or too long.
    static func read(_ request: URLRequest, like session: URLSession) async -> Data? {
        let own = URLSession(configuration: configuration(like: session))
        defer { own.invalidateAndCancel() }
        guard let (bytes, resp) = try? await own.bytes(for: request, delegate: SameOrigin()),
              (resp as? HTTPURLResponse)?.statusCode == 200, resp.expectedContentLength <= Int64(maxBytes) else { return nil }
        var data = Data()
        do {
            for try await b in bytes {
                if data.count == maxBytes { return nil }
                data.append(b)
            }
        } catch { return nil }
        return data
    }

    static func isSameOrigin(_ a: URL?, _ b: URL?) -> Bool {
        func origin(_ u: URL?) -> [String]? {
            guard let u, let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased() else { return nil }
            return [scheme, host, String(u.port ?? (scheme == "https" ? 443 : 80))]
        }
        guard let a = origin(a) else { return false }
        return a == origin(b)
    }

    private final class SameOrigin: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(isSameOrigin(task.originalRequest?.url, request.url) ? request : nil)
        }
    }
}

private struct SSOProvidersEnvelope: Decodable, Sendable {
    let providers: [SSO.Provider]
}

extension LumiAPIClient {
    /// `GET /api/auth/sso/providers` (public). Any failure (404 on a
    /// server without SSO, network) lists nothing. Asked of a server the
    /// person has only named: nothing of this app goes with it, it leads
    /// nowhere else, and no long answer is read.
    public func ssoProviders() async -> [SSO.Provider] {
        guard let base = baseURL, let url = Self.endpoint(base, "/api/auth/sso/providers") else { return [] }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let data = await SSOLookup.read(req, like: session) else { return [] }
        if let list = try? JSONDecoder().decode([SSO.Provider].self, from: data) { return list }
        return (try? JSONDecoder().decode(SSOProvidersEnvelope.self, from: data))?.providers ?? []
    }
}
