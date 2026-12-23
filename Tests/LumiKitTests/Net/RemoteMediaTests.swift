import Foundation
import Testing
@testable import LumiKit

/// A site on the network, by host. Every request it gets is written down
/// whole.
final class RemoteSite: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable { case body(Int, Data), redirect(String), fail }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var answers: [String: Answer] = [:]
    private nonisolated(unsafe) static var log: [URLRequest] = []

    static func answer(_ url: String, _ a: Answer) { lock.withLock { answers[url] = a } }
    static func asked(_ part: String) -> [URLRequest] { lock.withLock { log.filter { $0.url?.absoluteString.contains(part) == true } } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let a = Self.lock.withLock { () -> Answer in
            Self.log.append(request)
            return Self.answers[url.absoluteString] ?? .fail
        }
        switch a {
        case let .body(status, data):
            let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Set-Cookie": "id=1; Path=/"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(to):
            let r = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": to])!
            var next = URLRequest(url: URL(string: to)!)
            next.setValue(url.absoluteString, forHTTPHeaderField: "Referer")
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: r)
        case .fail:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        }
    }
}

@Suite("Remote media: the loader")
struct RemoteMediaTests {
    /// Its own names, so that tests running together do not meet.
    let id = UUID().uuidString.prefix(8).lowercased()
    func at(_ path: String, _ name: String = "a") -> String { "https://\(name)-\(id).example/\(path)" }

    static let open: [UInt8] = [93, 184, 216, 34]

    func loader(_ names: [String: [[UInt8]]] = [:]) -> RemoteMediaLoader {
        RemoteMediaLoader(lookUp: { host in names.first { host.hasPrefix($0.key + "-") }?.value ?? [Self.open] },
                          configure: { $0.protocolClasses = [RemoteSite.self] })
    }

    func refusal(_ url: String, _ loader: RemoteMediaLoader? = nil, max: Int64 = 1000) async -> RemoteMediaRefusal? {
        do {
            _ = try await (loader ?? self.loader()).load(URL(string: url)!, maxBytes: max)
            return nil
        } catch { return error }
    }

