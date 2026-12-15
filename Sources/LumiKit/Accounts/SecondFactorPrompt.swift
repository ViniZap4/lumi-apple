import Foundation
import Observation

/// One pending question for a second factor: the SSO sign-in's code
/// (`#sso_mfa`) or a step-up (password, plus a code when the account has
/// a factor). The view binds to the fields; `ask` suspends until the
/// person submits (Return) or cancels (Esc). Nothing here is persisted
/// and the fields are wiped when the question ends.
@MainActor
@Observable
public final class SecondFactorPrompt {
    public enum Kind: Sendable, Equatable {
        /// Only a code (SSO with a lumi factor).
        case code
        /// Password, plus a code when `needsCode`.
        case stepUp
    }

    public private(set) var kind: Kind?
    public private(set) var methods: [String] = ["totp"]
    public private(set) var needsCode = true
    public var method = "totp"
    public var password = ""
    public var code = ""
    /// The previous attempt's failure, shown above the fields.
    public var error: String?

    private var continuation: CheckedContinuation<MFA.StepUpCredentials?, Never>?

    public init() {}

    public var isAsking: Bool { kind != nil }

    /// The code as it goes on the wire for the chosen method.
    public var cleanedCode: String {
        method == "recovery" ? MFA.cleanRecovery(code) : MFA.cleanCode(code)
    }

    /// Submit is possible: a password for a step-up, and a full code when
    /// one is needed (6 digits, or any recovery code).
    public var canSubmit: Bool {
        guard let kind else { return false }
        if kind == .stepUp && password.isEmpty { return false }
        guard kind == .code || needsCode else { return true }
        return method == "recovery" ? !cleanedCode.isEmpty : cleanedCode.count == 6
    }

    /// Ask and wait. A question already open is cancelled first.
    public func ask(_ kind: Kind, methods: [String] = ["totp"], needsCode: Bool = true,
                    error: String? = nil) async -> MFA.StepUpCredentials? {
        finish(nil)
        self.kind = kind
        self.methods = MFA.methods(methods)
        self.method = self.methods[0]
        self.needsCode = kind == .code || needsCode
        self.error = error
        return await withCheckedContinuation { continuation = $0 }
    }

    public func submit() {
        guard canSubmit else { return }
        let creds = MFA.StepUpCredentials(password: kind == .stepUp ? password : "",
                                          method: needsCode ? method : nil,
                                          code: needsCode ? cleanedCode : nil)
        finish(creds)
    }

    public func cancel() { finish(nil) }

    private func finish(_ value: MFA.StepUpCredentials?) {
        let c = continuation
        continuation = nil
        kind = nil
        password = ""
        code = ""
        error = nil
        c?.resume(returning: value)
    }
}
