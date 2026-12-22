import Foundation

/// Thin URLSession-backed REST client for talking to a `lumi-server`
/// instance. Owns the base URL + session token; both are mutable via actor
/// methods so the rest of the app sees a Sendable surface.
///
/// All requests:
/// * encode JSON bodies with `JSONEncoder()` (server expects camel_case
///   keys in the v2 spec — but the existing endpoints accept snake_case JSON;
///   we encode using the DTO's CodingKeys so each request DTO carries the
///   exact wire shape it needs).
/// * include `X-Lumi-Token` when a token is set.
/// * decode 2xx responses with `decoder`.
/// * map non-2xx responses through `decodeServerError` into `LumiAPIError`.
public actor LumiAPIClient {
    public private(set) var baseURL: URL?
    public private(set) var token: String?
    let session: URLSession
    /// Until when the server asked for no more requests (`Retry-After` on a
    /// 429 or a 503). Requests a person makes still go; what lumi asks by
    /// itself waits.
    private var pausedUntil: Date?

    public func pause() -> TimeInterval { max(0, pausedUntil?.timeIntervalSinceNow ?? 0) }

    /// Seconds or a date; an hour at most, whatever was asked.
    static func retryAfter(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let h = header?.trimmingCharacters(in: .whitespaces), !h.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let s = TimeInterval(h) ?? f.date(from: h)?.timeIntervalSince(now), s > 0 else { return nil }
        return min(s, 3600)
    }
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    /// Optional observer notified after every REST call. The accounts
    /// store uses it to track per-account `restHealth` (SPEC-LIVROS §4.2)
    /// without each call site reporting failures by hand.
    private var outcomeObserver: (@Sendable (Result<Void, LumiAPIError>) -> Void)?

    public init(session: URLSession = .shared) {
        self.session = session
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    /// One client per account (SPEC-LIVROS A1): base URL and token are fixed
    /// at construction. `setBaseURL` stays for legacy tests only.
    public init(baseURL: URL, token: String?, session: URLSession = .shared,
                outcomeObserver: (@Sendable (Result<Void, LumiAPIError>) -> Void)? = nil) {
        self.session = session
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
        self.baseURL = baseURL
        self.token = token
        self.outcomeObserver = outcomeObserver
    }

    /// Join a base URL (optionally with a path) and an absolute API path.
    public static func endpoint(_ baseURL: URL, _ path: String) -> URL? {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + (path.hasPrefix("/") ? path : "/" + path))
    }

    public func setOutcomeObserver(_ observer: (@Sendable (Result<Void, LumiAPIError>) -> Void)?) {
        self.outcomeObserver = observer
    }

    /// `GET /api/info` (public). New in SPEC-LIVROS §3.5; older servers
    /// answer 404, which callers treat as "unknown server identity".
    public func serverInfo() async throws(LumiAPIError) -> ServerInfo {
        try await request(method: "GET", path: "/api/info", body: nil as EmptyBody?, requireToken: false)
    }

    /// `GET /api/vaults/:vault/changes?after=N&limit=L` (SPEC-LIVROS §3.5).
    /// A 410 surfaces as `.server(status: 410, code: "resync_required", …)`;
    /// use `LumiAPIError.isResyncRequired` and `resyncHead(from:)`.
    public func vaultChanges(vaultID: UUID, after: Int64, limit: Int = 500) async throws(LumiAPIError) -> VaultChangesResponse {
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/changes?after=\(after)&limit=\(min(max(limit, 1), 1000))"
        return try await request(method: "GET", path: path, body: nil as EmptyBody?, requireToken: true)
    }

    public func setBaseURL(_ url: URL?) {
        self.baseURL = url
    }

    public func setToken(_ token: String?) {
        self.token = token
    }

    /// `POST /api/auth/login` — username + password, returns session token + user.
    public func login(username: String, password: String) async throws(LumiAPIError) -> SessionResponse {
        let body = LoginRequest(username: username, password: password)
        return try await request(method: "POST", path: "/api/auth/login", body: body, requireToken: false)
    }

    /// `POST /api/auth/register` — only allowed when the server's
    /// `RegistrationPolicy` is `open`; otherwise a 403 with code
    /// `registration_closed` is returned. `consent` is required if the server
    /// has `tos_version` / `privacy_version` configured — the values must
    /// match the server's current versions exactly (no legal-fetch endpoint
    /// exists yet on the server side). Pass empty strings when the server
    /// doesn't require consent.
    public func register(
        username: String,
        password: String,
        displayName: String,
        tosVersion: String,
        privacyVersion: String
    ) async throws(LumiAPIError) -> SessionResponse {
        let body = RegisterRequest(
            username: username,
            password: password,
            displayName: displayName,
            consent: ConsentBody(tosVersion: tosVersion, privacyVersion: privacyVersion)
        )
        return try await request(method: "POST", path: "/api/auth/register", body: body, requireToken: false)
    }

    /// `POST /api/auth/logout` — invalidates the current token server-side.
    /// Caller is still responsible for clearing local state.
    public func logout() async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(method: "POST", path: "/api/auth/logout", body: EmptyBody(), requireToken: true)
    }

    /// `POST /api/auth/logout {"scope": …}` (SPEC-LIVROS §8.1). `.device`
    /// also ends every session linked to this one on the server ("Sair
    /// neste Mac").
    public func logout(scope: LogoutScope) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(method: "POST", path: "/api/auth/logout",
                                                 body: LogoutRequest(scope: scope.rawValue), requireToken: true)
    }

    /// `POST /api/auth/device-links` (authenticated): a one-time code bound
    /// to the requester's PKCE challenge (SPEC-LIVROS §8.4).
    public func issueDeviceLink(challenge: String, label: String) async throws(LumiAPIError) -> DeviceLinkCode {
        try await request(method: "POST", path: "/api/auth/device-links",
                          body: DeviceLinkIssueRequest(challenge: challenge, label: label), requireToken: true)
    }

    /// `POST /api/auth/device-links/redeem` (public): exchanges the code and
    /// the PKCE verifier for a new session of this client. A refused code
    /// answers 401 `invalid_link` (surfaced as `.unauthorized`).
    public func redeemDeviceLink(code: String, verifier: String, label: String) async throws(LumiAPIError) -> SessionResponse {
        try await request(method: "POST", path: "/api/auth/device-links/redeem",
                          body: DeviceLinkRedeemRequest(code: code, verifier: verifier, label: label), requireToken: false)
    }

    /// `GET /api/users/me` — validates the current token and returns the user.
    public func currentUser() async throws(LumiAPIError) -> UserDTO {
        try await request(method: "GET", path: "/api/users/me", body: nil as EmptyBody?, requireToken: true)
    }

    /// `GET /api/invites/:token` — public preview, no auth required. Used
    /// to render a "join Work as Editor?" confirmation screen before the user
    /// commits.
    public func previewInvite(token: String) async throws(LumiAPIError) -> InvitePreview {
        try await request(method: "GET", path: "/api/invites/\(token)", body: nil as EmptyBody?, requireToken: false)
    }

    /// `POST /api/invites/:token/accept` (authenticated). Attaches membership
    /// to the user the client is currently signed in as. Server returns just
    /// the vault descriptor.
    public func acceptInviteAsExistingUser(token: String) async throws(LumiAPIError) -> AcceptedVault {
        let envelope: AcceptExistingResponse = try await request(method: "POST", path: "/api/invites/\(token)/accept", body: EmptyBody(), requireToken: true)
        return envelope.vault
    }

    /// `POST /api/invites/:token/accept` (signup variant). Used when no
    /// session exists yet — the server creates the user, attaches them to
    /// the invited vault, and returns a fresh session token. `acceptedAt`
    /// defaults to "now" if the caller doesn't provide one.
    public func acceptInviteWithSignup(
        token: String,
        username: String,
        password: String,
        displayName: String,
        tosVersion: String,
        privacyVersion: String,
        acceptedAt: Date = Date()
    ) async throws(LumiAPIError) -> AcceptedInviteSession {
        let body = AcceptSignupRequest(
            username: username,
            password: password,
            displayName: displayName,
            consent: AcceptSignupConsent(
                tosVersion: tosVersion,
                privacyVersion: privacyVersion,
                acceptedAt: acceptedAt
            )
        )
        let envelope: AcceptSignupResponse = try await request(method: "POST", path: "/api/invites/\(token)/accept", body: body, requireToken: false)
        return AcceptedInviteSession(token: envelope.token, expiresAt: envelope.expiresAt, vault: envelope.vault)
    }

    /// `GET /api/vaults` — list vaults the authenticated user is a member of.
    public func listVaults() async throws(LumiAPIError) -> [RemoteVault] {
        let envelope: VaultListResponse = try await request(method: "GET", path: "/api/vaults", body: nil as EmptyBody?, requireToken: true)
        return envelope.vaults
    }

    /// `GET /api/vaults/:vault` — vault detail.
    public func vaultDetail(id: UUID) async throws(LumiAPIError) -> RemoteVault {
        try await request(method: "GET", path: "/api/vaults/\(id.uuidString.lowercased())", body: nil as EmptyBody?, requireToken: true)
    }

    /// `POST /api/vaults` — create a new vault. Caller becomes its Admin.
    /// `slug` is optional; the server derives one from `name` when omitted.
    /// On slug collision the server returns 409 with code `slug_taken`.
    public func createVault(name: String, slug: String? = nil) async throws(LumiAPIError) -> RemoteVault {
        let body = CreateVaultRequest(name: name, slug: slug?.isEmpty == true ? nil : slug)
        return try await request(method: "POST", path: "/api/vaults", body: body, requireToken: true)
    }

    /// `PATCH /api/vaults/:vault` — rename. Capability `vault.manage` required.
    public func renameVault(vaultID: UUID, name: String) async throws(LumiAPIError) -> RemoteVault {
        let body = UpdateVaultRequest(name: name)
        return try await request(method: "PATCH", path: "/api/vaults/\(vaultID.uuidString.lowercased())", body: body, requireToken: true)
    }

    /// `DELETE /api/vaults/:vault` — destructive. Capability `vault.manage`
    /// required. Server returns 204.
    public func deleteVault(vaultID: UUID) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(
            method: "DELETE",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())",
            body: EmptyBody(),
            requireToken: true
        )
    }

    /// `POST /api/vaults/:vault/transfer-ownership` — owner only. Target must
    /// already be a member; the server returns the updated vault DTO with the
    /// new `owner_user_id`. Non-owners get 403; a non-member target gets a
    /// 400 validation error. Audited server-side as `vault.transfer`.
    public func transferOwnership(vaultID: UUID, newOwnerUserID: UUID) async throws(LumiAPIError) -> RemoteVault {
        let body = TransferOwnershipRequest(userID: newOwnerUserID.uuidString.lowercased())
        return try await request(
            method: "POST",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())/transfer-ownership",
            body: body,
            requireToken: true
        )
    }

    /// `POST /api/vaults/:vault/copies` — capability `vault.export` required.
    /// Forks the vault's current FS state + a fresh CRDT into a brand-new
    /// vault owned by `recipientUsername` (201 → the fork's vault DTO, with
    /// `copied_from` provenance). No membership, no live link — edits diverge
    /// permanently after creation. Unknown recipients surface as a 400 with
    /// code `recipient_not_found` (see `LumiAPIError.isRecipientNotFound`).
    public func copyVault(vaultID: UUID, recipientUsername: String) async throws(LumiAPIError) -> RemoteVault {
        let body = CopyVaultRequest(recipientUsername: recipientUsername)
        return try await request(
            method: "POST",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())/copies",
            body: body,
            requireToken: true
        )
    }

    /// `GET /api/vaults/:vault/members`.
    public func listMembers(vaultID: UUID) async throws(LumiAPIError) -> [RemoteMember] {
        let envelope: MemberListResponse = try await request(method: "GET", path: "/api/vaults/\(vaultID.uuidString.lowercased())/members", body: nil as EmptyBody?, requireToken: true)
        return envelope.members
    }

    /// `PATCH /api/vaults/:vault/members/:user` `{role_id}` — capability
    /// `members.manage`. 204; `owner_protected` / `sole_admin` come back as 409.
    public func changeMemberRole(vaultID: UUID, userID: UUID, roleID: UUID) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(
            method: "PATCH",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())/members/\(userID.uuidString.lowercased())",
            body: ChangeMemberRoleRequest(roleID: roleID.uuidString.lowercased()),
            requireToken: true
        )
    }

    /// `DELETE /api/vaults/:vault/members/:user` — capability `members.manage`.
    public func removeMember(vaultID: UUID, userID: UUID) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(
            method: "DELETE",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())/members/\(userID.uuidString.lowercased())",
            body: EmptyBody(),
            requireToken: true
        )
    }

    /// `GET /api/vaults/:vault/roles`.
    public func listRoles(vaultID: UUID) async throws(LumiAPIError) -> [RemoteRole] {
        let envelope: RoleListResponse = try await request(method: "GET", path: "/api/vaults/\(vaultID.uuidString.lowercased())/roles", body: nil as EmptyBody?, requireToken: true)
        return envelope.roles
    }

    /// `POST /api/vaults/:vault/invites` — capability `members.invite` required.
    public func createInvite(
        vaultID: UUID,
        roleID: UUID,
        maxUses: Int,
        expiresAt: Date,
        emailHint: String?
    ) async throws(LumiAPIError) -> CreatedInvite {
        let body = CreateInviteRequest(
            roleID: roleID.uuidString.lowercased(),
            maxUses: maxUses,
            expiresAt: expiresAt,
            emailHint: emailHint?.isEmpty == true ? nil : emailHint
        )
        return try await request(
            method: "POST",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())/invites",
            body: body,
            requireToken: true
        )
    }

    /// `GET /api/vaults/:vault/invites` — capability `members.invite` required.
    public func listInvites(vaultID: UUID) async throws(LumiAPIError) -> [VaultInvite] {
        let envelope: InviteListResponse = try await request(
            method: "GET",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())/invites",
            body: nil as EmptyBody?,
            requireToken: true
        )
        return envelope.invites
    }

    /// `DELETE /api/vaults/:vault/invites/:token` — capability `members.invite`
    /// required. Server responds 204; we synthesize an empty JSON body so the
    /// generic decoder is happy.
    public func revokeInvite(vaultID: UUID, token: String) async throws(LumiAPIError) {
        let _: EmptyResponse = try await request(
            method: "DELETE",
            path: "/api/vaults/\(vaultID.uuidString.lowercased())/invites/\(token)",
            body: EmptyBody(),
            requireToken: true
        )
    }

    /// `GET /api/vaults/:vault/audit?limit=&offset=` — capability `audit.read`
    /// required. Returns the paginated audit log.
    public func listAuditEntries(vaultID: UUID, limit: Int = 50, offset: Int = 0) async throws(LumiAPIError) -> AuditListResponse {
        var path = "/api/vaults/\(vaultID.uuidString.lowercased())/audit"
        var query: [String] = []
        if limit > 0 { query.append("limit=\(limit)") }
        if offset > 0 { query.append("offset=\(offset)") }
        if !query.isEmpty { path += "?" + query.joined(separator: "&") }
        return try await request(method: "GET", path: path, body: nil as EmptyBody?, requireToken: true)
    }

    /// `GET /api/vaults/:vault/notes?limit=&offset=` — capability `note.read`
    /// required. Returns the paginated list of notes (metadata only, no body).
    public func listNotes(vaultID: UUID, limit: Int = 50, offset: Int = 0) async throws(LumiAPIError) -> RemoteNoteListResponse {
        var path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes"
        var query: [String] = []
        if limit > 0 { query.append("limit=\(limit)") }
        if offset > 0 { query.append("offset=\(offset)") }
        if !query.isEmpty { path += "?" + query.joined(separator: "&") }
        return try await request(method: "GET", path: path, body: nil as EmptyBody?, requireToken: true)
    }

    /// `GET /api/vaults/:vault/notes/:id` — capability `note.read`. Note
    /// metadata only; `created_at` is the offline replica's lineage stamp.
    public func getNote(vaultID: UUID, noteID: String) async throws(LumiAPIError) -> RemoteNote {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)"
        return try await request(method: "GET", path: path, body: nil as EmptyBody?, requireToken: true)
    }

    /// `GET /api/vaults/:vault/notes/:id/content` — capability `note.read`
    /// required. Returns the full note payload: metadata + parsed
    /// frontmatter + raw body. The `frontmatter` JSON field is currently
    /// dropped by the client (E.1.2 slice 2 renders body only); slice 3 will
    /// surface it for the editor.
    public func getNoteContent(vaultID: UUID, noteID: String) async throws(LumiAPIError) -> RemoteNoteContent {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)/content"
        return try await request(method: "GET", path: path, body: nil as EmptyBody?, requireToken: true)
    }

    /// `GET /api/vaults/:vault/notes/:id/snapshot` — capability `note.read`
    /// required. Returns body text + base64 state vector. Slice 4d's
    /// canonical load path for server notes (replaces `getNoteContent`
    /// for editor-bound flows because the snapshot bundles the clock the
    /// next `applyDiff` save needs).
    public func getNoteSnapshot(vaultID: UUID, noteID: String) async throws(LumiAPIError) -> RemoteNoteSnapshot {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)/snapshot"
        return try await request(method: "GET", path: path, body: nil as EmptyBody?, requireToken: true)
    }

    /// `POST /api/vaults/:vault/notes/:id/diff` — capability `note.edit`
    /// required. Sends the full new body; the server CRDT computes the
    /// minimal (remove, insert) op against the current state, preserves
    /// concurrent edits, and returns the post-merge snapshot. Pass the
    /// `baseClock` you last observed (from snapshot or a prior diff) so
    /// the server can place the patch correctly; nil is acceptable for
    /// first-write-after-create when no prior clock was captured.
    public func applyNoteDiff(
        vaultID: UUID,
        noteID: String,
        baseClock: String?,
        baseState: String? = nil,
        text: String,
        origin: String = "apple-diff"
    ) async throws(LumiAPIError) -> RemoteNoteSnapshot {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)/diff"
        let body = ApplyDiffRequest(baseClock: baseClock, baseState: baseState, text: text, origin: origin)
        return try await request(method: "POST", path: path, body: body, requireToken: true)
    }

    /// `POST /api/vaults/:vault/notes/:id/diff` — capability `note.edit`
    /// required. Phase H slice 3 sibling of `applyNoteDiff`: instead of
    /// sending the full body text and letting the server compute the
    /// delta, the caller produces a lib0-v1 Y.Doc update locally (via
    /// `LumiCRDT.encodeDiff(againstStateVector:)`) and sends only those
    /// raw bytes. The server applies them directly via `doc.ApplyUpdate`,
    /// merges concurrent edits, and returns the same post-merge snapshot
    /// shape as the text path.
    ///
    /// `update` is wire-encoded as base64 because the diff endpoint
    /// accepts JSON only. Empty `update` is a no-op server-side (returns
    /// the current snapshot unchanged).
    public func applyNoteUpdate(
        vaultID: UUID,
        noteID: String,
        update: Data,
        origin: String = "apple-diff"
    ) async throws(LumiAPIError) -> RemoteNoteSnapshot {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)/diff"
        let body = ApplyUpdateRequest(update: update.base64EncodedString(), origin: origin)
        return try await request(method: "POST", path: path, body: body, requireToken: true)
    }

    /// `POST /api/vaults/:vault/notes/:id/ws-ticket` — mints a single-use
    /// (~30 s) ticket for the live-sync WebSocket upgrade (`?ticket=`),
    /// so the long-lived token never lands in a URL. Servers without the
    /// endpoint answer 404; callers then fall back to `?token=`.
    public func createWSTicket(vaultID: UUID, noteID: String, mode: SyncMode = .edit) async throws(LumiAPIError) -> WSTicket {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)/ws-ticket"
        // Edit tickets keep the empty body older servers expect; read
        // tickets (M2: Viewers, mirror books) ask {"mode":"read"}.
        if mode == .read {
            return try await request(method: "POST", path: path, body: WSTicketRequest(mode: mode.rawValue), requireToken: true)
        }
        return try await request(method: "POST", path: path, body: EmptyBody(), requireToken: true)
    }

    /// `PATCH /api/vaults/:vault/notes/:id {"publish": bool}` (M3, note.edit):
    /// sets / removes `publish: true` in the note's frontmatter. Canvas
    /// notes answer 400.
    public func setNotePublish(vaultID: UUID, noteID: String, publish: Bool) async throws(LumiAPIError) {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let urlPath = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)"
        let _: EmptyResponse = try await request(method: "PATCH", path: urlPath, body: PublishFlagRequest(publish: publish), requireToken: true)
    }

    /// `GET /api/vaults/:vault/federations` (M2; any member).
    public func listFederations(vaultID: UUID) async throws(LumiAPIError) -> [FederationLink] {
        let r: FederationListResponse = try await request(method: "GET", path: "/api/vaults/\(vaultID.uuidString.lowercased())/federations",
                                                          body: nil as EmptyBody?, requireToken: true)
        return r.federations
    }

    /// `POST /api/vaults/:vault/federation-invites` — a mirror invite,
    /// optionally a publish mirror (M3: needs vault.federate AND
    /// vault.manage; sever_policy defaults to purge for publish).
    public func createFederationInvite(vaultID: UUID, _ body: FederationInviteRequest) async throws(LumiAPIError) -> FederationInvite {
        try await request(method: "POST", path: "/api/vaults/\(vaultID.uuidString.lowercased())/federation-invites",
                          body: body, requireToken: true)
    }

    /// `POST /api/vaults/:vault/notes` — capability `note.create` required.
    /// Returns the new note's metadata row (matching the list endpoint
    /// shape). Server derives the slug id from `title`; tags default to an
    /// empty list when omitted.
    public func createNote(
        vaultID: UUID,
        title: String,
        body: String = "",
        tags: [String] = [],
        kind: String? = nil,
        frontmatter: [String: String]? = nil
    ) async throws(LumiAPIError) -> RemoteNote {
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes"
        let req = CreateNoteRequest(title: title, body: body, tags: tags, kind: kind, frontmatter: frontmatter)
        return try await request(method: "POST", path: path, body: req, requireToken: true)
    }

    /// `DELETE /api/vaults/:vault/notes/:id` — capability `note.delete`
    /// required. Server responds 204 No Content.
    public func deleteNote(vaultID: UUID, noteID: String) async throws(LumiAPIError) {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)"
        let _: EmptyResponse = try await request(method: "DELETE", path: path, body: EmptyBody(), requireToken: true)
    }

    /// `PATCH /api/vaults/:vault/notes/:id` — capability `note.edit` required
    /// (plus `note.move` if `path` is provided). Each field is optional; nil
    /// means "leave alone". Returns the updated note metadata DTO (matching
    /// the list endpoint's row shape) so the caller can refresh its cache.
    ///
    /// Slice 3 only wires `body`; title/path/tags surfaces land later.
    public func updateNote(
        vaultID: UUID,
        noteID: String,
        title: String? = nil,
        body: String? = nil,
        path: String? = nil,
        tags: [String]? = nil
    ) async throws(LumiAPIError) -> RemoteNote {
        let escaped = noteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noteID
        let urlPath = "/api/vaults/\(vaultID.uuidString.lowercased())/notes/\(escaped)"
        let body = UpdateNoteRequest(title: title, body: body, path: path, tags: tags)
        return try await request(method: "PATCH", path: urlPath, body: body, requireToken: true)
    }

    func request<Body: Encodable & Sendable, Response: Decodable & Sendable>(
        method: String,
        path: String,
        body: Body?,
        requireToken: Bool
    ) async throws(LumiAPIError) -> Response {
        do {
            let response: Response = try await performRequest(method: method, path: path, body: body, requireToken: requireToken)
            outcomeObserver?(.success(()))
            return response
        } catch {
            outcomeObserver?(.failure(error))
            throw error
        }
    }

    /// A raw JSON exchange for endpoints whose non-2xx answers carry a
    /// body the caller must read (the ops executor's `207` and flat error
    /// envelope, SPEC-OPS §10.3). Only transport failures throw
    /// (`.network`), plus `.unauthorized` for a 401 or a missing token.
    public func rawJSON(method: String, path: String, body: Data?, delivery: RequestDelivery? = nil) async throws(LumiAPIError) -> RawJSONResponse {
        guard let baseURL else { throw .network(message: "no server configured") }
        guard let url = Self.endpoint(baseURL, path) else { throw .network(message: "invalid path \(path)") }
        guard let token else { throw .unauthorized }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(token, forHTTPHeaderField: "X-Lumi-Token")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            delivery?.failed(error)
            outcomeObserver?(.failure(.network(message: error.localizedDescription)))
            throw .network(message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw .invalidResponse(status: -1) }
        delivery?.answered(http.statusCode)
        if http.statusCode == 401 {
            outcomeObserver?(.failure(.unauthorized))
            throw .unauthorized
        }
        outcomeObserver?(.success(()))
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
        }
        return RawJSONResponse(status: http.statusCode, body: data, headers: headers)
    }

    private func performRequest<Body: Encodable & Sendable, Response: Decodable & Sendable>(
        method: String,
        path: String,
        body: Body?,
        requireToken: Bool
    ) async throws(LumiAPIError) -> Response {
        guard let baseURL else {
            throw .network(message: "no server configured")
        }
        // String-join instead of `relativeTo:` so a base path
        // (`https://x.com/lumi`, SPEC-LIVROS §2.1) is preserved.
        guard let url = Self.endpoint(baseURL, path) else {
            throw .network(message: "invalid path \(path)")
        }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body, !(body is EmptyBody) {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                req.httpBody = try encoder.encode(body)
            } catch {
                throw .decoding(message: "failed to encode request body: \(error.localizedDescription)")
            }
        }
        if requireToken {
            guard let token else { throw .unauthorized }
            req.setValue(token, forHTTPHeaderField: "X-Lumi-Token")
        } else if let token {
            // Send the token even for non-required calls (e.g. logout after
            // re-issuing) — server ignores it if not needed.
            req.setValue(token, forHTTPHeaderField: "X-Lumi-Token")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw .network(message: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw .invalidResponse(status: -1)
        }

        if (200..<300).contains(http.statusCode) {
            if Response.self == EmptyResponse.self || data.isEmpty {
                // EmptyResponse decodes from an empty body fine if we hand it
                // a "null"; just synthesize one.
                let empty = "null".data(using: .utf8)!
                do {
                    return try decoder.decode(Response.self, from: empty)
                } catch {
                    throw .decoding(message: "expected empty body but decode failed: \(error.localizedDescription)")
                }
            }
            do {
                return try decoder.decode(Response.self, from: data)
            } catch {
                throw .decoding(message: error.localizedDescription)
            }
        }

        if [429, 503].contains(http.statusCode), let s = Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After")) {
            pausedUntil = Date().addingTimeInterval(s)
        }
        // 401, 423 account_locked, the `{ "error": code, "detail"? }`
        // envelope, or a bare status.
        throw LumiAPIError.fromResponse(status: http.statusCode, body: data,
                                        retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"))
    }
}

