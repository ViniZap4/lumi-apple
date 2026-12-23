import Foundation

/// A raw JSON answer (`LumiAPIClient.rawJSON`): status, body, headers
/// (lower-cased names).
public struct RawJSONResponse: Sendable {
    public let status: Int
    public let body: Data
    public let headers: [String: String]
}

// MARK: - ULID

/// ULIDs (26 Crockford base-32 characters: 48-bit milliseconds + 80
/// random bits) for executor idempotency keys (SPEC-OPS §10.4) and
/// generated-id seeds.
public enum ULID {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    public static func make(now: Date = Date()) -> String {
        var rng = SystemRandomNumberGenerator()
        return make(millis: UInt64(max(0, now.timeIntervalSince1970 * 1000)), random: (rng.next(), rng.next()))
    }

    /// When `make` made it; nil: not one.
    static func date(of id: String) -> Date? {
        let c = Array(id.utf8)
        guard c.count == 26, c.allSatisfy(alphabet.contains) else { return nil }
        let millis = c.prefix(10).reduce(UInt64(0)) { $0 << 5 | UInt64(alphabet.firstIndex(of: $1) ?? 0) }
        return Date(timeIntervalSince1970: Double(millis) / 1000)
    }

    /// Deterministic form (tests): `random.0` supplies the high 16 bits of
    /// the 80 random bits, `random.1` the low 64.
    public static func make(millis: UInt64, random: (UInt64, UInt64)) -> String {
        var out = [UInt8](repeating: 0, count: 26)
        var t = millis & 0xFFFF_FFFF_FFFF
        for i in stride(from: 9, through: 0, by: -1) {
            out[i] = alphabet[Int(t & 31)]
            t >>= 5
        }
        // 80 bits: hi (16) + lo (64), 16 characters.
        var hi = random.0 & 0xFFFF
        var lo = random.1
        for i in stride(from: 25, through: 10, by: -1) {
            out[i] = alphabet[Int(lo & 31)]
            lo = (lo >> 5) | ((hi & 31) << 59)
            hi >>= 5
        }
        return String(decoding: out, as: UTF8.self)
    }
}

// MARK: - Wire shapes (SPEC-OPS §10.1, §10.3)

/// One op of an executor request.
public struct OpCall: @unchecked Sendable {
    public var op: String
    /// Note id or path; nil for multi-note and vault ops.
    public var note: String?
    /// The `crdt_epoch` the caller read (lineage check).
    public var epoch: String?
    public var args: JV

    public init(op: String, note: String? = nil, epoch: String? = nil, args: JV = .emptyObj()) {
        self.op = op
        self.note = note
        self.epoch = epoch
        self.args = args
    }

    var jv: JV {
        let o = JV.emptyObj()
        o.set("op", .str(op))
        if let note, !note.isEmpty { o.set("note", .str(note)) }
        if let epoch, !epoch.isEmpty { o.set("epoch", .str(epoch)) }
        o.set("args", args)
        return o
    }
}

/// One op's outcome.
public struct OpCallResult: @unchecked Sendable {
    public var ok: Bool
    public var op: String
    public var note: String?
    public var result: JV?
    public var crdtEpoch: String?
    public var stateVector: String?
    /// Multi-note ops: `[{note, id, create?, kind?, crdt_epoch, …}]`.
    public var steps: JV?
    /// Per-op error `{code, message_pt, details}`.
    public var error: OpError?
}

/// The executor's answer. `status` is 200, 207 (partial) or the status of
/// a whole-request error (`error` set, flat envelope).
public struct OpsResponse: @unchecked Sendable {
    public var status: Int
    public var changesetID: String?
    /// Revert answers: the changeset that was reverted.
    public var reverted: String?
    public var dryRun: Bool
    public var results: [OpCallResult]
    /// Whole-request error (flat `{error, message_pt, details}`).
    public var error: OpError?
    /// `Idempotent-Replayed: true` (a retried request the server had
    /// already applied).
    public var replayed: Bool
    /// The body named `results`: the executor itself answered.
    var hasResults = false

    /// This server does not have the op, or no executor at all. A 404 that
    /// names results is about a note that is not there.
    var lacksOp: Bool { status == 405 || status == 501 || status == 404 && !hasResults || firstError?.code == "unknown_op" }

    public var isPartial: Bool { status == 207 }
    public var allOK: Bool { error == nil && !results.isEmpty && results.allSatisfy(\.ok) }
    /// The first failure: the whole-request error, else the first op error.
    public var firstError: OpError? { error ?? results.first { !$0.ok }?.error }
}

/// The headless op path (SPEC-OPS §11): `POST /api/vaults/:vault/ops`
/// and `POST /api/changesets/:id/revert`. Live sessions never use it —
/// they plan locally (`OpsLive`). One ULID idempotency key per user
/// action; a transport failure or a 502/503/504 is retried with the same
/// key, so a lost response never applies twice.
public struct OpsExecutorClient: Sendable {
    public let client: LumiAPIClient
    public var maxAttempts: Int
    public var retryDelay: Duration

