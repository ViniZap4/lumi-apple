import Foundation
import Testing
@testable import LumiKit

/// A server for the queue: answers per host, and keeps what it was asked.
final class QueueServer: URLProtocol, @unchecked Sendable {
    typealias Answer = @Sendable (Asked) -> Result<(Int, String), URLError>
    struct Asked: Sendable { var path, token, body: String
        var key: String { (try? JV.parse(data: Data(body.utf8)))?["idempotency_key"]?.s.str ?? "" }
        var op: String { (try? JV.parse(data: Data(body.utf8)))?["ops"]?.arr.first?["op"]?.s.str ?? "" }
    }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var answers: [String: Answer] = [:]
    private nonisolated(unsafe) static var log: [String: [Asked]] = [:]

    static func answer(_ host: String, _ a: @escaping Answer) { lock.withLock { answers[host] = a } }
    static func asked(_ host: String) -> [Asked] { lock.withLock { log[host] ?? [] } }
    static func ok(_ result: String = #"{"id":"c9"}"#) -> Result<(Int, String), URLError> {
        .success((200, #"{"changeset_id":"cs1","results":[{"ok":true,"op":"x","result":\#(result)}]}"#))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        }
        let host = request.url!.host()!
        let q = Asked(path: request.url!.path, token: request.value(forHTTPHeaderField: "X-Lumi-Token") ?? "", body: String(decoding: data, as: UTF8.self))
        let a = Self.lock.withLock { Self.log[host, default: []].append(q); return Self.answers[host] }
        switch a?(q) ?? .failure(URLError(.cannotConnectToHost)) {
        case let .success((status, body)):
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(e): client?.urlProtocol(self, didFailWithError: e)
        }
    }

    static func client(_ account: AccountKey) -> LumiAPIClient {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [QueueServer.self]
        return LumiAPIClient(baseURL: URL(string: account.serverURL)!, token: "tok-" + account.username, session: URLSession(configuration: c))
    }
}

/// Comments and issues written offline (SPEC-QUADRO-VIVO §10.2): they leave
/// only when the server accepted them, under the account that wrote them.
@MainActor
@Suite("Unsent comments and issues")
struct UnsentOpsTests {
    let host = "q-\(UUID().uuidString.prefix(8).lowercased()).test"
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-unsent-\(UUID().uuidString)", isDirectory: true)
    let vault = UUID()
    var ana: AccountKey { AccountKey(serverURL: "https://" + host, username: "ana") }
    var bia: AccountKey { AccountKey(serverURL: "https://" + host, username: "bia") }

    func center(signedIn: [AccountKey]? = nil, now: @escaping () -> Date = { Date() }) -> UnsentCenter {
        let c = UnsentCenter(store: UnsentStore(root: root.appendingPathComponent("unsent")), now: now)
        let known = signedIn ?? [ana]
        c.executor = { known.contains($0) ? OpsExecutorClient(client: QueueServer.client($0), maxAttempts: 1, retryDelay: .zero) : nil }
        return c
    }

    func comment(_ body: String, by who: AccountKey? = nil, re: String? = nil) -> UnsentOp {
        UnsentOp(kind: .comment, account: who ?? ana, vaultID: vault, note: "n1", path: "Issues/A-1.md", op: re == nil ? "comment.add" : "comment.reply",
                 args: .obj(["body": .str(GS(body))]), text: body, re: re)
    }

    // MARK: what an answer means

    static func answer(_ status: Int, _ body: String) -> WriteAnswer {
        .of(OpsExecutorClient.decode(RawJSONResponse(status: status, body: Data(body.utf8), headers: [:])))
    }

    nonisolated static let laters: [(Int, String)] = [
        (401, #"{"error":"unauthorized"}"#), (429, #"{"error":"rate_limited"}"#), (500, #"{"error":"internal"}"#), (503, "down"),
        (403, #"{"error":"mfa_enrolment_required"}"#), (403, "<html>proxy</html>"), (404, "<html>proxy</html>"), (400, "nope"),
        (403, #"{"message":"a proxy"}"#), (200, "<html>portal</html>"), (200, "{}"), (500, #"{"error":"validation_failed"}"#),
        (409, #"{"error":"conflict","details":{"reason":"the request is still running"}}"#),
        (200, #"{"results":[{"ok":false,"op":"x","error":{"code":"crdt_unavailable"}}]}"#),
    ]

    @Test("signed out, too many requests, trouble, a proxy's page: it waits", arguments: laters)
    func later(_ status: Int, _ body: String) { #expect(Self.answer(status, body) == .later) }

    @Test("413 and lumi's own refusals are about the text")
    func refusals() {
        for (s, b) in [(413, "<html>too big</html>"), (403, #"{"error":"capability_missing"}"#), (404, #"{"error":"not_found"}"#),
                       (400, #"{"error":"validation_failed"}"#), (409, #"{"error":"conflict"}"#),
                       (200, #"{"results":[{"ok":false,"op":"x","error":{"code":"stale_address"}}]}"#)] {
            guard case let .refused(why) = Self.answer(s, b) else { Issue.record("\(s) \(b)"); continue }
            #expect(!why.isEmpty)
        }
        #expect(WriteAnswer.of(LumiAPIError.invalidResponse(status: 413)) != .later)
        #expect(WriteAnswer.of(LumiAPIError.invalidResponse(status: 403)) == .later)
        #expect(WriteAnswer.of(LumiAPIError.server(status: 403, code: "mfa_enrolment_required", detail: nil)) == .later)
    }

    // MARK: sending

    @Test("no connection: it stays on disk; after a restart it goes once, oldest first")
    func offlineThenRestart() async throws {
        let c = center()
        let a = comment("um"), b = comment("dois")
        try c.add(a)
        try c.add(b)
        guard case .waiting = await c.submit(b) else { Issue.record("should wait"); return }
        #expect(QueueServer.asked(host).count == 1)   // the first one stopped the run
        QueueServer.answer(host) { _ in QueueServer.ok() }
        let again = center()
        #expect(again.items.map(\.text) == ["um", "dois"])
        #expect(again.items.allSatisfy { $0.attemptedAt == nil }, "it never left this device")
        await again.send(ana)
        #expect(again.items.isEmpty && center().items.isEmpty)
        #expect(QueueServer.asked(host).map(\.key) == [a.key, a.key, b.key])
    }

    @Test("401, 429, 5xx and a proxy's page stop the run and keep everything", arguments: [401, 429, 502, 403])
    func stops(_ status: Int) async throws {
        QueueServer.answer(host) { _ in .success((status, "<html></html>")) }
        let c = center()
        try c.add(comment("um"))
        try c.add(comment("dois"))
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 1)
        #expect(c.items.count == 2 && c.items.allSatisfy { $0.refused == nil })
        QueueServer.answer(host) { _ in QueueServer.ok() }
        await c.send(ana)
        #expect(c.items.isEmpty)
    }

    @Test("a refused one stays with its reason, the next one goes; try again is a new request")
    func refused() async throws {
        QueueServer.answer(host) { $0.body.contains("ruim") ? .success((403, #"{"error":"capability_missing","message_pt":"Sem permissão."}"#)) : QueueServer.ok() }
        let c = center()
        var told: [String] = []
        c.onSettled = { op, _ in told.append(op.text) }
        let bad = comment("ruim")
        try c.add(bad)
        try c.add(comment("bom"))
        await c.send(ana)
        #expect(c.items.map(\.text) == ["ruim"])
        #expect(c.items.first?.refused?.isEmpty == false)
        #expect(told == ["ruim", "bom"])
        #expect(center().items.first?.refused == c.items.first?.refused)
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 2)   // not on its own
        QueueServer.answer(host) { _ in QueueServer.ok() }
        await c.retry(bad.id)
        #expect(c.items.isEmpty)
        #expect(QueueServer.asked(host).last?.key != bad.key)
    }

    @Test("only the account that wrote it sends it, with its own session")
    func ownAccount() async throws {
        QueueServer.answer(host) { _ in QueueServer.ok() }
        let c = center(signedIn: [bia])
        try c.add(comment("de ana"))
        try c.add(comment("de bia", by: bia))
        await c.send(ana)
        await c.send(bia)
        #expect(QueueServer.asked(host).map(\.token) == ["tok-bia"])
        #expect(c.items.map(\.text) == ["de ana"])
    }

    @Test("a discarded one is not written back by the answer it was waiting for")
    func discardedInFlight() async throws {
        let c = center()
        let op = comment("um")
        try c.add(op)
        QueueServer.answer(host) { _ in
            DispatchQueue.main.sync { MainActor.assumeIsolated { c.discard(op.id) } }
            return .success((403, #"{"error":"forbidden"}"#))
        }
        guard case .gone = await c.submit(op) else { Issue.record("should be gone"); return }
        #expect(center().items.isEmpty)
    }

    @Test("two sends at once make one request")
    func once() async throws {
        QueueServer.answer(host) { _ in QueueServer.ok() }
        let c = center()
        try c.add(comment("um"))
        async let x: Void = c.send(ana)
        async let y: Void = c.send(ana)
        _ = await (x, y)
        #expect(QueueServer.asked(host).count == 1)
    }

    // MARK: a lost answer

    /// A comment whose answer never came, met again `hours` later.
    func lost(_ op: UnsentOp, hours: Double) async throws -> UnsentCenter {
        QueueServer.answer(host) { _ in .failure(URLError(.timedOut)) }
        let c = center()
        try c.add(op)
        await c.send(ana)
        #expect(c.items.first?.attemptedAt != nil)
        return center(now: { Date().addingTimeInterval(hours * 3600) })
    }

    @Test("a lost answer: the same key while the server remembers it")
    func sameKey() async throws {
        let op = comment("um")
        let c = try await lost(op, hours: 22)
        QueueServer.answer(host) { _ in QueueServer.ok() }
        await c.send(ana)
        #expect(QueueServer.asked(host).map(\.key) == [op.key, op.key] && c.items.isEmpty)
    }

    nonisolated static func list(_ body: String, author: String = "ana") -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return #"{"open":1,"threads":[{"resolved":false,"root":{"id":"c1","author":"\#(author)","agent":false,"at":"\#(f.string(from: Date()))","body":"\#(body)"},"replies":[]}]}"#
    }

    @Test("after 23 h: it is on the note already, so it is not sent again")
    func arrived() async throws {
        let c = try await lost(comment("um"), hours: 24)
        QueueServer.answer(host) { _ in QueueServer.ok(Self.list("um")) }
        await c.send(ana)
        #expect(QueueServer.asked(host).map(\.op) == ["comment.add", "comment.list"] && c.items.isEmpty)
    }

    @Test("after 23 h: it is not there (or it is someone else's), so it goes with a new key")
    func notArrived() async throws {
        let op = comment("um")
        let c = try await lost(op, hours: 24)
        QueueServer.answer(host) { _ in QueueServer.ok(Self.list("um", author: "bia")) }
        await c.send(ana)
        #expect(QueueServer.asked(host).map(\.op) == ["comment.add", "comment.list", "comment.add"])
        #expect(QueueServer.asked(host).last?.key != op.key && c.items.isEmpty)
    }

    @Test("after 23 h: the list cannot be read, so nothing is sent")
    func unknown() async throws {
        let c = try await lost(comment("um"), hours: 24)
        QueueServer.answer(host) { _ in .success((200, "<html></html>")) }
        await c.send(ana)
        #expect(QueueServer.asked(host).map(\.op) == ["comment.add", "comment.list"] && c.items.count == 1)
    }

    @Test("after 23 h an issue asks its author instead of being created twice")
    func issueUnsure() async throws {
        let c = try await lost(UnsentOp(kind: .issue, account: ana, vaultID: vault, op: "issue.create", args: .obj(["title": .str("X")]), text: "X"), hours: 24)
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 1)
        #expect(c.items.first?.refused == L("sync.unsent.unsure"))
    }

    // MARK: leaving

    var drafts: NoteStateStore { NoteStateStore(root: root.appendingPathComponent("notestate")) }
    var replicas: ReplicaStore { ReplicaStore(root: root.appendingPathComponent("replicas")) }

    func filled() throws -> UnsentCenter {
        let c = center()
        try c.add(comment("na fila"))
        try c.add(comment("de bia", by: bia))
        drafts.save(NoteStateKey(account: ana, vault: vault, note: "Issues/A-1.md"), NoteDeviceState(draft: "rascunho", seen: "2026-12-01 10:00", path: "Issues/A-1.md"))
        drafts.save(NoteStateKey(account: ana, vault: vault, note: "Issues/A-2.md"), NoteDeviceState(seen: "2026-12-01 10:00"))
        return c
    }

    @Test("session ended, account or book removed: every unsent text is offered, another account's stays")
    func offered() throws {
        let c = try filled()
        #expect(c.unsentCount(account: ana, drafts: drafts) == 2)
        #expect(c.leave(account: ana, reason: .sessionEnded, drafts: drafts, into: replicas) == UnsentLeaving(offered: 2))
        let kept = replicas.recovered(account: ana)
        #expect(Set(kept.map(\.text)) == ["na fila", "rascunho"])
        #expect(kept.allSatisfy { !$0.uploadable && $0.kind == .comment && $0.conflictTitle.contains("A-1") && !$0.conflictTitle.contains("conflito") })
        #expect(c.items.map(\.text) == ["de bia"])
        #expect(c.unsentCount(account: ana, drafts: drafts) == 0)
        #expect(drafts.load(NoteStateKey(account: ana, vault: vault, note: "Issues/A-2.md")) == NoteDeviceState())
        #expect(try ReplicaStore.export(kept, to: root.appendingPathComponent("out")).count == 2)
    }

    @Test("access lost (T24): nothing is offered, and the count says what went")
    func dropped() throws {
        let c = try filled()
        #expect(c.leave(account: ana, vault: vault, reason: .accessRevoked, offerExport: false, drafts: drafts, into: replicas) == UnsentLeaving(dropped: 2))
        #expect(replicas.recovered().isEmpty && c.items.map(\.text) == ["de bia"])
    }

    @Test("a text that cannot be written for the export stays where it was")
    func notWritten() throws {
        let c = try filled()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("replicas"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("replicas/recovered"))
        #expect(c.leave(account: ana, reason: .accountRemoved, drafts: drafts, into: replicas) == UnsentLeaving(kept: 2))
        #expect(c.unsentCount(account: ana, drafts: drafts) == 2)
    }

    @Test("sign-out keeps drafts for the same account; read markers go")
    func signOut() throws {
        _ = try filled()
        drafts.keepDrafts(account: ana)
        #expect(drafts.load(NoteStateKey(account: ana, vault: vault, note: "Issues/A-1.md")) == NoteDeviceState(draft: "rascunho", path: "Issues/A-1.md"))
        #expect(drafts.load(NoteStateKey(account: ana, vault: vault, note: "Issues/A-2.md")) == NoteDeviceState())
    }

    @Test("an unsent note that cannot be written for the export keeps its replica")
    func purgeKeeps() throws {
        let r = replicas
        let dirty = ReplicaKey(account: ana, vaultID: vault, noteID: "n1"), clean = ReplicaKey(account: ana, vaultID: vault, noteID: "n2")
        try r.save(ReplicaMeta(key: dirty, title: "T", dirty: true), state: Data([1]))
        try r.save(ReplicaMeta(key: clean, title: "U", dirty: false), state: Data([1]))
        try Data().write(to: root.appendingPathComponent("replicas/recovered"))
        #expect(r.purge(account: ana, reason: .accountRemoved) { _ in "texto" }.isEmpty)
        #expect(r.exists(dirty) && !r.exists(clean))
    }

    // MARK: conflict copies

    @Test("a conflict copy: an outage keeps it, a refusal keeps it with the reason and is not sent again")
    func conflictCopies() async throws {
        let store = RemoteVaultsStore(client: QueueServer.client(ana))
        store.replicaStore = replicas
        store.setClient(QueueServer.client(ana), account: ana)
        QueueServer.answer(host) { _ in .success((200, "[]")) }
        await store.selectVault(vault)
        for t in ["um", "dois"] {
            try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: t), title: t, path: nil, text: t,
                                                     reason: .noteDeleted, uploadable: true))
        }
        func posts() -> Int { QueueServer.asked(host).count { $0.path.hasSuffix("/notes") && !$0.body.isEmpty } }
        #expect(!store.isOffline)
        QueueServer.answer(host) { _ in .success((503, "down")) }
        await store.uploadRecoveredNotes()
        #expect(posts() == 1 && replicas.recovered().allSatisfy { $0.refused == nil })
        QueueServer.answer(host) { _ in .success((403, #"{"error":"forbidden"}"#)) }
        await store.uploadRecoveredNotes()
        #expect(posts() == 3 && replicas.recovered().count == 2 && replicas.recovered().allSatisfy { $0.refused != nil })
        await store.uploadRecoveredNotes()
        #expect(posts() == 3)
    }
}
