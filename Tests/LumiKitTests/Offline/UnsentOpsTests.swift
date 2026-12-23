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

    @Test("401 and 429 stop the run and keep everything", arguments: [401, 429])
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

    @Test("M2: a server error on one text does not hold the others, and each failing one waits longer")
    func troubleGoesOn() async throws {
        var t = Date()
        let c = center(now: { t })
        QueueServer.answer(host) { $0.body.contains("ruim") ? .success((500, #"{"error":"internal"}"#)) : QueueServer.ok() }
        for b in ["ruim 1", "ruim 2", "bom", "ruim 3", "bom 2"] { try c.add(comment(b)) }
        await c.send(ana)
        #expect(c.items.map(\.text) == ["ruim 1", "ruim 2", "ruim 3"])
        #expect(c.items.allSatisfy { $0.refused == nil && $0.trouble?.reason.isEmpty == false })
        #expect(QueueServer.asked(host).count == 5)
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 5, "they wait before the next try")
        t += 31
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 8)
        t += 31
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 8, "twice as long now")
        await c.send(ana, fresh: true)
        #expect(QueueServer.asked(host).count == 11, "the server came back")
    }

    @Test("M2, N4: texts that fail for hours are told once, together, with the last reason; once across restarts")
    func stuck() async throws {
        var t = Date()
        func hours(_ h: Double, _ c: UnsentCenter) async {
            for _ in 0..<Int(h * 2) { t += 1800; await c.send(ana) }
        }
        QueueServer.answer(host) { _ in .success((503, #"{"error":"crdt_unavailable"}"#)) }
        var told: [[String?]] = []
        let c = center(now: { t })
        c.onStuck = { told.append($0.map { $0.trouble?.reason }) }
        for b in ["um", "dois", "tres"] { try c.add(comment(b)) }
        await c.send(ana)
        await hours(5, c)
        #expect(told.isEmpty)
        QueueServer.answer(host) { _ in .success((403, #"{"error":"mfa_enrolment_required"}"#)) }
        await hours(2, c)
        #expect(told.count == 1 && told.first?.count == 3)
        #expect(told.first?.first == WriteAnswerReason.of(status: 403, code: "mfa_enrolment_required"))
        let again = center(now: { t })
        again.onStuck = { told.append($0.map { $0.trouble?.reason }) }
        await hours(8, again)
        #expect(told.count == 1 && again.items.allSatisfy { $0.trouble?.told == true })
    }

    @Test("N11: hours without a try are not hours of failing; an answer from the server starts the clock again")
    func clock() async throws {
        var t = Date(), told = 0
        QueueServer.answer(host) { _ in .failure(URLError(.timedOut)) }
        let c = center(now: { t })
        c.onStuck = { _ in told += 1 }
        try c.add(comment("um"))
        await c.send(ana)
        t += 9 * 3600   // the Mac slept
        await c.send(ana)
        #expect(told == 0)
        for _ in 0..<10 { t += 1800; await c.send(ana) }
        #expect(told == 0 && c.items.first?.trouble != nil)
        // another text goes through: the server is back
        QueueServer.answer(host) { $0.body.contains("um") ? .failure(URLError(.timedOut)) : QueueServer.ok() }
        try c.add(comment("dois"))
        t += 1800
        await c.send(ana)
        #expect(c.items.map(\.text) == ["um"])
        for _ in 0..<4 { t += 1800; await c.send(ana) }
        #expect(told == 0)
        for _ in 0..<10 { t += 1800; await c.send(ana) }
        #expect(told == 1)
    }

    @Test("F5: a text that hangs again after others went through is failing on its own: it is reported")
    func hangsAlone() async throws {
        var t = Date(), told = 0
        QueueServer.answer(host) { $0.body.contains("um") ? .failure(URLError(.timedOut)) : QueueServer.ok() }
        let c = center(now: { t })
        c.onStuck = { _ in told += 1 }
        try c.add(comment("um"))
        for i in 0..<24 {
            try c.add(comment("outro \(i)"))
            await c.send(ana)
            t += 1800
        }
        #expect(c.items.map(\.text) == ["um"] && told == 1)
    }

    @Test("L4: no room to write the attempt down: nothing is sent, the disk is named, and trying again says it again")
    func diskFull() async throws {
        QueueServer.answer(host) { _ in QueueServer.ok() }
        let c = center(), op = comment("um")
        var told: [String?] = []
        c.onStuck = { told += $0.map { $0.trouble?.reason } }
        try c.add(op)
        try c.add(comment("dois"))
        let folder = c.store.url(op).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        guard case let .notWritten(why) = await c.submit(op) else { Issue.record("should name the disk"); return }
        #expect(why == L("sync.unsent.disk") && QueueServer.asked(host).isEmpty && c.items.count == 2)
        await c.send(ana)
        #expect(told.isEmpty, "said already")
        await c.retry(op.id)
        #expect(told == [L("sync.unsent.disk")] && QueueServer.asked(host).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        await c.send(ana)
        #expect(c.items.isEmpty && QueueServer.asked(host).count == 2)
    }

    @Test("L4: a refused one tried again with a full disk stays refused and says why")
    func retryDiskFull() async throws {
        QueueServer.answer(host) { _ in .success((403, #"{"error":"forbidden"}"#)) }
        let c = center(), op = comment("um")
        try c.add(op)
        await c.send(ana)
        let why = c.items.first?.refused
        var told = 0
        c.onStuck = { _ in told += 1 }
        let folder = c.store.url(op).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        await c.retry(op.id)
        await c.retry(op.id)
        #expect(told == 2 && why != nil && c.items.first?.refused == why && QueueServer.asked(host).count == 1)
    }

    enum WriteAnswerReason {
        static func of(status: Int, code: String) -> String? {
            OpsExecutorClient.decode(RawJSONResponse(status: status, body: Data(#"{"error":"\#(code)"}"#.utf8), headers: [:])).firstError?.localizedMessage
        }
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

    @Test("N4: a server that hangs stops the run; the text that hung goes after the others next time")
    func hangs() async throws {
        var t = Date()
        let c = center(now: { t })
        QueueServer.answer(host) { _ in .failure(URLError(.timedOut)) }
        for b in ["um", "dois", "tres"] { try c.add(comment(b)) }
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 1)
        QueueServer.answer(host) { $0.body.contains("um") ? .failure(URLError(.timedOut)) : QueueServer.ok() }
        t += 1
        await c.send(ana)
        #expect(c.items.map(\.text) == ["um"], "one that always hangs does not hold the others")
    }

    @Test("N4: a sent text is answered when it settles, not when the rest of the queue does")
    func submitReturns() async throws {
        let gate = DispatchSemaphore(value: 0)
        QueueServer.answer(host) { q in
            if q.body.contains("dois") { _ = gate.wait(timeout: .now() + 5) }
            return QueueServer.ok()
        }
        let c = center()
        let a = comment("um")
        try c.add(a)
        try c.add(comment("dois"))
        guard case .sent = await c.submit(a) else { Issue.record("should be sent"); return }
        #expect(c.items.map(\.text) == ["dois"])
        gate.signal()
        await c.send(ana)
        #expect(c.items.isEmpty)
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

    struct C { var id, author, body: String; var minutes = 0.0; var edited = false }
    struct T { var root: C?; var rootID = ""; var replies: [C] = [] }

    /// The note's comments, their times in the book's zone (Tokyo, so a
    /// device zone would not match).
    nonisolated static let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    nonisolated static func list(_ threads: [T], zone: TimeZone = tokyo) -> String {
        func c(_ c: C) -> [String: Any] {
            ["id": c.id, "author": c.author, "agent": false, "at": NoteStateStore.minute(Date().addingTimeInterval(c.minutes * 60), tz: zone), "body": c.body, "edited": c.edited]
        }
        let out = threads.map { t -> [String: Any] in
            var o: [String: Any] = ["resolved": false, "replies": t.replies.map(c)]
            if let r = t.root { o["root"] = c(r) } else { o["root"] = NSNull(); o["root_id"] = t.rootID }
            return o
        }
        return String(decoding: try! JSONSerialization.data(withJSONObject: ["open": 1, "threads": out]), as: UTF8.self)
    }

    /// The server a day later: the note has these comments.
    func note(_ threads: [T], timezone: String = "Asia/Tokyo") {
        let l = Self.list(threads)
        QueueServer.answer(host) { q in
            if q.path.hasSuffix("/settings") { return .success((200, #"{"timezone":"\#(timezone)"}"#)) }
            return QueueServer.ok(q.op == "comment.list" ? l : #"{"id":"c99"}"#)
        }
    }

    /// What was asked after the first, lost, request.
    func later(_ c: UnsentCenter) async -> [String] {
        await c.send(ana)
        return QueueServer.asked(host).dropFirst().map(\.op).filter { !$0.isEmpty }
    }

    func asks(_ c: UnsentCenter) -> Bool { c.items.count == 1 && c.items.first?.refused == L("sync.unsent.unsure") }

    @Test("after 23 h: it is on the note already, so it is not sent again")
    func arrived() async throws {
        let c = try await lost(comment("um"), hours: 24)
        note([T(root: C(id: "c1", author: "ana", body: "um"))])
        #expect(await later(c) == ["comment.list"] && c.items.isEmpty)
    }

    @Test("after 23 h: it is not there (or it is someone else's), so it goes with a new key")
    func notArrived() async throws {
        let op = comment("um")
        let c = try await lost(op, hours: 24)
        note([T(root: C(id: "c1", author: "bia", body: "um"))])
        #expect(await later(c) == ["comment.list", "comment.add"])
        #expect(QueueServer.asked(host).last?.key != op.key && c.items.isEmpty)
    }

    @Test("H1: the same text in another thread is another comment: this one goes")
    func otherThread() async throws {
        let c = try await lost(comment("ok", re: "c1"), hours: 24)
        note([T(root: C(id: "c1", author: "bia", body: "a", minutes: -60)), T(root: C(id: "c2", author: "bia", body: "b", minutes: -60), replies: [C(id: "c3", author: "ana", body: "ok")])])
        #expect(await later(c) == ["comment.list", "comment.reply"] && c.items.isEmpty)
    }

    @Test("H1: two matches: it asks")
    func twoMatches() async throws {
        let c = try await lost(comment("ok"), hours: 24)
        note([T(root: C(id: "c1", author: "ana", body: "ok")), T(root: C(id: "c2", author: "ana", body: "ok", minutes: 1))])
        #expect(await later(c) == ["comment.list"] && asks(c))
    }

    @Test("H1: the same text hours before or after is no proof: it asks", arguments: [-300.0, 300.0, 4.0])
    func hoursApart(_ minutes: Double) async throws {
        let c = try await lost(comment("ok"), hours: 24)
        note([T(root: C(id: "c1", author: "ana", body: "ok", minutes: minutes))])
        #expect(await later(c) == ["comment.list"] && asks(c))
    }

    @Test("H1: a reply to a reply is looked for in its root's thread, `^` or not", arguments: ["c2", "^c2", "c1", "^c1"])
    func replyToReply(_ re: String) async throws {
        let c = try await lost(comment("ok", re: re), hours: 24)
        note([T(root: C(id: "c1", author: "bia", body: "a", minutes: -60), replies: [C(id: "c2", author: "bia", body: "b", minutes: -50), C(id: "c3", author: "ana", body: "ok")])])
        #expect(await later(c) == ["comment.list"] && c.items.isEmpty)
    }

    @Test("H1: a thread whose root was deleted is still found by `root_id`")
    func deletedRoot() async throws {
        let c = try await lost(comment("ok", re: "c1"), hours: 24)
        note([T(rootID: "c1", replies: [C(id: "c2", author: "bia", body: "b", minutes: -50), C(id: "c3", author: "ana", body: "ok")])])
        #expect(await later(c) == ["comment.list"] && c.items.isEmpty)
    }

    @Test("H1: a book zone this device does not know: it asks")
    func unknownZone() async throws {
        let c = try await lost(comment("ok"), hours: 24)
        note([], timezone: "Marte/Olympus")
        #expect(await later(c) == ["comment.list"] && asks(c))
    }

    @Test("a comment of ours that was edited, or one that is gone, may be this one: it asks")
    func editedOrGone() async throws {
        let c = try await lost(comment("ok"), hours: 24)
        note([T(root: C(id: "c1", author: "ana", body: "ok, mas outro texto", edited: true))])
        #expect(await later(c) == ["comment.list"] && asks(c))
        await c.retry(try #require(c.items.first).id)
        #expect(c.items.isEmpty, "asked once: its author said to send it")
        let op = comment("ok")
        let look = { (l: String) in UnsentCenter.look(for: op, in: try! JV.parse(data: Data(l.utf8)), since: Date(), zone: Self.tokyo, hasTwin: false) }
        #expect(look(Self.list([T(root: C(id: "c1", author: "bia", body: "x")), T(root: C(id: "c3", author: "bia", body: "y"))])) == .ask)
        #expect(look(Self.list([T(root: C(id: "c1", author: "bia", body: "x")), T(root: C(id: "c2", author: "bia", body: "y"))])) == .absent)
    }

    @Test("H1: one listed comment never answers for two equal texts")
    func oneIDOneText() async throws {
        QueueServer.answer(host) { _ in .failure(URLError(.timedOut)) }
        let c = center()
        try c.add(comment("ok"))
        try c.add(comment("ok"))
        await c.send(ana)   // a hang ends the run,
        await c.send(ana)   // so each one gets its own
        #expect(c.items.allSatisfy { $0.attemptedAt != nil } && c.items.count == 2)
        let day = center(now: { Date().addingTimeInterval(24 * 3600) })
        note([T(root: C(id: "c1", author: "ana", body: "ok"))])
        #expect(await later(day).filter { $0 == "comment.add" }.count == 1, "the second first request; nothing a day later")
        #expect(day.items.count == 2 && day.items.allSatisfy { $0.refused == L("sync.unsent.unsure") })
    }

    @Test("H1: the id that answered for one text is not taken by the next equal one")
    func idIsTaken() async throws {
        var t = Date()
        let c = center(now: { t })
        QueueServer.answer(host) { _ in .failure(URLError(.timedOut)) }
        try c.add(comment("ok"))
        await c.send(ana)
        t += 24 * 3600
        note([T(root: C(id: "c1", author: "ana", body: "ok"))])
        await c.send(ana)
        #expect(c.items.isEmpty)
        try c.add(comment("ok"))
        #expect(c.items.first?.taken == ["c1"])
    }

    @Test("H1: two equal texts in the same minute: the second one, its answer lost, is not taken for the first")
    func takenIsNotAccepted() async throws {
        var t = Date()
        let c = center(now: { t })
        QueueServer.answer(host) { _ in QueueServer.ok(#"{"id":"c1"}"#) }
        try c.add(comment("ok"))
        await c.send(ana)
        #expect(c.items.isEmpty)
        try c.add(comment("ok"))
        QueueServer.answer(host) { _ in .failure(URLError(.timedOut)) }
        await c.send(ana)
        t += 24 * 3600
        note([T(root: C(id: "c1", author: "ana", body: "ok"))])
        let before = QueueServer.asked(host).count
        await c.send(ana)
        #expect(QueueServer.asked(host).dropFirst(before).map(\.op).filter { !$0.isEmpty } == ["comment.list", "comment.add"])
        #expect(c.items.isEmpty)
    }

    @Test("a text that never left goes at any age, without a question")
    func neverLeft() async throws {
        let c = center()
        try c.add(comment("ok"))
        await c.send(ana)
        #expect(c.items.first?.attemptedAt == nil)
        let old = center(now: { Date().addingTimeInterval(40 * 24 * 3600) })
        note([T(root: C(id: "c1", author: "ana", body: "ok", minutes: -600))])
        #expect(await later(old) == ["comment.add"] && old.items.isEmpty)
    }

    @Test("a lost answer, then a refusal inside the same try: it may have arrived, so trying again looks first")
    func lostThenRefused() async throws {
        let c = center()
        c.executor = { OpsExecutorClient(client: QueueServer.client($0), maxAttempts: 2, retryDelay: .zero) }
        let h = host
        QueueServer.answer(host) { _ in
            QueueServer.asked(h).count == 1 ? .success((502, "bad gateway")) : .success((403, #"{"error":"forbidden"}"#))
        }
        try c.add(comment("ok"))
        await c.send(ana)
        #expect(QueueServer.asked(host).count == 2)
        #expect(c.items.first?.refused != nil && c.items.first?.attemptedAt != nil)
        note([T(root: C(id: "c1", author: "ana", body: "ok"))])
        await c.retry(try #require(c.items.first).id)
        #expect(QueueServer.asked(host).dropFirst(2).map(\.op).filter { !$0.isEmpty } == ["comment.list"] && c.items.isEmpty)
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

    @Test("L7: a text whose answer was lost says in the export that it may have arrived; one that never left does not")
    func mayHaveArrived() async throws {
        QueueServer.answer(host) { $0.body.contains("um") ? .failure(URLError(.timedOut)) : .failure(URLError(.notConnectedToInternet)) }
        let c = center()
        try c.add(comment("um"))
        try c.add(comment("dois"))
        await c.send(ana)
        await c.send(ana)
        c.leave(account: ana, reason: .sessionEnded, drafts: drafts, into: replicas)
        let kept = replicas.recovered(account: ana)
        #expect(kept.map { $0.mayHaveArrived == true } == [true, false])
        let files = try ReplicaStore.export(kept, to: root.appendingPathComponent("out")).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(files[0].contains(L("sync.recovery.may_have_arrived")) && files[0].hasSuffix("um") && files[1] == "dois")
    }

    @Test("L10: a dirty replica whose text cannot be read is kept and counted when texts are offered; it goes with the access")
    func unreadable() throws {
        let r = replicas, k = ReplicaKey(account: ana, vaultID: vault, noteID: "n1")
        try r.save(ReplicaMeta(key: k, title: "T", dirty: true), state: Data([1]))
        #expect(r.purge(account: ana, reason: .accountRemoved) { _ in nil }.isEmpty)
        #expect(r.exists(k) && r.pending(account: ana).count == 1)
        r.purge(account: ana, reason: .accessRevoked, offer: false) { _ in "texto" }
        #expect(!r.exists(k) && r.recovered().isEmpty)
    }

    @Test("F4: a replica whose header cannot be read (a newer lumi wrote it) stays when texts are offered; it goes with the access")
    func newerHeader() throws {
        let r = replicas, k = ReplicaKey(account: ana, vaultID: vault, noteID: "n1"), sent = ReplicaKey(account: ana, vaultID: vault, noteID: "n2")
        for x in [k, sent] { try r.save(ReplicaMeta(key: x, title: "T", dirty: x == k), state: Data([1])) }
        var meta = ReplicaMeta(key: k, title: "T", dirty: true)
        meta.version = 9
        try r.save(meta, state: Data([1]))
        try Data([1, 0, 0, 0, 1, 7]).write(to: r.logURL(k))
        #expect(r.purge(account: ana, reason: .accountRemoved) { _ in "texto" }.isEmpty)
        #expect(r.exists(k) && !r.exists(sent) && FileManager.default.fileExists(atPath: r.logURL(k).path))
        r.purge(account: ana, reason: .accessRevoked, offer: false) { _ in "texto" }
        #expect(!r.exists(k))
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

    @Test("sign-out: what the server already has leaves; an unsent note and another account's stay")
    func wipeSent() throws {
        let r = replicas
        let dirty = ReplicaKey(account: ana, vaultID: vault, noteID: "n1"), clean = ReplicaKey(account: ana, vaultID: vault, noteID: "n2")
        let other = ReplicaKey(account: bia, vaultID: vault, noteID: "n2")
        for k in [dirty, clean, other] { try r.save(ReplicaMeta(key: k, title: "T", dirty: k == dirty), state: Data([1])) }
        r.saveListing(BookListingCache(notes: [], capabilities: nil), account: ana, vaultID: vault)
        r.wipeSent(account: ana)
        #expect(r.exists(dirty) && !r.exists(clean) && r.exists(other))
        #expect(r.loadListing(account: ana, vaultID: vault) == nil)
    }

    @Test("N1: sign-out: the same note id in two books of one account: the unsent one stays")
    func wipeSentSameID() throws {
        let r = replicas, sentBook = UUID()
        let dirty = ReplicaKey(account: ana, vaultID: vault, noteID: "readme"), clean = ReplicaKey(account: ana, vaultID: sentBook, noteID: "readme")
        for k in [dirty, clean] {
            try r.save(ReplicaMeta(key: k, title: "T", dirty: k == dirty), state: Data([1]))
            r.saveListing(BookListingCache(notes: [], capabilities: nil), account: ana, vaultID: k.vaultID)
        }
        try r.append(dirty, [.local(Data([2]))])
        r.wipeSent(account: ana)
        #expect(r.exists(dirty) && r.load(dirty)?.updates.count == 2, "the only copy of the text")
        #expect(!r.exists(clean))
        #expect([vault, sentBook].allSatisfy { r.loadListing(account: ana, vaultID: $0) == nil })
    }

    @Test("N1: leaving: one that cannot be kept for the export stays; the same note id in another book goes")
    func purgeSameID() throws {
        let r = replicas
        let dirty = ReplicaKey(account: ana, vaultID: vault, noteID: "readme"), clean = ReplicaKey(account: ana, vaultID: UUID(), noteID: "readme")
        for k in [dirty, clean] { try r.save(ReplicaMeta(key: k, title: "T", dirty: k == dirty), state: Data([1])) }
        try Data().write(to: root.appendingPathComponent("replicas/recovered"))
        r.purge(account: ana, reason: .accountRemoved) { _ in "texto" }
        #expect(r.exists(dirty) && !r.exists(clean))
    }

    // MARK: the list

    @Test("the list shows texts only of signed-in accounts; the others are a count")
    func listing() throws {
        let vid = vault.uuidString.lowercased()
        let book = Book(id: "b1", name: "Livro", kind: .bound, serverURL: ana.serverURL, account: "ana", vaultID: vid, path: nil, sort: 10, addedAt: Date(), lastOpenedAt: nil)
        var bad = comment("ruim")
        bad.refused = "não"
        let copy = RecoveredNote(key: ReplicaKey(account: bia, vaultID: vault, noteID: "n"), title: "segredo", path: nil, text: "segredo", reason: .sessionEnded, uploadable: false)
        let l = UnsentList(ops: [comment("um"), bad, comment("de bia", by: bia)], copies: [copy], notes: [], signedIn: [ana], books: [book])
        #expect(l.entries.compactMap { if case let .op(o) = $0.item { o.text } else { nil } } == ["ruim", "um"])
        #expect(l.entries.allSatisfy { $0.bookID == "b1" })
        #expect(l.hidden == [UnsentList.Hidden(account: bia, count: 2)])
        #expect(!"\(l)".contains("segredo") && !"\(l)".contains("de bia"))
    }

    @Test("its keys: move, retry, discard and export of an account ask, close")
    func listKeys() {
        var log: [String] = []
        let m = UnsentListModel(actions: .init(retry: { log.append("retry " + $0.text) }, discard: { log.append("discard " + $0.id.prefix(3)) },
                                               export: { log.append("export " + $0.text) }, open: { _ in log.append("open") },
                                               erase: { log.append("erase " + $0.username) }, exportAll: { log.append("export all " + $0.username) }, close: { log.append("close") }))
        let copy = RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: "n"), title: "t", path: nil, text: "cópia", reason: .noteDeleted, uploadable: false)
        m.show(UnsentList(ops: [comment("um"), comment("de bia", by: bia)], copies: [copy], notes: [], signedIn: [ana], books: []))
        #expect(m.ids.count == 3 && m.selection == m.ids[0])
        for k in ["r", "d", "j", "r", "e", "d", "y", "Enter", "j", "d", "Escape", "d", "y", "e", "n", "e", "y", "q"] { #expect(m.key(k), "\(k)") }
        #expect(log == ["retry um", "export cópia", "discard cop", "erase bia", "export all bia", "close"])
        #expect(!m.key(":"))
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
            try replicas.saveRecovered(RecoveredNote(key: ReplicaKey(account: ana, vaultID: vault, noteID: t), title: t, path: t + ".md", text: t,
                                                     reason: .noteDeleted, uploadable: true))
        }
        // One key per copy, however many times it is sent.
        func sent() -> Set<String> { Set(QueueServer.asked(host).filter { $0.op == "note.create" }.map(\.key)) }
        #expect(!store.isOffline)
        QueueServer.answer(host) { _ in .success((503, "down")) }
        await store.uploadRecoveredNotes()
        #expect(sent().count == 1 && replicas.recovered().allSatisfy { $0.refused == nil })
        QueueServer.answer(host) { _ in .success((403, #"{"error":"forbidden"}"#)) }
        await store.uploadRecoveredNotes()
        #expect(sent().count == 2 && replicas.recovered().count == 2 && replicas.recovered().allSatisfy { $0.refused != nil })
        let requests = QueueServer.asked(host).count
        await store.uploadRecoveredNotes()
        #expect(QueueServer.asked(host).count == requests)
    }
}