    public init(client: LumiAPIClient, maxAttempts: Int = 3, retryDelay: Duration = .milliseconds(400)) {
        self.client = client
        self.maxAttempts = max(1, maxAttempts)
        self.retryDelay = retryDelay
    }

    /// Run ops on one vault. `linkStyle` (SPEC-OPS §10.1) is sent only
    /// when it is `wiki`, so older servers keep working.
    public func run(vaultID: UUID, ops: [OpCall], idempotencyKey: String = ULID.make(),
                    dryRun: Bool = false, includeEdits: Bool = false,
                    linkStyle: LinkFormat = .markdown,
                    delivery: RequestDelivery? = nil) async throws(LumiAPIError) -> OpsResponse {
        let body = Self.requestBody(ops: ops, idempotencyKey: idempotencyKey, dryRun: dryRun, includeEdits: includeEdits,
                                    linkStyle: linkStyle)
        let path = "/api/vaults/\(vaultID.uuidString.lowercased())/ops"
        return try await send(path: path, body: body, delivery: delivery)
    }

    /// Undo a changeset (§12). The revert is itself a changeset.
    public func revert(changesetID: String) async throws(LumiAPIError) -> OpsResponse {
        let id = changesetID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? changesetID
        return try await send(path: "/api/changesets/\(id)/revert", body: Data("{}".utf8))
    }

    static func requestBody(ops: [OpCall], idempotencyKey: String, dryRun: Bool, includeEdits: Bool,
                            linkStyle: LinkFormat = .markdown) -> Data {
        var obj: [String: Any] = [
            "idempotency_key": idempotencyKey,
            "ops": ops.map(\.jv.foundation),
        ]
        if linkStyle == .wiki { obj["link_style"] = "wiki" }
        if dryRun { obj["dry_run"] = true }
        if includeEdits { obj["include_edits"] = true }
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    private func send(path: String, body: Data, delivery: RequestDelivery? = nil) async throws(LumiAPIError) -> OpsResponse {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let raw = try await client.rawJSON(method: "POST", path: path, body: body, delivery: delivery)
                if [502, 503, 504].contains(raw.status), attempt < maxAttempts {
                    try? await Task.sleep(for: retryDelay * attempt)
                    continue
                }
                return Self.decode(raw)
            } catch {
                // a server that hangs is not asked again at once
                guard case .network = error, attempt < maxAttempts, delivery?.timedOut != true else { throw error }
                try? await Task.sleep(for: retryDelay * attempt)
            }
        }
    }

    /// Decode a response (pure; unit-tested): the flat whole-request
    /// envelope, per-op error objects, 207.
    public static func decode(_ raw: RawJSONResponse) -> OpsResponse {
        var out = OpsResponse(status: raw.status, changesetID: nil, reverted: nil, dryRun: false, results: [],
                              error: nil, replayed: raw.headers["idempotent-replayed"]?.lowercased() == "true")
        guard let doc = try? JV.parse(data: raw.body), doc.isObj else {
            if !(200..<300).contains(raw.status) {
                out.error = OpError(code: raw.status == 429 ? "rate_limited" : "internal",
                                    message: "HTTP \(raw.status)")
            }
            return out
        }
        out.changesetID = doc["changeset_id"].flatMap { $0.isStr ? $0.s.str : nil }
        out.reverted = doc["reverted"].flatMap { $0.isStr ? $0.s.str : nil }
        out.dryRun = doc["dry_run"]?.b ?? false
        if let code = doc["error"], code.isStr, !code.s.isEmpty {
            out.error = OpError(code: code.s.str, message: doc["details"]?["reason"]?.s.str ?? "",
                                details: doc["details"], messagePT: doc["message_pt"].flatMap { $0.isStr && !$0.s.isEmpty ? $0.s.str : nil })
        }
        out.hasResults = doc["results"]?.isArr == true
        for r in doc["results"]?.arr ?? [] {
            var e: OpError?
            if let x = r["error"], x.isObj {
                let code = x["code"]?.s.str ?? "internal"
                e = OpError(code: code, message: x["details"]?["reason"]?.s.str ?? "", details: x["details"],
                            messagePT: x["message_pt"].flatMap { $0.isStr && !$0.s.isEmpty ? $0.s.str : nil })
            }
            func str(_ k: GS) -> String? { r[k].flatMap { $0.isStr ? $0.s.str : nil } }
            out.results.append(OpCallResult(ok: r["ok"]?.b ?? false, op: str("op") ?? "", note: str("note"),
                                            result: r["result"], crdtEpoch: str("crdt_epoch"),
                                            stateVector: str("state_vector"), steps: r["steps"], error: e))
        }
        if out.error == nil, !(200..<300).contains(raw.status), raw.status != 207 {
            out.error = out.results.first { !$0.ok }?.error ?? OpError(code: "internal", message: "HTTP \(raw.status)")
        }
        return out
    }
}
