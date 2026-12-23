import Foundation
import Observation

/// The sign-in providers of the server that was typed (SPEC-ENTERPRISE
/// §9.1). It is asked by itself once the person left the address field
/// (`AccountField.addressIsWritten`), as `SignupGate` does: never about half
/// an address, and once per server. A server without SSO, an old one and no
/// answer at all look the same: no buttons, no error.
@MainActor
@Observable
public final class SSOProviderFinder {
    public private(set) var providers: [SSO.Provider] = []

    /// The server that `providers` are of, or that is being asked.
    @ObservationIgnored private var server: String?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let read: @MainActor (String) async -> [SSO.Provider]

    public init(read: @escaping @MainActor (String) async -> [SSO.Provider]) { self.read = read }

    /// The address as it is now; "" when no provider is wanted. Nothing is
    /// asked: the buttons of another server go.
    public func typed(_ address: String) {
        if SignupGate.server(address) != server { begin(nil) }
    }

    /// The address is written. A server that was asked is not asked again.
    public func written(_ address: String) {
        guard let next = SignupGate.server(address), next != server else { return }
        begin(next)
    }

    /// The person asked: also when it was asked before.
    public func ask(_ address: String) async {
        guard let next = SignupGate.server(address) else { return }
        begin(next)
        await pending?.value
    }

    /// The sheet is gone: what is being asked is not needed.
    public func stop() { begin(nil) }

    private func begin(_ next: String?) {
        pending?.cancel()
        pending = nil
        if next != server { providers = [] }
        server = next
        guard let next else { return }
        pending = Task { [weak self, read] in
            let found = await read(next)
            // Another address meanwhile: this answer says nothing about it.
            guard !Task.isCancelled, let self, server == next else { return }
            providers = found
        }
    }
}