// MARK: - DTOs

public enum LogoutScope: String, Sendable {
    case session
    case device
}

struct LogoutRequest: Codable, Sendable {
    let scope: String
}

struct DeviceLinkIssueRequest: Codable, Sendable {
    let challenge: String
    let label: String
}

struct DeviceLinkRedeemRequest: Codable, Sendable {
    let code: String
    let verifier: String
    let label: String
    var client: String = lumiClientKind
}

/// The `client` kind every sign-in of this app declares (login, register,
/// device-link redeem; SPEC-OPS §10.5). The server stores it on the
/// session and derives the op origin (`op:apple`) from it; servers before
/// the ops layer ignore the field.
public let lumiClientKind = "apple"

/// Answer of `POST /api/auth/device-links`.
public struct DeviceLinkCode: Codable, Sendable, Equatable {
    public let code: String
    public let expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case code
        case expiresAt = "expires_at"
    }

    public init(code: String, expiresAt: Date?) {
        self.code = code
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt).flatMap(SessionResponse.parseISO8601)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        try c.encodeIfPresent(expiresAt.map(BooksFile.timestamp), forKey: .expiresAt)
    }
}

public struct LoginRequest: Codable, Sendable {
    public let username: String
    public let password: String
    public var client: String = lumiClientKind
}

