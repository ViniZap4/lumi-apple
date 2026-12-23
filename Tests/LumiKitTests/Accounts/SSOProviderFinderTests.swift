import Foundation
import Testing
@testable import LumiKit

/// The sign-in buttons appear by themselves once the address is written.
@MainActor
@Suite("SSO providers: asked quietly, once per written address")
struct SSOProviderFinderTests {
    @MainActor final class Net {
        var answers: [String: [SSO.Provider]] = [:]
        var asked: [String] = []
        var held: [String: CheckedContinuation<Void, Never>] = [:]
        var hold: Set<String> = []
        func read(_ s: String) async -> [SSO.Provider] {
            asked.append(s)
            if hold.contains(s) { await withCheckedContinuation { held[s] = $0 } }
            return answers[s] ?? []
        }
    }

    let net = Net()
    let a = "https://a.test", b = "https://b.test"
    let google = SSO.Provider(id: "1", slug: "g", displayName: "Google", kind: "oidc", icon: "google")
    let key = SSO.Provider(id: "2", slug: "k", displayName: "Chave", kind: "oidc")

    func finder() -> SSOProviderFinder {
        let net = net
        return SSOProviderFinder { await net.read($0) }
    }
    func until(_ what: () -> Bool) async { for _ in 0..<2000 where !what() { try? await Task.sleep(for: .milliseconds(1)) } }
    /// Long enough for a request that should not be made.
    func settle() async { try? await Task.sleep(for: .milliseconds(40)) }

    @Test("L2: nothing is asked while the address is being typed, only once it is written")
    func typing() async {
        net.answers[a] = [google]
        let f = finder()
        for n in 1...a.count { f.typed(String(a.prefix(n))) }
        await settle()
        #expect(net.asked.isEmpty && f.providers.isEmpty)
        f.written(a)
        await until { !f.providers.isEmpty }
        #expect(net.asked == [a] && f.providers == [google])
        f.typed(a + "/")
        f.written(a + "/")
        await settle()
        #expect(net.asked == [a] && f.providers == [google], "the same server written another way")
    }

    @Test("another address: the buttons go at once, and the late answer of the first says nothing")
    func changed() async {
        net.answers = [a: [google], b: [key]]
        net.hold = [a]
        let f = finder()
        f.written(a)
        await until { net.held[a] != nil }
        f.typed(b)
        f.written(b)
        await until { !f.providers.isEmpty }
        net.held[a]?.resume()
        await settle()
        #expect(f.providers == [key])
        f.typed("https://b.tes!")
        #expect(f.providers.isEmpty)
    }

    @Test("no answer shows nothing and is not asked again on its own; the person can ask")
    func quiet() async {
        let f = finder()
        f.written(a)
        await until { net.asked.count == 1 }
        await settle()
        f.written(a)
        await settle()
        #expect(net.asked == [a] && f.providers.isEmpty)
        net.answers[a] = [google]
        await f.ask(a)
        #expect(net.asked == [a, a] && f.providers == [google])
        await f.ask("não é\nendereço")
        #expect(net.asked.count == 2)
    }

    @Test("the sheet closed: the answer goes nowhere")
    func stopped() async {
        net.answers[a] = [google]
        net.hold = [a]
        let f = finder()
        f.written(a)
        await until { net.held[a] != nil }
        f.stop()
        net.held[a]?.resume()
        await settle()
        #expect(f.providers.isEmpty)
    }

    @Test("L2: the sheet asks when the focus leaves the address")
    func sheet() throws {
        let s = try BookSettingsFileTests.appSource("ServerMenu.swift")
        let left = try #require(s.range(of: "AccountField.addressIsWritten(from, to)"))
        #expect(s[left.upperBound...].prefix(250).contains("finder.written(serverURL)"))
    }

    @Test("L2: the request keeps nothing and sends nothing of this app, and follows no other origin")
    func request() {
        let c = SSOLookup.configuration(like: .shared)
        #expect(c.httpCookieStorage == nil && !c.httpShouldSetCookies && c.httpCookieAcceptPolicy == .never)
        #expect(c.urlCredentialStorage == nil && c.urlCache == nil)
        func same(_ x: String, _ y: String) -> Bool { SSOLookup.isSameOrigin(URL(string: x), URL(string: y)) }
        #expect(same("https://a.test/x", "https://A.test:443/y") && same("http://a.test:8080/", "http://a.test:8080/z"))
        #expect(!same("https://a.test/", "http://a.test/") && !same("https://a.test/", "https://b.a.test/") && !same("https://a.test/", "https://a.test:8443/"))
        #expect(!SSOLookup.isSameOrigin(nil, nil))
    }

    @Test("L2: an answer over 64 KB is not read", arguments: [false, true])
    func longAnswer(isLong: Bool) async throws {
        let host = "sso-long-\(UUID().uuidString.prefix(8).lowercased()).test"
        let body = #"[{"id":"p1","slug":"g","display_name":"G","kind":"oidc"}]"# + String(repeating: " ", count: isLong ? SSOLookup.maxBytes : 10)
        HostRoutedURLProtocol.route(host: host) { _ in (200, Data(body.utf8)) }
        let client = LumiAPIClient(baseURL: URL(string: "https://\(host)")!, token: nil, session: HostRoutedURLProtocol.session)
        #expect(await client.ssoProviders().count == (isLong ? 0 : 1))
    }
}
