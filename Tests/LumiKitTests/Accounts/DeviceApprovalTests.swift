import Foundation
import Testing
@testable import LumiKit

// LUMI-343: approving a TUI device sign-in from the Mac (SPEC-ENTERPRISE
// §11.2, §11.7). Security-critical: the link never adds accounts and the
// model never approves without an explicit approve().

@Suite("Device approval: user code")
struct DeviceUserCodeTests {
    @Test("normalises case, dashes and spaces")
    func normalises() {
        #expect(DeviceUserCode.normalize("BCDF-GHJK") == "BCDFGHJK")
        #expect(DeviceUserCode.normalize("bcdf-ghjk") == "BCDFGHJK")
        #expect(DeviceUserCode.normalize(" bc df gh jk ") == "BCDFGHJK")
        #expect(DeviceUserCode.normalize("ZXWV-TSRQ") == "ZXWVTSRQ")
        #expect(DeviceUserCode.display("BCDFGHJK") == "BCDF-GHJK")
    }

    @Test("refuses anything outside the alphabet or length", arguments: [
        "", "BCDF-GHJ", "BCDF-GHJKL", "ABCD-FGHJ", "BCDF-GHJ1", "BCDF_GHJK", "BCDF\tGHJK", "BCDF\nGHJK",
        "BCDF-GHJY", "BCDF-GHJÉ", "ßCDF-GHJK", "BCDF%GHJK", "ＢCDF-GHJK", "BCDF-GHJK'", "BCDF-GHJK;--",
        String(repeating: "B", count: 100),
    ])
    func refuses(_ raw: String) {
        #expect(DeviceUserCode.normalize(raw) == nil)
    }

    @Test("typing formats and drops what is not in the alphabet")
    func formatsInput() {
        #expect(DeviceUserCode.formatInput("bcdf") == "BCDF")
        #expect(DeviceUserCode.formatInput("bcdfg") == "BCDF-G")
        #expect(DeviceUserCode.formatInput("bcdf-ghjk-xyz") == "BCDF-GHJK")
        #expect(DeviceUserCode.formatInput("a1é bc") == "BC")
    }
}

@Suite("Device approval: lumi://device links")
struct DeviceApprovalLinkTests {
    static let ana = AccountKey(serverURL: "https://notes.example.com", username: "ana")
    static let bia = AccountKey(serverURL: "https://other.example.org", username: "bia")

    private func parse(_ s: String) -> Result<DeviceApprovalLink.Request, DeviceApprovalLink.Failure> {
        guard let url = URL(string: s) else { return .failure(.malformed("url")) }
        do { return .success(try DeviceApprovalLink.parse(url)) } catch { return .failure(error) }
    }