public struct RegisterRequest: Codable, Sendable {
    public let username: String
    public let password: String
    public let displayName: String
    public let consent: ConsentBody
    public var client: String = lumiClientKind

    enum CodingKeys: String, CodingKey {
        case username
        case password
        case displayName = "display_name"
        case consent
        case client
    }
}

public struct ConsentBody: Codable, Sendable, Equatable {
    public let tosVersion: String
    public let privacyVersion: String

    enum CodingKeys: String, CodingKey {
        case tosVersion = "tos_version"
        case privacyVersion = "privacy_version"
    }
}

public struct SessionResponse: Codable, Sendable, Equatable {
    public let token: String
    public let expiresAt: Date?
    public let user: UserDTO
    /// `"mfa_enrolment"` on an enrolment-only session (SPEC-ENTERPRISE
    /// §13.3): the account must set up a second factor first.
    public var restricted: String? = nil

    enum CodingKeys: String, CodingKey {
        case token
        case expiresAt = "expires_at"
        case user
        case restricted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.token = try container.decode(String.self, forKey: .token)
        self.user = try container.decode(UserDTO.self, forKey: .user)
        self.restricted = (try? container.decodeIfPresent(String.self, forKey: .restricted)).flatMap { $0 }
        // Server emits RFC3339 with offset; tolerate the absence too. Try
        // with fractional seconds first (`.SSSSSSZ`), then without.
        if let raw = try container.decodeIfPresent(String.self, forKey: .expiresAt) {
            self.expiresAt = SessionResponse.parseISO8601(raw)
        } else {
            self.expiresAt = nil
        }
    }

