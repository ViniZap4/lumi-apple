import Foundation

/// One op the model asked for, after the catalog split it.
public struct AIOpCall: Sendable, Equatable {
    public let op: String
    public let note: String?
    /// The op args, a JSON object.
    public let args: String
    public let read: Bool
    public let destructive: Bool

    public init(op: String, note: String?, args: String, read: Bool, destructive: Bool) {
        self.op = op
        self.note = note
        self.args = args
        self.read = read
        self.destructive = destructive
    }
}

/// A person must decide before the op runs (SPEC-AI §6.3).
public struct AIApprovalWait: Sendable, Equatable {
    /// Server books: the `lcf_` id (the app's confirmation overlay shows
    /// it). nil for a local book (the panel asks inline).
    public let confirmationID: String?
    public let reasons: [String]
    public let expiresAt: Date?
    public let addsRemoteURLs: Bool

    public init(confirmationID: String?, reasons: [String], expiresAt: Date?, addsRemoteURLs: Bool = false) {
        self.confirmationID = confirmationID
        self.reasons = reasons
        self.expiresAt = expiresAt
        self.addsRemoteURLs = addsRemoteURLs
    }
}

public enum AIOpStatus: Sendable, Equatable {
    /// `result`: compact JSON for the model.
    case ok(result: String, changesetID: String?, notes: [String])
    case failed(String, code: String)
    /// A person said no: nothing changed.
    case denied
    case cancelled
}

/// Carries out ops for the conversation loop: the server executor with
/// the run's `lpk_` (bound books, origin `ai:mac` derived by the server)
/// or the in-process planners (local books).
@MainActor
public protocol AIToolExecutor: AnyObject {
    /// Ops this executor can run (the catalog filter).
    func supports(_ op: String) -> Bool
    /// Run one op. `awaiting` is called (once) when a person must approve
    /// before anything is applied.
    func execute(_ call: AIOpCall, tainted: Bool, awaiting: @escaping @MainActor (AIApprovalWait) -> Void) async -> AIOpStatus
}

// MARK: - Server books

/// The HTTP seam (tests swap it).
public protocol AIHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data)
}

public struct URLSessionAITransport: AIHTTPTransport {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }
    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let (data, resp) = try await session.data(for: request)
        return ((resp as? HTTPURLResponse)?.statusCode ?? -1, data)
    }
}

/// `POST /api/vaults/:vault/ops` as the agent (`Authorization: Bearer
/// lpk_…`, `Lumi-Agent-Run`; SPEC-AI §2.3). A separate code path from the
/// app's session client: the `lpk_` never approves anything, and the
/// session never runs agent ops. On `409 needs_confirmation` it reports
/// the wait, polls `GET /api/ai/confirmations/:id` at ≤ 1/s, and re-sends
/// the SAME request (same idempotency key, same body) with the
/// `confirm_token` once (§6.3). The token never reaches the model.
@MainActor
public final class ServerAgentExecutor: AIToolExecutor {
    public let baseURL: URL
    public let vaultID: String
    public let runID: String
    private let token: String
    private let transport: AIHTTPTransport
    private let pollInterval: Duration
    /// Server-only ops cannot run elsewhere; every registry op runs here.
    public func supports(_ op: String) -> Bool { true }
    /// Called on 401 (token revoked or expired): the app re-mints.
    public var onUnauthorized: (() -> Void)?

    public init(baseURL: URL, vaultID: String, token: String, runID: String = ULID.make(),
                transport: AIHTTPTransport = URLSessionAITransport(), pollInterval: Duration = .seconds(1)) {
        self.baseURL = baseURL
        self.vaultID = vaultID.lowercased()
        self.token = token
        self.runID = runID
        self.transport = transport
        self.pollInterval = pollInterval
    }

