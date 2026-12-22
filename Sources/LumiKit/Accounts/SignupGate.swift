import Foundation
import Observation

/// Does the server the person typed take new accounts? (`registration` of
/// `GET /api/info`, SPEC-ADMIN.) It only counts while the field still names
/// that server; no answer means unknown, and nothing is hidden. An invite
/// creates an account whatever this says.
@MainActor
@Observable
public final class SignupGate {
    public typealias Answer = Result<ServerInfo, LumiAPIError>

    private var policy: (server: String, isClosed: Bool)?
    /// One read per server, shared by the quiet one, "Check" and the submit.
    /// A failure is not kept, so the next one asks again.
    @ObservationIgnored private var flight: (id: UUID, server: String, answer: Task<Answer, Never>)?
    @ObservationIgnored private let read: @MainActor (String) async -> Answer

    public init(read: @escaping @MainActor (String) async -> Answer) { self.read = read }

    /// The server a typed address names; nil while it names none.
    public static func server(_ typed: String) -> String? { try? ServerURL.normalize(typed) }

    public func isClosed(_ typed: String) -> Bool {
        guard let policy, policy.isClosed else { return false }
        return policy.server == Self.server(typed)
    }

    /// nil: not an address.
    @discardableResult
    public func ask(_ typed: String, again: Bool = false) async -> Answer? {
        guard let server = Self.server(typed) else { return nil }
        if !again, let flight, flight.server == server { return await flight.answer.value }
        let id = UUID(), task = Task { await read(server) }
        flight = (id, server, task)
        let answer = await task.value
        // Another server, or a newer read, was asked meanwhile.
        guard flight?.id == id else { return answer }
        switch answer {
        case .failure:
            flight = nil
        case let .success(info):
            if let r = info.registration, !r.isEmpty { policy = (server, r != "open") }
        }
        return answer
    }

    /// The server refused to create an account: that is its policy now.
    public func refused(_ typed: String) {
        guard let server = Self.server(typed) else { return }
        policy = (server, true)
        Task { await ask(typed, again: true) }
    }

    /// Create an account through `send`, unless the server says it takes
    /// none; then nothing is sent and the answer is its own error.
    public func signUp<T>(_ typed: String, send: () async throws(LumiAPIError) -> T) async throws(LumiAPIError) -> T {
        await ask(typed)
        if isClosed(typed) {
            refused(typed)
            throw .server(status: 403, code: Self.closedCode, detail: nil)
        }
        do {
            return try await send()
        } catch {
            if Self.isClosed(error) { refused(typed) }
            throw error
        }
    }

    public static let closedCode = "registration_closed"

    public static func isClosed(_ error: LumiAPIError) -> Bool {
        if case .server(_, closedCode, _) = error { return true }
        return false
    }
}