    public init(token: String, expiresAt: Date?, user: UserDTO) {
        self.token = token
        self.expiresAt = expiresAt
        self.user = user
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(token, forKey: .token)
        try container.encode(user, forKey: .user)
        if let expiresAt {
            // Value-type FormatStyle is Sendable and doesn't need a cached
            // global formatter.
            let str = expiresAt.ISO8601Format(.iso8601(timeZone: .gmt))
            try container.encode(str, forKey: .expiresAt)
        }
    }

    static func parseISO8601(_ raw: String) -> Date? {
        // Try fractional first, then plain.
        if let d = try? Date(raw, strategy: .iso8601.year().month().day().dateTimeSeparator(.standard).time(includingFractionalSeconds: true).timeZone(separator: .omitted)) {
            return d
        }
        return try? Date(raw, strategy: .iso8601)
    }
}

public struct UserDTO: Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let username: String
    public let displayName: String

    enum CodingKeys: String, CodingKey {
        case id
        case username
        case displayName = "display_name"
    }

    public init(id: String, username: String, displayName: String) {
        self.id = id
        self.username = username
        self.displayName = displayName
    }
}

struct ServerErrorEnvelope: Decodable, Sendable {
    let error: String
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case error, detail, message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.error = try c.decode(String.self, forKey: .error)
        // Most endpoints hint via `detail`; the SPEC-V3 ownership-protection
        // envelope (`owner_protected`) ships its human-readable text as
        // `message`. Fold both into `detail` so callers see one field.
        if let detail = try c.decodeIfPresent(String.self, forKey: .detail) {
            self.detail = detail
        } else {
            self.detail = try c.decodeIfPresent(String.self, forKey: .message)
        }
    }
}

