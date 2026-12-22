import Foundation
import Testing
@testable import LumiKit

/// A URLProtocol answering with status, headers and body per request.
final class FilesURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, [String: String], Data)
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]
    static func route(host: String, _ h: @escaping Handler) { lock.lock(); handlers[host] = h; lock.unlock() }
    static func handler(_ host: String?) -> Handler? { lock.lock(); defer { lock.unlock() }; return host.flatMap { handlers[$0] } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let h = Self.handler(request.url?.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
        }
        let (status, headers, body) = h(request)
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FilesURLProtocol.self]
        return URLSession(configuration: c)
    }
}

final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite("Attachments v1 client")
struct AttachmentsTests {
    let vault = UUID(uuidString: "8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f")!

    func client(_ host: String) -> AttachmentsClient {
        AttachmentsClient(baseURL: URL(string: "https://\(host)")!, token: "tok", vaultID: vault, session: FilesURLProtocol.session)
    }

    @Test("GET sends the token, encodes path segments, and revalidates by ETag (304 → cached bytes)")
    func getAndCache() async throws {
        let host = "fa-\(UUID().uuidString.prefix(8).lowercased()).test"
        let log = Log()
        FilesURLProtocol.route(host: host) { req in
            log.add("\(req.url!.absoluteString)|\(req.value(forHTTPHeaderField: "X-Lumi-Token") ?? "")|\(req.value(forHTTPHeaderField: "If-None-Match") ?? "")")
            if req.value(forHTTPHeaderField: "If-None-Match") == "\"s1\"" { return (304, [:], Data()) }
            return (200, ["ETag": "\"s1\"", "Content-Type": "image/png"], Data([9, 8, 7]))
        }
        let cache = AttachmentCache()
        let c = client(host)
        let a = try await cache.load(c, path: "Formatação/minha foto.png")
        let b = try await cache.load(c, path: "Formatação/minha foto.png")
        #expect(a.data == Data([9, 8, 7]) && b.data == a.data && b.mime == "image/png")
        let lines = log.all
        #expect(lines.count == 2, "\(lines)")
        #expect(lines[0].contains("/api/vaults/8c5a1d9f-2e3b-4c4d-9e5f-6a7b8c9d0e1f/files/Formata%C3%A7%C3%A3o/minha%20foto.png|tok|"))
        #expect(lines[1].hasSuffix("|tok|\"s1\""))
    }

