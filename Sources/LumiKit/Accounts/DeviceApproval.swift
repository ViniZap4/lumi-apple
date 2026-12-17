import Foundation
import Observation

// Approving a TUI/CLI device sign-in from the Mac app (LUMI-343,
// SPEC-ENTERPRISE §11 and the §11.7 amendment): the user code, the
// `lumi://device?code=` deep link, the `/api/auth/device/{verify,approve,
// deny}` calls with their error mapping, and the approval sheet's state
// machine. Nothing here ever approves by itself: only `approve()` does,
// and only the sheet's explicit Aprovar calls it.

// MARK: - User code (§11.2)

public enum DeviceUserCode {
    /// The §11.2 alphabet: consonants only, no vowels, no Y.
    public static let alphabet = "BCDFGHJKLMNPQRSTVWXZ"
    public static let length = 8
    private static let allowed = Set(alphabet.unicodeScalars)

    /// The code as the server reads it: upper-cased, `-` and spaces
    /// dropped, then exactly 8 characters of the alphabet. Anything else
    /// (another character, a non-ASCII letter, a wrong length) is nil.
    /// Non-ASCII is refused before upper-casing so `ß` cannot become `SS`.
    public static func normalize(_ raw: String) -> String? {
        guard raw.utf8.count <= 64 else { return nil }
        var out = String.UnicodeScalarView()
        for s in raw.unicodeScalars {
            if s == "-" || s == " " { continue }
            guard s.isASCII else { return nil }
            let up = Unicode.Scalar(UInt8(ascii: s).asciiUpper)
            guard allowed.contains(up) else { return nil }
            out.append(up)
        }
        guard out.count == length else { return nil }
        return String(out)
    }

    /// `XXXX-XXXX`.
    public static func display(_ normalized: String) -> String {
        guard normalized.count == length else { return normalized }
        return String(normalized.prefix(4)) + "-" + String(normalized.suffix(4))
    }

    /// What the field shows while typing: upper-cased ASCII letters of
    /// the alphabet only, at most 8, with the dash after the fourth.
    public static func formatInput(_ raw: String) -> String {
        var kept = ""
        for s in raw.unicodeScalars where s.isASCII {
            let up = Unicode.Scalar(UInt8(ascii: s).asciiUpper)
            if allowed.contains(up) { kept.unicodeScalars.append(up) }
            if kept.count == length { break }
        }
        return kept.count > 4 ? String(kept.prefix(4)) + "-" + String(kept.dropFirst(4)) : kept
    }
}

private extension UInt8 {
    var asciiUpper: UInt8 { (0x61...0x7A).contains(self) ? self - 0x20 : self }
}

// MARK: - Deep link (§11.7)

/// `lumi://device?code=<user_code>[&server=<url>]`. Strict like
/// `LumiOpenURL`: it only selects an account this Mac already has, never
/// adds accounts or books, and never approves.
public enum DeviceApprovalLink {
    public struct Request: Equatable, Sendable {
        /// Normalised (8 characters, no dash).
        public let code: String
        /// Exactly as given; must equal a signed-in account's server URL.
        public let serverURL: String?

        public init(code: String, serverURL: String? = nil) {
            self.code = code
            self.serverURL = serverURL
        }
    }

    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        case notDeviceLink
        case malformed(String)
        case invalidCode
        case unknownServer
        case noAccount

