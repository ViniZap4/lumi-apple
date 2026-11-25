import Foundation

/// Failure shapes from `LumiAPIClient`. Categorised so callers can branch on
/// the kind of failure without inspecting underlying error strings.
public enum LumiAPIError: Error, Sendable, Equatable {
    /// Underlying URLSession or connection failure (offline, TLS, DNS, etc.).
    /// Stores the localized message so the type can stay Equatable / Sendable
    /// without leaking arbitrary NSError graphs.
    case network(message: String)

    /// Server responded but with a non-2xx status. `code` is the server's
    /// `"error"` field (e.g. `"validation_failed"`, `"unauthorized"`);
    /// `detail` is the optional human-readable hint.
    case server(status: Int, code: String, detail: String?)

    /// 401 specifically. Surfaced as a distinct case so callers can clear the
    /// stored session without parsing `.server` codes.
    case unauthorized

    /// Response body couldn't be decoded into the expected DTO. Usually means
    /// the client is talking to a server it doesn't understand.
    case decoding(message: String)

    /// Anything else: unexpected status with no parseable error envelope.
    case invalidResponse(status: Int)

    /// `423 {"error":"account_locked","retry_after":<seconds>}` — the
    /// password was right but the account is locked after too many wrong
    /// ones. `retryAfter` is nil when the server did not say.
    case accountLocked(retryAfter: Int?)
}

extension LumiAPIError {
    /// pt-BR copy for a locked account: "Conta bloqueada — tente de novo
    /// em N min" (minutes rounded up, at least 1).
    public static func accountLockedMessage(retryAfter: Int?) -> String {
        guard let s = retryAfter, s > 0 else { return "Conta bloqueada — tente de novo mais tarde." }
        let minutes = max(1, (s + 59) / 60)
        return "Conta bloqueada — tente de novo em \(minutes) min"
    }

    /// Map a non-2xx response to an error (pure; unit-tested).
    public static func fromResponse(status: Int, body: Data, retryAfterHeader: String? = nil) -> LumiAPIError {
        if status == 401 { return .unauthorized }
        let decoder = JSONDecoder()
        if status == 423, let locked = try? decoder.decode(LockedEnvelope.self, from: body), locked.error == "account_locked" {
            let header = retryAfterHeader.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return .accountLocked(retryAfter: locked.retryAfter ?? header)
        }
        if let envelope = try? decoder.decode(ServerErrorEnvelope.self, from: body) {
            return .server(status: status, code: envelope.error, detail: envelope.detail)
        }
        return .invalidResponse(status: status)
    }
}

private struct LockedEnvelope: Decodable {
    let error: String
    let retryAfter: Int?

    enum CodingKeys: String, CodingKey {
        case error
        case retryAfter = "retry_after"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = try c.decode(String.self, forKey: .error)
        // Seconds as an integer; tolerate a float.
        if let i = try? c.decodeIfPresent(Int.self, forKey: .retryAfter) {
            retryAfter = i
        } else if let d = try? c.decodeIfPresent(Double.self, forKey: .retryAfter) {
            retryAfter = Int(d.rounded(.up))
        } else {
            retryAfter = nil
        }
    }
}

extension LumiAPIError {
    /// True when this error represents a strict-conflict rejection of an
    /// `applyDiff` call — the server received a stale `base_clock` and
    /// refused to merge. Callers handle this by refetching the snapshot
    /// (to restore baseline) and preserving the user's in-memory edits.
    /// Slice 4c.
    public var isApplyDiffConflict: Bool {
        if case let .server(status, code, _) = self,
           status == 409,
           ["conflict", "base_required", "base_mismatch"].contains(code) {
            return true
        }
        return false
    }

    /// True when the server rejected a `copyVault` call because the
    /// requested recipient username doesn't exist on this server
    /// (`400 {"error":"recipient_not_found"}`). Callers surface this as
    /// "check the username" rather than a generic failure. SPEC-V3
    /// share-a-copy.
    public var isRecipientNotFound: Bool {
        if case let .server(status, code, _) = self,
           status == 400,
           code == "recipient_not_found" {
            return true
        }
        return false
    }

    /// True when a member mutation (remove, role change) bounced off the
    /// vault owner's non-removable Admin-equivalent grant
    /// (`409 {"error":"owner_protected","message":...}`). The server's
    /// human-readable `message` rides in the error's `detail` slot. SPEC-V3
    /// vault ownership.
    public var isOwnerProtected: Bool {
        if case let .server(status, code, _) = self,
           status == 409,
           code == "owner_protected" {
            return true
        }
        return false
    }
}