    @Test("good links parse to the normalised code")
    func good() throws {
        #expect(try parse("lumi://device?code=BCDF-GHJK").get() == .init(code: "BCDFGHJK"))
        #expect(try parse("LUMI://DEVICE?code=bcdfghjk").get() == .init(code: "BCDFGHJK"))
        #expect(try parse("lumi://device/?code=BCDF%20GHJK").get() == .init(code: "BCDFGHJK"))
        #expect(try parse("lumi://device?code=BCDF-GHJK&server=https%3A%2F%2Fnotes.example.com").get()
            == .init(code: "BCDFGHJK", serverURL: "https://notes.example.com"))
        let built = try #require(DeviceApprovalLink.link(code: "bcdfghjk", serverURL: "https://notes.example.com"))
        #expect(try parse(built).get() == .init(code: "BCDFGHJK", serverURL: "https://notes.example.com"))
        #expect(DeviceApprovalLink.isDeviceLink(URL(string: "lumi://Device?code=x")!))
        #expect(!DeviceApprovalLink.isDeviceLink(URL(string: "lumi://open?code=x")!))
    }

    @Test("bad codes are refused", arguments: [
        "lumi://device?code=AEIO-UBCD", "lumi://device?code=BCDF-GHJ", "lumi://device?code=BCDF-GHJKL",
        "lumi://device?code=BCDF-GHJ1", "lumi://device?code=BCDF%2DGHJ%C3%89", "lumi://device?code=%C3%9FCDF-GHJK",
    ])
    func badCode(_ s: String) {
        #expect(parse(s) == .failure(.invalidCode))
    }

    @Test("injection and malformed links are refused", arguments: [
        "lumi://device", "lumi://device?", "lumi://device?code=", "lumi://device?code",
        "lumi://device?code=BCDFGHJK&code=BCDFGHJK", "lumi://device?code=BCDFGHJK&approve=1",
        "lumi://device?code=BCDFGHJK&account=ana", "lumi://device?code=BCDFGHJK&vault=x",
        "lumi://device?code=BCDF%26approve%3D1", "lumi://device?code=BCDF%0AGHJK",
        "lumi://device?code=BCDFGHJK%00", "lumi://device/approve?code=BCDFGHJK",
        "lumi://device?code=BCDFGHJK#approve", "lumi://user:pw@device?code=BCDFGHJK",
        "lumi://device:8080?code=BCDFGHJK", "lumi://device?code=BCDFGHJK&server=javascript:alert(1)",
        "lumi://device?code=BCDFGHJK&server=", "lumi://device?code=BCDFGHJK&server=http%3A%2F%2Fevil.example.com",
        "lumi://device?code=BCDFGHJK&server=https%3A%2F%2Fa.example.com%0A",
    ])
    func malformed(_ s: String) {
        guard case .failure = parse(s) else {
            Issue.record("accepted \(s)")
            return
        }
    }

    @Test("other schemes and hosts are not device links")
    func notDevice() {
        #expect(parse("https://device?code=BCDFGHJK") == .failure(.notDeviceLink))
        #expect(parse("lumi://open?code=BCDFGHJK") == .failure(.notDeviceLink))
        #expect(parse("lumi:device?code=BCDFGHJK") == .failure(.notDeviceLink))
    }

    @Test("too long is refused")
    func tooLong() {
        #expect(parse("lumi://device?code=BCDFGHJK&server=https://a.example.com/" + String(repeating: "x", count: 1100))
            == .failure(.malformed("too long")))
    }

    @Test("server selects only an existing signed-in account, exactly; never adds one")
    func candidates() throws {
        let any = DeviceApprovalLink.Request(code: "BCDFGHJK")
        #expect(try DeviceApprovalLink.candidates(any, signedIn: [Self.ana, Self.bia]) == [Self.ana, Self.bia])
        let pinned = DeviceApprovalLink.Request(code: "BCDFGHJK", serverURL: "https://notes.example.com")
        #expect(try DeviceApprovalLink.candidates(pinned, signedIn: [Self.ana, Self.bia]) == [Self.ana])
        let slash = DeviceApprovalLink.Request(code: "BCDFGHJK", serverURL: "https://notes.example.com/")
        #expect(throws: DeviceApprovalLink.Failure.unknownServer) {
            try DeviceApprovalLink.candidates(slash, signedIn: [Self.ana])
        }
        let unknown = DeviceApprovalLink.Request(code: "BCDFGHJK", serverURL: "https://evil.example.com")
        #expect(throws: DeviceApprovalLink.Failure.unknownServer) {
            try DeviceApprovalLink.candidates(unknown, signedIn: [Self.ana])
        }
        #expect(throws: DeviceApprovalLink.Failure.noAccount) {
            try DeviceApprovalLink.candidates(any, signedIn: [])
        }
    }
}

@Suite("Device approval: error mapping")
struct DeviceApprovalErrorTests {
    private func map(_ status: Int, _ code: String?, retry: String? = nil,
                     _ phase: DeviceApprovalError.Phase = .decide) -> DeviceApprovalError {
        let body = code.map { Data("{\"error\":\"\($0)\"}".utf8) } ?? Data()
        return DeviceApprovalError.from(status: status, body: body, retryAfter: retry, phase: phase)
    }

