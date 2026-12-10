import Foundation

/// One note of a `POST /api/vaults/:vault/import` batch (§2.4): the file text
/// verbatim, frontmatter included.
public struct LinkImportNote: Codable, Sendable, Equatable {
    public var key: String
    public var path: String
    public var content: String
    public var mtime: String?

    public init(key: String, path: String, content: String, mtime: String? = nil) {
        self.key = key
        self.path = path
        self.content = content
        self.mtime = (mtime?.isEmpty ?? true) ? nil : mtime
    }
}

public struct LinkImportRequest: Codable, Sendable, Equatable {
    public var job: String
    public var dryRun: Bool
    public var onConflict: String
    public var notes: [LinkImportNote]

    public init(job: String, dryRun: Bool, onConflict: String, notes: [LinkImportNote]) {
        self.job = job
        self.dryRun = dryRun
        self.onConflict = onConflict
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case job, notes
        case dryRun = "dry_run"
        case onConflict = "on_conflict"
    }
}

/// One entry's outcome, in request order.
public struct LinkImportResult: Decodable, Sendable, Equatable {
    public var key: String
    public var noteID: String
    public var path: String
    /// created|exists|conflict|skipped|invalid|updated
    public var status: String
    public var epoch: String?
    public var conflict: LinkConflict?
    public var resolution: String
    public var error: String

    public init(key: String, noteID: String = "", path: String = "", status: String, epoch: String? = nil,
                conflict: LinkConflict? = nil, resolution: String = "", error: String = "") {
        self.key = key
        self.noteID = noteID
        self.path = path
        self.status = status
        self.epoch = epoch
        self.conflict = conflict
        self.resolution = resolution
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case key, path, status, epoch, conflict, resolution, error
        case noteID = "note_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        noteID = try c.decodeIfPresent(String.self, forKey: .noteID) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        status = try c.decode(String.self, forKey: .status)
        epoch = try c.decodeIfPresent(String.self, forKey: .epoch)
        conflict = try c.decodeIfPresent(LinkConflict.self, forKey: .conflict)
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution) ?? ""
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

public struct LinkImportResponse: Decodable, Sendable, Equatable {
    public var dryRun: Bool
    public var vaultHead: Int64
    public var results: [LinkImportResult]

    public init(dryRun: Bool = false, vaultHead: Int64 = 0, results: [LinkImportResult]) {
        self.dryRun = dryRun
        self.vaultHead = vaultHead
        self.results = results
    }

    enum CodingKeys: String, CodingKey {
        case results
        case dryRun = "dry_run"
        case vaultHead = "vault_head"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        vaultHead = try c.decodeIfPresent(Int64.self, forKey: .vaultHead) ?? 0
        results = try c.decodeIfPresent([LinkImportResult].self, forKey: .results) ?? []
    }
}

/// A vault the job targets.
public struct LinkRemoteVault: Sendable, Equatable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// An attachment on the server (`GET .../files`).
public struct LinkRemoteFile: Sendable, Equatable {
    public var path: String
    public var sha256: String

    public init(path: String, sha256: String) {
        self.path = path
        self.sha256 = sha256
    }
}

/// Transport failures a link job tells apart.
public enum LinkAPIError: Error, Equatable, Sendable {
    /// 401: the session ended ("Precisa entrar").
    case unauthorized
    case http(status: Int, retryAfter: TimeInterval?, code: String?)
    case network(String)
    /// 412 on a create-only attachment `PUT`.
    case fileExists
    /// The server has no attachments (older servers).
    case filesUnsupported

    public var status: Int? {
        if case let .http(s, _, _) = self { return s }
        return nil
    }
}

/// What a link job needs from the server. The real one wraps
/// `LumiAPIClient`; tests use an in-memory fake.
public protocol LinkAPI: Sendable {
    func importBatch(vaultID: String, _ request: LinkImportRequest) async throws(LinkAPIError) -> LinkImportResponse
    func createVault(name: String) async throws(LinkAPIError) -> LinkRemoteVault
    func listFiles(vaultID: String) async throws(LinkAPIError) -> [LinkRemoteFile]
    func uploadFile(vaultID: String, path: String, data: Data, createOnly: Bool) async throws(LinkAPIError)
    /// `max_file_mb` of `GET /api/info`; 0 when unknown.
    func maxFileMB() async -> Int
    /// `PATCH /api/vaults/:vault/settings` with a JSON map (`vault.manage`).
    func patchSettings(vaultID: String, body: Data) async throws(LinkAPIError)
}

/// `LinkAPI` over the account's `LumiAPIClient` (REST + attachments).
public struct LumiLinkAPI: LinkAPI {
    public let client: LumiAPIClient
    public let session: URLSession

