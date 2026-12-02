import Foundation
import Testing
@testable import LumiKit

private let acct = AccountKey(serverURL: "https://lumi.test", username: "ana")
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func req(_ id: String, expiresIn: TimeInterval = 120, account: AccountKey = acct, reasons: [String] = ["destructive"]) -> AIConfirmationRequest {
    AIConfirmationRequest(id: id, account: account, vaultID: "v1", tokenName: "Claude Code no Mac", runtime: "mcp",
                          ops: ["task.delete"], notes: ["n1"], reasons: reasons, expiresAt: t0.addingTimeInterval(expiresIn))
}

private func row(_ id: String, status: String) -> AIConfirmation {
    try! JSONDecoder().decode(AIConfirmation.self, from: Data(#"{"id":"\#(id)","vault_id":"v1","reasons":[],"status":"\#(status)"}"#.utf8))
}

@MainActor
final class DecideSpy {
    var calls: [(String, Bool)] = []
    var fail: LumiAPIError?
    func decide(_ key: AccountKey, _ id: String, _ approve: Bool) async throws -> AIConfirmation {
        calls.append((id, approve))
        if let fail { throw fail }
        return row(id, status: approve ? "approved" : "denied")
    }
}

@MainActor
@Suite("AI confirmation queue — explicit approval only (SPEC-AI §6.3, §6.4)")
struct AIConfirmationQueueTests {
    @Test("Return, Enter and Space never approve; Escape denies; nothing is sent by a key")
    func keysNeverApprove() async {
        let spy = DecideSpy()
        let q = AIConfirmationQueue { try await spy.decide($0, $1, $2) }
        q.ingest(req("a"), now: t0)
        q.markShown("a", now: t0)
        #expect(q.handleKey(.return) == .swallowed)
        #expect(q.handleKey(.enter) == .swallowed)
        #expect(q.handleKey(.space) == .swallowed)
        #expect(spy.calls.isEmpty)
        #expect(q.items.count == 1)
        #expect(q.handleKey(.escape) == .deny)
        let empty = AIConfirmationQueue { try await spy.decide($0, $1, $2) }
        #expect(empty.handleKey(.escape) == .ignored)
    }

    @Test("Aprovar arms only after the request was shown for armDelay")
    func arming() async {
        let spy = DecideSpy()
        let q = AIConfirmationQueue(armDelay: 0.8) { try await spy.decide($0, $1, $2) }
        q.ingest(req("a"), now: t0)
        // Not shown yet: a click cannot approve.
        #expect(!q.canApprove("a", now: t0.addingTimeInterval(5)))
        #expect(await q.approve("a", now: t0.addingTimeInterval(5)) == false)
        q.markShown("a", now: t0.addingTimeInterval(5))
        #expect(!q.canApprove("a", now: t0.addingTimeInterval(5.3)))
        #expect(await q.approve("a", now: t0.addingTimeInterval(5.3)) == false)
        #expect(spy.calls.isEmpty)
        #expect(q.canApprove("a", now: t0.addingTimeInterval(5.9)))
        #expect(await q.approve("a", now: t0.addingTimeInterval(5.9)))
        #expect(spy.calls.count == 1 && spy.calls[0] == ("a", true))
        #expect(q.items.isEmpty)
    }

    @Test("only the request on screen can be approved; expired ones cannot")
    func onlyCurrent() async {
        let spy = DecideSpy()
        let q = AIConfirmationQueue(armDelay: 0) { try await spy.decide($0, $1, $2) }
        q.ingest(req("b", expiresIn: 100), now: t0)
        q.ingest(req("a", expiresIn: 50), now: t0)
        #expect(q.current?.id == "a")
        #expect(q.queuedCount == 1)
        q.markShown("b", now: t0)
        #expect(!q.canApprove("b", now: t0))
        q.markShown("a", now: t0)
        #expect(!q.canApprove("a", now: t0.addingTimeInterval(51)))
        #expect(q.secondsLeft(q.current!, now: t0.addingTimeInterval(10.2)) == 40)
    }

    @Test("Recusar sends deny and dequeues; the next request takes its place")
    func denyQueue() async {
        let spy = DecideSpy()
        var resolved: [(String, AIConfirmationQueue.Outcome)] = []
        let q = AIConfirmationQueue { try await spy.decide($0, $1, $2) }
        q.onResolved = { resolved.append(($0.id, $1)) }
        q.ingest(req("a", expiresIn: 50), now: t0)
        q.ingest(req("b", expiresIn: 100), now: t0)
        q.ingest(req("a", expiresIn: 50), now: t0) // duplicate (feed + list)
        #expect(q.items.count == 2)
        await q.deny("a")
        #expect(spy.calls.count == 1 && spy.calls[0] == ("a", false))
        #expect(q.current?.id == "b")
        #expect(resolved.count == 1 && resolved[0].0 == "a" && resolved[0].1 == .denied)
    }

    @Test("decided elsewhere / expired: 404 or 409 removes it; network keeps it with a message")
    func failures() async {
        let spy = DecideSpy()
        let q = AIConfirmationQueue(armDelay: 0) { try await spy.decide($0, $1, $2) }
        q.ingest(req("a"), now: t0)
        q.markShown("a", now: t0)
        spy.fail = .network(message: "offline")
        #expect(await q.approve("a", now: t0) == false)
        #expect(q.items.count == 1 && q.lastError != nil)
        spy.fail = .server(status: 404, code: "not_found", detail: nil)
        #expect(await q.approve("a", now: t0) == false)
        #expect(q.items.isEmpty)
    }

    @Test("pending list at launch/reconnect replaces the account's queue; other accounts stay; expiry prunes")
    func replacePending() {
        let other = AccountKey(serverURL: "https://other.test", username: "ana")
        let q = AIConfirmationQueue { _, id, _ in row(id, status: "approved") }
        q.ingest(req("a"), now: t0)
        q.ingest(req("x", account: other), now: t0)
        let listRow = AIConfirmationRequest(row: row("c", status: "pending"), account: acct, tokenName: nil, now: t0)
        #expect(listRow.tokenName == "agente de IA")
        q.replacePending([listRow], for: acct, now: t0)
        #expect(Set(q.items.map(\.id)) == ["c", "x"])
        // A feed event for the same id adds the token name.
        q.ingest(AIConfirmationRequest(event: AIConfirmEvent(confirmationID: "c", vaultID: "v1", tokenName: "Claude", ops: [], notes: [], reasons: [], expiresAt: t0.addingTimeInterval(60)), account: acct), now: t0)
        #expect(q.items.first { $0.id == "c" }?.tokenName == "Claude")
        q.prune(now: t0.addingTimeInterval(500))
        #expect(q.items.isEmpty)
        q.ingest(req("old", expiresIn: -1), now: t0)
        #expect(q.items.isEmpty)
    }

    @Test("reason labels are pt-BR and flag remote URLs")
    func reasons() {
        var r = req("a", reasons: ["destructive", "tainted"])
        r.addsRemoteURLs = true
        #expect(r.reasonLabels.count == 3)
        #expect(r.reasonLabels[0].hasPrefix("Apaga"))
        #expect(r.reasonLabels[2].contains("links"))
    }
}

@Suite("AI rules — policy gating, banner, undo toast, token draft (SPEC-AI §4.1, §6.5)")
struct AIRulesTests {
    @Test("policy picker needs vault.manage (or a wildcard that covers it)")
    func gating() {
        #expect(AIRules.canManagePolicy(capabilities: ["vault.manage"]))
        #expect(AIRules.canManagePolicy(capabilities: ["vault.*"]))
        #expect(AIRules.canManagePolicy(capabilities: ["*"]))
        #expect(!AIRules.canManagePolicy(capabilities: ["note.read", "note.edit", "members.manage"]))
        #expect(!AIRules.canManagePolicy(capabilities: []))
        #expect(!AIRules.canManagePolicy(capabilities: nil))
    }

    @Test("banner: only shared books with an effective policy other than off")
    func banner() {
        #expect(AIRules.bannerText(nil) == nil)
        #expect(AIRules.bannerText(AIPolicyView(policy: nil, effective: .allowed, shared: false)) == nil)
        #expect(AIRules.bannerText(AIPolicyView(policy: .off, effective: .off, shared: true)) == nil)
        #expect(AIRules.bannerText(AIPolicyView(policy: .read, effective: .read, shared: true, setByUsername: "ana"))
                == "A IA está ativada neste livro por ana (leitura).")
        #expect(AIRules.bannerText(AIPolicyView(policy: .allowed, effective: .allowed, shared: true, setByUsername: "ana"))
                == "A IA está ativada neste livro por ana (leitura e escrita).")
        #expect(AIRules.bannerText(AIPolicyView(policy: .allowed, effective: .allowed, shared: true))?.contains("um administrador") == true)
    }

    @Test("undo is offered to the token owner only, never for a revert")
    func undo() {
        let e = AIChangesetEvent(vaultID: "v", changesetID: "cs1", origin: "ai:mcp", userID: "U1", tokenName: "t", ops: ["note.append"], notes: ["n1", "n2", "n3"])
        #expect(AIRules.offersUndo(e, myUserID: "u1"))
        #expect(!AIRules.offersUndo(e, myUserID: "u2"))
        #expect(!AIRules.offersUndo(e, myUserID: nil))
        let rev = AIChangesetEvent(vaultID: "v", changesetID: "cs2", origin: "ai:mcp:revert", userID: "u1", tokenName: "t", ops: [], notes: [], reverts: "cs1")
        #expect(!AIRules.offersUndo(rev, myUserID: "u1"))
        let human = AIChangesetEvent(vaultID: "v", changesetID: "cs3", origin: "op:apple", userID: "u1", tokenName: "", ops: [], notes: [])
        #expect(!AIRules.offersUndo(human, myUserID: "u1"))
        #expect(AIRules.changesetToast(e) { $0 == "n1" ? "Diário" : nil } == "Alteração da IA em Diário e mais 2")
        let one = AIChangesetEvent(vaultID: "v", changesetID: "c", origin: "ai:mcp", userID: "u1", tokenName: "t", ops: [], notes: ["n9"])
        #expect(AIRules.changesetToast(one) { _ in nil } == "Alteração da IA em n9")
    }

    @Test("token draft validation")
    func draft() {
        var d = AgentTokenDraft()
        #expect(d.problem == nil && d.request?.books == .all && d.request?.scope == ["read", "write"])
        d.name = "  "
        #expect(d.problem != nil && d.request == nil)
        d.name = String(repeating: "x", count: 65)
        #expect(d.problem != nil)
        d.name = "ok"
        d.allBooks = false
        #expect(d.problem == "Escolha ao menos um livro.")
        d.books = ["b", "a"]
        #expect(d.request?.books == .some(["a", "b"]))
        #expect(AgentScope.level(of: ["read", "write", "destructive"]) == .destructive)
        #expect(AIRules.mcpCommand == "claude mcp add lumi -- lumi mcp")
    }
}

