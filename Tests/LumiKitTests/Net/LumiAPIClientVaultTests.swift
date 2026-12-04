import Testing
import Foundation
@testable import LumiKit

private func makeClient() -> LumiAPIClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]
    let session = URLSession(configuration: config)
    return LumiAPIClient(session: session)
}

/// Helper around the typed-throw API. Sidesteps a Swift 6 compiler crash
/// (SIL ownership verifier) we hit when combining `do/catch let as
/// LumiAPIError` with an inner `try await` on a typed-throw async call.
private func catchAPIError(_ body: () async throws -> Void) async -> LumiAPIError? {
    do {
        try await body()
        return nil
    } catch let error as LumiAPIError {
        return error
    } catch {
        return nil
    }
}

private let baseURL = URL(string: "https://lumi.test")!

/// All MockURLProtocol-using vault tests live under one `.serialized` suite
/// so they share a single ordering domain. (Different `@Suite` blocks would
/// run in parallel with each other even when each is serialized internally —
/// they'd stomp on the shared static handler.)
@Suite("LumiAPIClient + RemoteVaultsStore", .serialized)
struct LumiAPIClientVaultTests {
    // MARK: - Auth flows (merged here to share MockURLProtocol serialization
    // with vault tests; separate suites would run in parallel and stomp on
    // the static mock handler.)

