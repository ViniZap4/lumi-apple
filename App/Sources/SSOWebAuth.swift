import Foundation
import AuthenticationServices
import LumiKit
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Runs one SSO sign-in in `ASWebAuthenticationSession` (SPEC-ENTERPRISE
/// §9.2 Apple row). The PKCE verifier stays in this object's memory; only
/// its S256 challenge goes to the server. The session's callback is
/// `lumi://sso#sso=<code>` (fragment, never query); the code plus the
/// verifier redeem a session (`AccountsStore.signInWithSSO`).
@MainActor
final class SSOWebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Failure: Error, Equatable {
        case cancelled
        case invalidStart
        case invalidCallback
        /// `#sso_error=<code>` (§9.11).
        case server(String)
        /// `#sso_pending`: the server needs a password or second factor
        /// this app cannot collect yet; the person finishes on the web.
        case needsMoreSteps
    }

    private var session: ASWebAuthenticationSession?

    /// Sign in through `provider` and store the account. Returns the
    /// account on success.
    func signIn(accounts: AccountsStore, serverURL: String, provider: SSO.Provider) async throws -> Account {
        let normalized = try ServerURL.normalize(serverURL)
        guard let base = URL(string: normalized) else { throw Failure.invalidStart }
        let verifier = DeviceLink.makeVerifier()
        guard let start = SSO.startURL(serverURL: base, provider: provider,
                                       challenge: DeviceLink.challenge(for: verifier))
        else { throw Failure.invalidStart }
        let callback = try await run(start)
        switch SSO.parseCallback(callback) {
        case .code(let code)?:
            return try await accounts.signInWithSSO(serverURL: normalized, code: code, verifier: verifier,
                                                    label: "Lumi.app")
        case .error(let code)?:
            throw Failure.server(code)
        case .pending?:
            throw Failure.needsMoreSteps
        case nil:
            throw Failure.invalidCallback
        }
    }

    private func run(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: SSO.callbackScheme) { callback, error in
                if let callback {
                    cont.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    cont.resume(throwing: Failure.cancelled)
                } else {
                    cont.resume(throwing: error ?? Failure.cancelled)
                }
            }
            s.presentationContextProvider = self
            // The IdP's own session may be reused (SSO); lumi's binding
            // cookie lives only for this flow either way.
            s.prefersEphemeralWebBrowserSession = false
            session = s
            if !s.start() {
                session = nil
                cont.resume(throwing: Failure.invalidStart)
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if canImport(AppKit)
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
            #else
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let w = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first {
                return w
            }
            return ASPresentationAnchor()
            #endif
        }
    }

    /// pt-BR / English copy for a failure.
    static func message(_ error: Error) -> String? {
        switch error {
        case Failure.cancelled: return nil
        case Failure.server(let code): return L("account.sso.error", code)
        case Failure.needsMoreSteps: return L("account.sso.needs_web")
        case Failure.invalidStart, Failure.invalidCallback: return L("account.sso.failed")
        case let e as LumiAPIError: return e.localizedMessage()
        default: return L("account.sso.failed")
        }
    }
}
