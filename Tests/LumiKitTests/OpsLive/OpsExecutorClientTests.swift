import Foundation
import Testing
@testable import LumiKit

/// Its own URLProtocol (the shared `MockURLProtocol` is serialized with
/// another suite), scripted per request.
final class OpsMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) throws -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _handler: Handler?

    static func setHandler(_ h: Handler?) {
        lock.lock()
        defer { lock.unlock() }
        _handler = h
    }

    private static var handler: Handler? {
        lock.lock()
        defer { lock.unlock() }
        return _handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            stream.close()
        }
        guard let h = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try h(request, body)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class OpsRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [Data] = []
    private var _paths: [String] = []
    func add(_ path: String, _ b: Data) {
        lock.lock()
        defer { lock.unlock() }
        _paths.append(path)
        _bodies.append(b)
    }
    var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return _bodies }
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return _paths }
}

@Suite("Ops executor client (SPEC-OPS §10, §12)", .serialized)
struct OpsExecutorClientTests {
    static let vault = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    static func client() -> LumiAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OpsMockURLProtocol.self]
        return LumiAPIClient(baseURL: URL(string: "https://lumi.test")!, token: "tok", session: URLSession(configuration: config))
    }

    static func respond(_ req: URLRequest, _ status: Int, _ json: String, headers: [String: String] = [:]) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, Data(json.utf8))
    }

    @Test("ULIDs are 26 Crockford characters, time-prefixed")
    func ulid() {
        let a = ULID.make(millis: 1_700_000_000_000, random: (0, 0))
        #expect(a.count == 26)
        #expect(a.hasSuffix("0000000000000000"))
        #expect(ULID.make(millis: 1, random: (0xFFFF, .max)).hasSuffix("ZZZZZZZZZZZZZZZZ"))
        #expect(ULID.make() != ULID.make())
        #expect(ULID.make().allSatisfy { "0123456789ABCDEFGHJKMNPQRSTVWXYZ".contains($0) })
    }

    @Test("decode: 200 with a changeset, 207 per-op errors, flat whole-request errors")
    func decode() {
        let ok = OpsExecutorClient.decode(RawJSONResponse(status: 200, body: Data("""
        {"changeset_id":"cs_01","results":[{"ok":true,"op":"task.toggle","note":"n","result":{"task":{"h":"ab","n":0}},"crdt_epoch":"e1"}]}
        """.utf8), headers: ["idempotent-replayed": "true"]))
        #expect(ok.allOK && ok.changesetID == "cs_01" && ok.replayed)
        #expect(ok.results.first?.result?["task"]?["h"]?.s == "ab")

        let partial = OpsExecutorClient.decode(RawJSONResponse(status: 207, body: Data("""
        {"changeset_id":"cs_02","results":[{"ok":true,"op":"card.move","note":"a"},
         {"ok":false,"op":"task.toggle","note":"b","error":{"code":"stale_address","message_pt":"O alvo mudou.","details":{"fresh":{}}}}]}
        """.utf8), headers: [:]))
        #expect(partial.isPartial && !partial.allOK && partial.error == nil)
        #expect(partial.firstError?.code == "stale_address" && partial.firstError?.messagePT == "O alvo mudou.")
        #expect(partial.firstError?.fresh != nil)

        let flat = OpsExecutorClient.decode(RawJSONResponse(status: 403, body: Data("""
        {"error":"mirror_read_only","message_pt":"Este livro é um espelho somente leitura.","results":[]}
        """.utf8), headers: [:]))
        #expect(flat.error?.code == "mirror_read_only" && flat.firstError?.messagePT == "Este livro é um espelho somente leitura.")

        let bare = OpsExecutorClient.decode(RawJSONResponse(status: 429, body: Data(), headers: [:]))
        #expect(bare.error?.code == "rate_limited")
    }

    @Test("a network failure is retried with the same idempotency key")
    func retrySameKey() async throws {
        let rec = OpsRequestRecorder()
        let calls = OpsRequestRecorder()
        OpsMockURLProtocol.setHandler { req, body in
            calls.add(req.url!.path, body)
            rec.add(req.url!.path, body)
            if calls.paths.count == 1 { throw URLError(.networkConnectionLost) }
            if calls.paths.count == 2 { return Self.respond(req, 503, "") }
            return Self.respond(req, 200, #"{"changeset_id":"cs_9","results":[{"ok":true,"op":"task.toggle"}]}"#)
        }
        defer { OpsMockURLProtocol.setHandler(nil) }
        let ex = OpsExecutorClient(client: Self.client(), maxAttempts: 3, retryDelay: .milliseconds(1))
        let r = try await ex.run(vaultID: Self.vault, ops: [OpCall(op: "task.toggle", note: "inbox",
                                                                     args: .obj(["task": .obj(["h": .str("9be1c2d0"), "n": .int(0)])]))],
                                 idempotencyKey: "01JTESTKEY")
        #expect(r.changesetID == "cs_9")
        #expect(rec.paths.count == 3)
        #expect(rec.paths.allSatisfy { $0 == "/api/vaults/11111111-2222-3333-4444-555555555555/ops" })
        let keys = rec.bodies.compactMap { try? JV.parse(data: $0)["idempotency_key"]?.s.str }
        #expect(keys == ["01JTESTKEY", "01JTESTKEY", "01JTESTKEY"])
        let first = try JV.parse(data: rec.bodies[0])
        #expect(first["ops"]?.arr.first?["op"]?.s == "task.toggle")
        #expect(first["ops"]?.arr.first?["note"]?.s == "inbox")
        #expect(first["ops"]?.arr.first?["args"]?["task"]?["h"]?.s == "9be1c2d0")
    }

    @Test("revert posts to /api/changesets/:id/revert")
    func revert() async throws {
        let rec = OpsRequestRecorder()
        OpsMockURLProtocol.setHandler { req, body in
            rec.add(req.url!.path, body)
            return Self.respond(req, 200, #"{"changeset_id":"cs_10","reverted":"cs_9","results":[{"ok":true,"op":"changeset.revert","note":"inbox.md"}]}"#)
        }
        defer { OpsMockURLProtocol.setHandler(nil) }
        let r = try await OpsExecutorClient(client: Self.client()).revert(changesetID: "cs_9")
        #expect(rec.paths == ["/api/changesets/cs_9/revert"])
        #expect(r.reverted == "cs_9" && r.allOK)
    }

    @Test("401 surfaces as unauthorized, not retried")
    func unauthorized() async {
        let rec = OpsRequestRecorder()
        OpsMockURLProtocol.setHandler { req, body in
            rec.add(req.url!.path, body)
            return Self.respond(req, 401, #"{"error":"unauthorized"}"#)
        }
        defer { OpsMockURLProtocol.setHandler(nil) }
        do {
            _ = try await OpsExecutorClient(client: Self.client(), retryDelay: .milliseconds(1)).run(vaultID: Self.vault, ops: [])
            Issue.record("expected unauthorized")
        } catch {
            #expect(error == .unauthorized)
        }
        #expect(rec.paths.count == 1)
    }
}
