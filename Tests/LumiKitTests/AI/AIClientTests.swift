import Foundation
import Testing
@testable import LumiKit

/// Per-host mock (parallel-safe: each test uses its own host) that records
/// method, path, headers and body of every request.
final class AIMockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        let method: String
        let path: String
        let query: String?
        let headers: [String: String]
        let body: Data
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
    }
    typealias Handler = @Sendable (Seen) -> (Int, String)
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]
    private nonisolated(unsafe) static var seen: [String: [Seen]] = [:]

    static func route(_ host: String, _ h: @escaping Handler) {
        lock.lock(); defer { lock.unlock() }
        handlers[host] = h
        seen[host] = []
    }

    static func requests(_ host: String) -> [Seen] {
        lock.lock(); defer { lock.unlock() }
        return seen[host] ?? []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let host = request.url?.host ?? ""
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable {
                let n = s.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            s.close()
        }
        var headers: [String: String] = [:]
        for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k.lowercased()] = v }
        let seen = Seen(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", query: request.url?.query,
                        headers: headers, body: body)
        Self.lock.lock()
        let h = Self.handlers[host]
        Self.seen[host, default: []].append(seen)
        Self.lock.unlock()
        guard let h else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (status, text) = h(seen)
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [AIMockURLProtocol.self]
        return URLSession(configuration: c)
    }
}

func aiMockClient(_ handler: @escaping AIMockURLProtocol.Handler) -> (LumiAPIClient, String) {
    let host = "ai-\(UUID().uuidString.prefix(8).lowercased()).test"
    AIMockURLProtocol.route(host, handler)
    return (LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: "sess-tok", session: AIMockURLProtocol.session), host)
}

private let tokenJSON = """
{"id":"0f6c0d1e-4a52-4c3b-9a60-1d2e3f405162","prefix":"lpk_AbCdEfGh","name":"Claude Code no Mac","runtime":"mcp",
 "provider":"anthropic","books":"*","scope":["read","write"],"origin":"ai:mcp",
 "created_at":"2026-12-02T10:00:00.123456789Z","expires_at":"2027-03-02T10:00:00Z","last_used_at":null,"revoked_at":null,"active":true}
"""
private let vid = UUID(uuidString: "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f")!

@Suite("AI REST client (SPEC-AI §2.2, §4.1, §5, §6.3)")
struct AIClientTests {
    @Test("dates: Go RFC 3339 with nanoseconds, plain, offsets")
    func dates() {
        #expect(AIDate.parse("2026-12-02T10:00:00.123456789Z") == AIDate.parse("2026-12-02T10:00:00.123Z"))
        #expect(AIDate.parse("2026-12-02T10:00:00Z") != nil)
        #expect(AIDate.parse("2026-12-02T07:00:00-03:00") == AIDate.parse("2026-12-02T10:00:00Z"))
        #expect(AIDate.parse(nil) == nil)
        #expect(AIDate.parse("nope") == nil)
    }