    @Test("upload: If-None-Match *, 412 → ' 2' suffix; returns the server path")
    func upload() async throws {
        let host = "fu-\(UUID().uuidString.prefix(8).lowercased()).test"
        let log = Log()
        FilesURLProtocol.route(host: host) { req in
            let path = req.url!.path
            log.add("\(req.httpMethod!) \(path) \(req.value(forHTTPHeaderField: "If-None-Match") ?? "-") \(req.value(forHTTPHeaderField: "Content-Type") ?? "")")
            if path.hasSuffix("/foto.png") { return (412, [:], Data(#"{"error":"exists"}"#.utf8)) }
            return (201, ["ETag": "\"x\""], Data(#"{"path":"attachments/foto 2.png","size":3,"mime":"image/png","sha256":"x","updated_at":"2026-12-02T10:00:00Z"}"#.utf8))
        }
        let path = try await client(host).upload(name: "foto.png", data: Data([1, 2, 3]))
        #expect(path == "attachments/foto 2.png")
        #expect(log.all == ["PUT /api/vaults/\(vault.uuidString.lowercased())/files/attachments/foto.png * image/png",
                            "PUT /api/vaults/\(vault.uuidString.lowercased())/files/attachments/foto 2.png * image/png"])
    }

    @Test("errors map to pt-BR reasons: 413 with max_bytes, 415, 403 mirror")
    func errors() async {
        let host = "fe-\(UUID().uuidString.prefix(8).lowercased()).test"
        FilesURLProtocol.route(host: host) { req in
            if req.url!.path.hasSuffix("big.png") { return (413, [:], Data(#"{"error":"file_too_large","max_bytes":26214400}"#.utf8)) }
            if req.url!.path.hasSuffix("m.png") { return (403, [:], Data(#"{"error":"mirror_read_only"}"#.utf8)) }
            return (415, [:], Data(#"{"error":"unsupported_type"}"#.utf8))
        }
        let c = client(host)
        await #expect(throws: AttachmentError.tooLarge(maxBytes: 26_214_400)) { try await c.upload(name: "big.png", data: Data()) }
        #expect(AttachmentError.tooLarge(maxBytes: 26_214_400).message == "arquivo maior que 25 MB")
        await #expect(throws: AttachmentError.unsupportedType) { try await c.upload(name: "x.png", data: Data()) }
        await #expect(throws: AttachmentError.unsupportedType) { try await c.upload(name: "x.svg", data: Data()) }
        await #expect(throws: AttachmentError.forbidden("mirror_read_only")) { try await c.upload(name: "m.png", data: Data()) }
    }

    @Test("list decodes a bare array with a prefix")
    func list() async throws {
        let host = "fl-\(UUID().uuidString.prefix(8).lowercased()).test"
        FilesURLProtocol.route(host: host) { req in
            #expect(req.url!.query == "prefix=img/")
            return (200, [:], Data(#"[{"path":"img/a.png","size":3,"mime":"image/png","sha256":"s","updated_at":"2026-12-02T10:00:00Z"}]"#.utf8))
        }
        let l = try await client(host).list(prefix: "img/")
        #expect(l == [AttachmentInfo(path: "img/a.png", size: 3, mime: "image/png", sha256: "s")])
    }

    @Test("naming: pasted images, sanitised drops, dedupe suffixes")
    func naming() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!
        #expect(AttachmentNaming.pastedName(now: d, timeZone: TimeZone(identifier: "UTC")!) == "colado-20261202-120000.png")
        #expect(AttachmentNaming.sanitize("../a/b\\c.png") == "-a-b-c.png")
        #expect(AttachmentNaming.sanitize(".hidden.png") == "hidden.png")
        #expect(AttachmentNaming.sanitize("a [1]|b #2^.png") == "a 1 b 2 .png")
        #expect(AttachmentNaming.deduped("foto.png", 3) == "foto 3.png")
        #expect(AttachmentNaming.deduped("LEIAME", 2) == "LEIAME 2")
    }
}

@Suite("Attachment references")
struct AttachmentRefTests {
    @Test("LUMI-337: what is written reads back to the same file, in a local and in a server book", arguments: [
        "attachments/foto.png", "attachments/foto 2.png", "attachments/a (1).png", "attachments/100%.png", "attachments/a%20b.png",
        "attachments/n#1.png", "attachments/o quê?.png", "attachments/a|400.png", "attachments/[x].png", "attachments/água.pdf", "nota/x.mp4",
    ])
    func written337(_ file: String) throws {
        for note in ["n.md", "Projetos/lumi/n.md", "attachments/n.md"] {
            let text = LinkWriter.attachment(file, from: note)
            #expect(text.hasPrefix("![") && !text.contains("[["))
            let root = URL(fileURLWithPath: "/tmp/book", isDirectory: true)
            for local in [true, false] {
                let base = local ? root.appendingPathComponent(note).deletingLastPathComponent() : nil
                guard case let .media(m)? = MarkdownParser.parse(text, baseURL: base).blocks.first else { Issue.record("\(text): no media"); continue }
                let back = AttachmentRef.written(m.url, root: local ? root : nil, notePath: note)
                #expect(back.flatMap { AttachmentRef.resolve($0, notePath: note, files: [file, "outra/foto.png"]) } == file, "\(text) in \(note), local \(local)")
                #expect(m.display == .none)
            }
        }
    }

    let files = ["attachments/foto.png", "Formatação/img/capa.png", "x/foto.png"]

    @Test("rendered URLs back to the written reference, then shortest-path resolution")
    func written() {
        let root = URL(fileURLWithPath: "/tmp/book", isDirectory: true)
        let note = "Formatação/Texto.md"
        let inFolder = URL(fileURLWithPath: "/tmp/book/Formatação/foto.png")
        #expect(AttachmentRef.written(inFolder, root: root, notePath: note) == "foto.png")
        #expect(AttachmentRef.written(URL(fileURLWithPath: "/tmp/book/attachments/foto.png"), root: root, notePath: note) == "/attachments/foto.png")
        #expect(AttachmentRef.written(URL(string: "img/capa%20nova.png")!, root: nil, notePath: note) == "img/capa nova.png")
        #expect(AttachmentRef.written(URL(string: "https://x.test/a.png")!, root: nil, notePath: note) == nil)
        #expect(AttachmentRef.resolve("img/capa.png", notePath: note, files: files) == "Formatação/img/capa.png")
        #expect(AttachmentRef.resolve("capa.png", notePath: "Comece aqui.md", files: files) == "Formatação/img/capa.png")
        #expect(AttachmentRef.resolve("foto.png", notePath: "Comece aqui.md", files: files) == "attachments/foto.png")
        #expect(AttachmentRef.resolve("foto.png", notePath: "x/n.md", files: files) == "x/foto.png")
        #expect(AttachmentRef.resolve("nada.png", notePath: note, files: files) == nil)
    }
}
