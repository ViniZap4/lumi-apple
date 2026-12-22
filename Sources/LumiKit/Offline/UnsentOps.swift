import Foundation
import Observation

// Comments and issues written on a server book that the server has not
// taken yet (SPEC-QUADRO-VIVO §10.2, SPEC-PROJECTS-V2 §6.1). Each one is
// on disk before its first request, under the account and book it was
// written for, and only that account ever sends it. It leaves when the
// server accepts it. One the server refuses stays, with the reason, until
// its author decides. Any other answer (no connection, signed out, too
// many requests, a server in trouble) means "not now": it waits.

/// What an answer says about a text we sent.
public enum WriteAnswer: Equatable, Sendable {
    case accepted
    /// Not about the text: send it again later.
    case later
    /// The server read it and will not take it, now or later.
    case refused(String)

    static let laterStatus: Set<Int> = [401, 408, 425, 429]
    static let laterCodes: Set<String> = [
        "unauthorized", "token_expired", "rate_limited", "internal", "crdt_unavailable", "mfa_enrolment_required",
    ]

    public static func of(_ r: OpsResponse) -> WriteAnswer {
        if r.status == 413 { return .refused(L("sync.unsent.too_large")) }
        if (200..<300).contains(r.status), r.allOK { return .accepted }
        guard let e = r.firstError, refuses(status: r.status, code: e.code, reason: e.message) else { return .later }
        return .refused(e.localizedMessage)
    }

    public static func of(_ e: LumiAPIError) -> WriteAnswer {
        switch e {
        case let .server(status, code, detail):
            if status == 413 { return .refused(L("sync.unsent.too_large")) }
            return refuses(status: status, code: code, reason: detail ?? "") ? .refused(e.localizedMessage()) : .later
        case .invalidResponse(413): return .refused(L("sync.unsent.too_large"))
        case .network, .unauthorized, .decoding, .invalidResponse, .accountLocked: return .later
        }
    }

    /// 2xx carries the answer of one op inside an accepted request.
    static func refuses(status: Int, code: String, reason: String) -> Bool {
        guard (200..<300).contains(status) || (400..<500).contains(status), !laterStatus.contains(status) else { return false }
        // the same request is still running on the server
        if code == "conflict", reason.contains("still running") { return false }
        return !code.isEmpty && !laterCodes.contains(code)
    }
}

/// Whether a request may have reached the server although no answer came.
public final class RequestDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var arrived = false
    public init() {}

    public var mayHaveArrived: Bool { lock.withLock { arrived } }

    func failed(_ error: any Error) {
        let never: Set<URLError.Code> = [
            .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
            .internationalRoamingOff, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .appTransportSecurityRequiresSecureConnection,
        ]
        if let e = error as? URLError, never.contains(e.code) { return }
        lock.withLock { arrived = true }
    }

    /// 401 and 429 are said before anything is written.
    func answered(_ status: Int) {
        if status != 401, status != 429 { lock.withLock { arrived = true } }
    }
}