    @Test("every server answer maps to its case")
    func mapping() {
        #expect(map(404, "invalid_user_code", .verify) == .wrongCode)
        #expect(map(404, "invalid_user_code", .decide) == .expired)
        #expect(map(404, "not_found") == .noProvider)
        #expect(map(404, nil) == .noProvider)
        #expect(map(429, "rate_limited", retry: "120") == .rateLimited(retryAfter: 120))
        #expect(map(429, "rate_limited") == .rateLimited(retryAfter: nil))
        #expect(map(403, "reauth_required") == .notFresh)
        #expect(map(428, "step_up_required") == .notFresh)
        #expect(map(403, "client_not_allowed") == .clientNotAllowed)
        #expect(map(401, "unauthorized") == .signedOut)
        if case .other = map(500, "internal") {} else { Issue.record("500 should be other") }
        if case .other = map(403, "forbidden") {} else { Issue.record("403 forbidden should be other") }
    }

    @Test("messages in pt-BR and English, never the raw code")
    func messages() {
        let cases: [DeviceApprovalError] = [.wrongCode, .expired, .rateLimited(retryAfter: nil), .rateLimited(retryAfter: 61),
                                            .notFresh, .clientNotAllowed, .noProvider]
        for c in cases {
            let pt = c.message
            let en = L10n.$override.withValue(.en) { c.message }
            #expect(!pt.isEmpty && !en.isEmpty)
            #expect(pt != en, "\(c) has the same copy in both languages")
            #expect(!pt.contains("account.device"), "\(c) has no pt-BR copy")
            #expect(!en.contains("account.device"), "\(c) has no English copy")
        }
        #expect(DeviceApprovalError.rateLimited(retryAfter: 61).message.contains("2"))
        #expect(DeviceApprovalError.wrongCode.message == "Código incorreto. Confira o código mostrado no terminal.")
        #expect(L10n.$override.withValue(.en) { DeviceApprovalError.expired.message }.contains("expired"))
    }

    @Test("verify answer decodes and cleans server text")
    func decode() throws {
        let data = Data(#"{"client":"tui","label":"mac\u0007-mini","created_at":"2026-12-17T18:00:00Z","requester":"203.0.113.x"}"#.utf8)
        let info = try #require(DeviceRequestInfo.decode(data))
        #expect(info.client == "tui")
        #expect(info.label == "mac-mini")
        #expect(info.requester == "203.0.113.x")
        #expect(info.isExpired(at: info.createdAt.addingTimeInterval(599)) == false)
        #expect(info.isExpired(at: info.createdAt.addingTimeInterval(600)))
        let noIP = try #require(DeviceRequestInfo.decode(Data(#"{"client":"cli","label":"","created_at":"2026-12-17T18:00:00Z","requester":""}"#.utf8)))
        #expect(noIP.requester == nil)
        #expect(DeviceRequestInfo.decode(Data(#"{"client":"tui"}"#.utf8)) == nil)
    }
}

// MARK: - State machine

private actor FakeDeviceService: DeviceApprovalService {
    var verifyResult: Result<DeviceRequestInfo, DeviceApprovalError>
    var approveResults: [DeviceApprovalError?]
    var denyResult: DeviceApprovalError?
    var stepUpResults: [DeviceApprovalError?]
    private(set) var calls: [String] = []

    init(verify: Result<DeviceRequestInfo, DeviceApprovalError>, approve: [DeviceApprovalError?] = [nil],
         deny: DeviceApprovalError? = nil, stepUp: [DeviceApprovalError?] = [nil]) {
        verifyResult = verify
        approveResults = approve
        denyResult = deny
        stepUpResults = stepUp
    }

    func verify(_ code: String) async throws(DeviceApprovalError) -> DeviceRequestInfo {
        calls.append("verify:" + code)
        return try verifyResult.get()
    }

    func approve(_ code: String) async throws(DeviceApprovalError) {
        calls.append("approve:" + code)
        let r = approveResults.isEmpty ? nil : approveResults.removeFirst()
        if let r { throw r }
    }

    func deny(_ code: String) async throws(DeviceApprovalError) {
        calls.append("deny:" + code)
        if let denyResult { throw denyResult }
    }

    func stepUpNeeds() async -> (needsCode: Bool, methods: [String]) { (true, ["totp"]) }

    func stepUp(_ creds: MFA.StepUpCredentials) async throws(DeviceApprovalError) {
        calls.append("stepUp:" + creds.password + ":" + (creds.code ?? ""))
        let r = stepUpResults.isEmpty ? nil : stepUpResults.removeFirst()
        if let r { throw r }
    }
}

@MainActor
@Suite("Device approval: sheet state machine")
struct DeviceApprovalModelTests {
    static let ana = AccountKey(serverURL: "https://notes.example.com", username: "ana")
    static let bia = AccountKey(serverURL: "https://other.example.org", username: "bia")
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let info = DeviceRequestInfo(client: "tui", label: "mac-mini", createdAt: t0, requester: "203.0.113.x")

