import Foundation
import Testing
@testable import LumiKit

private func vaultJSON(extra: String = "") -> Data {
    Data(#"{"id":"3f2504e0-4f89-11d3-9a0c-0305e82c3301","slug":"eng","name":"Engenharia","created_by":"3f2504e0-4f89-11d3-9a0c-0305e82c3302","role":"Viewer","can_edit":false\#(extra)}"#.utf8)
}

private func drainBody(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let n = stream.read(&buf, maxLength: buf.count)
        if n <= 0 { break }
        data.append(buf, count: n)
    }
    return data
}

@Suite("Enterprise E8: access chip, kinds, grants, SSO handoff, step-up")
struct EnterpriseTests {
    @Test("a server without an organization sends no enterprise fields: the pre-E1 rule decides")
    func compatNoOrg() throws {
        let v = try JSONDecoder().decode(RemoteVault.self, from: vaultJSON())
        #expect(v.kind == nil && v.group == nil && v.access == nil)
        #expect(EnterpriseAccess.level(of: v, canEdit: nil) == .read)
        #expect(EnterpriseAccess.viaPhrase(v.access) == "")
        #expect(EnterpriseAccess.kindWord(kind: v.kind, group: v.group) == "")
    }

    @Test("§5.5 payload decodes; the access object wins over role / can_edit; the seal and via show")
    func payload() throws {
        let v = try JSONDecoder().decode(RemoteVault.self, from: vaultJSON(extra: #"""
        ,"kind":"group","group":{"id":"g1","slug":"engenharia","name":"Engenharia"},
         "access":{"level":"read","read_only":true,"via":["group:engenharia"],"ceilings":["read_only_book"]}
        """#))
        #expect(v.kind == "group")
        #expect(v.group?.name == "Engenharia")
        let level = EnterpriseAccess.level(of: v, canEdit: true)
        #expect(level == .read)
        #expect(level.readOnly)
        #expect(EnterpriseAccess.viaPhrase(v.access, group: v.group) == "via grupo Engenharia")
        #expect(EnterpriseAccess.chip(level: level, access: v.access, group: v.group) == "via grupo Engenharia")
        #expect(EnterpriseAccess.sealReason(v.access) == "Somente leitura: o livro foi marcado como somente leitura.")
        #expect(EnterpriseAccess.kindWord(kind: v.kind, group: v.group) == "grupo Engenharia")
        // Round-trips through the listing cache.
        let again = try JSONDecoder().decode(RemoteVault.self, from: JSONEncoder().encode(v))
        #expect(again.access == v.access && again.group == v.group && again.kind == v.kind)
    }

    @Test("levels: admin, edit, comment, read; edit+read_only reads; revoked is 'sem acesso'")
    func levels() throws {
        func level(_ a: String, ro: Bool = false) throws -> BookAccessLevel {
            let v = try JSONDecoder().decode(RemoteVault.self, from: vaultJSON(extra: #","access":{"level":"\#(a)","read_only":\#(ro),"via":["direct"],"ceilings":[]}"#))
            return EnterpriseAccess.level(of: v, canEdit: false)
        }
        #expect(try level("admin") == .admin)
        #expect(try level("edit") == .edit)
        #expect(try level("edit", ro: true) == .read)
        #expect(try level("comment") == .comments)
        #expect(try level("read") == .read)
        #expect(EnterpriseAccess.level(of: nil, canEdit: true, revoked: true) == .none)
        #expect(BookAccessLevel.none.rowWord == "sem acesso")
        #expect(BookAccessLevel.none.readOnly)
    }

    @Test("via: own access says nothing; org, group owner, several sources")
    func via() {
        #expect(EnterpriseAccess.viaPhrase(BookAccessInfo(level: "edit", readOnly: false, via: ["direct", "group:x"])) == "")
        #expect(EnterpriseAccess.viaPhrase(BookAccessInfo(level: "edit", readOnly: false, via: ["owner"])) == "")
        #expect(EnterpriseAccess.viaPhrase(BookAccessInfo(level: "read", readOnly: true, via: ["org"])) == "via organização")
        #expect(EnterpriseAccess.viaPhrase(BookAccessInfo(level: "admin", readOnly: false, via: ["group-owner:ops"])) == "dono do grupo ops")
        #expect(EnterpriseAccess.viaPhrase(BookAccessInfo(level: "edit", readOnly: false, via: ["group:a", "group:b", "org"])) == "via grupo a +2")
        #expect(EnterpriseAccess.chip(level: .edit, access: BookAccessInfo(level: "edit", readOnly: false, via: ["org"]), group: nil)
            == "edição · via organização")
    }

    @Test("kind words and a malformed access object never hide the book")
    func kinds() throws {
        #expect(EnterpriseAccess.kindWord(kind: "org", group: nil) == "organização")
        #expect(EnterpriseAccess.kindWord(kind: "personal", group: nil) == "pessoal")
        #expect(EnterpriseAccess.kindWord(kind: "group", group: nil) == "grupo")
        #expect(EnterpriseAccess.kindWord(kind: "future-kind", group: nil) == "")
        let v = try JSONDecoder().decode(RemoteVault.self, from: vaultJSON(extra: #","access":{"oops":1},"group":7"#))
        #expect(v.name == "Engenharia" && v.access == nil && v.group == nil)
    }

    @Test("grants: group names, guests see 'Outro grupo', org, no_inherit; old servers hide the section")
    func grants() async throws {
        let host = "grants-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: host) { req in
            if req.url?.path.hasSuffix("/grants") == true, req.url?.path.contains("3f2504e0") == true {
                return (200, Data(#"{"grants":[{"id":"1","subject_kind":"group","subject_id":"g","role_id":"r","role":"Editor","no_inherit":true,"group":{"slug":"eng","name":"Engenharia"}},{"id":"2","subject_kind":"group","role":"Viewer","no_inherit":false,"group":{"slug":"","name":""}},{"id":"3","subject_kind":"org","role":"Viewer","no_inherit":false}]}"#.utf8))
            }
            return (404, Data())
        }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "t", session: HostRoutedURLProtocol.session)
        let g = try #require(try await client.bookGrants(vaultID: UUID(uuidString: "3f2504e0-4f89-11d3-9a0c-0305e82c3301")!))
        #expect(g.map(\.subjectTitle) == ["Engenharia", "Outro grupo", "Toda a organização"])
        #expect(g[0].detail == "Editor · sem subgrupos")
        #expect(g[2].detail == "Viewer")
        #expect(try await client.bookGrants(vaultID: UUID()) == nil)
    }

    @Test("SSO start URL: apple client, S256 challenge, fixed return_to, base path kept; unsafe ids refused")
    func ssoStart() throws {
        let verifier = DeviceLink.makeVerifier()
        let challenge = DeviceLink.challenge(for: verifier)
        let p = SSO.Provider(id: "3f2504e0-4f89", slug: "entra", displayName: "Entra", kind: "oidc")
        let url = try #require(SSO.startURL(serverURL: URL(string: "https://x.example.com/lumi/")!, provider: p, challenge: challenge))
        let c = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(c.path == "/lumi/api/auth/sso/3f2504e0-4f89/start")
        #expect(c.queryItems?.first { $0.name == "client" }?.value == "apple")
        #expect(c.queryItems?.first { $0.name == "challenge" }?.value == challenge)
        #expect(c.queryItems?.first { $0.name == "return_to" }?.value == "lumi://sso")
        #expect(!url.absoluteString.contains(verifier)) // the verifier never leaves the app
        #expect(SSO.startURL(serverURL: URL(string: "https://x")!, provider: SSO.Provider(id: "../admin", slug: "", displayName: "", kind: ""), challenge: challenge) == nil)
        #expect(SSO.startURL(serverURL: URL(string: "https://x")!, provider: p, challenge: "short") == nil)
        #expect(SSO.startURL(serverURL: URL(string: "ftp://x")!, provider: p, challenge: challenge) == nil)
    }

    @Test("SSO provider mark: the server's word, else what the kind tells; an address or an unknown word is the key", arguments: [
        (#""microsoft""#, "oidc", SSO.ProviderMark.microsoft), (#""google""#, "oidc", .google), (#""github""#, "github", .github),
        (#""gitlab""#, "oidc", .gitlab), (#""okta""#, "oidc", .okta), (#""generic""#, "github", .generic),
        ("null", "github", .github), ("null", "oidc", .generic), ("7", "oidc", .generic),
        (#""https://x.test/i.svg""#, "oidc", .generic), (#""Google""#, "oidc", .generic),
    ] as [(String, String, SSO.ProviderMark)])
    func providerMark(icon: String, kind: String, mark: SSO.ProviderMark) throws {
        let json = #"{"id":"1","slug":"s","display_name":"S","kind":"\#(kind)","icon":\#(icon)}"#
        #expect(try JSONDecoder().decode(SSO.Provider.self, from: Data(json.utf8)).mark == mark)
    }

    @Test("SSO callback: only lumi://sso with one fragment parameter; a code in the query is ignored")
    func ssoCallback() {
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso=abc123")!) == .code("abc123"))
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_error=provider_disabled")!) == .error("provider_disabled"))
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_pending=p1")!) == .pending("p1"))
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_error=link_confirm_required&sso_pending=t1")!) == .pending("t1"))
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_error=link_confirm_required&sso_pending=")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_error=sso_cancelled&sso_pending=t1")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso?sso=abc")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://open#sso=abc")!) == nil)
        #expect(SSO.parseCallback(URL(string: "https://sso#sso=abc")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso=a&sso_error=b")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso=")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso/x#sso=a")!) == nil)
    }

    @Test("SSO outcomes: a request to the administrators is news; every known code has its sentence in both languages, any other shows the code")
    func ssoOutcomes() {
        let known = ["sso_cancelled", "sso_not_provisioned", "tenant_not_allowed", "hd_mismatch", "org_not_allowed", "sso_state_invalid",
                     "sso_token_invalid", "sso_provider_unavailable", "identity_in_use", "link_confirm_required", "step_up_required", "mfa_enrolment_required"]
        var said: [[String]] = []
        for language in [ResolvedLanguage.en, .ptBR] {
            L10n.$override.withValue(language) {
                #expect(SSO.outcome("sso_request_pending") == .requested)
                #expect(!L("account.sso.requested.title").hasPrefix("account.") && !L("account.sso.requested.detail").hasPrefix("account."))
                said.append(known.map { code in
                    guard case let .failed(why) = SSO.outcome(code) else { return "" }
                    #expect(!why.isEmpty && !why.contains(code) && !why.hasPrefix("account."), "\(code)")
                    return why
                })
                #expect(SSO.outcome("username_exhausted") == .failed(L("account.sso.error", "username_exhausted")))
            }
        }
        #expect(zip(said[0], said[1]).allSatisfy { $0 != $1 })
        #expect(Set(said[0]).count == known.count - 3, "the four ways of having no access read the same")
    }

    @Test("SSO providers are feature-detected: a list, an envelope, or nothing on servers without SSO")
    func ssoProviders() async {
        let a = "sso-a-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: a) { _ in (200, Data(#"[{"id":"p1","slug":"entra","display_name":"Microsoft Entra","kind":"oidc"}]"#.utf8)) }
        let b = "sso-b-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: b) { _ in (200, Data(#"{"providers":[{"id":"p2","slug":"gh","display_name":"GitHub","kind":"github"}]}"#.utf8)) }
        let c = "sso-c-\(UUID().uuidString.prefix(8).lowercased()).test"
        HostRoutedURLProtocol.route(host: c) { _ in (404, Data("Cannot GET".utf8)) }
        func client(_ h: String) -> LumiAPIClient {
            LumiAPIClient(baseURL: URL(string: "https://\(h)")!, token: nil, session: HostRoutedURLProtocol.session)
        }
        #expect(await client(a).ssoProviders().map(\.displayName) == ["Microsoft Entra"])
        #expect(await client(b).ssoProviders().map(\.kind) == ["github"])
        #expect(await client(c).ssoProviders().isEmpty)
    }

    @Test("428 step_up_required: password, step-up, one retry; a wrong password never reaches the account observer")
    func stepUp() async throws {
        let host = "step-\(UUID().uuidString.prefix(8).lowercased()).test"
        final class Box: @unchecked Sendable { var stepped = false; var calls = 0; var lastBody = "" }
        let box = Box()
        HostRoutedURLProtocol.route(host: host) { req in
            if req.url?.path == "/api/auth/step-up" {
                let body = String(decoding: req.httpBodyStream.map(drainBody) ?? req.httpBody ?? Data(), as: UTF8.self)
                box.lastBody = body
                if body.contains("right") { box.stepped = true; return (200, Data(#"{"expires_at":"2026-12-14T00:00:00Z"}"#.utf8)) }
                return (401, Data(#"{"error":"invalid_credentials"}"#.utf8))
            }
            box.calls += 1
            return box.stepped ? (200, Data(#"{}"#.utf8)) : (428, Data(#"{"error":"step_up_required"}"#.utf8))
        }
        final class Seen: @unchecked Sendable { var failures: [LumiAPIError] = [] }
        let seen = Seen()
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "tok", session: HostRoutedURLProtocol.session,
                                   outcomeObserver: { if case .failure(let e) = $0 { seen.failures.append(e) } })
        let action: () async throws(LumiAPIError) -> Bool = {
            let _: EmptyResponse = try await client.request(method: "POST", path: "/api/org/books/x/self-add",
                                                           body: EmptyBody(), requireToken: true)
            return true
        }
        // Wrong password: the 428 path fails with 401, never seen by the observer.
        await #expect(throws: LumiAPIError.self) {
            _ = try await StepUpGate.run(client: client, askPassword: { "wrong" }, action)
        }
        #expect(!seen.failures.contains(.unauthorized))
        // Cancelled prompt: the original 428 comes back.
        do {
            _ = try await StepUpGate.run(client: client, askPassword: { nil }, action)
            Issue.record("expected 428")
        } catch {
            #expect(error.isStepUpRequired)
        }
        let ok = try await StepUpGate.run(client: client, askPassword: { "right" }, action)
        #expect(ok)
        #expect(box.lastBody.contains("right"))
    }
}
