import Foundation
import Observation

/// The fields of the sign-in sheet as they were when it was submitted.
/// Everything sent comes from here, so an edit made while a request is out
/// changes nothing.
public struct AccountForm: Equatable, Sendable {
    /// Normalized.
    public let server: String
    public let username, password, displayName, tosVersion, privacyVersion: String

    /// nil: not an address.
    public init?(server typed: String, username: String, password: String, displayName: String = "", tosVersion: String = "", privacyVersion: String = "") {
        guard let server = SignupGate.server(typed) else { return nil }
        (self.server, self.username, self.password) = (server, username, password)
        (self.displayName, self.tosVersion, self.privacyVersion) = (displayName, tosVersion, privacyVersion)
    }
}

/// The text fields of the sign-in sheet.
public enum AccountField: Hashable, Sendable {
    case server, invite, username, password, displayName, tosVersion, privacyVersion

    /// Focus went from the address to another field: it is written, so the
    /// server can be asked quietly. Not when it went nowhere (the window lost
    /// it, the sheet is closing) or to a button such as Cancel.
    public static func addressIsWritten(_ from: AccountField?, _ to: AccountField?) -> Bool {
        from == .server && to != nil && to != .server
    }
}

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
    public nonisolated static func server(_ typed: String) -> String? { try? ServerURL.normalize(typed) }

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
            if let closed = Self.isClosed(info) { policy = (server, closed) }
        }
        return answer
    }

    /// The server refused to create an account: that is its policy now.
    private func refused(_ server: String) {
        policy = (server, true)
        Task { await ask(server, again: true) }
    }

    /// Create an account through `send`, unless the server says, when asked
    /// now, that it takes none; then nothing is sent and the answer is its
    /// own error. `send` gets the form this checked, not what is typed by
    /// the time the answer comes.
    public func signUp<T>(_ form: AccountForm, send: (AccountForm) async throws(LumiAPIError) -> T) async throws(LumiAPIError) -> T {
        let answer = await ask(form.server, again: true)
        // The person gave up while this waited.
        if Task.isCancelled { throw .network(message: "cancelled") }
        // Its own answer first: another read may have been asked meanwhile.
        if (try? answer?.get()).flatMap(Self.isClosed) ?? isClosed(form.server) {
            policy = (form.server, true)
            throw .server(status: 403, code: Self.closedCode, detail: nil)
        }
        do {
            return try await send(form)
        } catch {
            if Self.isClosed(error) { refused(form.server) }
            throw error
        }
    }

    /// nil: it does not say.
    private static func isClosed(_ info: ServerInfo) -> Bool? {
        info.registration.flatMap { $0.isEmpty ? nil : $0 != "open" }
    }

    public static let closedCode = "registration_closed"

    public static func isClosed(_ error: LumiAPIError) -> Bool {
        if case .server(_, closedCode, _) = error { return true }
        return false
    }
}
