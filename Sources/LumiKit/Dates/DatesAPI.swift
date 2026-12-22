import Foundation

// Server side of the dates layer (SPEC-DATES §5, §6): book settings,
// `lpc_` calendar tokens and agenda.read / daily.open through the
// executor. Calendar routes are sessions-only on the server.

/// One calendar subscription token (the secret is never listed).
public struct CalendarTokenInfo: Identifiable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var prefix: String
    public var books: [String]
    public var createdAt: String
    public var lastUsedAt: String?
}

/// A token just created: the secret is shown once.
public struct CreatedCalendarToken: Sendable {
    public var token: String
    public var path: String
    public var info: CalendarTokenInfo

    /// `https://host/api/calendars/<token>.ics`.
    public func url(serverURL: URL) -> URL? { URL(string: path, relativeTo: serverURL)?.absoluteURL }

    /// The `webcal://` form calendar apps subscribe to.
    public func webcal(serverURL: URL) -> String? {
        guard let u = url(serverURL: serverURL)?.absoluteString else { return nil }
        if u.hasPrefix("https://") { return "webcal://" + u.dropFirst("https://".count) }
        if u.hasPrefix("http://") { return "webcal://" + u.dropFirst("http://".count) }
        return nil
    }
}

public enum DatesAPIError: Error, Sendable, Equatable {
    case status(Int, String)
}

extension LumiAPIClient {
    private func dateJSON(_ method: String, _ path: String, _ body: JV? = nil) async throws -> (Int, JV?) {
        let data = body.map { Data(JSONText.stringify($0, indent: "").str.utf8) }
        let raw = try await rawJSON(method: method, path: path, body: data)
        let doc = raw.body.isEmpty ? nil : try? JV.parse(data: raw.body)
        guard (200..<300).contains(raw.status) else {
            let code = doc?["error"]?.s.str ?? "http_\(raw.status)"
            throw DatesAPIError.status(raw.status, doc?["message_pt"]?.s.str ?? code)
        }
        return (raw.status, doc)
    }

    /// A 2xx whose body is not a settings object (a proxy's page, a cut
    /// answer) is a failed read, never "a book with default settings".
    static func settingsAnswer(_ doc: JV?) throws -> BookDateSettings {
        guard let doc, doc.isObj else { throw BookSettingsFileError.unreadable }
        return BookDateSettings.from(json: doc)
    }

    /// `GET /api/vaults/:vault/settings` (defaults applied).
    public func bookSettings(vaultID: UUID) async throws -> BookDateSettings {
        let (_, doc) = try await dateJSON("GET", "/api/vaults/\(vaultID.uuidString.lowercased())/settings")
        return try Self.settingsAnswer(doc)
    }

    /// `PATCH /api/vaults/:vault/settings` (`vault.manage`).
    public func updateBookSettings(vaultID: UUID, _ s: BookDateSettings) async throws -> BookDateSettings {
        let (_, doc) = try await dateJSON("PATCH", "/api/vaults/\(vaultID.uuidString.lowercased())/settings", s.jv)
        return try Self.settingsAnswer(doc)
    }

    /// `PATCH /api/vaults/:vault/settings` with one section's body
    /// (`templates`/`rules`, `task_statuses`; SPEC-TEMPLATES §3,
    /// SPEC-PROJECTS §2.1). Sessions with `vault.manage` only.
    public func patchBookSettings(vaultID: UUID, _ body: JV) async throws -> BookDateSettings {
        let (_, doc) = try await dateJSON("PATCH", "/api/vaults/\(vaultID.uuidString.lowercased())/settings", body)
        return try Self.settingsAnswer(doc)
    }

    static func tokenInfo(_ v: JV) -> CalendarTokenInfo {
        func s(_ k: GS) -> String { v[k]?.s.str ?? "" }
        return CalendarTokenInfo(id: s("id"), name: s("name"), prefix: s("prefix"),
                                 books: (v["books"]?.arr ?? []).map(\.s.str), createdAt: s("created_at"),
                                 lastUsedAt: v["last_used_at"].flatMap { $0.isStr ? $0.s.str : nil })
    }

    /// `GET /api/calendars`.
    public func calendarTokens() async throws -> [CalendarTokenInfo] {
        let (_, doc) = try await dateJSON("GET", "/api/calendars")
        return (doc?["calendars"]?.arr ?? []).map(Self.tokenInfo)
    }

    /// `POST /api/calendars {name, books}`.
    public func createCalendarToken(name: String, books: [UUID]) async throws -> CreatedCalendarToken {
        let body = JV.obj(["name": .str(GS(name)), "books": .strs(books.map { GS($0.uuidString.lowercased()) })])
        let (_, doc) = try await dateJSON("POST", "/api/calendars", body)
        return CreatedCalendarToken(token: doc?["token"]?.s.str ?? "", path: doc?["path"]?.s.str ?? "",
                                    info: Self.tokenInfo(doc?["calendar"] ?? .emptyObj()))
    }

    /// `DELETE /api/calendars/:id`.
    public func revokeCalendarToken(id: String) async throws {
        _ = try await dateJSON("DELETE", "/api/calendars/\(id)")
    }
}

extension OpsExecutorClient {
    /// `agenda.read` on a server book (vault scope; items carry `note_id`).
    public func agenda(vaultID: UUID, query: Ops.AgendaQuery) async throws -> [Ops.AgendaItem] {
        let r = try await run(vaultID: vaultID, ops: [OpCall(op: "agenda.read", args: query.jv)])
        if let e = r.firstError { throw e }
        return (r.results.first?.result?["items"]?.arr ?? []).map(Ops.AgendaItem.from)
    }

    /// `daily.open`: the daily note's path and id (created on demand).
    public func dailyOpen(vaultID: UUID, date: String) async throws -> (path: String, noteID: String?, created: Bool) {
        let r = try await run(vaultID: vaultID, ops: [OpCall(op: "daily.open", args: .obj(["date": .str(GS(date))]))])
        if let e = r.firstError { throw e }
        let res = r.results.first
        let path = res?.result?["path"]?.s.str ?? ""
        let id = res?.steps?.arr.first?["id"].flatMap { $0.isStr ? $0.s.str : nil }
        return (path, id, res?.result?["created"]?.b ?? false)
    }
}