        public var description: String {
            switch self {
            case .notDeviceLink: return L("account.device.link.not_device")
            case let .malformed(why): return L("account.device.link.malformed", why)
            case .invalidCode: return L("account.device.link.invalid_code")
            case .unknownServer: return L("account.device.link.unknown_server")
            case .noAccount: return L("account.device.link.no_account")
            }
        }
    }

    static let maxLength = 1024
    static let allowedKeys: Set<String> = ["code", "server"]

    /// True for `lumi://device…` (any case), so the app routes it here.
    public static func isDeviceLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "lumi" && url.host?.lowercased() == "device"
    }

    public static func link(code: String, serverURL: String? = nil) -> String? {
        guard let n = DeviceUserCode.normalize(code) else { return nil }
        var comps = URLComponents()
        comps.scheme = "lumi"
        comps.host = "device"
        var items = [URLQueryItem(name: "code", value: DeviceUserCode.display(n))]
        if let serverURL { items.append(URLQueryItem(name: "server", value: serverURL)) }
        comps.queryItems = items
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return comps.string
    }

    public static func parse(_ url: URL) throws(Failure) -> Request {
        guard url.absoluteString.utf8.count <= maxLength else { throw .malformed("too long") }
        guard url.scheme?.lowercased() == "lumi" else { throw .notDeviceLink }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw .malformed("unparsable") }
        guard (comps.host ?? "").lowercased() == "device" else { throw .notDeviceLink }
        guard comps.user == nil, comps.password == nil, comps.port == nil, comps.fragment == nil else {
            throw .malformed("unexpected URL parts")
        }
        guard comps.path.isEmpty || comps.path == "/" else { throw .malformed("unexpected path") }
        var params: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            guard allowedKeys.contains(item.name) else { throw .malformed("unknown parameter “\(item.name)”") }
            guard params[item.name] == nil else { throw .malformed("repeated parameter “\(item.name)”") }
            guard let v = item.value, !v.isEmpty else { throw .malformed("empty “\(item.name)”") }
            guard !v.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                throw .malformed("control characters in “\(item.name)”")
            }
            params[item.name] = v
        }
        guard let raw = params["code"] else { throw .malformed("needs code") }
        guard let code = DeviceUserCode.normalize(raw) else { throw .invalidCode }
        var server: String?
        if let s = params["server"] {
            guard s.utf8.count <= 512, (try? ServerURL.normalize(s)) != nil else { throw .malformed("invalid server URL") }
            server = s
        }
        return Request(code: code, serverURL: server)
    }

    /// The accounts this request may approve for: with `server`, the
    /// signed-in accounts whose server URL is exactly that (an unknown
    /// server is an error, never a sign-in prompt); without, every
    /// signed-in account (the person picks).
    public static func candidates(_ request: Request, signedIn: [AccountKey]) throws(Failure) -> [AccountKey] {
        guard !signedIn.isEmpty else { throw .noAccount }
        guard let server = request.serverURL else { return signedIn }
        let match = signedIn.filter { $0.serverURL == server }
        guard !match.isEmpty else { throw .unknownServer }
        return match
    }
}

// MARK: - Wire

/// What `/device/verify` says about the pending request (§11.4).
public struct DeviceRequestInfo: Equatable, Sendable {
    /// `tui` or `cli`.
    public let client: String
    public let label: String
    public let createdAt: Date
    /// Truncated requester IP; nil or empty → "origem desconhecida".
    public let requester: String?

    public init(client: String, label: String, createdAt: Date, requester: String?) {
        self.client = client
        self.label = label
        self.createdAt = createdAt
        self.requester = requester
    }

    /// Codes live 600 s (§11.2).
    public static let lifetime: TimeInterval = 600

    public func isExpired(at now: Date) -> Bool { now.timeIntervalSince(createdAt) >= Self.lifetime }

    static func decode(_ data: Data) -> DeviceRequestInfo? {
        struct Wire: Decodable {
            let client: String?
            let label: String?
            let created_at: String?
            let requester: String?
        }
        guard let w = try? JSONDecoder().decode(Wire.self, from: data), let c = w.client, !c.isEmpty,
              let ts = w.created_at else { return nil }
        let f = ISO8601DateFormatter()
        var date = f.date(from: ts)
        if date == nil {
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            date = f.date(from: ts)
        }
        guard let date else { return nil }
        // Server text shown in the sheet: bounded, no control characters.
        func clean(_ s: String?, _ max: Int) -> String {
            String((s ?? "").unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.prefix(max)
                .map(Character.init))
        }
        let req = clean(w.requester, 64)
        return DeviceRequestInfo(client: clean(c, 16), label: clean(w.label, 128), createdAt: date,
                                 requester: req.isEmpty ? nil : req)
    }
}