    @Test("GET /api/agent-tokens decodes the list (books \"*\" and ids, session header)")
    func listTokens() async throws {
        let (client, host) = aiMockClient { _ in
            (200, #"{"agent_tokens":[\#(tokenJSON),{"id":"1f6c0d1e-4a52-4c3b-9a60-1d2e3f405162","prefix":"lpk_x","name":"b","runtime":"mcp","provider":"anthropic","books":["8C5A1D9F-2E3B-4C4D-9E5F-6A7B8C9D0E1F"],"scope":["read"],"origin":"ai:mcp","created_at":"2026-12-02T10:00:00Z","expires_at":"2027-03-02T10:00:00Z","last_used_at":"2026-12-02T11:00:00Z","revoked_at":"2026-12-02T12:00:00Z","active":false}]}"#)
        }
        let list = try await client.listAgentTokens()
        #expect(list.count == 2)
        #expect(list[0].books == .all)
        #expect(list[0].level == .write)
        #expect(list[0].createdAt != nil)
        #expect(list[1].books == .some([vid.uuidString.lowercased()]))
        #expect(!list[1].active && list[1].revokedAt != nil)
        let r = try #require(AIMockURLProtocol.requests(host).first)
        #expect(r.method == "GET" && r.path == "/api/agent-tokens")
        #expect(r.headers["x-lumi-token"] == "sess-tok")
    }

    @Test("POST /api/agent-tokens sends the draft and returns the secret once")
    func mint() async throws {
        let (client, host) = aiMockClient { _ in (201, #"{"token":"lpk_\#(String(repeating: "a", count: 43))","agent_token":\#(tokenJSON)}"#) }
        var d = AgentTokenDraft()
        d.allBooks = false
        d.books = [vid.uuidString.lowercased()]
        d.scope = .destructive
        d.expiresInDays = 30
        let minted = try await client.mintAgentToken(try #require(d.request))
        #expect(minted.token.hasPrefix("lpk_"))
        #expect(minted.agentToken.name == "Claude Code no Mac")
        let r = try #require(AIMockURLProtocol.requests(host).first)
        #expect(r.method == "POST" && r.path == "/api/agent-tokens")
        let j = try #require(r.json)
        #expect(j["name"] as? String == "Claude Code no Mac")
        #expect(j["runtime"] as? String == "mcp")
        #expect(j["provider"] as? String == "anthropic")
        #expect(j["books"] as? [String] == [vid.uuidString.lowercased()])
        #expect(j["scope"] as? [String] == ["read", "write", "destructive"])
        #expect(j["expires_in_days"] as? Int == 30)
        // "*" for all books.
        var all = AgentTokenDraft()
        all.allBooks = true
        let data = try JSONEncoder().encode(try #require(all.request))
        #expect(String(decoding: data, as: UTF8.self).contains(#""books":"*""#))
    }

    @Test("DELETE /api/agent-tokens/:id → 204; a 409 too_many_tokens surfaces as .server")
    func revokeAndLimit() async throws {
        let id = UUID()
        let (client, host) = aiMockClient { s in s.method == "DELETE" ? (204, "") : (409, #"{"error":"too_many_tokens","message":"Limite"}"#) }
        try await client.revokeAgentToken(id: id)
        let r = try #require(AIMockURLProtocol.requests(host).first)
        #expect(r.method == "DELETE" && r.path == "/api/agent-tokens/\(id.uuidString.lowercased())")
        do {
            _ = try await client.mintAgentToken(MintAgentTokenRequest(name: "x", books: .all, scope: ["read"]))
            Issue.record("expected 409")
        } catch {
            #expect(error == .server(status: 409, code: "too_many_tokens", detail: "Limite"))
        }
    }

    @Test("GET/PUT ai-policy: decode, explicit null resets to the default")
    func policy() async throws {
        let (client, host) = aiMockClient { s in
            if s.method == "GET" {
                return (200, #"{"policy":null,"effective":"off","shared":true}"#)
            }
            return (200, #"{"policy":"read","effective":"read","shared":true,"set_by":"u1","set_by_username":"ana","set_at":"2026-12-02T10:00:00Z"}"#)
        }
        let p = try await client.aiPolicy(vaultID: vid)
        #expect(p.policy == nil && p.effective == .off && p.shared)
        let set = try await client.setAIPolicy(vaultID: vid, policy: .read)
        #expect(set.policy == .read && set.setByUsername == "ana" && set.setAt != nil)
        _ = try await client.setAIPolicy(vaultID: vid, policy: nil)
        let reqs = AIMockURLProtocol.requests(host)
        #expect(reqs[0].path == "/api/vaults/\(vid.uuidString.lowercased())/ai-policy")
        #expect(reqs[1].method == "PUT")
        #expect(String(decoding: reqs[1].body, as: UTF8.self) == #"{"policy":"read"}"#)
        #expect(String(decoding: reqs[2].body, as: UTF8.self) == #"{"policy":null}"#)
        // An unknown future value fails closed.
        let odd = try JSONDecoder().decode(AIPolicyView.self, from: Data(#"{"policy":"weird","effective":"weird","shared":false}"#.utf8))
        #expect(odd.effective == .off && odd.policy == nil)
    }

    @Test("consents: list, set (vault and all-books null), delete one, erase, export bytes")
    func consents() async throws {
        let cid = UUID()
        let (client, host) = aiMockClient { s in
            switch (s.method, s.path) {
            case ("GET", "/api/ai/consents"):
                return (200, #"{"ai_consents":[{"id":"\#(cid.uuidString)","provider":"anthropic","vault_id":null,"scope":"always","created_at":"2026-12-02T10:00:00Z","updated_at":"2026-12-02T10:00:00Z"},{"id":"\#(UUID().uuidString)","provider":"anthropic","vault_id":"\#(vid.uuidString)","scope":"once","created_at":"2026-12-02T10:00:00Z","updated_at":"2026-12-02T10:00:00Z","expires_at":"2026-12-02T11:00:00Z"}]}"#)
            case ("PUT", _):
                return (200, #"{"id":"\#(cid.uuidString)","provider":"anthropic","vault_id":null,"scope":"never","created_at":"2026-12-02T10:00:00Z","updated_at":"2026-12-02T10:00:00Z"}"#)
            case ("DELETE", "/api/ai/consents"):
                return (200, #"{"erased":2}"#)
            case ("DELETE", _):
                return (204, "")
            case ("GET", "/api/ai/consents/export"):
                return (200, #"{"generated_at":"x","ai_consents":[],"agent_tokens":[]}"#)
            default:
                return (404, #"{"error":"not_found"}"#)
            }
        }
        let list = try await client.listAIConsents()
        #expect(list.count == 2)
        #expect(list[0].vaultID == nil && list[0].scopeLabel == "Sempre")
        #expect(list[1].vaultID == vid.uuidString.lowercased() && list[1].expiresAt != nil)
        let row = try await client.setAIConsent(provider: "anthropic", vaultID: nil, scope: .never)
        #expect(row.scope == "never")
        _ = try await client.setAIConsent(provider: "anthropic", vaultID: vid, scope: .always)
        try await client.deleteAIConsent(id: cid)
        #expect(try await client.eraseAIConsents() == 2)
        let data = try await client.exportAIConsents()
        #expect(String(decoding: data, as: UTF8.self).contains("ai_consents"))
        let reqs = AIMockURLProtocol.requests(host)
        let put0 = try #require(reqs[1].json)
        #expect(put0["vault_id"] is NSNull)
        #expect(put0["scope"] as? String == "never")
        #expect(reqs[2].json?["vault_id"] as? String == vid.uuidString.lowercased())
        #expect(reqs[3].method == "DELETE" && reqs[3].path == "/api/ai/consents/\(cid.uuidString.lowercased())")
        #expect(reqs[4].method == "DELETE" && reqs[4].path == "/api/ai/consents")
        #expect(reqs[5].path == "/api/ai/consents/export")
    }

    @Test("export: a non-2xx maps to LumiAPIError")
    func exportError() async {
        let (client, _) = aiMockClient { _ in (403, #"{"error":"agent_forbidden"}"#) }
        do {
            _ = try await client.exportAIConsents()
            Issue.record("expected an error")
        } catch {
            #expect(error == .server(status: 403, code: "agent_forbidden", detail: nil))
        }
    }

    @Test("confirmations: pending list, status, approve and deny paths; cli session refusal")
    func confirmations() async throws {
        let row = #"{"id":"lcf_01JF0000000000000000000000","vault_id":"\#(vid.uuidString)","token_id":"0f6c0d1e-4a52-4c3b-9a60-1d2e3f405162","run_id":"01JFRUN","reasons":["destructive","tainted"],"summary":{"ops":["task.delete"],"notes":["n1","n2"],"adds_remote_urls":true},"status":"STATUS","created_at":"2026-12-02T10:00:00Z","expires_at":"2026-12-02T10:02:00Z"}"#
        let (client, host) = aiMockClient { s in
            if s.path == "/api/ai/confirmations" { return (200, #"{"confirmations":[\#(row.replacingOccurrences(of: "STATUS", with: "pending"))]}"#) }
            if s.path.hasSuffix("/approve") { return (200, row.replacingOccurrences(of: "STATUS", with: "approved")) }
            if s.path.hasSuffix("/deny") { return (403, #"{"error":"confirmation_needs_app","message_pt":"Aprove pelo app lumi ou pelo TUI."}"#) }
            return (200, row.replacingOccurrences(of: "STATUS", with: "expired"))
        }
        let pending = try await client.pendingAIConfirmations()
        let c = try #require(pending.first)
        #expect(c.id.hasPrefix("lcf_") && c.vaultID == vid.uuidString.lowercased())
        #expect(c.ops == ["task.delete"] && c.notes == ["n1", "n2"] && c.addsRemoteURLs)
        #expect(c.reasons == ["destructive", "tainted"] && c.status == "pending")
        #expect(c.expiresAt == AIDate.parse("2026-12-02T10:02:00Z"))
        #expect(try await client.aiConfirmation(id: c.id).status == "expired")
        #expect(try await client.decideAIConfirmation(id: c.id, approve: true).status == "approved")
        do {
            _ = try await client.decideAIConfirmation(id: c.id, approve: false)
            Issue.record("expected 403")
        } catch {
            #expect(error == .server(status: 403, code: "confirmation_needs_app", detail: nil))
        }
        let reqs = AIMockURLProtocol.requests(host)
        #expect(reqs[1].path == "/api/ai/confirmations/\(c.id)")
        #expect(reqs[2].method == "POST" && reqs[2].path == "/api/ai/confirmations/\(c.id)/approve")
        #expect(reqs[3].method == "POST" && reqs[3].path == "/api/ai/confirmations/\(c.id)/deny")
        // Ids never escape their path segment.
        #expect(LumiAPIClient.pathSegment("../x/y") == "%2E%2E%2Fx%2Fy")
    }

    @Test("sign-in declares client kind apple (the server only lets web/apple/tui sessions decide)")
    func clientKind() throws {
        let body = try JSONEncoder().encode(LoginRequest(username: "a", password: "b"))
        #expect(String(decoding: body, as: UTF8.self).contains(#""client":"apple""#))
    }
}

@Suite("AI feed events (SPEC-AI §7)")
struct AIFeedEventTests {
    @Test("ai.confirm and ai.changeset decode; malformed → nil; ids lower-cased")
    func decode() throws {
        let confirm = SSEEvent(event: "ai.confirm", data: #"{"confirmation_id":"lcf_1","vault_id":"8C5A1D9F-2E3B-4C4D-9E5F-6A7B8C9D0E1F","token_name":"Claude Code no Mac","runtime":"mcp","ops":["task.delete"],"notes":["n1"],"reasons":["destructive"],"adds_remote_urls":false,"expires_at":"2026-12-02T10:02:00.5Z"}"#)
        guard case .aiConfirm(let c) = try #require(FeedEvent.decode(confirm)) else { Issue.record("not aiConfirm"); return }
        #expect(c.confirmationID == "lcf_1" && c.vaultID == vid.uuidString.lowercased())
        #expect(c.tokenName == "Claude Code no Mac" && c.ops == ["task.delete"] && c.expiresAt != nil)

        let cs = SSEEvent(event: "ai.changeset", data: #"{"vault_id":"\#(vid.uuidString)","changeset_id":"cs_1","origin":"ai:mcp","user_id":"ABC","token_name":"t","ops":["note.append"],"notes":["n1"],"created_at":"2026-12-02T10:00:00Z"}"#)
        guard case .aiChangeset(let e) = try #require(FeedEvent.decode(cs)) else { Issue.record("not aiChangeset"); return }
        #expect(e.changesetID == "cs_1" && e.userID == "abc" && e.reverts == nil && e.notes == ["n1"])

        #expect(FeedEvent.decode(SSEEvent(event: "ai.confirm", data: "{")) == nil)
        #expect(FeedEvent.decode(SSEEvent(event: "ai.changeset", data: #"{"x":1}"#)) == nil)
    }
}
