import Foundation
import Testing
@testable import LumiKit

/// Creating accounts follows the server's policy (LUMI-357).
@MainActor
@Suite("Signup: open, closed, unknown")
struct SignupGateTests {
    /// A server per host; `hold` keeps an answer back until released.
    @MainActor final class Net {
        var answers: [String: SignupGate.Answer] = [:]
        var asked: [String] = []
        var held: [String: CheckedContinuation<Void, Never>] = [:]
        var hold: Set<String> = []
        func read(_ s: String) async -> SignupGate.Answer {
            asked.append(s)
            if hold.contains(s) { await withCheckedContinuation { held[s] = $0 } }
            return answers[s] ?? .failure(.network(message: "down"))
        }
    }

    static func info(_ registration: String?) -> SignupGate.Answer {
        .success(ServerInfo(name: "n", version: "1", protocolVersion: 1, publicKey: nil, registration: registration))
    }

    let net = Net()
    let a = "https://a.test", b = "https://b.test"
    var gate: SignupGate { let net = net; return SignupGate { await net.read($0) } }

    func until(_ what: () -> Bool) async { for _ in 0..<2000 where !what() { await Task.yield(); try? await Task.sleep(for: .milliseconds(1)) } }

    @Test("open and unknown hide nothing; anything else is closed", arguments: [("open", false), ("invite-only", true), ("closed", true), ("", false), (nil, false)] as [(String?, Bool)])
    func policies(_ value: String?, _ closed: Bool) async {
        net.answers[a] = Self.info(value)
        let g = gate
        #expect(!g.isClosed(a), "nothing is hidden before the answer")
        await g.ask("a.test/")
        #expect(g.isClosed(a) == closed && g.isClosed("  https://A.test/ ") == closed && !g.isClosed(b) && !g.isClosed(""))
    }

    @Test("an old server or none at all: unknown, and the next read asks again")
    func noAnswer() async {
        let g = gate
        await g.ask(a)
        #expect(!g.isClosed(a))
        net.answers[a] = Self.info("invite-only")
        await g.ask(a)
        await g.ask(a)
        #expect(g.isClosed(a) && net.asked == [a, a], "a failure is not kept, an answer is")
        #expect(await g.ask("not an address\n") == nil)
    }

    @Test("the late answer of the server typed before says nothing about this one")
    func late() async {
        net.answers = [a: Self.info("invite-only"), b: Self.info("open")]
        net.hold = [a]
        let g = gate
        let first = Task { await g.ask(a) }
        await until { net.held[a] != nil }
        await g.ask(b)
        net.held[a]?.resume()
        _ = await first.value
        #expect(!g.isClosed(b) && !g.isClosed(a))
        net.hold = []
        await g.ask(a)
        #expect(g.isClosed(a), "asked again once it is the one typed")
    }

    @Test("a closed server is told apart before anything is sent")
    func notSent() async {
        net.answers[a] = Self.info("invite-only")
        let g = gate
        var sent = 0
        await #expect(throws: LumiAPIError.server(status: 403, code: "registration_closed", detail: nil)) {
            try await g.signUp(a) { () async throws(LumiAPIError) -> Int in sent += 1; return 1 }
        }
        #expect(sent == 0 && g.isClosed(a))
    }

    @Test("403 registration_closed closes it even when the policy cannot be read; another error does not")
    func refused() async {
        let g = gate
        let no = LumiAPIError.server(status: 403, code: "registration_closed", detail: nil), taken = LumiAPIError.server(status: 409, code: "username_taken", detail: nil)
        await #expect(throws: taken) { try await g.signUp(a) { () async throws(LumiAPIError) -> Int in throw taken } }
        #expect(!g.isClosed(a))
        await #expect(throws: no) { try await g.signUp(a) { () async throws(LumiAPIError) -> Int in throw no } }
        #expect(g.isClosed(a))
        let n = net.asked.count
        await until { net.asked.count >= n }
        #expect(g.isClosed(a), "the read that follows failed: it stays closed")
        // opened again meanwhile
        net.answers[a] = Self.info("open")
        await g.ask(a, again: true)
        #expect(!g.isClosed(a))
        #expect(try! await g.signUp(a) { () async throws(LumiAPIError) -> Int in 7 } == 7)
    }

    @Test("`registration` as true or false counts, and an unknown form hides nothing else")
    func forms() throws {
        func read(_ v: String) throws -> ServerInfo { try JSONDecoder().decode(ServerInfo.self, from: Data(#"{"name":"n","registration":\#(v)}"#.utf8)) }
        #expect(try ["true", "false", #""open""#, "null", "{}"].map { try read($0).registration } == ["open", "closed", "open", nil, nil])
        #expect(try read("[1]").name == "n")
    }

    @Test("the sheet: the option goes, invites do not ask the policy, a signup never turns into a sign-in")
    func sheet() throws {
        let s = try BookSettingsFileTests.appSource("ServerMenu.swift")
        #expect(s.contains("signupClosed ? [.signIn, .invite] : Mode.allCases") && s.contains("let asked = mode") && s.contains("switch asked {"))
        let invite = try #require(s.range(of: "acceptInviteWithSignup(")), register = try #require(s.range(of: "gate.signUp("))
        #expect(register.lowerBound < invite.lowerBound && !s[invite.lowerBound...].contains("gate.signUp("))
    }
}
