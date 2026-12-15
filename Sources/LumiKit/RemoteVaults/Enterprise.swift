import Foundation

// SPEC-ENTERPRISE (LUMI-154) on the Apple client, wave E8: the §5.5
// payload (book kind, owning group, effective access with `via` and
// `ceilings`), book grants for "Pessoas" (§6.1), step-up (§13.4) and the
// SSO handoff (§9.3). Every field is optional: a server without an
// organization sends none of them (§2) and the client behaves as before.

/// The owning group of a `group` book (`{"id","slug","name"}`).
public struct BookGroupRef: Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let slug: String
    public let name: String

    public init(id: String, slug: String, name: String) {
        self.id = id
        self.slug = slug
        self.name = name
    }
}

/// The caller's effective access to a book (§5.5, §6.6).
public struct BookAccessInfo: Codable, Sendable, Equatable, Hashable {
    /// `admin|edit|comment|read`.
    public let level: String
    public let readOnly: Bool
    /// Sorted sources: `owner`, `direct`, `group:<slug>`,
    /// `group-owner:<slug>`, `org`.
    public let via: [String]
    /// Ceilings that removed something: `archived`, `read_only_book`,
    /// `mirror`, `agent`.
    public let ceilings: [String]

    enum CodingKeys: String, CodingKey {
        case level, via, ceilings
        case readOnly = "read_only"
    }

    public init(level: String, readOnly: Bool, via: [String] = [], ceilings: [String] = []) {
        self.level = level
        self.readOnly = readOnly
        self.via = via
        self.ceilings = ceilings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decode(String.self, forKey: .level)
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        via = try c.decodeIfPresent([String].self, forKey: .via) ?? []
        ceilings = try c.decodeIfPresent([String].self, forKey: .ceilings) ?? []
    }
}

/// Book kinds (§5.1). Unknown values read as `standard`.
public enum BookKind: String, Sendable, Equatable {
    case standard, personal, group, org

    public init(wire: String?) { self = wire.flatMap(BookKind.init(rawValue:)) ?? .standard }
}

public enum EnterpriseAccess {
    /// The access level of a server book (§2.2 table, extended by §6.6):
    /// the server's `access` object wins when present; without it, the
    /// pre-enterprise role / `can_edit` rule. `revoked` (no access left)
    /// reads "sem acesso".
    public static func level(of vault: RemoteVault?, canEdit: Bool?, revoked: Bool = false) -> BookAccessLevel {
        if revoked { return .none }
        if vault?.isMirror == true { return .mirror }
        if let a = vault?.access {
            switch a.level {
            case "admin": return .admin
            case "edit": return a.readOnly ? .read : .edit
            case "comment": return .comments
            case "read": return .read
            default: break
            }
        }
        return BookAccessLevel.of(role: vault?.role, canEdit: canEdit ?? vault?.canEdit, mirror: false)
    }

    /// "via grupo Engenharia" (§6.6): said only when the access does not
    /// come from the person themselves (owner or direct membership).
    /// Groups are named by slug on the wire; the owning group's display
    /// name is used when it matches. "" when there is nothing to say.
    public static func viaPhrase(_ access: BookAccessInfo?, group: BookGroupRef? = nil) -> String {
        guard let via = access?.via, !via.isEmpty else { return "" }
        if via.contains("owner") || via.contains("direct") { return "" }
        func name(_ slug: String) -> String { group?.slug == slug ? group!.name : slug }
        var phrases: [String] = []
        for v in via {
            if v.hasPrefix("group-owner:") {
                phrases.append(L("books.access.via_group_owner", name(String(v.dropFirst("group-owner:".count)))))
            } else if v.hasPrefix("group:") {
                phrases.append(L("books.access.via_group", name(String(v.dropFirst("group:".count)))))
            } else if v == "org" {
                phrases.append(L("books.access.via_org"))
            }
        }
        guard let first = phrases.first else { return "" }
        return phrases.count == 1 ? first : L("books.access.via_more", first, phrases.count - 1)
    }

    /// The read-only seal's reason when a ceiling caused it: a book marked
    /// read-only, archived, or a mirror (§6.3). nil otherwise.
    public static func sealReason(_ access: BookAccessInfo?) -> String? {
        guard let c = access?.ceilings else { return nil }
        if c.contains("read_only_book") { return L("books.access.ceiling.read_only_book") }
        if c.contains("archived") { return L("books.access.ceiling.archived") }
        if c.contains("mirror") { return L("books.access.ceiling.mirror") }
        return nil
    }

    /// The kind word shown next to a book ("grupo Engenharia",
    /// "organização", "pessoal"); "" for standard books.
    public static func kindWord(kind: String?, group: BookGroupRef?) -> String {
        switch BookKind(wire: kind) {
        case .standard: return ""
        case .personal: return L("books.kind.personal")
        case .org: return L("books.kind.org")
        case .group: return group.map { L("books.kind.group_named", $0.name) } ?? L("books.kind.group")
        }
    }

    /// The whole access chip: the level's row word (SPEC-PARTE2 §2.2:
    /// nothing for admin and plain read, which shows as the seal), then
    /// the via phrase.
    public static func chip(level: BookAccessLevel, access: BookAccessInfo?, group: BookGroupRef?) -> String {
        let parts = [level.rowWord, viaPhrase(access, group: group)].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }
}