/// One comment or issue the server does not have yet.
public struct UnsentOp: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case comment, issue }

    public var id: String
    /// The idempotency key: the same request is never applied twice.
    public var key: String
    public var kind: Kind
    public var serverURL: String
    public var username: String
    public var vaultID: UUID
    /// The note a comment is for (its server id and its path).
    public var note: String?
    public var path: String?
    public var op: String
    /// The op's arguments, JSON, resolved when it was written.
    public var args: String
    /// What the person typed.
    public var text: String
    /// The thread a comment answers.
    public var re: String?
    public var wikiLinks: Bool
    public var createdAt: Date
    /// The first request under `key` that may have reached the server.
    public var attemptedAt: Date?
    /// The server's reason (nil: it waits).
    public var refused: String?

    public init(kind: Kind, account: AccountKey, vaultID: UUID, note: String? = nil, path: String? = nil, op: String, args: JV,
                text: String, re: String? = nil, wikiLinks: Bool = false, createdAt: Date = Date()) {
        id = ULID.make()
        key = ULID.make()
        self.kind = kind
        serverURL = account.serverURL
        username = account.username
        self.vaultID = vaultID
        self.note = note
        self.path = path
        self.op = op
        self.args = (try? JSONSerialization.data(withJSONObject: args.foundation, options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        self.text = text
        self.re = re
        self.wikiLinks = wikiLinks
        self.createdAt = createdAt
    }

    public var account: AccountKey { AccountKey(serverURL: serverURL, username: username) }

    var verbCall: ProjectVerbCall { ProjectVerbCall(op: op, args: call.args) }
    var call: OpCall { OpCall(op: op, note: note, args: (try? JV.parse(data: Data(args.utf8))) ?? .emptyObj()) }
}

/// One file per text: `<root>/a-<account>/<vault>/<id>.json`.
public struct UnsentStore: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    /// Beside the replicas (`Application Support/lumi/unsent`).
    public static let shared = UnsentStore(root: ReplicaStore.defaultRoot().deletingLastPathComponent()
        .appendingPathComponent("unsent", isDirectory: true))

    func url(_ op: UnsentOp) -> URL {
        root.appendingPathComponent("a-" + ReplicaStore.hex(op.account.keychainAccount, 32), isDirectory: true)
            .appendingPathComponent(op.vaultID.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent(op.id + ".json")
    }

    public func save(_ op: UnsentOp) throws {
        let u = url(op)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        var dir = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        try ReplicaStore.encoder.encode(op).write(to: u, options: ReplicaStore.writeOptions)
    }

    public func remove(_ op: UnsentOp) { try? FileManager.default.removeItem(at: url(op)) }

    /// Oldest first.
    public func all() -> [UnsentOp] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [UnsentOp] = []
        for case let u as URL in walker where u.pathExtension == "json" {
            if let data = try? Data(contentsOf: u), let op = try? ReplicaStore.decoder.decode(UnsentOp.self, from: data) { out.append(op) }
        }
        return out.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }
}

/// The queue of every account on this device, shared by all windows.
@MainActor
@Observable
public final class UnsentCenter {
    public enum Outcome {
        case sent(result: JV?, changeset: String?)
        /// No answer yet: it goes when the server is back.
        case waiting
        case refused(String)
        /// Discarded, or offered in an export, meanwhile.
        case gone
    }

    /// How long the server is trusted to remember a key (it keeps 24 h).
    static let keyLife: TimeInterval = 23 * 3600