/// Why a device call failed, as the sheet says it (pt-BR / English).
public enum DeviceApprovalError: Error, Equatable, Sendable {
    /// `404 invalid_user_code` on verify: no such live code.
    case wrongCode
    /// `404 invalid_user_code` after the code verified (it expired or was
    /// used meanwhile), or the 600 s passed on this side.
    case expired
    /// `429 rate_limited`, with `Retry-After` seconds when sent.
    case rateLimited(retryAfter: Int?)
    /// `403 reauth_required` / `428 step_up_required`: the session is not
    /// fresh (§10.2) and the step-up was cancelled or failed.
    case notFresh
    /// `403 client_not_allowed`: only web or apple sessions approve.
    case clientNotAllowed
    /// `404` without `invalid_user_code`: no identity provider configured.
    case noProvider
    /// The account's session ended (401).
    case signedOut
    /// The step-up itself failed (wrong password or code); its message.
    case stepUpFailed(String)
    case network(String)
    case other(String)

    public enum Phase: Sendable { case verify, decide }

    /// Pure mapping of a non-2xx answer (unit-tested).
    public static func from(status: Int, body: Data, retryAfter: String?, phase: Phase) -> DeviceApprovalError {
        let code = (try? JSONDecoder().decode(Envelope.self, from: body))?.error ?? ""
        switch (status, code) {
        case (401, _): return .signedOut
        case (404, "invalid_user_code"): return phase == .verify ? .wrongCode : .expired
        case (404, _): return .noProvider
        case (429, _):
            let s = retryAfter.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return .rateLimited(retryAfter: s.map { max(1, $0) })
        case (428, _), (403, "reauth_required"), (403, "step_up_required"): return .notFresh
        case (403, "client_not_allowed"): return .clientNotAllowed
        default:
            let err: LumiAPIError = code.isEmpty ? .invalidResponse(status: status)
                : .server(status: status, code: code, detail: nil)
            return .other(err.localizedMessage())
        }
    }

    public var message: String {
        switch self {
        case .wrongCode: return L("account.device.error.wrong_code")
        case .expired: return L("account.device.error.expired")
        case let .rateLimited(s):
            guard let s else { return L("account.device.error.rate_limited") }
            return L("account.device.error.rate_limited_in", max(1, (s + 59) / 60))
        case .notFresh: return L("account.device.error.not_fresh")
        case .clientNotAllowed: return L("account.device.error.client_not_allowed")
        case .noProvider: return L("account.device.error.no_provider")
        case .signedOut: return L("errors.session_expired")
        case let .stepUpFailed(m): return m
        case let .network(m): return L("errors.network", m)
        case let .other(m): return m
        }
    }

    private struct Envelope: Decodable { let error: String }
}

/// The three device calls plus the step-up, behind a protocol so the
/// sheet's model is tested without a server.
public protocol DeviceApprovalService: Sendable {
    func verify(_ code: String) async throws(DeviceApprovalError) -> DeviceRequestInfo
    func approve(_ code: String) async throws(DeviceApprovalError)
    func deny(_ code: String) async throws(DeviceApprovalError)
    /// Whether the step-up needs a second-factor code, and its methods.
    func stepUpNeeds() async -> (needsCode: Bool, methods: [String])
    func stepUp(_ creds: MFA.StepUpCredentials) async throws(DeviceApprovalError)
}

private struct DeviceCodeBody: Encodable { let user_code: String }

/// The real service over an account's API client.
public struct LumiDeviceApprovalService: DeviceApprovalService {
    let client: LumiAPIClient

    public init(client: LumiAPIClient) { self.client = client }

    private func post(_ action: String, _ code: String, phase: DeviceApprovalError.Phase)
        async throws(DeviceApprovalError) -> Data {
        guard let body = try? JSONEncoder().encode(DeviceCodeBody(user_code: code)) else { throw .other("encode") }
        let r: RawJSONResponse
        do throws(LumiAPIError) { r = try await client.rawJSON(method: "POST", path: "/api/auth/device/" + action, body: body) } catch {
            switch error {
            case .unauthorized: throw .signedOut
            case let .network(m): throw .network(m)
            default: throw .other(error.localizedMessage())
            }
        }
        guard (200..<300).contains(r.status) else {
            throw DeviceApprovalError.from(status: r.status, body: r.body, retryAfter: r.headers["retry-after"], phase: phase)
        }
        return r.body
    }