    private func model(_ svc: FakeDeviceService, code: String? = "bcdf-ghjk", accounts: [AccountKey] = [ana],
                       now: Date = t0.addingTimeInterval(30),
                       ask: (@MainActor (Bool, [String], String?) async -> MFA.StepUpCredentials?)? = nil) -> DeviceApprovalModel {
        DeviceApprovalModel(accounts: accounts, code: code, service: { _ in svc },
                            ask: ask ?? { _, _, _ in MFA.StepUpCredentials(password: "pw", method: "totp", code: "123456") },
                            now: { now })
    }

    @Test("a prefilled code verifies but never approves by itself")
    func neverAutoApproves() async {
        let svc = FakeDeviceService(verify: .success(Self.info))
        let m = model(svc)
        #expect(m.codeInput == "BCDF-GHJK")
        #expect(m.account == Self.ana)
        await m.verify()
        #expect(m.phase == .review(Self.info))
        #expect(m.canDecide)
        #expect(await svc.calls == ["verify:BCDFGHJK"])
    }

    @Test("approve only from review; approve sends the verified code")
    func approves() async {
        let svc = FakeDeviceService(verify: .success(Self.info))
        let m = model(svc)
        await m.approve() // not in review yet: nothing happens
        #expect(await svc.calls.isEmpty)
        await m.verify()
        await m.approve()
        #expect(m.phase == .approved(Self.info))
        #expect(m.isDone)
        #expect(await svc.calls == ["verify:BCDFGHJK", "approve:BCDFGHJK"])
    }

    @Test("deny")
    func denies() async {
        let svc = FakeDeviceService(verify: .success(Self.info))
        let m = model(svc)
        await m.verify()
        await m.deny()
        #expect(m.phase == .denied(Self.info))
        #expect(await svc.calls == ["verify:BCDFGHJK", "deny:BCDFGHJK"])
    }

    @Test("an incomplete code or no account cannot verify")
    func cannotVerify() async {
        let svc = FakeDeviceService(verify: .success(Self.info))
        let short = model(svc, code: "BCDF")
        #expect(!short.canVerify)
        await short.verify()
        #expect(short.phase == .entering)
        let noAccount = model(svc, accounts: [Self.ana, Self.bia])
        #expect(noAccount.account == nil)
        #expect(!noAccount.canVerify)
        #expect(await svc.calls.isEmpty)
    }

    @Test("wrong code stays on the field with the error")
    func wrongCode() async {
        let m = model(FakeDeviceService(verify: .failure(.wrongCode)))
        await m.verify()
        #expect(m.phase == .entering)
        #expect(m.error == .wrongCode)
    }

    @Test("too many attempts, no provider and wrong client surface on verify", arguments: [
        DeviceApprovalError.rateLimited(retryAfter: 60), .noProvider, .clientNotAllowed,
    ])
    func verifyErrors(_ e: DeviceApprovalError) async {
        let m = model(FakeDeviceService(verify: .failure(e)))
        await m.verify()
        #expect(m.phase == .entering)
        #expect(m.error == e)
    }

    @Test("a request already past 600 s cannot be approved")
    func expiredLocally() async {
        let svc = FakeDeviceService(verify: .success(Self.info))
        let m = model(svc, now: Self.t0.addingTimeInterval(601))
        await m.verify()
        #expect(m.error == .expired)
        #expect(!m.canDecide)
        await m.approve()
        #expect(await svc.calls == ["verify:BCDFGHJK"])
    }

