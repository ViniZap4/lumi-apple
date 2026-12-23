import Foundation
import Testing
@testable import LumiKit

@Suite("Favicons (batch 1203)")
struct FaviconStoreTests {
    @Test("host: lowercased, punycoded, http(s) DNS names only")
    func host() {
        #expect(FaviconHost.of(URL(string: "https://WWW.Swift.org/docs?x=1#y")!) == "www.swift.org")
        #expect(FaviconHost.of(URL(string: "http://example.com:8080/a")!) == "example.com")
        #expect(FaviconHost.of("https://bücher.example/livros") == "xn--bcher-kva.example")
        #expect(FaviconHost.of("https://münchen.de") == "xn--mnchen-3ya.de")
        #expect(FaviconHost.normalize("例え.jp") == "xn--r8jz45g.jp")
        #expect(FaviconHost.of(URL(string: "https://192.168.0.1/admin")!) == nil)
        #expect(FaviconHost.of(URL(string: "http://[::1]:8080/")!) == nil)
        #expect(FaviconHost.of(URL(string: "http://localhost:3000")!) == nil)
        #expect(FaviconHost.of(URL(string: "https://intranet/")!) == nil)
        #expect(FaviconHost.of(URL(string: "mailto:ana@example.com")!) == nil)
        #expect(FaviconHost.of(URL(string: "file:///Users/x/nota.md")!) == nil)
        #expect(FaviconHost.of(URL(string: "lumi://open?book=x")!) == nil)
        #expect(FaviconHost.of("nota.md") == nil)
        #expect(FaviconHost.normalize("a_b.example.com") == nil)
        #expect(FaviconHost.normalize("-bad.example.com") == nil)
    }

    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _urls: [URLRequest] = []
        var urls: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _urls }
        func add(_ r: URLRequest) { lock.lock(); _urls.append(r); lock.unlock() }
    }

    static func stub(_ calls: Calls, status: @escaping @Sendable (String) -> Int, headers: [String: String] = [:]) -> FaviconStore.Fetch {
        { req in
            calls.add(req)
            let host = req.url?.lastPathComponent ?? ""
            let code = status(host)
            let resp = HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: headers)!
            return (code == 200 ? FaviconStoreTests.png : Data("{\"error\":\"favicon_not_found\"}".utf8), resp)
        }
    }

    let server = URL(string: "https://lumi-api.example.net")!

    @Test("200 is cached: one request per host; only the account's server is asked")
    func cacheHit() async {
        let calls = Calls()
        let store = FaviconStore(fetch: Self.stub(calls, status: { _ in 200 }, headers: ["Cache-Control": "private, max-age=86400", "ETag": "\"abc\""]))
        let a = await store.followed(host: "github.com", server: server, token: "tok")
        let b = await store.followed(host: "github.com", server: server, token: "tok")
        #expect(a == Self.png && b == Self.png)
        #expect(calls.urls.count == 1)
        let req = calls.urls[0]
        #expect(req.url?.absoluteString == "https://lumi-api.example.net/api/favicons/github.com?followed=1")
        #expect(req.value(forHTTPHeaderField: "X-Lumi-Token") == "tok")
        #expect(req.httpShouldHandleCookies == false)
    }

    @Test("404 → nil, negative-cached; errors back off")
    func misses() async {
        let calls = Calls()
        let store = FaviconStore(fetch: Self.stub(calls, status: { $0 == "gone.example" ? 404 : 429 }, headers: ["Retry-After": "120"]))
        #expect(await store.followed(host: "gone.example", server: server, token: nil) == nil)
        #expect(await store.followed(host: "gone.example", server: server, token: nil) == nil)
        #expect(await store.followed(host: "busy.example", server: server, token: nil) == nil)
        #expect(await store.followed(host: "busy.example", server: server, token: nil) == nil)
        #expect(calls.urls.count == 2)
    }

    @Test("expired entries refetch with If-None-Match; 304 keeps the bytes")
    func revalidate() async {
        let calls = Calls()
        final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let fetch: FaviconStore.Fetch = { req in
            calls.add(req)
            let code = req.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" ? 304 : 200
            return (code == 200 ? FaviconStoreTests.png : Data(), HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: ["ETag": "\"v1\""])!)
        }
        let store = FaviconStore(fetch: fetch, now: { clock.t })
        #expect(await store.followed(host: "swift.org", server: server, token: nil) == Self.png)
        clock.t = clock.t.addingTimeInterval(2 * 86_400)
        #expect(await store.followed(host: "swift.org", server: server, token: nil) == Self.png)
        #expect(calls.urls.count == 2)
        #expect(calls.urls[1].value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
    }

    @Test("non-images, oversize bodies and bad hosts are refused")
    func refuse() async {
        let calls = Calls()
        let html: FaviconStore.Fetch = { req in
            calls.add(req)
            return (Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let store = FaviconStore(fetch: html)
        #expect(await store.followed(host: "svg.example", server: server, token: nil) == nil)
        #expect(await store.followed(host: "../admin", server: server, token: nil) == nil)
        #expect(await store.followed(host: "10.0.0.1", server: server, token: nil) == nil)
        #expect(calls.urls.count == 1)
        #expect(FaviconStore.isImage(Data(repeating: 0, count: 2)) == false)
        #expect(FaviconStore.isImage(Data([0x00, 0x00, 0x01, 0x00, 1, 0])) == true)
    }

    @Test("clear() forgets everything (sign-out)")
    func clear() async {
        let calls = Calls()
        let store = FaviconStore(fetch: Self.stub(calls, status: { _ in 200 }))
        _ = await store.followed(host: "github.com", server: server, token: nil)
        #expect(await store.cached(host: "github.com", server: server) != nil)
        await store.clear()
        #expect(await store.cached(host: "github.com", server: server) == nil)
    }

    @Test("preference: link favicons on by default") @MainActor
    func preferenceDefault() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("favprefs-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("apple.yaml")
        let prefs = LumiPreferences(store: PreferencesStore(fileURL: url))
        #expect(prefs.showLinkFavicons == true)
        prefs.showLinkFavicons = false
        #expect(prefs.showLinkFavicons == false)
    }
}