    func request(_ method: String, _ path: String, body: Data?) -> URLRequest? {
        guard let url = LumiAPIClient.endpoint(baseURL, path) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue(runID, forHTTPHeaderField: "Lumi-Agent-Run")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
        }
        return r
    }

    static func body(_ call: AIOpCall, key: String, confirmToken: String?) -> Data {
        let op = JV.emptyObj()
        op.set("op", .str(call.op))
        if let n = call.note, !n.isEmpty { op.set("note", .str(n)) }
        op.set("args", (try? JV.parse(call.args)) ?? .emptyObj())
        let o = JV.emptyObj()
        if let confirmToken { o.set("confirm_token", .str(confirmToken)) }
        o.set("idempotency_key", .str(key))
        o.set("ops", .arr([op]))
        return Data(JSONText.stringify(o, indent: "").str.utf8)
    }

    public func execute(_ call: AIOpCall, tainted: Bool, awaiting: @escaping @MainActor (AIApprovalWait) -> Void) async -> AIOpStatus {
        let key = ULID.make()
        var confirm: String?
        var waited = false
        while true {
            if Task.isCancelled { return .cancelled }
            guard let req = request("POST", "/api/vaults/\(vaultID)/ops", body: Self.body(call, key: key, confirmToken: confirm)) else {
                return .failed(L("ai.exec.bad_server_url"), code: "internal")
            }
            let status: Int, data: Data
            do { (status, data) = try await transport.send(req) } catch {
                if Task.isCancelled { return .cancelled }
                return .failed(L("ai.exec.network"), code: "network")
            }
            if status == 401 {
                onUnauthorized?()
                return .failed(L("ai.exec.unauthorized"), code: "unauthorized")
            }
            let resp = OpsExecutorClient.decode(RawJSONResponse(status: status, body: data, headers: [:]))
            if let e = resp.error, e.code == "needs_confirmation" {
                guard !waited, let tok = e.details?["confirm_token"]?.s.str, !tok.isEmpty,
                      let id = e.details?["confirmation_id"]?.s.str, !id.isEmpty else {
                    return .failed(L("ai.exec.approval_stale"), code: "confirmation_expired")
                }
                let wait = AIApprovalWait(confirmationID: id,
                                          reasons: (e.details?["reasons"]?.arr ?? []).map(\.s.str),
                                          expiresAt: AIDate.parse(e.details?["expires_at"]?.s.str),
                                          addsRemoteURLs: e.details?["adds_remote_urls"]?.b ?? false)
                awaiting(wait)
                switch await poll(id, until: wait.expiresAt ?? Date().addingTimeInterval(AIConfirmationRequest.ttl)) {
                case "approved":
                    confirm = tok
                    waited = true
                    continue
                case "denied": return .denied
                case "cancelled": return .cancelled
                default: return .failed(L("ai.exec.approval_expired"), code: "confirmation_expired")
                }
            }
            if let e = resp.error {
                if e.code == "confirmation_denied" { return .denied }
                return .failed(Self.uiMessage(e), code: e.code)
            }
            guard let r = resp.results.first else { return .failed(L("ai.exec.empty_response"), code: "internal") }
            if !r.ok { return .failed(r.error.map(Self.uiMessage) ?? L("ai.exec.op_failed"), code: r.error?.code ?? "internal") }
            let out = JV.emptyObj()
            out.set("ok", .bool(true))
            if let res = r.result { out.set("result", res) }
            if let cs = resp.changesetID { out.set("changeset_id", .str(cs)) }
            var notes: [String] = []
            if let n = r.note { notes.append(n) }
            for s in r.steps?.arr ?? [] { if let n = s["note"]?.s.str, !n.isEmpty { notes.append(n) } }
            return .ok(result: JSONText.stringify(out, indent: "").str, changesetID: resp.changesetID, notes: notes)
        }
    }

    /// `GET /api/ai/confirmations/:id` at ≤ 1/s until decided or expired.
    func poll(_ id: String, until expiry: Date) async -> String {
        let deadline = expiry.addingTimeInterval(5)
        while Date() < deadline {
            do { try await Task.sleep(for: pollInterval) } catch { return "cancelled" }
            guard let req = request("GET", "/api/ai/confirmations/\(LumiAPIClient.pathSegment(id))", body: nil),
                  let (status, data) = try? await transport.send(req), status == 200,
                  let doc = try? JV.parse(data: data) else { continue }
            let s = doc["status"]?.s.str ?? "pending"
            if s != "pending" { return s }
        }
        return "expired"
    }
}

// MARK: - Local books

/// What a local (folder) book offers the in-process executor. The app
/// implements it over its files; an open note is edited through its
/// editor (one `ai:mac` transaction, one undo step).
@MainActor
public protocol AILocalBookHost: AnyObject {
    /// Resolve a note reference ("inbox", "projetos/x.md") to its path and
    /// whole file text (frontmatter included).
    func readNote(_ ref: String) -> (path: String, text: String)?
    /// Apply sequential edits to the note at `path`.
    func applyEdits(path: String, _ edits: [TextEdit]) throws
    /// Create a note; returns its path.
    func createNote(path: String, text: String) throws -> String
    /// Every note path of the book (book-relative).
    func notePaths() -> [String]
    /// Full-text search: (path, title, snippet).
    func search(_ query: String, limit: Int) -> [(path: String, title: String, snippet: String)]
}

/// Plans ops in-process for a local book (SPEC-AI §1: local-only books
/// never touch the server). Destructive ops ask the person through
/// `confirm` before anything is written.
@MainActor
public final class LocalPlannerExecutor: AIToolExecutor {
    /// Strong: nothing else retains the host (it holds the app weakly, so
    /// no cycle); a weak reference here dropped it at once and every call
    /// failed "The book was closed." (LUMI-201).
    public var host: AILocalBookHost?
    /// Ask a person (the panel's inline card). True = approved.
    public var confirm: (@MainActor (AIApprovalWait) async -> Bool)?