    public private(set) var items: [UnsentOp]
    @ObservationIgnored let store: UnsentStore
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored private var running: [AccountKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var awaited: Set<String> = []
    @ObservationIgnored private var done: [String: Outcome] = [:]
    /// The account's own executor (nil: not signed in, everything waits).
    @ObservationIgnored public var executor: ((AccountKey) -> OpsExecutorClient?)?
    /// A text was accepted or refused with nobody waiting for the answer
    /// (sent again on reconnect, or "tentar de novo").
    @ObservationIgnored public var onSettled: ((UnsentOp, Outcome) -> Void)?

    public init(store: UnsentStore, now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.now = now
        items = store.all()
    }

    // MARK: reading

    public func items(_ account: AccountKey?, vault: UUID? = nil, kind: UnsentOp.Kind? = nil) -> [UnsentOp] {
        guard let account else { return [] }
        return items.filter { $0.account == account && (vault == nil || $0.vaultID == vault) && (kind == nil || $0.kind == kind) }
    }

    /// Accounts with something that waits.
    public var waitingAccounts: Set<AccountKey> { Set(items.filter { $0.refused == nil }.map(\.account)) }

    // MARK: writing

    /// Keep it before anything is sent. Throws when it cannot be written:
    /// the text then stays where it was typed.
    public func add(_ op: UnsentOp) throws {
        try store.save(op)
        items.append(op)
    }

    /// Send what waits for the account and say how this one went.
    public func submit(_ op: UnsentOp) async -> Outcome {
        awaited.insert(op.id)
        await send(op.account)
        awaited.remove(op.id)
        if let r = done.removeValue(forKey: op.id) { return r }
        guard let left = items.first(where: { $0.id == op.id }) else { return .gone }
        return left.refused.map(Outcome.refused) ?? .waiting
    }

    /// "Tentar de novo": the server gave a final answer to the old key, so
    /// this is a new request.
    public func retry(_ id: String) async {
        guard var op = items.first(where: { $0.id == id }) else { return }
        op.refused = nil
        op.attemptedAt = nil
        op.key = ULID.make()
        guard replace(op) else { return }
        await send(op.account)
    }

    public func discard(_ id: String) {
        guard let op = items.first(where: { $0.id == id }) else { return }
        store.remove(op)
        items.removeAll { $0.id == id }
    }

    /// Send every waiting text of the account, oldest first, whatever is on
    /// screen. One run at a time: who asks meanwhile gets the same one.
    public func send(_ account: AccountKey) async {
        if let t = running[account] { return await t.value }
        let t = Task { @MainActor in await self.run(account) }
        running[account] = t
        await t.value
    }

    private func run(_ account: AccountKey) async {
        defer { running[account] = nil }
        var tried = Set<String>()
        while let op = items.first(where: { $0.account == account && $0.refused == nil && !tried.contains($0.key) }) {
            tried.insert(op.key)
            guard let client = executor?(account), await step(op, client) else { return }
        }
    }

    /// False: stop here, the rest waits too.
    private func step(_ asked: UnsentOp, _ client: OpsExecutorClient) async -> Bool {
        var op = asked
        if let first = op.attemptedAt, now().timeIntervalSince(first) > Self.keyLife {
            switch await landed(op, since: first, client) {
            case .accepted?: finish(op, .sent(result: nil, changeset: nil)); return true
            case let .refused(why)?: refuse(op, why); return true
            case .later?: return false
            case nil:
                op.key = ULID.make()
                op.attemptedAt = nil
            }
        }
        // Written before the request: if the app quits, the answer is lost.
        let first = op.attemptedAt == nil
        if first { op.attemptedAt = now() }
        guard replace(op) else { return false }
        let delivery = RequestDelivery()
        do {
            let r = try await client.run(vaultID: op.vaultID, ops: [op.call], idempotencyKey: op.key,
                                         linkStyle: op.wikiLinks ? .wiki : .markdown, delivery: delivery)
            switch WriteAnswer.of(r) {
            case .accepted: finish(op, .sent(result: r.results.first?.result, changeset: r.changesetID)); return true
            case let .refused(why): refuse(op, why); return true
            case .later: break
            }
        } catch {}
        if first, !delivery.mayHaveArrived {
            op.attemptedAt = nil
            replace(op)
        }
        return false
    }

    /// The key is too old to be trusted: did it arrive? nil: no.
    private func landed(_ op: UnsentOp, since: Date, _ client: OpsExecutorClient) async -> WriteAnswer? {
        guard op.kind == .comment, let note = op.note else { return .refused(L("sync.unsent.unsure")) }
        guard let r = try? await client.run(vaultID: op.vaultID, ops: [OpCall(op: "comment.list", note: note)]) else { return .later }
        let answer = WriteAnswer.of(r)
        guard answer == .accepted else { return answer }
        guard let list = r.results.first?.result, list["threads"]?.isArr == true else { return .later }
        return Self.contains(list, op, since: since) ? .accepted : nil
    }

    /// `at` is a wall time in the book's zone, so the bound is 14 h loose.
    static func contains(_ list: JV, _ op: UnsentOp, since: Date) -> Bool {
        let floor = NoteStateStore.minute(since.addingTimeInterval(-14 * 3600), tz: TimeZone(identifier: "UTC")!)
        let body = op.text.trimmingCharacters(in: .whitespacesAndNewlines)
        func same(_ c: JV?) -> Bool {
            guard let c, c.isObj else { return false }
            return c["author"]?.s.str.lowercased() == op.username.lowercased() && c["agent"]?.b != true
                && c["body"]?.s.str.trimmingCharacters(in: .whitespacesAndNewlines) == body && (c["at"]?.s.str ?? "") >= floor
        }
        return (list["threads"]?.arr ?? []).contains { t in
            op.re == nil ? same(t["root"]) : (t["replies"]?.arr ?? []).contains(where: same)
        }
    }

    private func finish(_ op: UnsentOp, _ how: Outcome) {
        store.remove(op)
        items.removeAll { $0.id == op.id }
        if awaited.contains(op.id) { done[op.id] = how } else { onSettled?(op, how) }
    }

    private func refuse(_ op: UnsentOp, _ why: String) {
        var op = op
        op.refused = why
        if replace(op), !awaited.contains(op.id) { onSettled?(op, .refused(why)) }
    }

    /// Discarded or exported meanwhile: nothing is written back.
    @discardableResult
    private func replace(_ op: UnsentOp) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == op.id }) else { return false }
        guard (try? store.save(op)) != nil else { return false }
        items[i] = op
        return true
    }
}