    @Test("loaded to a private file, which goes with its last use")
    func loads() async throws {
        RemoteSite.answer(at("x.png"), .body(200, Data("bytes".utf8)))
        var file: RemoteFile? = try await loader().load(URL(string: at("x.png"))!, maxBytes: 1000)
        let url = try #require(file?.url)
        #expect(try Data(contentsOf: url) == Data("bytes".utf8) && url.pathExtension == "png")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        file = nil
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("no cookie, account token, referrer or language goes with it, not on a second request nor after a redirect")
    func nothingOfThePerson() async throws {
        RemoteSite.answer(at("1.png"), .redirect(at("2.png", "b")))
        RemoteSite.answer(at("2.png", "b"), .body(200, Data([1])))
        for _ in 0..<2 { #expect(await refusal(at("1.png")) == nil) }
        let asked = RemoteSite.asked(String(id))
        #expect(asked.count == 4)
        for r in asked {
            let sent = Set((r.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() })
            #expect(sent.isDisjoint(with: ["cookie", "authorization", "x-lumi-token", "referer", "origin"]), "\(sent)")
            #expect(r.value(forHTTPHeaderField: "Accept-Language") == "*" && r.value(forHTTPHeaderField: "User-Agent") == "lumi")
        }
    }

    @Test("a redirect to a private address is refused, by its address, its name or what the name resolves to: nothing is sent there",
          arguments: ["https://192.168.0.1/x.png", "https://[::1]/x.png", "https://localhost/x.png", "https://router.lan/x.png",
                      "https://inside-ID.example/x.png", "http://a-ID.example/plain.png", "https://a-ID.example:8443/x.png"])
    func redirect(to raw: String) async {
        let to = raw.replacingOccurrences(of: "ID", with: id)
        RemoteSite.answer(at("r.png"), .redirect(to))
        RemoteSite.answer(to, .body(200, Data([1])))
        let why = await refusal(at("r.png"), loader(["inside": [[10, 0, 0, 5]]]))
        #expect(why == (to.hasPrefix("http:") ? .notHTTPS : .address))
        #expect(RemoteSite.asked(String(id)).map { $0.url?.absoluteString } == [at("r.png")])
        #expect(!RemoteSite.asked(to).contains { $0.url?.absoluteString == to })
    }

    @Test("a name with one private address among public ones is refused; one with none fails; neither is asked")
    func lookedUp() async {
        let names = loader(["mixed": [Self.open, [127, 0, 0, 1]], "none": []])
        #expect(await refusal(at("x.png", "mixed"), names) == .address)
        #expect(await refusal(at("x.png", "none"), names) == .failed)
        #expect(RemoteSite.asked(String(id)).isEmpty)
    }

    @Test("redirects end; an error, a page that is not there and too many bytes load nothing")
    func fails() async {
        RemoteSite.answer(at("loop.png"), .redirect(at("loop.png")))
        #expect(await refusal(at("loop.png")) == .failed)
        #expect(RemoteSite.asked(at("loop.png")).count == RemoteMediaLoader.maxRedirects + 1)
        RemoteSite.answer(at("404.png"), .body(404, Data([1])))
        #expect(await refusal(at("404.png")) == .failed)
        #expect(await refusal(at("down.png")) == .failed)
        RemoteSite.answer(at("big.png"), .body(200, Data(count: 1001)))
        #expect(await refusal(at("big.png")) == .tooLarge)
    }

    @Test("what may be asked for, by the address alone", arguments: [
        ("https://example.com/a.png", nil), ("https://example.com:443/a.png", nil), ("https://bücher.example/a.png", nil),
        ("http://example.com/a.png", .notHTTPS), ("ftp://example.com/a.png", .notHTTPS),
        ("https://user:pass@example.com/a.png", .address), ("https://example.com:8080/a.png", .address),
        ("https://127.0.0.1/a.png", .address), ("https://127%2E0.0.1/a.png", .address), ("https://2130706433/a.png", .address),
        ("https://[fe80::1]/a.png", .address), ("https://localhost/a.png", .address), ("https://nas/a.png", .address),
        ("https://nas.local/a.png", .address), ("https://nas.home.arpa/a.png", .address), ("https://db.internal/a.png", .address),
    ] as [(String, RemoteMediaRefusal?)])
    func names(url: String, why: RemoteMediaRefusal?) throws {
        // An address that is no URL is not drawn at all.
        guard let u = URL(string: url) else { return }
        #expect(RemoteMedia.refusal(u) == why)
    }

    @Test("private, local and reserved addresses", arguments: [
        ("93.184.216.34", true), ("1.1.1.1", true), ("172.32.0.1", true), ("100.128.0.1", true), ("2606:4700::1111", true),
        ("64:ff9b::5db8:d822", true), ("::ffff:1.1.1.1", true),
        ("0.0.0.0", false), ("10.1.2.3", false), ("100.64.0.1", false), ("127.0.0.1", false), ("169.254.169.254", false),
        ("172.16.0.1", false), ("172.31.255.255", false), ("192.168.1.1", false), ("198.18.0.1", false), ("224.0.0.1", false),
        ("255.255.255.255", false), ("::", false), ("::1", false), ("fe80::1%en0", false), ("fd00::1", false), ("ff02::1", false),
        ("::ffff:192.168.0.1", false), ("64:ff9b::a00:1", false), ("2002:7f00:1::", false), ("2001::1", false), ("2001:db8::1", false),
    ])
    func addresses(written: String, isPublic: Bool) throws {
        #expect(RemoteMedia.isPublic(try #require(RemoteMedia.bytes(written))) == isPublic)
    }

    @Test("a playlist is not played, whatever comes before its mark; nor what cannot be read or is not a file", arguments: [
        ("#EXTM3U\n", false), ("\u{FEFF}#EXTM3U", false), ("\r\n\t #EXTM3U", false), ("\u{FEFF} \n#EXTM3U8", false), ("   ", false), ("", false),
        ("ID3#EXTM3U", true), ("\0\0\0\u{18}ftypmp42", true), ("#EXT", true),
    ])
    func playable(text: String, plays: Bool) throws {
        let file = try #require(RemoteFile.make(ext: "mp4"))
        try Data(text.utf8).write(to: file.url)
        #expect(RemoteMedia.isPlayable(file.url) == plays)
        #expect(!RemoteMedia.isPlayable(file.url.appendingPathExtension("x")))
        #expect(!RemoteMedia.isPlayable(URL(string: "data:video/mp4;base64,AAAA")!) && !RemoteMedia.isPlayable(URL(string: "https://e.com/a.mp4")!))
    }

    @Test("files of a process that ended are swept, those of this one stay")
    func sweep() throws {
        let file = try #require(RemoteFile.make(ext: "png"))
        // Beyond the largest process id.
        let dead = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-remote-999999999", isDirectory: true)
        try FileManager.default.createDirectory(at: dead, withIntermediateDirectories: true)
        RemoteMedia.sweepFiles()
        #expect(!FileManager.default.fileExists(atPath: dead.path) && FileManager.default.fileExists(atPath: file.url.path))
    }

    @Test("a file and a data address are not remote")
    func local() {
        for (url, remote) in [("foto.png", false), ("file:///a.png", false), ("data:image/png;base64,AA", false), ("https://e.com/a", true), ("x:y", true)] {
            #expect(RemoteMedia.isRemote(URL(string: url)!) == remote, "\(url)")
        }
    }
}