    @Test("login success returns token + user")
    func loginSuccess() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = """
            {"token":"abc.def","expires_at":"2026-12-31T23:59:59Z",
             "user":{"id":"u1","username":"alice","display_name":"Alice"}}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        let session = try await client.login(username: "alice", password: "hunter2")
        #expect(session.token == "abc.def")
        #expect(session.user.username == "alice")
        #expect(session.user.displayName == "Alice")
    }

    @Test("login with bad credentials surfaces .unauthorized")
    func loginBadCreds() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"invalid_credentials","detail":"bad username or password"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await #expect(throws: LumiAPIError.unauthorized) {
            _ = try await client.login(username: "alice", password: "wrong")
        }
    }

    @Test("login on a locked account (423 account_locked) surfaces .accountLocked with retry_after")
    func loginLocked() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 423, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"account_locked","retry_after":540}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await #expect(throws: LumiAPIError.accountLocked(retryAfter: 540)) {
            _ = try await client.login(username: "alice", password: "right")
        }
    }

    @Test("M2/M3: read ws-ticket sends {mode:read}; publish PATCH; federations list; mirror invite with consent")
    func federationM2M3() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        @Sendable func body(_ request: URLRequest) -> String {
            var sent = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    sent.append(buffer, count: n)
                }
                stream.close()
            }
            return String(data: sent, encoding: .utf8) ?? ""
        }
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            let ok = { (status: Int, json: String) in
                (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }
            if path.hasSuffix("/ws-ticket") {
                #expect(body(request) == #"{"mode":"read"}"#)
                return ok(201, #"{"ticket":"t1","expires_at":"2026-11-25T10:00:30Z","crdt_epoch":"e1","mode":"read"}"#)
            }
            if path.hasSuffix("/federations") {
                return ok(200, #"{"federations":[{"id":"f1","vault_id":"x","role":"home","peer_url":"https://m.example","status":"active","mode":"mirror","sever_policy":"purge","publish":{"allowed":true,"scope":"folder:pub","index":false},"paused":false,"last_contact_at":null,"mirror_acked_seq":10,"head_seq":13,"lag_seq":3,"pending_deletes":2,"oldest_pending_delete_at":"2026-11-23T10:00:00Z","erasure_lagging":true},{"id":"f2","vault_id":"x","role":"follower","peer_url":"https://h.example","status":"active","mode":"mirror","publish":null,"paused":true,"home_seq":5,"promoted":false,"last_integrity_at":null}]}"#)
            }
            if path.hasSuffix("/federation-invites") {
                let b = body(request)
                #expect(b.contains(#""mode":"mirror""#))
                #expect(b.contains(#""scope":"flagged""#))
                #expect(b.contains(#""index":false"#))
                return ok(201, #"{"token":"tok","mode":"mirror","sever_policy":"purge","publish":{"allowed":true,"scope":"flagged"},"expires_at":"2026-12-01T00:00:00Z"}"#)
            }
            #expect(request.httpMethod == "PATCH")
            #expect(body(request) == #"{"publish":true}"#)
            return ok(200, "{}")
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let t = try await client.createWSTicket(vaultID: vaultID, noteID: "n1", mode: .read)
        #expect(t.mode == "read" && t.crdtEpoch == "e1")
        let links = try await client.listFederations(vaultID: vaultID)
        #expect(links.count == 2)
        #expect(links[0].lagSeq == 3 && links[0].pendingDeletes == 2 && links[0].erasureLagging)
        #expect(links[0].publish?.scope == "folder:pub")
        #expect(FederationCopy.lag(links[0]) == "3 alterações atrás")
        #expect(FederationCopy.pendingDeletes(links[0]) == "2 exclusões pendentes")
        #expect(FederationCopy.erasureWarning(links[0]) != nil)
        #expect(FederationCopy.status(links[1]) == "pausado")
        #expect(FederationCopy.integrity(links[1]) == "integridade ainda não verificada")
        #expect(links[1].publish == nil && links[1].homeSeq == 5)
        let inv = try await client.createFederationInvite(vaultID: vaultID, FederationInviteRequest(publish: PublishPolicy()))
        #expect(inv.token == "tok" && inv.severPolicy == "purge")
        try await client.setNotePublish(vaultID: vaultID, noteID: "n1", publish: true)
    }

    @Test("login with validation failure surfaces .server")
    func loginValidationFail() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"validation_failed","detail":"username required"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        do {
            _ = try await client.login(username: "", password: "x")
            Issue.record("expected throw")
        } catch let error as LumiAPIError {
            if case let .server(status, code, detail) = error {
                #expect(status == 400)
                #expect(code == "validation_failed")
                #expect(detail == "username required")
            } else {
                Issue.record("expected .server, got \(error)")
            }
        }
    }

    @Test("currentUser sends X-Lumi-Token header")
    func meTokenHeader() async throws {
        MockURLProtocol.setHandler { request in
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok-123")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = #"{"id":"u1","username":"alice","display_name":"Alice"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let user = try await client.currentUser()
        #expect(user.id == "u1")
    }

    @Test("currentUser without token throws .unauthorized before hitting network")
    func meWithoutTokenIsUnauthorized() async throws {
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await #expect(throws: LumiAPIError.unauthorized) {
            _ = try await client.currentUser()
        }
    }

    @Test("network failure surfaces .network")
    func networkFailure() async throws {
        MockURLProtocol.setHandler { _ in
            throw URLError(.notConnectedToInternet)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        do {
            _ = try await client.login(username: "a", password: "b")
            Issue.record("expected throw")
        } catch let error as LumiAPIError {
            if case .network = error { } else {
                Issue.record("expected .network, got \(error)")
            }
        }
    }

    @Test("malformed JSON in 2xx response surfaces .decoding")
    func decodingFailure() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, "not json".data(using: .utf8)!)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        do {
            _ = try await client.login(username: "a", password: "b")
            Issue.record("expected throw")
        } catch let error as LumiAPIError {
            if case .decoding = error { } else {
                Issue.record("expected .decoding, got \(error)")
            }
        }
    }

    @Test("sign-ins declare client \"apple\" (SPEC-OPS §10.5): login, register, device-link redeem")
    func signInsDeclareClientKind() async throws {
        let seen = LockedBox<[String]>([])
        MockURLProtocol.setHandler { request in
            var sent = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    sent.append(buffer, count: n)
                }
                stream.close()
            }
            let json = (try? JSONSerialization.jsonObject(with: sent)) as? [String: Any]
            seen.set(seen.get() + ["\(request.url?.path ?? "")=\(json?["client"] as? String ?? "-")"])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"token":"t","user":{"id":"u","username":"ana","display_name":"Ana"}}"#.utf8))
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        _ = try await client.login(username: "ana", password: "pw")
        _ = try await client.register(username: "ana", password: "pw", displayName: "Ana", tosVersion: "", privacyVersion: "")
        _ = try await client.redeemDeviceLink(code: "c", verifier: "v", label: "Lumi.app")
        #expect(seen.get() == [
            "/api/auth/login=apple",
            "/api/auth/register=apple",
            "/api/auth/device-links/redeem=apple",
        ])
    }

    @Test("register success returns session (201)")
    func registerSuccess() async throws {
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/auth/register")
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let body = """
            {"token":"new-tok","expires_at":"2026-12-31T23:59:59Z",
             "user":{"id":"u9","username":"bob","display_name":"Bob"}}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        let session = try await client.register(username: "bob", password: "pw", displayName: "Bob", tosVersion: "", privacyVersion: "")
        #expect(session.user.username == "bob")
        #expect(session.token == "new-tok")
    }

    @Test("register on closed server surfaces registration_closed")
    func registerClosed() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let body = #"{"error":"registration_closed"}"#.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        do {
            _ = try await client.register(username: "bob", password: "pw", displayName: "Bob", tosVersion: "", privacyVersion: "")
            Issue.record("expected throw")
        } catch let error as LumiAPIError {
            if case let .server(status, code, _) = error {
                #expect(status == 403)
                #expect(code == "registration_closed")
            } else {
                Issue.record("expected .server, got \(error)")
            }
        }
    }

    @Test("register with stale consent surfaces consent_required")
    func registerConsentRequired() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            let body = #"{"error":"consent_required"}"#.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        do {
            _ = try await client.register(username: "bob", password: "pw", displayName: "Bob", tosVersion: "old", privacyVersion: "old")
            Issue.record("expected throw")
        } catch let error as LumiAPIError {
            if case let .server(_, code, _) = error {
                #expect(code == "consent_required")
            } else {
                Issue.record("expected .server, got \(error)")
            }
        }
    }

    // MARK: - Invite flows

    @Test("previewInvite decodes the public preview envelope")
    func previewInvite() async throws {
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/invites/abc123")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301",
             "vault_name":"Work","vault_slug":"work",
             "role_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303","role_name":"Editor",
             "inviter_user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3304",
             "expires_at":"2026-12-31T23:59:59Z",
             "max_uses":5,"use_count":1,"email_hint":"a@e.com","requires_signup":true}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        let preview = try await client.previewInvite(token: "abc123")
        #expect(preview.vaultName == "Work")
        #expect(preview.roleName == "Editor")
        #expect(preview.useCount == 1)
        #expect(preview.maxUses == 5)
        #expect(preview.requiresSignup)
    }

    @Test("acceptInviteAsExistingUser returns the joined vault")
    func acceptExisting() async throws {
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/invites/abc/accept")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"vault":{"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","slug":"work","name":"Work"}}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let vault = try await client.acceptInviteAsExistingUser(token: "abc")
        #expect(vault.slug == "work")
        #expect(vault.name == "Work")
    }

    @Test("acceptInviteWithSignup returns session + vault")
    func acceptSignup() async throws {
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/invites/abc/accept")
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let body = """
            {"token":"new-tok","expires_at":"2026-12-31T23:59:59Z",
             "vault":{"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","slug":"work","name":"Work"}}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        let accepted = try await client.acceptInviteWithSignup(
            token: "abc",
            username: "bob",
            password: "pw",
            displayName: "Bob",
            tosVersion: "",
            privacyVersion: ""
        )
        #expect(accepted.token == "new-tok")
        #expect(accepted.vault.name == "Work")
    }

    @Test("createInvite returns token, url, and expiry")
    func createInviteRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let roleID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3303")!
        let expiry = Date().addingTimeInterval(7 * 24 * 3600)
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/invites")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok")
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let body = """
            {"token":"abc123","url":"https://lumi.test/invite/abc123",
             "expires_at":"2026-12-31T23:59:59Z","max_uses":3,"use_count":0}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let created = try await client.createInvite(vaultID: vaultID, roleID: roleID, maxUses: 3, expiresAt: expiry, emailHint: nil)
        #expect(created.token == "abc123")
        #expect(created.url == "https://lumi.test/invite/abc123")
        #expect(created.maxUses == 3)
    }

    @Test("listInvites decodes the envelope including revoked rows")
    func listInvitesEnvelope() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/invites")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"invites":[
              {"token":"a","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301",
               "role_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303",
               "inviter_user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3304",
               "email_hint":"a@e.com","max_uses":1,"use_count":0,
               "expires_at":"2026-12-31T23:59:59Z","created_at":"2026-05-13T10:00:00Z","revoked_at":null},
              {"token":"b","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301",
               "role_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303",
               "inviter_user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3304",
               "max_uses":0,"use_count":2,
               "expires_at":"2026-12-31T23:59:59Z","revoked_at":"2026-05-12T10:00:00Z"}
            ]}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let invites = try await client.listInvites(vaultID: vaultID)
        #expect(invites.count == 2)
        #expect(invites[0].token == "a")
        #expect(invites[0].emailHint == "a@e.com")
        #expect(invites[1].isRevoked)
        #expect(invites[1].maxUses == 0)
    }

    @Test("revokeInvite issues DELETE and returns void")
    func revokeRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/invites/abc")
            #expect(request.httpMethod == "DELETE")
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        try await client.revokeInvite(vaultID: vaultID, token: "abc")
    }

    @Test("createVault returns the vault DTO")
    func createVaultRoundtrip() async throws {
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok")
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let body = """
            {"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","slug":"work",
             "name":"Work","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302",
             "created_at":"2026-05-13T10:00:00Z"}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let vault = try await client.createVault(name: "Work", slug: "work")
        #expect(vault.name == "Work")
        #expect(vault.slug == "work")
    }

    @Test("createVault surfaces slug_taken on collision")
    func createVaultSlugTaken() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
            let body = #"{"error":"slug_taken","detail":"work"}"#.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let thrown = await catchAPIError {
            _ = try await client.createVault(name: "Work", slug: "work")
        }
        if case let .server(status, code, _) = thrown {
            #expect(status == 409)
            #expect(code == "slug_taken")
        } else {
            Issue.record("expected .server slug_taken, got \(String(describing: thrown))")
        }
    }

    @Test("renameVault PATCHes and decodes the updated DTO")
    func renameVaultRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301")
            #expect(request.httpMethod == "PATCH")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","slug":"work",
             "name":"Work Renamed","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302",
             "created_at":"2026-05-13T10:00:00Z"}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let updated = try await client.renameVault(vaultID: vaultID, name: "Work Renamed")
        #expect(updated.name == "Work Renamed")
    }

    @Test("deleteVault issues DELETE and returns void")
    func deleteVaultRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301")
            #expect(request.httpMethod == "DELETE")
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        try await client.deleteVault(vaultID: vaultID)
    }

    @Test("listAuditEntries decodes entries + pagination meta")
    func auditList() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/audit")
            // Query string carries pagination.
            let query = request.url?.query ?? ""
            #expect(query.contains("limit=25"))
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"entries":[
              {"id":1,"user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3302",
               "vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301",
               "action":"invite.created",
               "payload":{"role_name":"Editor","max_uses":3,"email_hint":"a@e.com"},
               "ip":"127.0.0.1","user_agent":"test","created_at":"2026-05-13T10:00:00Z"},
              {"id":2,"user_id":null,"vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301",
               "action":"vault.created","created_at":"2026-05-13T09:00:00Z"}
            ],"limit":25,"offset":0}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let resp = try await client.listAuditEntries(vaultID: vaultID, limit: 25, offset: 0)
        #expect(resp.entries.count == 2)
        #expect(resp.entries[0].action == "invite.created")
        if case let .string(s) = resp.entries[0].payload["role_name"] {
            #expect(s == "Editor")
        } else {
            Issue.record("expected role_name string in payload")
        }
        if case let .number(n) = resp.entries[0].payload["max_uses"] {
            #expect(n == 3)
        } else {
            Issue.record("expected max_uses number")
        }
        #expect(resp.entries[1].userID == nil)
        #expect(resp.limit == 25)
    }

    @Test("listAuditEntries without audit.read surfaces .server forbidden")
    func auditForbidden() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            return (response, #"{"error":"forbidden"}"#.data(using: .utf8)!)
        }
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let thrown = await catchAPIError {
            _ = try await client.listAuditEntries(vaultID: vaultID)
        }
        if case let .server(status, code, _) = thrown {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server forbidden, got \(String(describing: thrown))")
        }
    }

    @Test("createInvite without members.invite cap surfaces .server forbidden")
    func createForbidden() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let body = #"{"error":"forbidden"}"#.data(using: .utf8)!
            return (response, body)
        }
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let roleID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3303")!
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let thrown: LumiAPIError? = await catchAPIError {
            _ = try await client.createInvite(vaultID: vaultID, roleID: roleID, maxUses: 1, expiresAt: Date(), emailHint: nil)
        }
        if case let .server(status, code, _) = thrown {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server, got \(String(describing: thrown))")
        }
    }

    @Test("expired invite surfaces server code invite_expired")
    func inviteExpired() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 410, httpVersion: nil, headerFields: nil)!
            let body = #"{"error":"invite_expired"}"#.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        do {
            _ = try await client.previewInvite(token: "abc")
            Issue.record("expected throw")
        } catch let error as LumiAPIError {
            if case let .server(_, code, _) = error {
                #expect(code == "invite_expired")
            } else {
                Issue.record("expected .server, got \(error)")
            }
        }
    }

    // MARK: - Vault flows

    @Test("listVaults decodes the envelope")
    func listVaults() async throws {
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok-123")
            let body = """
            {"vaults":[
              {"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","slug":"work","name":"Work","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-05-13T10:00:00Z"},
              {"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303","slug":"personal","name":"Personal","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-05-12T10:00:00Z"}
            ]}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let vaults = try await client.listVaults()
        #expect(vaults.count == 2)
        #expect(vaults[0].slug == "work")
        #expect(vaults[0].name == "Work")
        #expect(vaults[1].slug == "personal")
    }

    @Test("vaultDetail returns single vault")
    func vaultDetail() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301")
            let body = """
            {"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","slug":"work","name":"Work","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-05-13T10:00:00Z"}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let vault = try await client.vaultDetail(id: vaultID)
        #expect(vault.id == vaultID)
        #expect(vault.name == "Work")
    }

    @Test("listMembers decodes members with capabilities array")
    func listMembers() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/members")
            let body = """
            {"members":[
              {"vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301",
               "user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3302",
               "username":"alice","display_name":"Alice",
               "role_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303",
               "role_name":"Admin",
               "capabilities":["vault.*","note.*"],
               "is_seed_role":true,
               "joined_at":"2026-05-13T10:00:00Z"}
            ]}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let members = try await client.listMembers(vaultID: vaultID)
        #expect(members.count == 1)
        #expect(members[0].username == "alice")
        #expect(members[0].roleName == "Admin")
        #expect(members[0].capabilities == ["vault.*", "note.*"])
        #expect(members[0].isSeedRole)
    }

    @Test("listMembers tolerates missing capabilities array")
    func listMembersNoCaps() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let body = """
            {"members":[
              {"vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301",
               "user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3302",
               "username":"alice","display_name":"Alice",
               "role_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303",
               "role_name":"Viewer",
               "is_seed_role":true,
               "joined_at":"2026-05-13T10:00:00Z"}
            ]}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let members = try await client.listMembers(vaultID: vaultID)
        #expect(members[0].capabilities.isEmpty)
    }

    @Test("listRoles decodes the envelope")
    func listRoles() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/roles")
            let body = """
            {"roles":[
              {"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","name":"Admin","capabilities":["vault.*"],"is_seed":true},
              {"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3304","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","name":"Viewer","capabilities":["note.read"],"is_seed":true}
            ]}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let roles = try await client.listRoles(vaultID: vaultID)
        #expect(roles.count == 2)
        #expect(roles[0].name == "Admin")
        #expect(roles[1].capabilities == ["note.read"])
    }

    @Test("listVaults without token throws .unauthorized")
    func listVaultsRequiresToken() async throws {
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await #expect(throws: LumiAPIError.unauthorized) {
            _ = try await client.listVaults()
        }
    }

    // MARK: - RemoteVaultsStore (same suite to share serialization domain)

    @Test("RemoteVaultsStore — refresh populates vaults; selectVault loads members + roles")
    @MainActor
    func storeHappyPath() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let path = request.url?.path ?? ""
            switch path {
            case "/api/vaults":
                let body = """
                {"vaults":[{"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","slug":"work","name":"Work","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-05-13T10:00:00Z"}]}
                """.data(using: .utf8)!
                return (response, body)
            case "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/members":
                let body = """
                {"members":[{"vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","username":"alice","display_name":"Alice","role_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303","role_name":"Admin","capabilities":["vault.*"],"is_seed_role":true,"joined_at":"2026-05-13T10:00:00Z"}]}
                """.data(using: .utf8)!
                return (response, body)
            case "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/roles":
                let body = """
                {"roles":[{"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3303","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","name":"Admin","capabilities":["vault.*"],"is_seed":true}]}
                """.data(using: .utf8)!
                return (response, body)
            default:
                let body = #"{"error":"not_found"}"#.data(using: .utf8)!
                let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (resp, body)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")

        let store = RemoteVaultsStore(client: client)
        await store.refresh()
        #expect(store.vaults.count == 1)
        #expect(store.isLoading == false)
        #expect(store.lastError == nil)

        await store.selectVault(vaultID)
        #expect(store.selectedVaultID == vaultID)
        #expect(store.members.count == 1)
        #expect(store.roles.count == 1)
    }

    @Test("RemoteVaultsStore — clear wipes state")
    @MainActor
    func storeClearWipes() async {
        let store = RemoteVaultsStore(client: LumiAPIClient())
        // Pre-load some state by reaching in via a fresh store; instead just
        // call clear() on an empty one and assert it stays empty.
        store.clear()
        #expect(store.vaults.isEmpty)
        #expect(store.selectedVaultID == nil)
        #expect(store.members.isEmpty)
        #expect(store.roles.isEmpty)
    }

    @Test("RemoteVaultsStore — refresh surfaces .unauthorized as lastError")
    @MainActor
    func storeUnauthorizedSurfaced() async throws {
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.refresh()
        #expect(store.lastError == .unauthorized)
        #expect(store.vaults.isEmpty)
    }

    // MARK: - Notes (E.1.2 first slice — read-only list)

    @Test("listNotes decodes envelope + paginates")
    func listNotesEnvelope() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes")
            #expect(request.url?.query == "limit=50&offset=10")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok-123")
            let body = """
            {"notes":[
              {"id":"hello-world","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"hello-world.md","title":"Hello World","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-20T12:30:00Z"},
              {"id":"untitled","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"drafts/untitled.md","title":"","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-19T10:00:00Z"}
            ],"limit":50,"offset":10}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let resp = try await client.listNotes(vaultID: vaultID, limit: 50, offset: 10)
        #expect(resp.notes.count == 2)
        #expect(resp.notes[0].id == "hello-world")
        #expect(resp.notes[0].title == "Hello World")
        #expect(resp.notes[0].vaultID == vaultID)
        #expect(resp.notes[0].path == "hello-world.md")
        #expect(resp.notes[1].title == "")
        #expect(resp.limit == 50)
        #expect(resp.offset == 10)
    }

    @Test("listNotes default pagination omits query params")
    func listNotesDefaultPagination() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            // offset defaults to 0, so it's stripped; limit=50 stays.
            #expect(request.url?.query == "limit=50")
            let body = #"{"notes":[],"limit":50,"offset":0}"#.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let resp = try await client.listNotes(vaultID: vaultID)
        #expect(resp.notes.isEmpty)
    }

    @Test("listNotes without note.read surfaces .server forbidden")
    func listNotesForbidden() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"forbidden","detail":"note.read required"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.listNotes(vaultID: vaultID)
        }
        if case let .server(status, code, _) = captured {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server forbidden, got \(String(describing: captured))")
        }
    }

    @Test("RemoteVaultsStore.selectVault loads notes alongside members/roles/invites/audit")
    @MainActor
    func storeSelectVaultLoadsNotes() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let userID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3302")!
        let roleID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3303")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let path = request.url?.path ?? ""
            let body: String
            if path.hasSuffix("/members") {
                body = """
                {"members":[{"vault_id":"\(vaultID.uuidString)","user_id":"\(userID.uuidString)","username":"alice","display_name":"Alice","role_id":"\(roleID.uuidString)","role_name":"Admin","capabilities":["*"],"is_seed_role":true,"joined_at":"2026-05-13T10:00:00Z"}]}
                """
            } else if path.hasSuffix("/roles") {
                body = """
                {"roles":[{"id":"\(roleID.uuidString)","vault_id":"\(vaultID.uuidString)","name":"Admin","capabilities":["*"],"is_seed":true}]}
                """
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else if path.hasSuffix("/notes") {
                body = """
                {"notes":[{"id":"hello","vault_id":"\(vaultID.uuidString)","path":"hello.md","title":"Hello","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-20T12:30:00Z"}],"limit":100,"offset":0}
                """
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vaultID)
        #expect(store.notes.count == 1)
        #expect(store.notes.first?.id == "hello")
        #expect(store.notesHasMore == false)
        #expect(store.lastError == nil)
    }

    @Test("getNoteContent decodes body + ignores frontmatter field")
    func getNoteContent() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes/hello-world/content")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok-123")
            // Server-side: includes a parsed frontmatter map alongside the
            // body. We decode body + id/path/vault_id; frontmatter ignored.
            let body = """
            {
              "id": "hello-world",
              "vault_id": "3F2504E0-4F89-11D3-9A0C-0305E82C3301",
              "path": "hello-world.md",
              "frontmatter": {"id":"hello-world","title":"Hello World","tags":["greeting"]},
              "body": "# Hello\\n\\nWorld."
            }
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let content = try await client.getNoteContent(vaultID: vaultID, noteID: "hello-world")
        #expect(content.id == "hello-world")
        #expect(content.vaultID == vaultID)
        #expect(content.path == "hello-world.md")
        #expect(content.body == "# Hello\n\nWorld.")
    }

    @Test("getNoteContent percent-encodes slugs with reserved characters")
    func getNoteContentEncodesSlug() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            // The slug contains a space (illegal in URL paths) — the client
            // must percent-encode before joining onto the URL. URL.path is
            // documented as returning the *decoded* path, so we assert via
            // .absoluteString which preserves the on-the-wire encoding.
            let absolute = request.url?.absoluteString ?? ""
            #expect(absolute.contains("/notes/with%20space/content"))
            let body = #"{"id":"with space","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"with space.md","body":"x"}"#.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let content = try await client.getNoteContent(vaultID: vaultID, noteID: "with space")
        #expect(content.id == "with space")
    }

    @Test("getNoteContent not_found surfaces .server")
    func getNoteContentNotFound() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"not_found","detail":"note no longer exists"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.getNoteContent(vaultID: vaultID, noteID: "gone")
        }
        if case let .server(status, code, _) = captured {
            #expect(status == 404)
            #expect(code == "not_found")
        } else {
            Issue.record("expected .server not_found, got \(String(describing: captured))")
        }
    }

    @Test("RemoteVaultsStore.loadOpenNote populates openNoteSnapshot on success")
    @MainActor
    func storeLoadOpenNote() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            // Slice 4d switched the load path from /content to /snapshot.
            #expect(request.url?.path.hasSuffix("/snapshot") == true)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"id":"hello","path":"hello.md","text":"hi there","vector_clock":"YWFhYQ=="}
            """.data(using: .utf8)!
            return (response, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.loadOpenNote(vaultID: vaultID, noteID: "hello")
        #expect(store.openNoteSnapshot?.id == "hello")
        #expect(store.openNoteSnapshot?.text == "hi there")
        #expect(store.openNoteSnapshot?.vectorClock == "YWFhYQ==")
        #expect(store.openNoteError == nil)
        #expect(store.openNoteIsLoading == false)
    }

    @Test("RemoteVaultsStore.loadOpenNote surfaces server errors via openNoteError")
    @MainActor
    func storeLoadOpenNoteError() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"not_found"}"#.data(using: .utf8)!
            return (response, data)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.loadOpenNote(vaultID: vaultID, noteID: "missing")
        #expect(store.openNoteSnapshot == nil)
        if case let .server(status, code, _) = store.openNoteError {
            #expect(status == 404)
            #expect(code == "not_found")
        } else {
            Issue.record("expected .server not_found on openNoteError, got \(String(describing: store.openNoteError))")
        }
        // loadOpenNote must NOT poison the umbrella `lastError` — that's
        // for vault-level refresh failures only.
        #expect(store.lastError == nil)
    }

    @Test("updateNote sends PATCH with only the non-nil fields")
    func updateNoteOmitsNilFields() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes/hello")
            #expect(request.httpMethod == "PATCH")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok-123")
            // URLProtocol doesn't expose POST/PATCH bodies via .httpBody —
            // they arrive on .httpBodyStream. Read the stream so we can
            // assert on the encoded JSON shape.
            var sentBody = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    sentBody.append(buffer, count: n)
                }
                stream.close()
            }
            let json = String(data: sentBody, encoding: .utf8) ?? ""
            #expect(json.contains("\"body\""))
            // nil fields must be omitted (not encoded as `null` — server
            // treats `null` as "clear the field").
            #expect(!json.contains("\"title\""))
            #expect(!json.contains("\"path\""))
            #expect(!json.contains("\"tags\""))

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = """
            {"id":"hello","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"hello.md","title":"Hello","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-22T14:00:00Z"}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let updated = try await client.updateNote(vaultID: vaultID, noteID: "hello", body: "new body")
        #expect(updated.id == "hello")
        #expect(updated.title == "Hello")
    }

    @Test("updateNote without note.write surfaces .server forbidden")
    func updateNoteForbidden() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"forbidden","detail":"note.write required"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.updateNote(vaultID: vaultID, noteID: "hello", body: "x")
        }
        if case let .server(status, code, _) = captured {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server forbidden, got \(String(describing: captured))")
        }
    }

    @Test("updateNote percent-encodes the slug")
    func updateNoteEncodesSlug() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let absolute = request.url?.absoluteString ?? ""
            #expect(absolute.contains("/notes/with%20space"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = """
            {"id":"with space","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"with space.md","title":"WS","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-22T14:00:00Z"}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let updated = try await client.updateNote(vaultID: vaultID, noteID: "with space", body: "x")
        #expect(updated.id == "with space")
    }

    @Test("RemoteVaultsStore.updateNoteRowFromPATCH replaces the cached row in place")
    @MainActor
    func storeUpdateRowFromPATCH() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        // Bootstrap the store with two cached rows.
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body: String
            let path = request.url?.path ?? ""
            if path.hasSuffix("/notes") {
                body = """
                {"notes":[
                  {"id":"alpha","vault_id":"\(vaultID.uuidString)","path":"alpha.md","title":"Alpha","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-19T10:00:00Z"},
                  {"id":"beta","vault_id":"\(vaultID.uuidString)","path":"beta.md","title":"Beta","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-19T10:00:00Z"}
                ],"limit":100,"offset":0}
                """
            } else if path.hasSuffix("/members") {
                body = #"{"members":[]}"#
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vaultID)
        #expect(store.notes.count == 2)

        // Simulate a PATCH response that bumps `updated_at` and changes title.
        let updated = RemoteNote(
            id: "beta",
            vaultID: vaultID,
            path: "beta.md",
            title: "Beta v2",
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 999_999)
        )
        store.updateNoteRowFromPATCH(updated)
        #expect(store.notes[1].title == "Beta v2")
        #expect(store.notes[0].id == "alpha") // unaffected

        // Updating a non-existent id is a no-op (e.g. after pagination).
        let phantom = RemoteNote(id: "ghost", vaultID: vaultID, path: "ghost.md", title: "G", createdAt: nil, updatedAt: nil)
        store.updateNoteRowFromPATCH(phantom)
        #expect(store.notes.count == 2)
    }

    @Test("RemoteVaultsStore.closeOpenNote clears all open-note state")
    @MainActor
    func storeCloseOpenNote() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"{"id":"x","path":"x.md","text":"x","vector_clock":"YWFhYQ=="}"#.data(using: .utf8)!
            return (response, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.loadOpenNote(vaultID: vaultID, noteID: "x")
        #expect(store.openNoteSnapshot != nil)
        store.closeOpenNote()
        #expect(store.openNoteSnapshot == nil)
        #expect(store.openNoteError == nil)
        #expect(store.openNoteIsLoading == false)
    }

    @Test("createNote POSTs the body envelope and decodes the new row")
    func createNoteRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok-123")
            // Body assertion via httpBodyStream (URLProtocol doesn't expose
            // POST/PATCH bodies via .httpBody).
            var sentBody = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    sentBody.append(buffer, count: n)
                }
                stream.close()
            }
            let json = String(data: sentBody, encoding: .utf8) ?? ""
            #expect(json.contains("\"title\""))
            #expect(json.contains("My Note"))
            #expect(json.contains("\"body\""))

            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let data = """
            {"id":"my-note","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"my-note.md","title":"My Note","created_at":"2026-05-22T15:00:00Z","updated_at":"2026-05-22T15:00:00Z"}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let created = try await client.createNote(vaultID: vaultID, title: "My Note", body: "hello")
        #expect(created.id == "my-note")
        #expect(created.title == "My Note")
        #expect(created.path == "my-note.md")
    }

    @Test("createNote omits tags array when empty; includes when non-empty")
    func createNoteTagsSerialization() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        actor BodyCapture {
            var jsons: [String] = []
            func append(_ s: String) { jsons.append(s) }
        }
        let capture = BodyCapture()

        MockURLProtocol.setHandler { request in
            var sent = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    sent.append(buf, count: n)
                }
                stream.close()
            }
            let s = String(data: sent, encoding: .utf8) ?? ""
            Task { await capture.append(s) }

            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let data = """
            {"id":"x","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"x.md","title":"x","created_at":"2026-05-22T15:00:00Z","updated_at":"2026-05-22T15:00:00Z"}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        _ = try await client.createNote(vaultID: vaultID, title: "x", body: "", tags: [])
        _ = try await client.createNote(vaultID: vaultID, title: "x", body: "", tags: ["alpha", "beta"])

        // Tiny breath so the Task above completes before we read.
        try await Task.sleep(nanoseconds: 10_000_000)
        let jsons = await capture.jsons
        #expect(jsons.count == 2)
        if jsons.count == 2 {
            #expect(!jsons[0].contains("\"tags\""))  // empty → omitted
            #expect(jsons[1].contains("\"tags\""))   // populated → present
            #expect(jsons[1].contains("alpha"))
        }
    }

    @Test("createNote without note.create surfaces .server forbidden")
    func createNoteForbidden() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"forbidden","detail":"note.create required"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.createNote(vaultID: vaultID, title: "x", body: "")
        }
        if case let .server(status, code, _) = captured {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server forbidden, got \(String(describing: captured))")
        }
    }

    @Test("deleteNote DELETEs and returns void on 204")
    func deleteNoteRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes/hello")
            #expect(request.httpMethod == "DELETE")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok-123")
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        try await client.deleteNote(vaultID: vaultID, noteID: "hello")
    }

    @Test("deleteNote forbidden surfaces .server")
    func deleteNoteForbidden() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"forbidden","detail":"note.delete required"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            try await client.deleteNote(vaultID: vaultID, noteID: "x")
        }
        if case let .server(status, code, _) = captured {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server forbidden, got \(String(describing: captured))")
        }
    }

    @Test("RemoteVaultsStore.createNote prepends to cache and respects no-dupe rule")
    @MainActor
    func storeCreateNote() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            let response = HTTPURLResponse(url: request.url!, statusCode: path.hasSuffix("/notes") && request.httpMethod == "POST" ? 201 : 200, httpVersion: nil, headerFields: nil)!
            let body: String
            if path.hasSuffix("/notes") && request.httpMethod == "POST" {
                body = """
                {"id":"new","vault_id":"\(vaultID.uuidString)","path":"new.md","title":"New","created_at":"2026-05-22T15:00:00Z","updated_at":"2026-05-22T15:00:00Z"}
                """
            } else if path.hasSuffix("/notes") {
                body = """
                {"notes":[
                  {"id":"existing","vault_id":"\(vaultID.uuidString)","path":"existing.md","title":"E","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-19T10:00:00Z"}
                ],"limit":100,"offset":0}
                """
            } else if path.hasSuffix("/members") {
                body = #"{"members":[]}"#
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vaultID)
        #expect(store.notes.count == 1)
        let created = try await store.createNote(title: "New")
        #expect(created.id == "new")
        #expect(store.notes.count == 2)
        #expect(store.notes[0].id == "new")   // prepended
        #expect(store.notes[1].id == "existing")

        // Calling again with the same id (server idempotency / re-create)
        // must not insert a dupe.
        _ = try await store.createNote(title: "New")
        #expect(store.notes.count == 2)
    }

    // MARK: - Snapshot + diff (slice 4d — CRDT-aware sync protocol)

    @Test("getNoteSnapshot decodes text + vector_clock")
    func getNoteSnapshotDecode() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes/hello/snapshot")
            #expect(request.httpMethod == "GET")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"id":"hello","path":"hello.md","text":"# Hello\\n\\nWorld.","vector_clock":"YWJjZA=="}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let snapshot = try await client.getNoteSnapshot(vaultID: vaultID, noteID: "hello")
        #expect(snapshot.id == "hello")
        #expect(snapshot.path == "hello.md")
        #expect(snapshot.text == "# Hello\n\nWorld.")
        #expect(snapshot.vectorClock == "YWJjZA==")
    }

    @Test("getNoteSnapshot 503 surfaces .server crdt_unavailable")
    func getNoteSnapshotCRDTUnavailable() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"crdt_unavailable"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.getNoteSnapshot(vaultID: vaultID, noteID: "x")
        }
        if case let .server(status, code, _) = captured {
            #expect(status == 503)
            #expect(code == "crdt_unavailable")
        } else {
            Issue.record("expected .server crdt_unavailable, got \(String(describing: captured))")
        }
    }

    @Test("applyNoteDiff sends base_clock + text + origin")
    func applyNoteDiffWireShape() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes/hello/diff")
            #expect(request.httpMethod == "POST")
            var sentBody = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    sentBody.append(buf, count: n)
                }
                stream.close()
            }
            let json = String(data: sentBody, encoding: .utf8) ?? ""
            #expect(json.contains("\"base_clock\""))
            #expect(json.contains("YWJjZA=="))
            #expect(json.contains("\"text\""))
            #expect(json.contains("new body"))
            #expect(json.contains("\"origin\""))
            #expect(json.contains("apple-diff"))

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = """
            {"id":"hello","path":"hello.md","text":"new body","vector_clock":"eHl6"}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let merged = try await client.applyNoteDiff(
            vaultID: vaultID,
            noteID: "hello",
            baseClock: "YWJjZA==",
            text: "new body"
        )
        #expect(merged.text == "new body")
        #expect(merged.vectorClock == "eHl6")
    }

    @Test("applyNoteDiff omits base_clock when nil or empty (create-then-first-save case)")
    func applyNoteDiffOmitsEmptyBaseClock() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            var sentBody = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    sentBody.append(buf, count: n)
                }
                stream.close()
            }
            let json = String(data: sentBody, encoding: .utf8) ?? ""
            // Server's `omitempty` semantics — wire body must NOT carry
            // `base_clock` at all when caller passed nil/empty.
            #expect(!json.contains("\"base_clock\""))
            #expect(json.contains("\"text\""))

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = """
            {"id":"fresh","path":"fresh.md","text":"first body","vector_clock":"AAAA"}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let merged = try await client.applyNoteDiff(
            vaultID: vaultID,
            noteID: "fresh",
            baseClock: nil,
            text: "first body"
        )
        #expect(merged.vectorClock == "AAAA")
    }

    @Test("applyNoteDiff 403 surfaces .server forbidden")
    func applyNoteDiffForbidden() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"forbidden","detail":"note.write required"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.applyNoteDiff(vaultID: vaultID, noteID: "x", baseClock: "Y", text: "z")
        }
        if case let .server(status, code, _) = captured {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server forbidden, got \(String(describing: captured))")
        }
    }

    @Test("applyNoteDiff 409 conflict maps to .server with isApplyDiffConflict true")
    func applyNoteDiffStrictConflict() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"conflict","detail":"base_clock is stale"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.applyNoteDiff(vaultID: vaultID, noteID: "x", baseClock: "stale", text: "z")
        }
        guard let err = captured else {
            Issue.record("expected conflict error, got nil")
            return
        }
        #expect(err.isApplyDiffConflict)
        if case let .server(status, code, detail) = err {
            #expect(status == 409)
            #expect(code == "conflict")
            #expect(detail == "base_clock is stale")
        } else {
            Issue.record("expected .server, got \(err)")
        }
    }

    @Test("applyNoteUpdate sends update (base64) + origin; no text or base_clock")
    func applyNoteUpdateWireShape() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes/hello/diff")
            #expect(request.httpMethod == "POST")
            var sentBody = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    sentBody.append(buf, count: n)
                }
                stream.close()
            }
            let json = String(data: sentBody, encoding: .utf8) ?? ""
            #expect(json.contains("\"update\""))
            // The bytes [0xde, 0xad] encode to "3q0=" in base64.
            #expect(json.contains("3q0="))
            #expect(json.contains("\"origin\""))
            #expect(json.contains("apple-diff"))
            // Slice-3 wire is purely update + origin — no text/base_clock leakage.
            #expect(!json.contains("\"text\""))
            #expect(!json.contains("\"base_clock\""))

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let data = """
            {"id":"hello","path":"hello.md","text":"merged body","vector_clock":"eHl6"}
            """.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let merged = try await client.applyNoteUpdate(
            vaultID: vaultID,
            noteID: "hello",
            update: Data([0xde, 0xad])
        )
        #expect(merged.text == "merged body")
        #expect(merged.vectorClock == "eHl6")
    }

    @Test("applyNoteUpdate 409 conflict surfaces via isApplyDiffConflict (same wire as text path)")
    func applyNoteUpdateStrictConflict() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
            let data = #"{"error":"conflict","detail":"stale"}"#.data(using: .utf8)!
            return (response, data)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok-123")
        let captured = await catchAPIError {
            _ = try await client.applyNoteUpdate(vaultID: vaultID, noteID: "hello", update: Data([0x00]))
        }
        #expect(captured?.isApplyDiffConflict == true)
    }

    @Test("isApplyDiffConflict false for non-409 .server, non-server cases")
    func isApplyDiffConflictPredicate() {
        // Wrong status — same code, different HTTP code.
        let wrongStatus: LumiAPIError = .server(status: 400, code: "conflict", detail: nil)
        #expect(!wrongStatus.isApplyDiffConflict)

        // Right status, wrong code (e.g. constraint conflict on another endpoint).
        let wrongCode: LumiAPIError = .server(status: 409, code: "duplicate", detail: nil)
        #expect(!wrongCode.isApplyDiffConflict)

        // The exact shape.
        let match: LumiAPIError = .server(status: 409, code: "conflict", detail: nil)
        #expect(match.isApplyDiffConflict)

        // Other error families are never strict-conflicts.
        #expect(!LumiAPIError.unauthorized.isApplyDiffConflict)
        #expect(!LumiAPIError.network(message: "offline").isApplyDiffConflict)
        #expect(!LumiAPIError.decoding(message: "bad").isApplyDiffConflict)
        #expect(!LumiAPIError.invalidResponse(status: 500).isApplyDiffConflict)
    }

    @Test("RemoteVaultsStore.bumpNoteUpdatedAt mutates updated_at on the cached row")
    @MainActor
    func storeBumpUpdatedAt() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body: String
            let path = request.url?.path ?? ""
            if path.hasSuffix("/notes") {
                body = """
                {"notes":[
                  {"id":"x","vault_id":"\(vaultID.uuidString)","path":"x.md","title":"X","created_at":"2026-05-01T10:00:00Z","updated_at":"2026-05-01T10:00:00Z"}
                ],"limit":100,"offset":0}
                """
            } else if path.hasSuffix("/members") {
                body = #"{"members":[]}"#
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vaultID)
        let originalUpdated = store.notes[0].updatedAt
        // Sleep enough that Date() > originalUpdated is observable.
        try await Task.sleep(nanoseconds: 5_000_000)
        store.bumpNoteUpdatedAt(noteID: "x", path: "x.md")
        guard let bumped = store.notes.first?.updatedAt,
              let original = originalUpdated else {
            Issue.record("expected updated_at to exist before and after bump")
            return
        }
        #expect(bumped > original)
        // Other fields preserved.
        #expect(store.notes[0].title == "X")
        #expect(store.notes[0].path == "x.md")
        // Bumping a missing id is a no-op.
        store.bumpNoteUpdatedAt(noteID: "nope", path: "n/a")
        #expect(store.notes.count == 1)
    }

    @Test("RemoteVaultsStore.deleteNote drops row and clears openNoteSnapshot if it was open")
    @MainActor
    func storeDeleteNote() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "DELETE" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body: String
            if path.hasSuffix("/snapshot") {
                body = """
                {"id":"target","path":"target.md","text":"open body","vector_clock":"YWFhYQ=="}
                """
            } else if path.hasSuffix("/notes") {
                body = """
                {"notes":[
                  {"id":"target","vault_id":"\(vaultID.uuidString)","path":"target.md","title":"T","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-19T10:00:00Z"},
                  {"id":"other","vault_id":"\(vaultID.uuidString)","path":"other.md","title":"O","created_at":"2026-05-19T10:00:00Z","updated_at":"2026-05-19T10:00:00Z"}
                ],"limit":100,"offset":0}
                """
            } else if path.hasSuffix("/members") {
                body = #"{"members":[]}"#
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vaultID)
        await store.loadOpenNote(vaultID: vaultID, noteID: "target")
        #expect(store.openNoteSnapshot?.id == "target")

        try await store.deleteNote(noteID: "target")
        #expect(store.notes.count == 1)
        #expect(store.notes[0].id == "other")
        // Deleted the open note → store must drop openNoteSnapshot so the
        // UI's "open" route doesn't render a dangling reference.
        #expect(store.openNoteSnapshot == nil)

        // Deleting a row that ISN'T the open note must NOT touch open state.
        // Re-prime openNoteSnapshot (mock still serves /target/snapshot).
        await store.loadOpenNote(vaultID: vaultID, noteID: "target")
        #expect(store.openNoteSnapshot?.id == "target")
        try await store.deleteNote(noteID: "other")
        #expect(!store.notes.contains(where: { $0.id == "other" }))
        // Open snapshot survives an unrelated delete.
        #expect(store.openNoteSnapshot?.id == "target")
    }

    @Test("RemoteVaultsStore.selectVault swallows 403 on notes endpoint")
    @MainActor
    func storeSelectVaultSwallowsNotesForbidden() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let userID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3302")!
        let roleID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3303")!
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/notes") {
                let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                let data = #"{"error":"forbidden","detail":"note.read required"}"#.data(using: .utf8)!
                return (response, data)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body: String
            if path.hasSuffix("/members") {
                body = """
                {"members":[{"vault_id":"\(vaultID.uuidString)","user_id":"\(userID.uuidString)","username":"bob","display_name":"Bob","role_id":"\(roleID.uuidString)","role_name":"Viewer","capabilities":[],"is_seed_role":true,"joined_at":"2026-05-13T10:00:00Z"}]}
                """
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vaultID)
        #expect(store.notes.isEmpty)
        #expect(store.notesHasMore == false)
        // Forbidden on a single section must not poison lastError.
        #expect(store.lastError == nil)
    }

    // MARK: - Wave 3 — REST snapshot never builds a replica

    @Test("loadOpenNote only fetches the preview snapshot (with state); no session, no replica")
    @MainActor
    func loadOpenNoteIsPreviewOnly() async {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"{"id":"hello","path":"hello.md","text":"initial body","vector_clock":"AAAA","state":"AAA="}"#.data(using: .utf8)!
            return (response, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.loadOpenNote(vaultID: vaultID, noteID: "hello")
        #expect(store.openNoteSnapshot?.text == "initial body")
        #expect(store.openNoteSnapshot?.stateData == Data([0, 0]))
        #expect(store.openSession == nil)
        #expect(store.openNotePhase == .closed)
        store.closeOpenNote()
        #expect(store.openNoteSnapshot == nil)
    }

    /// Owner report 2026-12-01 ("quando troca de página ele não troca de
    /// primeira"): A's slow snapshot landing after B opened must not
    /// replace B's (the reader showed A; "Load file contents" offered A's
    /// body for B).
    @Test("loadOpenNote: only the latest call lands (a slower, older fetch is dropped)")
    @MainActor
    func loadOpenNoteLatestWins() async {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        GatedSnapshotProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GatedSnapshotProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)

        func waitHeld(_ n: Int) async {
            for _ in 0..<500 where GatedSnapshotProtocol.heldCount() < n { try? await Task.sleep(nanoseconds: 2_000_000) }
        }

        let slow = Task { @MainActor in await store.loadOpenNote(vaultID: vaultID, noteID: "slow") }
        await waitHeld(1)
        #expect(GatedSnapshotProtocol.heldCount() == 1)
        await store.loadOpenNote(vaultID: vaultID, noteID: "fast")
        #expect(store.openNoteSnapshot?.id == "fast")
        GatedSnapshotProtocol.releaseHeld()
        await slow.value
        #expect(store.openNoteSnapshot?.id == "fast")
        #expect(store.openNoteSnapshot?.text == "body of fast")
        #expect(store.openNoteIsLoading == false)

        // A fetch for a note that was closed meanwhile lands nowhere.
        let late = Task { @MainActor in await store.loadOpenNote(vaultID: vaultID, noteID: "slow") }
        await waitHeld(1)
        store.closeOpenNote()
        GatedSnapshotProtocol.releaseHeld()
        await late.value
        #expect(store.openNoteSnapshot == nil)
    }

    @Test("createWSTicket POSTs to …/ws-ticket and decodes {ticket, expires_at}")
    func createWSTicket() async throws {
        let seen = LockedBox<String?>(nil)
        MockURLProtocol.setHandler { request in
            seen.set("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"ticket":"tk-9","expires_at":"2026-11-22T10:00:30Z"}"#.utf8))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let t = try await client.createWSTicket(vaultID: UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!, noteID: "n 1")
        #expect(t.ticket == "tk-9")
        #expect(seen.get() == "POST /api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/notes/n 1/ws-ticket")
    }

    // MARK: - Ownership + share-a-copy (SPEC-V3)

    @Test("RemoteVault decodes owner_user_id + copied_from")
    func vaultDecodesOwnershipFields() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let ownerID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3302")!
        let sourceID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3305")!
        MockURLProtocol.setHandler { request in
            let body = """
            {"id":"\(vaultID.uuidString)","slug":"work-copy","name":"Work (copy)",
             "created_by":"\(ownerID.uuidString)","created_at":"2026-07-01T10:00:00Z",
             "owner_user_id":"\(ownerID.uuidString)",
             "copied_from":{"vault_id":"\(sourceID.uuidString)","slug":"work",
                            "copied_by":"\(ownerID.uuidString)","copied_at":"2026-07-01T10:00:00Z"}}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let vault = try await client.vaultDetail(id: vaultID)
        #expect(vault.ownerUserID == ownerID)
        #expect(vault.copiedFrom?.vaultID == sourceID)
        #expect(vault.copiedFrom?.slug == "work")
        #expect(vault.copiedFrom?.copiedBy == ownerID)
        #expect(vault.copiedFrom?.copiedAt != nil)
    }

    @Test("RemoteVault decodes without owner_user_id / copied_from (pre-v3 servers)")
    func vaultDecodesWithoutOwnershipFields() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let body = """
            {"id":"\(vaultID.uuidString)","slug":"work","name":"Work",
             "created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-05-13T10:00:00Z"}
            """.data(using: .utf8)!
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let vault = try await client.vaultDetail(id: vaultID)
        #expect(vault.ownerUserID == nil)
        #expect(vault.copiedFrom == nil)
        #expect(vault.name == "Work")
    }

    @Test("transferOwnership POSTs user_id and decodes the updated vault")
    func transferOwnershipRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let newOwnerID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3305")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/transfer-ownership")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok")
            // Body arrives on .httpBodyStream under URLProtocol.
            var sentBody = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    sentBody.append(buffer, count: n)
                }
                stream.close()
            }
            let json = String(data: sentBody, encoding: .utf8) ?? ""
            #expect(json.contains("\"user_id\""))
            #expect(json.contains("3f2504e0-4f89-11d3-9a0c-0305e82c3305"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"id":"\(vaultID.uuidString)","slug":"work","name":"Work",
             "created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-05-13T10:00:00Z",
             "owner_user_id":"\(newOwnerID.uuidString)"}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let updated = try await client.transferOwnership(vaultID: vaultID, newOwnerUserID: newOwnerID)
        #expect(updated.ownerUserID == newOwnerID)
        #expect(updated.slug == "work")
    }

    @Test("transferOwnership as non-owner surfaces .server forbidden")
    func transferOwnershipForbidden() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            return (response, #"{"error":"forbidden","detail":"only the owner can transfer ownership"}"#.data(using: .utf8)!)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let thrown = await catchAPIError {
            _ = try await client.transferOwnership(vaultID: vaultID, newOwnerUserID: UUID())
        }
        if case let .server(status, code, _) = thrown {
            #expect(status == 403)
            #expect(code == "forbidden")
        } else {
            Issue.record("expected .server forbidden, got \(String(describing: thrown))")
        }
    }

    @Test("transferOwnership to non-member surfaces .server validation")
    func transferOwnershipNonMember() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (response, #"{"error":"validation_failed","detail":"target user is not a member of this vault"}"#.data(using: .utf8)!)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let thrown = await catchAPIError {
            _ = try await client.transferOwnership(vaultID: vaultID, newOwnerUserID: UUID())
        }
        if case let .server(status, code, detail) = thrown {
            #expect(status == 400)
            #expect(code == "validation_failed")
            #expect(detail == "target user is not a member of this vault")
        } else {
            Issue.record("expected .server validation_failed, got \(String(describing: thrown))")
        }
    }

    @Test("copyVault POSTs recipient_username and decodes the fork with copied_from")
    func copyVaultRoundtrip() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let recipientID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3305")!
        let forkID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3306")!
        MockURLProtocol.setHandler { request in
            #expect(request.url?.path == "/api/vaults/3f2504e0-4f89-11d3-9a0c-0305e82c3301/copies")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "X-Lumi-Token") == "tok")
            var sentBody = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    sentBody.append(buffer, count: n)
                }
                stream.close()
            }
            let json = String(data: sentBody, encoding: .utf8) ?? ""
            #expect(json.contains("\"recipient_username\""))
            #expect(json.contains("\"bob\""))
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let body = """
            {"id":"\(forkID.uuidString)","slug":"work-copy","name":"Work (copy)",
             "created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-07-02T10:00:00Z",
             "owner_user_id":"\(recipientID.uuidString)",
             "copied_from":{"vault_id":"\(vaultID.uuidString)","slug":"work",
                            "copied_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302",
                            "copied_at":"2026-07-02T10:00:00Z"}}
            """.data(using: .utf8)!
            return (response, body)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let fork = try await client.copyVault(vaultID: vaultID, recipientUsername: "bob")
        #expect(fork.id == forkID)
        #expect(fork.slug == "work-copy")
        #expect(fork.ownerUserID == recipientID)
        #expect(fork.copiedFrom?.vaultID == vaultID)
        #expect(fork.copiedFrom?.slug == "work")
    }

    @Test("copyVault unknown recipient maps to isRecipientNotFound")
    func copyVaultRecipientNotFound() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (response, #"{"error":"recipient_not_found"}"#.data(using: .utf8)!)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let thrown = await catchAPIError {
            _ = try await client.copyVault(vaultID: vaultID, recipientUsername: "ghost")
        }
        #expect(thrown?.isRecipientNotFound == true)
        if case let .server(status, code, _) = thrown {
            #expect(status == 400)
            #expect(code == "recipient_not_found")
        } else {
            Issue.record("expected .server recipient_not_found, got \(String(describing: thrown))")
        }
    }

    @Test("owner_protected 409 maps to isOwnerProtected and folds message into detail")
    func ownerProtectedMapping() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            // The SPEC-V3 envelope uses `message`, not `detail` — the
            // client must fold it into the error's detail slot so UIs
            // get a readable string without knowing about the variant.
            let response = HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
            return (response, #"{"error":"owner_protected","message":"the vault owner cannot be removed"}"#.data(using: .utf8)!)
        }
        let client = makeClient()
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let thrown = await catchAPIError {
            _ = try await client.transferOwnership(vaultID: vaultID, newOwnerUserID: UUID())
        }
        #expect(thrown?.isOwnerProtected == true)
        if case let .server(status, code, detail) = thrown {
            #expect(status == 409)
            #expect(code == "owner_protected")
            #expect(detail == "the vault owner cannot be removed")
        } else {
            Issue.record("expected .server owner_protected, got \(String(describing: thrown))")
        }
    }

    @Test("isRecipientNotFound / isOwnerProtected false for other errors")
    func ownershipErrorAccessorsNegative() {
        #expect(LumiAPIError.server(status: 404, code: "not_found", detail: nil).isRecipientNotFound == false)
        #expect(LumiAPIError.server(status: 400, code: "validation_failed", detail: nil).isRecipientNotFound == false)
        #expect(LumiAPIError.server(status: 409, code: "conflict", detail: nil).isOwnerProtected == false)
        #expect(LumiAPIError.server(status: 403, code: "owner_protected", detail: nil).isOwnerProtected == false)
        #expect(LumiAPIError.unauthorized.isOwnerProtected == false)
        #expect(LumiAPIError.network(message: "x").isRecipientNotFound == false)
    }

    @Test("RemoteVaultsStore.transferOwnership updates the cached row + selectedVaultOwner")
    @MainActor
    func storeTransferOwnership() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let aliceID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3302")!
        let bobID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3305")!
        let roleID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3303")!
        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let path = request.url?.path ?? ""
            let body: String
            if path.hasSuffix("/transfer-ownership") {
                body = """
                {"id":"\(vaultID.uuidString)","slug":"work","name":"Work","created_by":"\(aliceID.uuidString)","created_at":"2026-05-13T10:00:00Z","owner_user_id":"\(bobID.uuidString)"}
                """
            } else if path == "/api/vaults" {
                body = """
                {"vaults":[{"id":"\(vaultID.uuidString)","slug":"work","name":"Work","created_by":"\(aliceID.uuidString)","created_at":"2026-05-13T10:00:00Z","owner_user_id":"\(aliceID.uuidString)"}]}
                """
            } else if path.hasSuffix("/members") {
                body = """
                {"members":[
                  {"vault_id":"\(vaultID.uuidString)","user_id":"\(aliceID.uuidString)","username":"alice","display_name":"Alice","role_id":"\(roleID.uuidString)","role_name":"Admin","capabilities":["*"],"is_seed_role":true,"joined_at":"2026-05-13T10:00:00Z"},
                  {"vault_id":"\(vaultID.uuidString)","user_id":"\(bobID.uuidString)","username":"bob","display_name":"Bob","role_id":"\(roleID.uuidString)","role_name":"Admin","capabilities":["*"],"is_seed_role":true,"joined_at":"2026-05-14T10:00:00Z"}
                ]}
                """
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else if path.hasSuffix("/notes") {
                body = #"{"notes":[],"limit":100,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.refresh()
        await store.selectVault(vaultID)
        #expect(store.selectedVault?.ownerUserID == aliceID)
        #expect(store.selectedVaultOwner?.username == "alice")

        let updated = try await store.transferOwnership(newOwnerUserID: bobID)
        #expect(updated.ownerUserID == bobID)
        // Cached row replaced in place → derived owner flips too.
        #expect(store.vaults.first?.ownerUserID == bobID)
        #expect(store.selectedVaultOwner?.username == "bob")
    }

    @Test("RemoteVaultsStore.sendCopy returns the fork without touching the vaults cache")
    @MainActor
    func storeSendCopy() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        let forkID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3306")!
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/copies") {
                let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
                let body = """
                {"id":"\(forkID.uuidString)","slug":"work-copy","name":"Work (copy)","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-07-02T10:00:00Z","owner_user_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3305","copied_from":{"vault_id":"\(vaultID.uuidString)","slug":"work","copied_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","copied_at":"2026-07-02T10:00:00Z"}}
                """.data(using: .utf8)!
                return (response, body)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body: String
            if path == "/api/vaults" {
                body = """
                {"vaults":[{"id":"\(vaultID.uuidString)","slug":"work","name":"Work","created_by":"3F2504E0-4F89-11D3-9A0C-0305E82C3302","created_at":"2026-05-13T10:00:00Z"}]}
                """
            } else if path.hasSuffix("/members") {
                body = #"{"members":[]}"#
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else if path.hasSuffix("/notes") {
                body = #"{"notes":[],"limit":100,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.refresh()
        await store.selectVault(vaultID)
        #expect(store.vaults.count == 1)

        let fork = try await store.sendCopy(recipientUsername: "bob")
        #expect(fork.id == forkID)
        #expect(fork.copiedFrom?.slug == "work")
        // The fork belongs to the recipient — our own vault list must not
        // grow (we're not a member of the copy).
        #expect(store.vaults.count == 1)
        #expect(store.vaults.first?.id == vaultID)
    }

    @Test("RemoteVaultsStore ownership actions require a selected vault")
    @MainActor
    func storeOwnershipActionsRequireSelection() async {
        let store = RemoteVaultsStore(client: LumiAPIClient())
        var transferThrown: LumiAPIError?
        do {
            _ = try await store.transferOwnership(newOwnerUserID: UUID())
        } catch {
            transferThrown = error
        }
        #expect(transferThrown == .network(message: "nenhum livro escolhido"))
        var copyThrown: LumiAPIError?
        do {
            _ = try await store.sendCopy(recipientUsername: "bob")
        } catch {
            copyThrown = error
        }
        #expect(copyThrown == .network(message: "nenhum livro escolhido"))
    }

    @Test("RemoteVaultsStore.transferOwnership rethrows owner_protected with readable detail")
    @MainActor
    func storeTransferOwnershipOwnerProtected() async throws {
        let vaultID = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/transfer-ownership") {
                let response = HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
                return (response, #"{"error":"owner_protected","message":"owner grant is protected"}"#.data(using: .utf8)!)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body: String
            if path.hasSuffix("/members") {
                body = #"{"members":[]}"#
            } else if path.hasSuffix("/roles") {
                body = #"{"roles":[]}"#
            } else if path.hasSuffix("/invites") {
                body = #"{"invites":[]}"#
            } else if path.hasSuffix("/audit") {
                body = #"{"entries":[],"limit":50,"offset":0}"#
            } else if path.hasSuffix("/notes") {
                body = #"{"notes":[],"limit":100,"offset":0}"#
            } else {
                body = "{}"
            }
            return (response, body.data(using: .utf8)!)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = LumiAPIClient(session: URLSession(configuration: config))
        await client.setBaseURL(baseURL)
        await client.setToken("tok")
        let store = RemoteVaultsStore(client: client)
        await store.selectVault(vaultID)

        var thrown: LumiAPIError?
        do {
            _ = try await store.transferOwnership(newOwnerUserID: UUID())
        } catch {
            thrown = error
        }
        #expect(thrown?.isOwnerProtected == true)
        if case let .server(_, _, detail) = thrown {
            #expect(detail == "owner grant is protected")
        } else {
            Issue.record("expected .server owner_protected, got \(String(describing: thrown))")
        }
    }
}


/// Lock-protected box shared between the URL-loading thread and a test.
/// Snapshot responses without blocking the loading thread: requests for
/// note `slow` are held until `releaseHeld()`; any other note answers at
/// once (`loadOpenNoteLatestWins`).
final class GatedSnapshotProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var held: [GatedSnapshotProtocol] = []

    static func reset() { lock.lock(); held = []; lock.unlock() }
    static func heldCount() -> Int { lock.lock(); defer { lock.unlock() }; return held.count }
    static func releaseHeld() {
        lock.lock()
        let all = held
        held = []
        lock.unlock()
        for p in all { p.respond() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var noteID: String { (request.url?.path ?? "").contains("/notes/slow/") ? "slow" : "fast" }

    override func startLoading() {
        if noteID == "slow" {
            Self.lock.lock()
            Self.held.append(self)
            Self.lock.unlock()
            return
        }
        respond()
    }

    private func respond() {
        let id = noteID
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"\#(id)","path":"\#(id).md","text":"body of \#(id)","vector_clock":"AAAA"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
}