    public func verify(_ code: String) async throws(DeviceApprovalError) -> DeviceRequestInfo {
        let data = try await post("verify", code, phase: .verify)
        guard let info = DeviceRequestInfo.decode(data) else { throw .other(L("errors.decoding", "verify")) }
        return info
    }

    public func approve(_ code: String) async throws(DeviceApprovalError) { _ = try await post("approve", code, phase: .decide) }
    public func deny(_ code: String) async throws(DeviceApprovalError) { _ = try await post("deny", code, phase: .decide) }

    public func stepUpNeeds() async -> (needsCode: Bool, methods: [String]) {
        guard let s = try? await client.mfaStatus() else { return (false, ["totp"]) }
        return (s.hasFactor, s.recoveryRemaining > 0 ? ["totp", "recovery"] : ["totp"])
    }

    public func stepUp(_ creds: MFA.StepUpCredentials) async throws(DeviceApprovalError) {
        do throws(LumiAPIError) { try await client.stepUp(creds) } catch {
            if case let .network(m) = error { throw .network(m) }
            if case .server(429, _, _) = error { throw .rateLimited(retryAfter: nil) }
            throw .stepUpFailed(MFA.message(error))
        }
    }
}

// MARK: - The sheet's model

/// The approval sheet's state machine:
///
///     entering ──verify──▶ verifying ──ok──▶ review ──approve──▶ approving ──▶ approved
///        ▲                     │               │  ╰──deny──▶ denying ──▶ denied
///        ╰──── wrong code ─────╯               ╰─ not fresh ▶ steppingUp ▶ approving (once)
///
/// `approve()` is the only way to approved, and it runs only from
/// `review` (never from a link or `verify`).
@MainActor
@Observable
public final class DeviceApprovalModel: Identifiable {
    public enum Phase: Equatable, Sendable {
        case entering
        case verifying
        case review(DeviceRequestInfo)
        case approving(DeviceRequestInfo)
        case steppingUp(DeviceRequestInfo)
        case denying(DeviceRequestInfo)
        case approved(DeviceRequestInfo)
        case denied(DeviceRequestInfo)
    }

    public let id = UUID()
    public let accounts: [AccountKey]
    public var account: AccountKey? {
        didSet { if account != oldValue, !isBusy { back() } }
    }
    /// The code field as typed (formatted `XXXX-XXXX`).
    public var codeInput: String {
        didSet {
            let f = DeviceUserCode.formatInput(codeInput)
            if f != codeInput { codeInput = f }
        }
    }
    public private(set) var phase: Phase = .entering
    public private(set) var error: DeviceApprovalError?
    /// The step-up question, shown inline while `steppingUp`.
    public let prompt = SecondFactorPrompt()

    @ObservationIgnored private let service: (AccountKey) -> DeviceApprovalService?
    @ObservationIgnored private let ask: (@MainActor (Bool, [String], String?) async -> MFA.StepUpCredentials?)?
    @ObservationIgnored private let now: () -> Date
    /// The code that was verified (what approve/deny send).
    @ObservationIgnored private var verifiedCode: String?

    public init(accounts: [AccountKey], account: AccountKey? = nil, code: String? = nil,
                service: @escaping (AccountKey) -> DeviceApprovalService?,
                ask: (@MainActor (Bool, [String], String?) async -> MFA.StepUpCredentials?)? = nil,
                now: @escaping () -> Date = Date.init) {
        self.accounts = accounts
        self.account = account ?? (accounts.count == 1 ? accounts[0] : nil)
        self.codeInput = code.map { DeviceUserCode.formatInput($0) } ?? ""
        self.service = service
        self.ask = ask
        self.now = now
    }

    public var normalizedCode: String? { DeviceUserCode.normalize(codeInput) }