struct VaultListResponse: Decodable, Sendable {
    let vaults: [RemoteVault]
}

struct CreateVaultRequest: Codable, Sendable {
    let name: String
    let slug: String?
}

struct UpdateVaultRequest: Codable, Sendable {
    let name: String
}

/// Body for `POST /api/vaults/:vault/transfer-ownership`. The server takes
/// the target's user id as a canonical UUID string.
struct TransferOwnershipRequest: Codable, Sendable {
    let userID: String

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
    }
}

/// Body for `POST /api/vaults/:vault/copies` — SPEC-V3 share-a-copy.
struct CopyVaultRequest: Codable, Sendable {
    let recipientUsername: String

    enum CodingKeys: String, CodingKey {
        case recipientUsername = "recipient_username"
    }
}

struct ChangeMemberRoleRequest: Encodable, Sendable {
    let roleID: String
    enum CodingKeys: String, CodingKey { case roleID = "role_id" }
}

struct MemberListResponse: Decodable, Sendable {
    let members: [RemoteMember]
}

struct RoleListResponse: Decodable, Sendable {
    let roles: [RemoteRole]
}

/// Body for `POST /api/vaults/:vault/notes/:id/diff` — Phase H slice 3
/// raw-update shape. Mutually exclusive with `ApplyDiffRequest`: the
/// server rejects requests carrying both `text` and `update`. The
/// caller pre-computes the lib0-v1 Y.Doc update locally; the server
/// just applies + persists.
struct ApplyUpdateRequest: Encodable, Sendable {
    let update: String  // base64
    let origin: String