@Suite("agent-tokens.yaml — the file lumi mcp reads")
struct AgentTokensFileTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lumi-ai-\(UUID().uuidString)/agent-tokens.yaml")
    }

    @Test("upsert writes 0600, replaces the same server, keeps others, parses back")
    func upsert() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try AgentTokensFile.upsert(server: "https://Lumi.Example/", token: "lpk_one", at: url)
        try AgentTokensFile.upsert(server: "https://other.example", token: "lpk_two", at: url)
        try AgentTokensFile.upsert(server: "https://lumi.example", token: "lpk_three", at: url)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let entries = try AgentTokensFile.parse(String(contentsOf: url, encoding: .utf8))
        #expect(entries == [.init(server: "https://other.example", token: "lpk_two"),
                            .init(server: "https://lumi.example", token: "lpk_three")])
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("tokens:\n  - server: \"https://other.example\"\n    token: \"lpk_two\"\n"))
    }

    @Test("parses what a person writes by hand (unquoted, compact lists, comments)")
    func parseHand() throws {
        let text = "# mine\ntokens:\n- server: https://a.test\n  token: lpk_a\n  - server: 'https://b.test'\n    token: \"lpk_b\"\n"
        #expect(try AgentTokensFile.parse(text) == [.init(server: "https://a.test", token: "lpk_a"),
                                                    .init(server: "https://b.test", token: "lpk_b")])
        #expect(try AgentTokensFile.parse("") == [])
    }

    @Test("refuses session tokens and leaves an unknown file untouched")
    func refusals() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(throws: AgentTokensFile.FileError.notAgentToken) { try AgentTokensFile.upsert(server: "https://a", token: "sess", at: url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "other: 1\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: AgentTokensFile.FileError.unrecognized(line: 1)) { try AgentTokensFile.upsert(server: "https://a", token: "lpk_x", at: url) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "other: 1\n")
    }

    @Test("serverKey matches the TUI's normalisation")
    func serverKey() {
        #expect(AgentTokensFile.serverKey(" HTTPS://Lumi.Example:8443/ ") == "https://lumi.example:8443")
        #expect(AgentTokensFile.serverKey("https://x.test/base/") == "https://x.test/base")
    }
}
