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

    /// One enabled provider (`{id, slug, display_name, kind}`).
    public struct Provider: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let slug: String
        public let displayName: String
        /// `oidc|github`.
        public let kind: String

        enum CodingKeys: String, CodingKey {
            case id, slug, kind
            case displayName = "display_name"
        }

        public init(id: String, slug: String, displayName: String, kind: String) {
            self.id = id
            self.slug = slug
            self.displayName = displayName
            self.kind = kind
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
            displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? slug
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "oidc"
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
        if pairs.count == 2 { return parseMFA(pairs) }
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

private struct SSOProvidersEnvelope: Decodable, Sendable {
    let providers: [SSO.Provider]
}

extension LumiAPIClient {
    /// `GET /api/auth/sso/providers` (public). Any failure (404 on a
    /// server without SSO, network) lists nothing.
    public func ssoProviders() async -> [SSO.Provider] {
        guard let base = baseURL, let url = Self.endpoint(base, "/api/auth/sso/providers") else { return [] }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200
        else { return [] }
        if let list = try? JSONDecoder().decode([SSO.Provider].self, from: data) { return list }
        return (try? JSONDecoder().decode(SSOProvidersEnvelope.self, from: data))?.providers ?? []
    }
}