    public init(client: LumiAPIClient, session: URLSession = .shared) {
        self.client = client
        self.session = session
    }

    public func importBatch(vaultID: String, _ request: LinkImportRequest) async throws(LinkAPIError) -> LinkImportResponse {
        let body: Data
        do { body = try JSONEncoder().encode(request) } catch { throw .network("encode: \(error.localizedDescription)") }
        let raw: RawJSONResponse
        do {
            raw = try await client.rawJSON(method: "POST", path: "/api/vaults/\(vaultID.lowercased())/import", body: body)
        } catch {
            switch error {
            case .unauthorized: throw .unauthorized
            default: throw .network(error.localizedDescription)
            }
        }
        guard (200..<300).contains(raw.status) else {
            let retry = raw.headers["retry-after"].flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
            let code = (try? JSONDecoder().decode([String: String].self, from: raw.body))?["error"]
            throw .http(status: raw.status, retryAfter: retry, code: code)
        }
        do { return try JSONDecoder().decode(LinkImportResponse.self, from: raw.body) } catch {
            throw .network("decode: \(error.localizedDescription)")
        }
    }

    public func createVault(name: String) async throws(LinkAPIError) -> LinkRemoteVault {
        do {
            let v = try await client.createVault(name: name)
            return LinkRemoteVault(id: v.id.uuidString.lowercased(), name: v.name)
        } catch {
            throw Self.map(error)
        }
    }

    private func attachments(_ vaultID: String) async throws(LinkAPIError) -> AttachmentsClient {
        guard let base = await client.baseURL, let token = await client.token, let vault = UUID(uuidString: vaultID) else {
            throw .unauthorized
        }
        return AttachmentsClient(baseURL: base, token: token, vaultID: vault, session: session)
    }

    public func listFiles(vaultID: String) async throws(LinkAPIError) -> [LinkRemoteFile] {
        let c = try await attachments(vaultID)
        do {
            return try await c.list().map { LinkRemoteFile(path: $0.path, sha256: ($0.sha256 ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }
        } catch {
            throw Self.map(error)
        }
    }

    public func uploadFile(vaultID: String, path: String, data: Data, createOnly: Bool) async throws(LinkAPIError) {
        let c = try await attachments(vaultID)
        guard let mime = AttachmentKind.mime(for: path) else { throw .http(status: 415, retryAfter: nil, code: nil) }
        do { _ = try await c.put(path, data: data, mime: mime, create: createOnly) } catch { throw Self.map(error) }
    }

    public func patchSettings(vaultID: String, body: Data) async throws(LinkAPIError) {
        let raw: RawJSONResponse
        do {
            raw = try await client.rawJSON(method: "PATCH", path: "/api/vaults/\(vaultID.lowercased())/settings", body: body)
        } catch {
            switch error {
            case .unauthorized: throw .unauthorized
            default: throw .network(error.localizedDescription)
            }
        }
        guard (200..<300).contains(raw.status) else {
            let code = (try? JSONDecoder().decode([String: String].self, from: raw.body))?["error"]
            throw .http(status: raw.status, retryAfter: nil, code: code)
        }
    }

    public func maxFileMB() async -> Int {
        guard let base = await client.baseURL, let url = LumiAPIClient.endpoint(base, "/api/info"),
              let (data, _) = try? await session.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 0 }
        return obj["max_file_mb"] as? Int ?? 0
    }

    static func map(_ error: LumiAPIError) -> LinkAPIError {
        switch error {
        case .unauthorized: return .unauthorized
        case let .server(status, code, _): return .http(status: status, retryAfter: nil, code: code)
        case let .invalidResponse(status): return .http(status: status, retryAfter: nil, code: nil)
        case .accountLocked: return .unauthorized
        case let .network(m), let .decoding(m): return .network(m)
        }
    }

    static func map(_ error: AttachmentError) -> LinkAPIError {
        switch error {
        case .exists: return .fileExists
        case .unauthorized: return .unauthorized
        case .unsupportedType: return .http(status: 415, retryAfter: nil, code: nil)
        case .tooLarge: return .http(status: 413, retryAfter: nil, code: nil)
        case .server(let s): return .http(status: s, retryAfter: nil, code: nil)
        default: return .network("\(error)")
        }
    }
}
