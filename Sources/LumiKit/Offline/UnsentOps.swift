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

    /// The account (or the connection) is what waits: nothing else of it
    /// would go now. Any other "later" may be about this one text.
    static func stopsAccount(status: Int, code: String) -> Bool {
        [401, 408, 429, 504].contains(status) || ["unauthorized", "token_expired", "rate_limited"].contains(code)
    }

    static func stopsAccount(_ e: LumiAPIError) -> Bool {
        switch e {
        case .unauthorized, .accountLocked, .network: return true
        case let .server(status, code, _): return stopsAccount(status: status, code: code)
        case .decoding, .invalidResponse: return false
        }
    }
}

/// Whether a request may have reached the server although no answer came.
public final class RequestDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var arrived = false
    private var lost = false
    private var hung = false
    private var lostEarlier = false
    public init() {}

    /// The last word was a timeout: the server hangs.
    var timedOut: Bool { lock.withLock { hung } }

    public var mayHaveArrived: Bool { lock.withLock { arrived } }
    /// A try that may have been applied got no clear answer. What a later
    /// try of the same request was told does not change that.
    public var lostAnswer: Bool { lock.withLock { lost } }
    /// The same, of a try before the last one: the last answer, however
    /// clear, says nothing about that one.
    var lostBeforeLast: Bool { lock.withLock { lostEarlier } }

    func failed(_ error: any Error) {
        let never: Set<URLError.Code> = [
            .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
            .internationalRoamingOff, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .appTransportSecurityRequiresSecureConnection,
        ]
        lock.withLock {
            lostEarlier = lost
            if let e = error as? URLError, never.contains(e.code) { return }
            (arrived, lost, hung) = (true, true, (error as? URLError)?.code == .timedOut)
        }
    }

    /// 401 and 429 are said before anything is written.
    func answered(_ status: Int) {
        lock.withLock {
            lostEarlier = lost
            guard status != 401, status != 429 else { return }
            arrived = true
            if status >= 500 { lost = true }
        }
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
    /// The first request that may have reached the server with its answer
    /// lost (nil: it never left, or every answer came).
    public var attemptedAt: Date?
    /// Look for it on the note before it is sent again.
    var recheck: Bool?
    /// Ids of comments that answer for another text of this device.
    var taken: [String]?
    /// The server's reason (nil: it waits).
    public var refused: String?
    /// It keeps failing for a reason that is not about the text.
    public var trouble: Trouble?
    /// It got no answer, and then the server took another text: when it
    /// gets none again, that is about this one.
    var hung: Bool?

    public struct Trouble: Codable, Equatable, Sendable {
        public var since: Date
        public var reason: String
        /// The last failure.
        public var last: Date?
        /// Its author was told.
        public var told = false
        /// The server did not answer (nil: it answered, about this text).
        var noAnswer: Bool?
        /// It never left: this device could not write it down first.
        public var disk: Bool?

        public init(since: Date, reason: String) { (self.since, self.reason) = (since, reason) }
    }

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
        /// This device could not write it down, so it was not sent.
        case notWritten(String)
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
    /// Who waits for one text's own answer.
    @ObservationIgnored private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Texts the server had trouble with: each waits longer after every
    /// failure and goes after the others, so none holds the line.
    @ObservationIgnored private var pauses: [String: (times: Int, until: Date)] = [:]
    /// How long a text may keep failing before its author is told.
    static let patience: TimeInterval = 6 * 3600
    /// Longer than this without a try (the Mac slept, lumi was closed) and
    /// the clock starts again: nothing was failing meanwhile.
    static let gap: TimeInterval = 3600
    @ObservationIgnored private var toldAt: Date?
    /// Comments accepted a moment ago (place and id).
    @ObservationIgnored private var accepted: [(place: String, id: String, at: Date)] = []
    /// The account's own executor (nil: not signed in, everything waits).
    @ObservationIgnored public var executor: ((AccountKey) -> OpsExecutorClient?)?
    /// A text was accepted or refused with nobody waiting for the answer
    /// (sent again on reconnect, or "tentar de novo").
    @ObservationIgnored public var onSettled: ((UnsentOp, Outcome) -> Void)?
    /// Texts that have been failing for hours, or that this device cannot
    /// write down: told once, together, each with its last reason.
    @ObservationIgnored public var onStuck: (([UnsentOp]) -> Void)?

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
        var op = op
        // One written right after an equal one must not take its id.
        accepted.removeAll { now().timeIntervalSince($0.at) > 600 }
        let near = accepted.filter { $0.place == Self.place(op) }.map(\.id)
        if !near.isEmpty { op.taken = near }
        try store.save(op)
        items.append(op)
    }

    private static func place(_ op: UnsentOp) -> String { "\(op.account)|\(op.vaultID)|\(op.note ?? "")" }

    /// Send what waits for the account and say how this one went, as soon
    /// as it did: the others go on.
    public func submit(_ op: UnsentOp) async -> Outcome {
        awaited.insert(op.id)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiters[op.id, default: []].append(c)
            Task { @MainActor in
                await self.send(op.account)
                self.answered(op.id)   // the run ended before its turn
            }
        }
        awaited.remove(op.id)
        if let r = done.removeValue(forKey: op.id) { return r }
        guard let left = items.first(where: { $0.id == op.id }) else { return .gone }
        if left.trouble?.disk == true { return .notWritten(left.trouble?.reason ?? "") }
        return left.refused.map(Outcome.refused) ?? .waiting
    }

    private func answered(_ id: String) {
        for c in waiters.removeValue(forKey: id) ?? [] { c.resume() }
    }

    /// "Tentar de novo": the server gave a final answer to the old key, so
    /// this is a new request. When an earlier answer was lost, the note is
    /// looked at first. One that waits just goes now.
    public func retry(_ id: String) async {
        guard var op = items.first(where: { $0.id == id }) else { return }
        pauses[id] = nil
        // asked for: a full disk is said again
        if op.trouble?.disk == true {
            op.trouble = nil
            keep(op)
        }
        let old = op
        guard op.refused != nil else { return await send(op.account) }
        op.refused = nil
        op.trouble = nil
        op.recheck = op.attemptedAt == nil ? nil : true
        op.key = ULID.make()
        guard replace(op) else {
            diskFull(old)
            return
        }
        await send(op.account)
    }

    public func discard(_ id: String) {
        guard let op = items.first(where: { $0.id == id }) else { return }
        store.remove(op)
        items.removeAll { $0.id == id }
    }

    /// Send every waiting text of the account, oldest first, whatever is on
    /// screen. One run at a time: who asks meanwhile gets the same one.
    /// `fresh`: the server is back, so earlier failures no longer count.
    public func send(_ account: AccountKey, fresh: Bool = false) async {
        if fresh { for op in items where op.account == account { pauses[op.id] = nil } }
        if let t = running[account] { return await t.value }
        let t = Task { @MainActor in await self.run(account) }
        running[account] = t
        await t.value
    }

    private func run(_ account: AccountKey) async {
        defer { running[account] = nil }
        var tried = Set<String>()
        while let op = next(account, tried) {
            tried.insert(op.key)
            guard let client = executor?(account) else { return }
            let how = await step(op, client)
            if let left = items.first(where: { $0.id == op.id }) { tried.insert(left.key) }
            switch how {
            case .settled: pauses[op.id] = nil
            case let .trouble(reason): inTrouble(op.id, reason, noAnswer: false)
            case let .hangs(reason): inTrouble(op.id, reason, noAnswer: true)
            case .stop: break
            }
            answered(op.id)
            switch how {
            case .settled, .trouble: continue
            case .stop, .hangs: return
            }
        }
    }

    /// Oldest first; those that failed before go after the others.
    private func next(_ account: AccountKey, _ tried: Set<String>) -> UnsentOp? {
        let left = items.filter { $0.account == account && $0.refused == nil && !tried.contains($0.key) }
        return left.first { pauses[$0.id] == nil } ?? left.first { pauses[$0.id].map { $0.until <= now() } ?? false }
    }

    private func inTrouble(_ id: String, _ reason: String, noAnswer: Bool) {
        guard var op = items.first(where: { $0.id == id }) else { return }
        let times = (pauses[id]?.times ?? 0) + 1
        pauses[id] = (times, now().addingTimeInterval(min(600, 30 * pow(2, Double(times - 1)))))
        var t = op.trouble ?? UnsentOp.Trouble(since: now(), reason: reason)
        if now().timeIntervalSince(t.last ?? t.since) > Self.gap { t.since = now() }
        t.reason = reason
        t.last = now()
        t.noAnswer = noAnswer && op.hung != true ? true : nil
        t.disk = nil
        op.trouble = t
        keep(op)
        tellStuck()
    }

    private func isStuck(_ op: UnsentOp) -> Bool {
        guard op.refused == nil, let t = op.trouble, t.disk != true else { return false }
        return now().timeIntervalSince(t.since) >= Self.patience
    }

    /// One notice for every text that has been failing for hours. Others
    /// that get there soon after are on the list it opens.
    private func tellStuck() {
        let stuck = items.filter(isStuck)
        guard stuck.contains(where: { $0.trouble?.told == false }) else { return }
        if let at = toldAt, now().timeIntervalSince(at) < Self.patience { return }
        toldAt = now()
        for var op in stuck {
            op.trouble?.told = true
            keep(op)
        }
        onStuck?(stuck)
    }

    /// The server answers again: texts that only waited for it start over,
    /// once.
    private func answersAgain(_ account: AccountKey) {
        for var op in items where op.account == account && op.trouble?.noAnswer == true {
            op.trouble = nil
            op.hung = true
            keep(op)
        }
    }

    /// A text is never sent before its attempt is on disk: with no room for
    /// that it stays as it is, and says why. False: it is gone.
    @discardableResult
    private func diskFull(_ op: UnsentOp) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == op.id }) else { return false }
        let told = items.contains { $0.trouble?.disk == true }
        var t = UnsentOp.Trouble(since: now(), reason: L("sync.unsent.disk"))
        t.disk = true
        items[i].trouble = t
        if !told, !awaited.contains(op.id) { onStuck?([items[i]]) }
        return true
    }

    /// Show `op` as it is now, and store it when there is room.
    private func keep(_ op: UnsentOp) {
        if !replace(op), let i = items.firstIndex(where: { $0.id == op.id }) { items[i] = op }
    }

    /// `trouble`: this text did not go, for a reason that is not about it.
    /// `hangs`: no answer; the others are not made to wait for one too.
    /// `stop`: nothing of the account can go now.
    private enum Step { case settled, trouble(String), hangs(String), stop }

    private static func later(_ r: OpsResponse) -> Step {
        let e = r.firstError
        if [408, 504].contains(r.status) { return .hangs(e?.localizedMessage ?? L("sync.unsent.odd_answer")) }
        if WriteAnswer.stopsAccount(status: r.status, code: e?.code ?? "") { return .stop }
        return .trouble(e?.localizedMessage ?? L("sync.unsent.odd_answer"))
    }

    private static func later(_ e: LumiAPIError, _ delivery: RequestDelivery) -> Step {
        // it may have left: next time the others go first
        if case .network = e, delivery.mayHaveArrived { return .hangs(e.localizedMessage()) }
        return WriteAnswer.stopsAccount(e) ? .stop : .trouble(e.localizedMessage())
    }

    private func step(_ asked: UnsentOp, _ client: OpsExecutorClient) async -> Step {
        var op = asked
        if let first = op.attemptedAt, op.recheck == true || now().timeIntervalSince(first) > Self.keyLife {
            switch await landed(op, since: first, client) {
            case let .there(id): finish(op, .sent(result: .obj(["id": .str(GS(id))]), changeset: nil)); return .settled
            case .ask:
                // Its author decides: the next try just sends it.
                op.attemptedAt = nil
                refuse(op, L("sync.unsent.unsure"))
                return .settled
            case let .refused(why): refuse(op, why); return .settled
            case let .notNow(step): return step
            case .absent:
                op.key = ULID.make()
                op.attemptedAt = nil
                op.recheck = nil
            }
        }
        // Written before the request: if the app quits, the answer is lost.
        let first = op.attemptedAt == nil
        if first { op.attemptedAt = now() }
        if op.trouble?.disk == true { op.trouble = nil }
        guard replace(op) else { return diskFull(asked) ? .stop : .settled }
        let how: Step
        let delivery = RequestDelivery()
        do {
            let r = try await client.run(vaultID: op.vaultID, ops: [op.call], idempotencyKey: op.key,
                                         linkStyle: op.wikiLinks ? .wiki : .markdown, delivery: delivery)
            switch WriteAnswer.of(r) {
            case .accepted: finish(op, .sent(result: r.results.first?.result, changeset: r.changesetID)); return .settled
            case let .refused(why):
                // Refused now, but an earlier try may have been applied.
                if first, !delivery.lostAnswer { op.attemptedAt = nil }
                refuse(op, why)
                return .settled
            case .later: how = Self.later(r)
            }
        } catch {
            how = Self.later(error, delivery)
        }
        if first, !delivery.mayHaveArrived {
            op.attemptedAt = nil
            keep(op)
        }
        return how
    }

    enum Landed: Equatable {
        /// On the note, as this comment: nothing to send.
        case there(String)
        /// Not on the note, and nothing says it ever was.
        case absent
        /// It may be there, or have been: only its author can tell.
        case ask
    }

    private enum Found { case there(String), absent, ask, refused(String), notNow(Step) }

    /// The key cannot be trusted any more: did the text arrive?
    private func landed(_ op: UnsentOp, since: Date, _ client: OpsExecutorClient) async -> Found {
        guard op.kind == .comment, let note = op.note else { return .ask }
        let delivery = RequestDelivery()
        do {
            let r = try await client.run(vaultID: op.vaultID, ops: [OpCall(op: "comment.list", note: note)], delivery: delivery)
            switch WriteAnswer.of(r) {
            case let .refused(why): return .refused(why)
            case .later: return .notNow(Self.later(r))
            case .accepted: break
            }
            guard let list = r.results.first?.result, list["threads"]?.isArr == true else { return .notNow(.trouble(L("sync.unsent.odd_answer"))) }
            // Comment times are wall times in the book's zone.
            guard let zone = try await bookZone(op.vaultID, client) else { return .notNow(.trouble(L("sync.unsent.odd_answer"))) }
            let twins = items.contains { $0.id != op.id && Self.place($0) == Self.place(op) && $0.kind == .comment && $0.re == op.re && Self.body($0.text) == Self.body(op.text) }
            switch Self.look(for: op, in: list, since: since, zone: zone, hasTwin: twins) {
            case let .there(id): return .there(id)
            case .absent: return .absent
            case .ask: return .ask
            }
        } catch {
            return .notNow(Self.later(error, delivery))
        }
    }

    /// The book's zone; nil when it did not come or this device does not
    /// know it (`.some(nil)`).
    private func bookZone(_ vault: UUID, _ client: OpsExecutorClient) async throws(LumiAPIError) -> TimeZone?? {
        let raw = try await client.client.rawJSON(method: "GET", path: "/api/vaults/\(vault.uuidString.lowercased())/settings", body: nil)
        guard (200..<300).contains(raw.status), let doc = try? JV.parse(data: raw.body), doc.isObj else { return nil }
        let name = doc["timezone"]?.s.str ?? ""
        return .some(TimeZone(identifier: name.isEmpty ? QVTime.defaultTimezone : name))
    }

    private static func body(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// One clear match (author, text, thread, within 2 min of the first
    /// try) is ours. Anything that leaves a doubt is asked: an equal text
    /// at another time or twice, one of ours that was edited, a comment
    /// that is gone from the list, a zone we do not know.
    static func look(for op: UnsentOp, in list: JV, since: Date, zone: TimeZone?, hasTwin: Bool) -> Landed {
        guard let zone else { return .ask }
        let floor = NoteStateStore.minute(since.addingTimeInterval(-120), tz: zone), ceiling = NoteStateStore.minute(since.addingTimeInterval(120), tz: zone)
        let threads = list["threads"]?.arr ?? []
        func id(_ c: JV?) -> String { c?["id"]?.s.str ?? "" }
        func replies(_ t: JV) -> [JV] { t["replies"]?.arr ?? [] }
        let all = threads.flatMap { t in (t["root"]?.isObj == true ? [t["root"]!] : []) + replies(t) }
        // a deleted root is still named by its thread
        let numbers = Set((all.map { id($0) } + threads.compactMap { $0["root_id"]?.s.str }).compactMap { Int($0.dropFirst()) })
        var gone = numbers.count < (numbers.max() ?? 0)
        let place: [JV]
        if let re = op.re.map({ $0.hasPrefix("^") ? String($0.dropFirst()) : $0 }) {
            let mine = threads.first { t in id(t["root"]) == re || t["root_id"]?.s.str == re || replies(t).contains { id($0) == re } }
            place = mine.map(replies) ?? []
            if mine == nil { gone = true }
        } else {
            place = threads.compactMap { $0["root"] }.filter(\.isObj)
        }
        let ours = place.filter { c in
            c["author"]?.s.str.lowercased() == op.username.lowercased() && c["agent"]?.b != true
                && !(op.taken ?? []).contains(id(c))
        }
        let same = ours.filter { body($0["body"]?.s.str ?? "") == body(op.text) }
        func at(_ c: JV) -> String { c["at"]?.s.str ?? "" }
        func near(_ c: JV) -> Bool { at(c) >= floor && at(c) <= ceiling }
        if same.count == 1, near(same[0]), !hasTwin, !id(same[0]).isEmpty { return .there(id(same[0])) }
        return !same.isEmpty || gone || ours.contains { near($0) || (at($0) >= floor && $0["edited"]?.b == true) } ? .ask : .absent
    }

    private func finish(_ op: UnsentOp, _ how: Outcome) {
        store.remove(op)
        items.removeAll { $0.id == op.id }
        answersAgain(op.account)
        if case let .sent(result, _) = how, op.kind == .comment, let id = result?["id"]?.s.str, !id.isEmpty {
            // This id answers for this text only.
            let place = Self.place(op)
            accepted.append((place, id, now()))
            for var other in items where Self.place(other) == place && other.kind == .comment {
                other.taken = (other.taken ?? []) + [id]
                keep(other)
            }
        }
        if awaited.contains(op.id) { done[op.id] = how } else { onSettled?(op, how) }
    }

    private func refuse(_ op: UnsentOp, _ why: String) {
        var op = op
        op.refused = why
        op.trouble = nil
        guard items.contains(where: { $0.id == op.id }) else { return }
        keep(op)
        if !awaited.contains(op.id) { onSettled?(op, .refused(why)) }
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

    public init(offered: Int = 0, dropped: Int = 0, kept: Int = 0) { (self.offered, self.dropped, self.kept) = (offered, dropped, kept) }
}

extension UnsentCenter {
    /// Texts nobody sent yet: the queue and the comment drafts.
    public func unsentCount(account: AccountKey, vault: UUID? = nil, drafts: NoteStateStore) -> Int {
        items(account, vault: vault).count + drafts.drafts(account: account, vault: vault).count
    }

    /// Every unsent text of an account, to write elsewhere. Nothing leaves
    /// the stores. `unread`: offline notes that cannot be read.
    public func copies(account: AccountKey, reason: RecoveredNote.Reason = .sessionEnded, drafts: NoteStateStore, replicas: ReplicaStore,
                       materialize: ([Data]) -> String? = ReplicaText.materialize) -> (notes: [RecoveredNote], unread: [UnreadReplica]) {
        // first: one that reads again becomes a recovered text
        let unread = replicas.unread(account: account, materialize: materialize)
        var out = replicas.recovered(account: account) + items(account).map { RecoveredNote($0, reason: reason) }
            + drafts.drafts(account: account).map { RecoveredNote($0, account: account, reason: reason) }
        for s in replicas.pending(account: account) {
            guard let text = replicas.load(s.key).flatMap({ materialize($0.updates) }) else { continue }
            out.append(RecoveredNote(key: s.key, title: s.meta.title, path: s.meta.path, text: text, reason: reason, uploadable: false))
        }
        return (out, unread)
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
    /// A line or a body typed in a project and never saved.
    public init(_ h: P2ViewModel.Held, account: AccountKey, vaultID: UUID, reason: Reason) {
        self.init(key: ReplicaKey(account: account, vaultID: vaultID, noteID: h.path ?? ""),
                  title: h.path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? L("sync.recovery.issue", h.text),
                  path: h.path, text: h.text, reason: reason, uploadable: false)
        if h.path == nil { kind = .issue }
    }

    init(_ op: UnsentOp, reason: Reason) {
        self.init(key: ReplicaKey(account: op.account, vaultID: op.vaultID, noteID: op.note ?? op.id),
                  title: op.kind == .issue ? L("sync.recovery.issue", op.text) : Self.commentTitle(op.path),
                  path: op.path, text: op.text, reason: reason, createdAt: op.createdAt, uploadable: false)
        kind = op.kind
        // sent, with no answer yet
        if op.attemptedAt != nil { mayHaveArrived = true }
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