    public var isBusy: Bool {
        switch phase {
        case .verifying, .approving, .steppingUp, .denying: return true
        default: return false
        }
    }

    public var request: DeviceRequestInfo? {
        switch phase {
        case let .review(r), let .approving(r), let .steppingUp(r), let .denying(r), let .approved(r), let .denied(r): return r
        default: return nil
        }
    }

    public var canVerify: Bool { phase == .entering && account != nil && normalizedCode != nil }

    public var canDecide: Bool {
        guard case let .review(r) = phase else { return false }
        return !r.isExpired(at: now())
    }

    public var isDone: Bool {
        switch phase {
        case .approved, .denied: return true
        default: return false
        }
    }

    /// Back to the code field (another code or account).
    public func back() {
        guard !isBusy else { return }
        phase = .entering
        verifiedCode = nil
        error = nil
    }

    public func verify() async {
        guard canVerify, let account, let code = normalizedCode else { return }
        guard let svc = service(account) else { error = .signedOut; return }
        error = nil
        phase = .verifying
        do throws(DeviceApprovalError) {
            let info = try await svc.verify(code)
            verifiedCode = code
            phase = .review(info)
            if info.isExpired(at: now()) { error = .expired }
        } catch {
            phase = .entering
            self.error = error
        }
    }

    /// The explicit Aprovar. Runs the step-up once on "not fresh".
    public func approve() async {
        guard case let .review(info) = phase, let account, let code = verifiedCode else { return }
        guard !info.isExpired(at: now()) else { error = .expired; return }
        guard let svc = service(account) else { error = .signedOut; return }
        error = nil
        phase = .approving(info)
        do throws(DeviceApprovalError) {
            try await svc.approve(code)
            phase = .approved(info)
            return
        } catch DeviceApprovalError.notFresh {
            // fall through to the step-up
        } catch {
            settle(error, info)
            return
        }
        phase = .steppingUp(info)
        let needs = await svc.stepUpNeeds()
        var lastError: String?
        var stepped = false
        // A wrong password or code asks again (the server rate-limits).
        for _ in 0..<3 {
            guard let creds = await askCredentials(needs.needsCode, needs.methods, lastError), !creds.password.isEmpty else {
                phase = .review(info)
                error = .notFresh
                return
            }
            do throws(DeviceApprovalError) {
                try await svc.stepUp(creds)
                stepped = true
                break
            } catch DeviceApprovalError.stepUpFailed(let m) {
                lastError = m
            } catch {
                settle(error, info)
                return
            }
        }
        guard stepped else {
            phase = .review(info)
            error = lastError.map { .stepUpFailed($0) } ?? .notFresh
            return
        }
        phase = .approving(info)
        do throws(DeviceApprovalError) {
            try await svc.approve(code)
            phase = .approved(info)
        } catch {
            settle(error, info)
        }
    }

    /// Recusar.
    public func deny() async {
        guard case let .review(info) = phase, let account, let code = verifiedCode else { return }
        guard let svc = service(account) else { error = .signedOut; return }
        error = nil
        phase = .denying(info)
        do throws(DeviceApprovalError) {
            try await svc.deny(code)
            phase = .denied(info)
        } catch {
            settle(error, info)
        }
    }

    /// Closing the sheet cancels a pending step-up question.
    public func close() { prompt.cancel() }

    private func askCredentials(_ needsCode: Bool, _ methods: [String], _ err: String?) async -> MFA.StepUpCredentials? {
        if let ask { return await ask(needsCode, methods, err) }
        return await prompt.ask(.stepUp, methods: methods, needsCode: needsCode, error: err)
    }

    /// A failed decision: the code is gone (wrong, expired, no provider,
    /// wrong client) → back to the field; otherwise stay on the review.
    private func settle(_ e: DeviceApprovalError, _ info: DeviceRequestInfo) {
        error = e
        switch e {
        case .wrongCode, .expired, .noProvider, .clientNotAllowed, .signedOut:
            phase = .entering
            verifiedCode = nil
        default:
            phase = .review(info)
        }
    }
}
