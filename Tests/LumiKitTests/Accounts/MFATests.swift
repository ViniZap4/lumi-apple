import Foundation
import Testing
@testable import LumiKit

private func bodyOf(_ req: URLRequest) -> String {
    if let d = req.httpBody { return String(decoding: d, as: UTF8.self) }
    guard let stream = req.httpBodyStream else { return "" }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let n = stream.read(&buf, maxLength: buf.count)
        if n <= 0 { break }
        data.append(buf, count: n)
    }
    return String(decoding: data, as: UTF8.self)
}

private func host(_ p: String) -> String { "\(p)-\(UUID().uuidString.prefix(8).lowercased()).test" }

@Suite("Enterprise E8 apple: MFA settings, step-up with a factor, SSO with a lumi factor")
struct MFATests {
    @Test("seed in groups of 4, only otpauth://totp links, codes are 6 digits, known methods only")
    func helpers() {
        #expect(MFA.groupSecret("JBSWY3DPEHPK3PXPAB") == "JBSW Y3DP EHPK 3PXP AB")
        #expect(MFA.groupSecret(" ab cd ") == "abcd")
        #expect(MFA.safeOtpauth("otpauth://totp/lumi:ana?secret=X") != nil)
        #expect(MFA.safeOtpauth("otpauth://hotp/lumi:ana") == nil)
        #expect(MFA.safeOtpauth("javascript:alert(1)") == nil)
        #expect(MFA.cleanCode("12 34-5678") == "123456")
        #expect(MFA.cleanCode("١٢٣abc") == "")
        #expect(MFA.methods(["recovery", "sms", "TOTP"]) == ["recovery", "totp"])
        #expect(MFA.methods(["webauthn"]) == ["totp"])
    }