    @Test("expired on the server while reviewing: back to the field")
    func expiredOnServer() async {
        let m = model(FakeDeviceService(verify: .success(Self.info), approve: [.expired]))
        await m.verify()
        await m.approve()
        #expect(m.phase == .entering)
        #expect(m.error == .expired)
    }

    @Test("rate limited on approve stays on the review")
    func rateLimitedOnApprove() async {
        let m = model(FakeDeviceService(verify: .success(Self.info), approve: [.rateLimited(retryAfter: 30)]))
        await m.verify()
        await m.approve()
        #expect(m.phase == .review(Self.info))
        #expect(m.error == .rateLimited(retryAfter: 30))
    }

    @Test("not fresh: step up once, then approve again")
    func stepUpThenApprove() async {
        let svc = FakeDeviceService(verify: .success(Self.info), approve: [.notFresh, nil])
        let m = model(svc)
        await m.verify()
        await m.approve()
        #expect(m.phase == .approved(Self.info))
        #expect(await svc.calls == ["verify:BCDFGHJK", "approve:BCDFGHJK", "stepUp:pw:123456", "approve:BCDFGHJK"])
    }

    @Test("cancelling the step-up does not approve")
    func stepUpCancelled() async {
        let svc = FakeDeviceService(verify: .success(Self.info), approve: [.notFresh, nil])
        let m = model(svc, ask: { _, _, _ in nil })
        await m.verify()
        await m.approve()
        #expect(m.phase == .review(Self.info))
        #expect(m.error == .notFresh)
        #expect(await svc.calls == ["verify:BCDFGHJK", "approve:BCDFGHJK"])
    }

    @Test("a wrong password asks again with the error, at most three times")
    func stepUpRetries() async {
        let svc = FakeDeviceService(verify: .success(Self.info), approve: [.notFresh],
                                    stepUp: [.stepUpFailed("bad"), .stepUpFailed("bad"), .stepUpFailed("bad")])
        var seen: [String?] = []
        let m = model(svc, ask: { _, _, err in
            seen.append(err)
            return MFA.StepUpCredentials(password: "pw")
        })
        await m.verify()
        await m.approve()
        #expect(seen == [nil, "bad", "bad"])
        #expect(m.phase == .review(Self.info))
        #expect(m.error == .stepUpFailed("bad"))
        #expect(await svc.calls.filter { $0.hasPrefix("approve") }.count == 1)
    }

    @Test("still not fresh after the step-up: no loop")
    func stepUpOnlyOnce() async {
        let svc = FakeDeviceService(verify: .success(Self.info), approve: [.notFresh, .notFresh, nil])
        let m = model(svc)
        await m.verify()
        await m.approve()
        #expect(m.phase == .review(Self.info))
        #expect(m.error == .notFresh)
        #expect(await svc.calls.filter { $0.hasPrefix("approve") }.count == 2)
    }

    @Test("client not allowed on approve goes back to the field")
    func clientNotAllowed() async {
        let m = model(FakeDeviceService(verify: .success(Self.info), approve: [.clientNotAllowed]))
        await m.verify()
        await m.approve()
        #expect(m.phase == .entering)
        #expect(m.error == .clientNotAllowed)
    }

    @Test("changing the account or going back drops the review")
    func back() async {
        let svc = FakeDeviceService(verify: .success(Self.info))
        let m = model(svc, accounts: [Self.ana, Self.bia])
        m.account = Self.ana
        await m.verify()
        #expect(m.phase == .review(Self.info))
        m.account = Self.bia
        #expect(m.phase == .entering)
        await m.approve()
        #expect(await svc.calls == ["verify:BCDFGHJK"])
    }

    @Test("the code field keeps only the alphabet")
    func codeField() {
        let m = model(FakeDeviceService(verify: .success(Self.info)), code: nil)
        m.codeInput = "bcd1f-gh;jk!"
        #expect(m.codeInput == "BCDF-GHJK")
        #expect(m.normalizedCode == "BCDFGHJK")
    }
}