// MARK: - Leaving this device

/// What happened to the typed texts of an account (or one of its books).
public struct UnsentLeaving: Equatable, Sendable {
    /// Kept as recovered texts, to export or discard.
    public var offered = 0
    /// Erased: the access that read their notes is gone (T24).
    public var dropped = 0
    /// Could not be written elsewhere: still where they were.
    public var kept = 0
}

extension UnsentCenter {
    /// Texts nobody sent yet: the queue and the comment drafts.
    public func unsentCount(account: AccountKey, vault: UUID? = nil, drafts: NoteStateStore) -> Int {
        items(account, vault: vault).count + drafts.drafts(account: account, vault: vault).count
    }

    /// The account or book leaves: each text becomes a recovered text
    /// (`offerExport`) or goes with the access that read it, never silently.
    @discardableResult
    public func leave(account: AccountKey, vault: UUID? = nil, reason: RecoveredNote.Reason, offerExport: Bool = true,
                      drafts: NoteStateStore, into replicas: ReplicaStore) -> UnsentLeaving {
        var out = UnsentLeaving()
        for op in items(account, vault: vault) {
            if offerExport {
                guard (try? replicas.saveRecovered(RecoveredNote(op, reason: reason))) != nil else { out.kept += 1; continue }
                out.offered += 1
            } else {
                out.dropped += 1
            }
            discard(op.id)
        }
        for d in drafts.drafts(account: account, vault: vault) {
            if offerExport {
                guard (try? replicas.saveRecovered(RecoveredNote(d, account: account, reason: reason))) != nil else { out.kept += 1; continue }
                out.offered += 1
            } else {
                out.dropped += 1
            }
            drafts.remove(d)
        }
        // read markers hold no text
        drafts.keepDrafts(account: account, vault: vault)
        return out
    }
}

extension RecoveredNote {
    init(_ op: UnsentOp, reason: Reason) {
        self.init(key: ReplicaKey(account: op.account, vaultID: op.vaultID, noteID: op.note ?? op.id),
                  title: op.kind == .issue ? L("sync.recovery.issue", op.text) : Self.commentTitle(op.path),
                  path: op.path, text: op.text, reason: reason, createdAt: op.createdAt, uploadable: false)
        kind = op.kind
    }

    init(_ d: NoteStateStore.Draft, account: AccountKey, reason: Reason) {
        self.init(key: ReplicaKey(account: account, vaultID: d.vaultID, noteID: d.state.path ?? ""),
                  title: Self.commentTitle(d.state.path), path: d.state.path, text: d.state.draft, reason: reason, uploadable: false)
        kind = .comment
    }

    private static func commentTitle(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return L("sync.recovery.comment") }
        return L("sync.recovery.comment_in", ((path as NSString).lastPathComponent as NSString).deletingPathExtension)
    }
}