    @Test("SSO callback: #sso_mfa with methods (either order); a third parameter or a mixed pair is refused")
    func ssoMFACallback() {
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_mfa=lmf_abc&sso_methods=totp,recovery")!)
            == .mfa(token: "lmf_abc", methods: ["totp", "recovery"]))
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_methods=totp&sso_mfa=lmf_x")!) == .mfa(token: "lmf_x", methods: ["totp"]))
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_mfa=lmf_x")!) == .mfa(token: "lmf_x", methods: ["totp"]))
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_mfa=&sso_methods=totp")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_mfa=a&sso_mfa=b")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso=a&sso_methods=totp")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso#sso_mfa=a&sso_methods=totp&x=1")!) == nil)
        #expect(SSO.parseCallback(URL(string: "lumi://sso?sso_mfa=a&sso_methods=totp")!) == nil)
    }

    @Test("status decodes factors and policy; a server without MFA routes (404) hides the section")
    func status() async throws {
        let h = host("mfa-st")
        HostRoutedURLProtocol.route(host: h) { _ in
            (200, Data(#"{"factors":[{"id":"f1","kind":"totp","name":"","created_at":"2026-12-14T00:00:00Z","last_used_at":null}],"recovery_remaining":9,"required":true,"policy":"required","enrolment_available":true}"#.utf8))
        }
        let c = LumiAPIClient(baseURL: URL(string: "https://\(h)")!, token: "t", session: HostRoutedURLProtocol.session)
        let s = try #require(try await c.mfaStatus())
        #expect(s.hasFactor && s.required && s.recoveryRemaining == 9 && s.enrolmentAvailable && !s.isEnrolmentOnly)
        let none = host("mfa-404")
        HostRoutedURLProtocol.route(host: none) { _ in (404, Data(#"{"error":"not_found"}"#.utf8)) }
        let old = LumiAPIClient(baseURL: URL(string: "https://\(none)")!, token: "t", session: HostRoutedURLProtocol.session)
        #expect(try await old.mfaStatus() == nil)
    }

    @Test("enrol: begin → confirm with 6 digits → recovery codes once")
    func enrol() async throws {
        let h = host("mfa-en")
        final class Box: @unchecked Sendable { var confirmBody = "" }
        let box = Box()
        HostRoutedURLProtocol.route(host: h) { req in
            switch (req.httpMethod, req.url?.path) {
            case ("POST", "/api/auth/mfa/totp"):
                return (201, Data(#"{"id":"f-1","secret":"JBSWY3DPEHPK3PXP","otpauth_uri":"otpauth://totp/lumi:ana?secret=JBSWY3DPEHPK3PXP"}"#.utf8))
            case ("POST", "/api/auth/mfa/totp/f-1/confirm"):
                box.confirmBody = bodyOf(req)
                return (200, Data(#"{"id":"f-1","recovery_codes":["aaaa-bbbb","cccc-dddd"]}"#.utf8))
            default:
                return (404, Data())
            }
        }
        let c = LumiAPIClient(baseURL: URL(string: "https://\(h)")!, token: "t", session: HostRoutedURLProtocol.session)
        let e = try await c.beginTOTP()
        #expect(MFA.groupSecret(e.secret) == "JBSW Y3DP EHPK 3PXP")
        #expect(MFA.safeOtpauth(e.otpauthURI) != nil)
        let codes = try await c.confirmTOTP(id: e.id, code: "123 456")
        #expect(codes == ["aaaa-bbbb", "cccc-dddd"])
        #expect(box.confirmBody.contains(#""code":"123456""#))
    }

    @Test("regenerate and remove: 428 → password + code step-up → one retry; wrong codes stay coded and off the observer")
    func stepUpWithFactor() async throws {
        let h = host("mfa-su")
        final class Box: @unchecked Sendable { var stepped = false; var bodies: [String] = []; var deletes = 0 }
        let box = Box()
        HostRoutedURLProtocol.route(host: h) { req in
            let path = req.url?.path ?? ""
            if path == "/api/auth/step-up" {
                let b = bodyOf(req)
                box.bodies.append(b)
                guard b.contains(#""password":"right""#) else { return (401, Data(#"{"error":"invalid_credentials"}"#.utf8)) }
                guard b.contains(#""code""#) else { return (401, Data(#"{"error":"mfa_required","methods":["totp"]}"#.utf8)) }
                guard b.contains(#""code":"654321""#), b.contains(#""method":"totp""#) else {
                    return (401, Data(#"{"error":"invalid_code"}"#.utf8))
                }
                box.stepped = true
                return (200, Data(#"{"expires_at":"2026-12-15T03:00:00Z"}"#.utf8))
            }
            guard box.stepped else { return (428, Data(#"{"error":"step_up_required"}"#.utf8)) }
            if path == "/api/auth/mfa/recovery-codes" { return (200, Data(#"{"recovery_codes":["n1","n2"]}"#.utf8)) }
            if req.httpMethod == "DELETE", path == "/api/auth/mfa/factors/f-1" { box.deletes += 1; return (204, Data()) }
            return (404, Data())
        }
        final class Seen: @unchecked Sendable { var failures: [LumiAPIError] = [] }
        let seen = Seen()
        let c = LumiAPIClient(baseURL: URL(string: "https://\(h)")!, token: "t", session: HostRoutedURLProtocol.session,
                              outcomeObserver: { if case .failure(let e) = $0 { seen.failures.append(e) } })
        let regen: () async throws(LumiAPIError) -> [String] = { try await c.regenerateRecoveryCodes() }

        // Wrong code: a coded 401, never `.unauthorized` on the observer.
        do {
            _ = try await StepUpGate.run(client: c, ask: { MFA.StepUpCredentials(password: "right", method: "totp", code: "000000") }, regen)
            Issue.record("expected invalid_code")
        } catch {
            #expect(error == .server(status: 401, code: "invalid_code", detail: nil))
        }
        // Password alone on an account with a factor: mfa_required.
        do {
            _ = try await StepUpGate.run(client: c, ask: { MFA.StepUpCredentials(password: "right") }, regen)
            Issue.record("expected mfa_required")
        } catch {
            #expect(error == .server(status: 401, code: "mfa_required", detail: nil))
        }
        #expect(!seen.failures.contains(.unauthorized))
        // Cancelled: the 428 comes back.
        do {
            _ = try await StepUpGate.run(client: c, ask: { nil }, regen)
            Issue.record("expected 428")
        } catch {
            #expect(error.isStepUpRequired)
        }
        let fresh = try await StepUpGate.run(client: c, ask: { MFA.StepUpCredentials(password: "right", method: "totp", code: "654 321") }, regen)
        #expect(fresh == ["n1", "n2"])
        try await c.removeMFAFactor(id: "f-1")
        #expect(box.deletes == 1)
        #expect(MFA.message(.server(status: 401, code: "invalid_code", detail: nil)) == "Código incorreto.")
    }

    @Test("SSO with a lumi factor: POST /api/auth/sso/mfa {mfa_token, method, code} → handoff; wrong code stays coded")
    func ssoMFA() async throws {
        let h = host("sso-mfa")
        final class Box: @unchecked Sendable { var body = ""; var token: String? }
        let box = Box()
        HostRoutedURLProtocol.route(host: h) { req in
            guard req.url?.path == "/api/auth/sso/mfa" else { return (404, Data()) }
            box.body = bodyOf(req)
            box.token = req.value(forHTTPHeaderField: "X-Lumi-Token")
            if box.body.contains(#""code":"111111""#) { return (200, Data(#"{"sso":"handoff-1"}"#.utf8)) }
            return (401, Data(#"{"error":"invalid_code"}"#.utf8))
        }
        let c = LumiAPIClient(baseURL: URL(string: "https://\(h)")!, token: nil, session: HostRoutedURLProtocol.session)
        #expect(try await c.ssoMFA(token: "lmf_t", method: "totp", code: "111 111") == "handoff-1")
        #expect(box.body.contains(#""mfa_token":"lmf_t""#) && box.body.contains(#""method":"totp""#))
        #expect(box.token == nil)
        do {
            _ = try await c.ssoMFA(token: "lmf_t", method: "totp", code: "222222")
            Issue.record("expected invalid_code")
        } catch {
            #expect(error == .server(status: 401, code: "invalid_code", detail: nil))
        }
    }

    @Test("the prompt: submit needs a password and 6 digits; cancel answers nil and wipes the fields")
    @MainActor
    func prompt() async {
        let p = SecondFactorPrompt()
        async let answer = p.ask(.stepUp, methods: ["totp", "recovery"], needsCode: true)
        while !p.isAsking { await Task.yield() }
        #expect(p.methods == ["totp", "recovery"])
        p.code = "12345"
        #expect(!p.canSubmit)
        p.password = "pw"
        #expect(!p.canSubmit)
        p.code = "123 456"
        #expect(p.canSubmit)
        p.submit()
        let creds = await answer
        #expect(creds == MFA.StepUpCredentials(password: "pw", method: "totp", code: "123456"))
        #expect(p.password.isEmpty && p.code.isEmpty && !p.isAsking)

        async let second = p.ask(.code, methods: ["totp"])
        while !p.isAsking { await Task.yield() }
        p.code = "999999"
        p.cancel()
        #expect(await second == nil)
        #expect(p.code.isEmpty)
    }

    @Test("password sign-in with MFA: 401 mfa_required → code prompt → retry on a wrong code → session stored; restricted flagged")
    @MainActor
    func passwordLoginMFA() async throws {
        let h = host("login-mfa")
        final class Box: @unchecked Sendable { var verifyBodies: [String] = [] }
        let box = Box()
        HostRoutedURLProtocol.route(host: h) { req in
            let b = bodyOf(req)
            switch req.url?.path {
            case "/api/auth/login":
                if b.contains("wrongpw") { return (401, Data(#"{"error":"invalid_credentials"}"#.utf8)) }
                return (401, Data(#"{"error":"mfa_required","mfa_token":"lmf_1","methods":["totp","recovery"],"expires_at":"2026-12-15T03:05:00Z"}"#.utf8))
            case "/api/auth/mfa/verify":
                box.verifyBodies.append(b)
                if b.contains(#""code":"222222""#) {
                    return (200, Data(#"{"token":"sess-1","expires_at":"2027-01-14T00:00:00Z","user":{"id":"u1","username":"ana","display_name":"Ana"},"restricted":"mfa_enrolment"}"#.utf8))
                }
                if b.contains(#""code":"999999""#) { return (401, Data(#"{"error":"invalid_mfa_token"}"#.utf8)) }
                return (401, Data(#"{"error":"invalid_code"}"#.utf8))
            default:
                return (404, Data())
            }
        }
        let tokens = InMemoryTokenStore()
        let store = AccountsStore(fileURL: tempAccountsURL(), defaults: freshDefaults(), tokens: tokens, urlSession: HostRoutedURLProtocol.session)
        final class Asked: @unchecked Sendable { var calls: [(methods: [String], error: String?)] = []; var answers = ["111111", "222 222"] }
        let asked = Asked()
        let r = try await store.signIn(serverURL: "https://\(h)", username: "ana", password: "pw", askCode: { methods, err in
            asked.calls.append((methods, err))
            return MFA.StepUpCredentials(password: "", method: "totp", code: asked.answers.removeFirst())
        })
        #expect(r.account.username == "ana" && r.restricted)
        #expect(tokens.token(account: "https://\(h)#ana") == "sess-1")
        #expect(asked.calls.count == 2)
        #expect(asked.calls[0].methods == ["totp", "recovery"] && asked.calls[0].error == nil)
        #expect(asked.calls[1].error == "Código incorreto.")
        #expect(box.verifyBodies.last?.contains(#""mfa_token":"lmf_1""#) == true)
        #expect(box.verifyBodies.last?.contains(#""client":"apple""#) == true)

        // An expired or used token: back to the password.
        do {
            _ = try await store.signIn(serverURL: "https://\(h)", username: "ana", password: "pw", askCode: { _, _ in
                MFA.StepUpCredentials(password: "", method: "totp", code: "999999")
            })
            Issue.record("expected invalid_mfa_token")
        } catch {
            #expect(error == .server(status: 401, code: "invalid_mfa_token", detail: nil))
            #expect(MFA.message(error) == "A entrada expirou: comece de novo.")
        }
        // Cancelled prompt.
        do {
            _ = try await store.signIn(serverURL: "https://\(h)", username: "ana", password: "pw", askCode: { _, _ in nil })
            Issue.record("expected mfa_cancelled")
        } catch {
            #expect(error == .server(status: 401, code: "mfa_cancelled", detail: nil))
        }
        // A wrong password stays invalid credentials and never asks.
        do {
            _ = try await store.signIn(serverURL: "https://\(h)", username: "ana", password: "wrongpw", askCode: { _, _ in
                Issue.record("must not ask"); return nil
            })
            Issue.record("expected unauthorized")
        } catch {
            #expect(error == .unauthorized)
        }
    }

    @Test("a plain session decodes without restricted; the field round-trips absent")
    func sessionRestrictedField() throws {
        let plain = try JSONDecoder().decode(SessionResponse.self, from: Data(#"{"token":"t","user":{"id":"u","username":"a","display_name":"A"}}"#.utf8))
        #expect(plain.restricted == nil)
        let r = try JSONDecoder().decode(SessionResponse.self, from: Data(#"{"token":"t","user":{"id":"u","username":"a","display_name":"A"},"restricted":"mfa_enrolment"}"#.utf8))
        #expect(r.restricted == "mfa_enrolment")
    }
}