    /// Multi-note ops that only create notes (no rewrite of another note).
    static let createOps: Set<String> = ["note.create", "canvas.create"]

    public init(host: AILocalBookHost, confirm: (@MainActor (AIApprovalWait) async -> Bool)? = nil) {
        self.host = host
        self.confirm = confirm
    }

    public func supports(_ op: String) -> Bool {
        op == "search" || Self.createOps.contains(op) || OpsRegistry.entry(op)?.scope == "note"
    }

    public func execute(_ call: AIOpCall, tainted: Bool, awaiting: @escaping @MainActor (AIApprovalWait) -> Void) async -> AIOpStatus {
        guard let host else { return .failed(L("ai.exec.book_closed"), code: "internal") }
        guard supports(call.op) else { return .failed(L("ai.exec.unsupported_local"), code: "unsupported") }
        let args = (try? JV.parse(call.args)) ?? .emptyObj()
        if call.op == "search" {
            let q = args["query"]?.s.str ?? args["q"]?.s.str ?? ""
            let limit = Int(args["limit"]?.n ?? 10)
            let rows = host.search(q, limit: max(1, min(limit, 30)))
            let out = JV.obj(["results": .arr(rows.map { .obj(["path": .str($0.path), "title": .str($0.title), "snippet": .str($0.snippet)]) })])
            return .ok(result: JSONText.stringify(out, indent: "").str, changesetID: nil, notes: [])
        }
        // Writes: a person first when destructive (or tainted, §6.3).
        if AIInAppGate.needsConfirmation(destructive: call.destructive, read: call.read, tainted: tainted) {
            var reasons: [String] = []
            if call.destructive { reasons.append("destructive") }
            if tainted { reasons.append("tainted") }
            let wait = AIApprovalWait(confirmationID: nil, reasons: reasons, expiresAt: Date().addingTimeInterval(AIConfirmationRequest.ttl))
            awaiting(wait)
            guard let confirm else { return .denied }
            guard await confirm(wait) else { return Task.isCancelled ? .cancelled : .denied }
        }
        do {
            if Self.createOps.contains(call.op) {
                let ctx = OpsLive.context(kind: "markdown", frontmatter: "inline")
                let input = MultiIn(paths: host.notePaths().map { GS($0) })
                let out = try Ops.runMulti(call.op, input, args, ctx)
                guard out.steps.allSatisfy(\.create) else {
                    return .failed(L("ai.exec.unsupported_local"), code: "unsupported")
                }
                var created: [String] = []
                for s in out.steps where s.create {
                    let text = try OpsEdits.applyWire(GS(""), s.edits).str
                    created.append(try host.createNote(path: s.note.str, text: text))
                }
                let res = JV.emptyObj()
                res.set("ok", .bool(true))
                if let r = out.result { res.set("result", r) }
                return .ok(result: JSONText.stringify(res, indent: "").str, changesetID: nil, notes: created)
            }
            guard let ref = call.note, let note = host.readNote(ref) else {
                return .failed(L("ai.exec.note_not_found", call.note ?? ""), code: "not_found")
            }
            let kind = note.path.lowercased().hasSuffix(".canvas") ? "canvas" : (Self.isBoard(note.text) ? "board" : "markdown")
            let ctx = OpsLive.context(kind: kind, frontmatter: "inline", meta: Ops.readFrontmatter(GS(note.text)))
            let r = try OpsLive.plan([OpRequest(call.op, args)], text: note.text, ctx: ctx)
            if !call.read, r.changed { try host.applyEdits(path: note.path, r.sequential) }
            let res = JV.emptyObj()
            res.set("ok", .bool(true))
            if let first = r.outputs.first?.result { res.set("result", first) }
            return .ok(result: JSONText.stringify(res, indent: "").str, changesetID: nil, notes: call.read ? [] : [note.path])
        } catch let e as OpError {
            return .failed(Self.uiMessage(e), code: e.code)
        } catch {
            return .failed(L("ai.exec.write_failed", error.localizedDescription), code: "io")
        }
    }

    /// Obsidian Kanban frontmatter (`kanban-plugin:`).
    static func isBoard(_ text: String) -> Bool {
        text.hasPrefix("---") && text.prefix(600).contains("kanban-plugin:")
    }
}

extension AIToolExecutor {
    /// The server's error in the UI language: its English `message` when
    /// the app runs in English, else `message_pt` (codes stay as they are).
    static func uiMessage(_ e: OpError) -> String {
        L10n.current == .en && !e.message.isEmpty ? e.message : e.messagePT
    }
}