    enum CodingKeys: String, CodingKey {
        case update, origin
    }
}

/// Body for `POST /api/vaults/:vault/notes/:id/diff`. The server treats
/// `base_clock` as advisory in 2.2 (a hint about which CRDT history
/// position the diff is anchored to); we send it anyway so the wire
/// stays forward-compatible with the strict-conflict mode 4c will add.
/// `origin` labels the diff source for audit + WS broadcast filtering;
/// "apple-diff" is the canonical case for this client.
struct ApplyDiffRequest: Encodable, Sendable {
    let baseClock: String?
    var baseState: String? = nil
    let text: String
    let origin: String

    init(baseClock: String?, baseState: String? = nil, text: String, origin: String) {
        self.baseClock = baseClock
        self.baseState = baseState
        self.text = text
        self.origin = origin
    }

    enum CodingKeys: String, CodingKey {
        case baseClock = "base_clock"
        case baseState = "base_state"
        case text, origin
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // Omit when empty/nil so the server's `omitempty` JSON tag is
        // mirrored — keeps `base_clock` absent in the create-then-first-
        // save case where no prior clock has been observed.
        if let baseClock, !baseClock.isEmpty {
            try c.encode(baseClock, forKey: .baseClock)
        }
        if let baseState, !baseState.isEmpty {
            try c.encode(baseState, forKey: .baseState)
        }
        try c.encode(text, forKey: .text)
        try c.encode(origin, forKey: .origin)
    }
}