/// `vault.revoked` and offline replicas (SPEC-ENTERPRISE T24): only a
/// deleted book (or an unknown reason, old servers) offers the pending
/// texts for export; any lost access (removed, a group change, a hidden
/// folder, an unreadable federation) drops them without an export.
public enum RevokeReason {
    public static func offersExport(_ reason: String?) -> Bool {
        guard let reason, !reason.isEmpty else { return true }
        return reason == "deleted"
    }
}

// MARK: - Grants (§6.1, read-only list for "Pessoas")

/// One book grant (`GET /api/vaults/:vault/grants`). A guest sees other
/// groups as "Outro grupo" (the server omits their names).
public struct BookGrant: Decodable, Sendable, Equatable, Identifiable {
    public struct Group: Decodable, Sendable, Equatable {
        public let slug: String?
        public let name: String?
    }

    public let id: String
    /// `group|org|remote_group`.
    public let subjectKind: String
    public let role: String
    public let noInherit: Bool
    public let group: Group?

    enum CodingKeys: String, CodingKey {
        case id, role, group
        case subjectKind = "subject_kind"
        case noInherit = "no_inherit"
    }

    public init(id: String, subjectKind: String, role: String, noInherit: Bool = false, group: Group? = nil) {
        self.id = id
        self.subjectKind = subjectKind
        self.role = role
        self.noInherit = noInherit
        self.group = group
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        subjectKind = try c.decode(String.self, forKey: .subjectKind)
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        noInherit = try c.decodeIfPresent(Bool.self, forKey: .noInherit) ?? false
        group = try c.decodeIfPresent(Group.self, forKey: .group)
    }

    /// "Engenharia", "Toda a organização", "Outro grupo".
    public var subjectTitle: String {
        switch subjectKind {
        case "org": return L("books.grants.org")
        case "group":
            if let n = group?.name, !n.isEmpty { return n }
            if let s = group?.slug, !s.isEmpty { return s }
            return L("books.grants.other_group")
        default: return L("books.grants.other_group")
        }
    }

    /// "Editor · sem subgrupos" (`no_inherit`).
    public var detail: String {
        noInherit ? role + " · " + L("books.grants.no_inherit") : role
    }
}

private struct GrantsEnvelope: Decodable, Sendable {
    let grants: [BookGrant]
}

extension LumiAPIClient {
    /// `GET /api/vaults/:vault/grants` (session, membership is enough).
    /// nil when the server has no organization layer (404, `422
    /// org_required`): the section stays hidden.
    public func bookGrants(vaultID: UUID) async throws(LumiAPIError) -> [BookGrant]? {
        do {
            let env: GrantsEnvelope = try await request(
                method: "GET", path: "/api/vaults/\(vaultID.uuidString.lowercased())/grants",
                body: nil as EmptyBody?, requireToken: true)
            return env.grants
        } catch {
            switch error {
            case .server(404, _, _), .invalidResponse(404), .server(422, _, _): return nil
            default: throw error
            }
        }
    }
}

// MARK: - Step-up (§13.4, SPEC-ADMIN §7.3)

extension LumiAPIError {
    /// `428 step_up_required`: the action needs a fresh password (and the
    /// second factor once MFA ships) via `POST /api/auth/step-up`.
    public var isStepUpRequired: Bool {
        if case .server(428, _, _) = self { return true }
        return false
    }
}

private struct StepUpRequest: Encodable, Sendable {
    let password: String
}

private struct StepUpResponse: Decodable, Sendable {
    let expiresAt: String?
    enum CodingKeys: String, CodingKey { case expiresAt = "expires_at" }
}

extension LumiAPIClient {
    /// `POST /api/auth/step-up {password}` (session only). Marks this
    /// session as recently authenticated; the caller retries the refused
    /// action. A wrong password answers `invalid_credentials` (401, which
    /// this client surfaces as `.unauthorized`; callers must not sign the
    /// account out for it).
    public func stepUp(password: String) async throws(LumiAPIError) {
        let _: StepUpResponse = try await request(method: "POST", path: "/api/auth/step-up",
                                                  body: StepUpRequest(password: password), requireToken: true)
    }

    /// Step-up through a throwaway client with this one's server and
    /// token but no outcome observer: a wrong password (401) must not
    /// mark the account as needing sign-in.
    public func stepUpIsolated(password: String) async throws(LumiAPIError) {
        guard let base = baseURL, let token else { throw .unauthorized }
        let probe = LumiAPIClient(baseURL: base, token: token, session: session)
        try await probe.stepUp(password: password)
    }
}

/// Retry-once wrapper for actions the server may refuse with `428
/// step_up_required` (SPEC-ENTERPRISE §13.4): ask for the password,
/// step up, run the action again. `askPassword` returning nil cancels
/// (the original 428 is rethrown).
public enum StepUpGate {
    public static func run<T: Sendable>(
        client: LumiAPIClient,
        askPassword: @MainActor () async -> String?,
        _ action: () async throws(LumiAPIError) -> T
    ) async throws(LumiAPIError) -> T {
        do {
            return try await action()
        } catch where error.isStepUpRequired {
            guard let password = await askPassword(), !password.isEmpty else { throw error }
            try await client.stepUpIsolated(password: password)
            return try await action()
        }
    }
}