/// Body for `POST /api/vaults/:vault/notes`. Tags default to an empty
/// list (and are omitted from the wire when empty so the server's
/// `omitempty` JSON tag round-trips cleanly).
struct CreateNoteRequest: Encodable, Sendable {
    let title: String
    let body: String
    let tags: [String]
    /// `"canvas"` creates a JSON Canvas note (CRDT-CLIENT-PROTOCOL §13);
    /// omitted for markdown.
    var kind: String? = nil
    /// Extra frontmatter the server allow-lists on create: today only
    /// `kanban-plugin: board|basic` (a new Kanban board).
    var frontmatter: [String: String]? = nil

    enum CodingKeys: String, CodingKey {
        case title, body, tags, kind, frontmatter
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(body, forKey: .body)
        try c.encodeIfPresent(kind, forKey: .kind)
        if let frontmatter, !frontmatter.isEmpty { try c.encode(frontmatter, forKey: .frontmatter) }
        // Omit when empty so the JSON matches the server's `tags,omitempty`
        // tag — symmetric with how we'd receive it back.
        if !tags.isEmpty {
            try c.encode(tags, forKey: .tags)
        }
    }
}

/// Body for `PATCH /api/vaults/:vault/notes/:id`. All fields optional — the
/// server treats nil as "leave alone".
struct UpdateNoteRequest: Encodable, Sendable {
    let title: String?
    let body: String?
    let path: String?
    let tags: [String]?

    enum CodingKeys: String, CodingKey {
        case title, body, path, tags
    }

    func encode(to encoder: Encoder) throws {
        // Explicit encoder so nil fields are *omitted* rather than emitted
        // as `null` (the server treats nil and null differently — null
        // would mean "clear the field", we mean "don't touch it").
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let title { try c.encode(title, forKey: .title) }
        if let body { try c.encode(body, forKey: .body) }
        if let path { try c.encode(path, forKey: .path) }
        if let tags { try c.encode(tags, forKey: .tags) }
    }
}

struct WSTicketRequest: Encodable, Sendable { let mode: String }
struct PublishFlagRequest: Encodable, Sendable { let publish: Bool }
struct FederationListResponse: Decodable, Sendable { let federations: [FederationLink] }

struct EmptyBody: Codable, Sendable {}
struct EmptyResponse: Codable, Sendable {
    init(from decoder: Decoder) throws {
        // Tolerate null or empty objects equivalently.
        _ = try? decoder.singleValueContainer().decodeNil()
    }
}
