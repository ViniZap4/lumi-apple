import Foundation
import Testing
@testable import LumiKit

// The Mac's in-app AI (SPEC-AI R2) with a deterministic provider: the
// `ga` suggestion, chunking, the tool loop, confirmation gating, the book
// gate and the provider wire formats.

// MARK: - Fakes

@MainActor
final class FakeLocalBook: AILocalBookHost {
    var notes: [String: String]
    var writes: [(String, [TextEdit])] = []
    init(_ notes: [String: String]) { self.notes = notes }

    func readNote(_ ref: String) -> (path: String, text: String)? {
        let path = ref.hasSuffix(".md") || ref.hasSuffix(".canvas") ? ref : ref + ".md"
        return notes[path].map { (path, $0) }
    }
    func applyEdits(path: String, _ edits: [TextEdit]) throws {
        writes.append((path, edits))
        notes[path] = TextEdit.apply(edits, to: notes[path] ?? "")
    }
    func createNote(path: String, text: String) throws -> String { notes[path] = text; return path }
    func notePaths() -> [String] { notes.keys.sorted() }
    func search(_ query: String, limit: Int) -> [(path: String, title: String, snippet: String)] {
        notes.filter { $0.value.localizedCaseInsensitiveContains(query) }.keys.sorted().prefix(limit).map { ($0, $0, "…") }
    }
}

final class FakeHTTP: AIHTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var requests: [URLRequest] = []
    let handler: @Sendable (URLRequest, Int) -> (Int, String)
    init(_ handler: @escaping @Sendable (URLRequest, Int) -> (Int, String)) { self.handler = handler }
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let n = lock.withLock { () -> Int in
            requests.append(request)
            return requests.count - 1
        }
        let (s, b) = handler(request, n)
        return (s, Data(b.utf8))
    }
    var all: [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
}

func toolUse(_ name: String, _ input: String, id: String = "t1") -> AIEvent {
    .toolUse(AIToolUse(id: id, name: name, input: input))
}

func personal() -> AIBookContext { AIBookContext(id: "b1", kind: .local) }

// MARK: - Suggestion

@Suite("AI suggestion (ga)")
@MainActor
struct AISuggestionTests {
    @Test("reescrever: streamed proposal, word hunks, accept all is minimal ranged edits")
    func rewriteAcceptAll() async {
        let p = ScriptedAIProvider { _, _ in [.text("O gato "), .text("preto dorme "), .text("no sofá.")] }
        let note = "Intro.\nO gato dorme na cama.\nFim."
        let sel = (note as NSString).range(of: "O gato dorme na cama.")
        let s = AISuggestion(action: .reescrever, range: sel, original: "O gato dorme na cama.", provider: p)
        s.start()
        await s.wait()
        #expect(s.phase == .ready)
        #expect(s.proposal == "O gato preto dorme no sofá.")
        #expect(s.hunks.count >= 2)
        let r = try! #require(s.acceptAllEdits())
        #expect(r.expected == "O gato dorme na cama.")
        // No replace-all: every edit is inside the selection and smaller.
        #expect(r.edits.allSatisfy { $0.location >= sel.location && $0.length < sel.length })
        #expect(TextEdit.apply(r.edits, to: note) == "Intro.\nO gato preto dorme no sofá.\nFim.")
    }

    @Test("X rejects a hunk, s accepts one, then the rest")
    func hunkReview() async {
        let p = ScriptedAIProvider { _, _ in [.text("Um cão grande corre rápido.")] }
        let original = "Um gato pequeno corre devagar."
        var note = "# T\n" + original
        let range = NSRange(location: 4, length: (original as NSString).length)
        let s = AISuggestion(action: .corrigir, range: range, original: original, provider: p)
        s.start()
        await s.wait()
        #expect(s.hunks.count == 2)
        s.rejectFocused()
        #expect(s.pendingHunks.count == 1)
        let one = try! #require(s.acceptFocusedEdits())
        note = TextEdit.apply(one.edits, to: note)
        #expect(note == "# T\nUm gato pequeno corre rápido.")
        #expect(s.pendingHunks.isEmpty)
        #expect(s.acceptAllEdits() == nil)
    }

    @Test("s then a: offsets follow the hunks already accepted")
    func acceptOneThenAll() async {
        let p = ScriptedAIProvider { _, _ in [.text("aaa XX bbb YY ccc")] }
        let original = "aaa x bbb y ccc"
        var note = original
        let s = AISuggestion(action: .reescrever, range: NSRange(location: 0, length: 15), original: original, provider: p)
        s.start()
        await s.wait()
        #expect(s.hunks.count == 2)
        let first = try! #require(s.acceptFocusedEdits())
        #expect(AISuggestion.locate(first.expected, in: note, near: s.range) == 0)
        note = TextEdit.apply(first.edits, to: note)
        let rest = try! #require(s.acceptAllEdits())
        #expect(rest.expected == note)
        note = TextEdit.apply(rest.edits, to: note)
        #expect(note == "aaa XX bbb YY ccc")
    }

    @Test("resumir inserts a summary callout after the selection; explicar writes nothing")
    func insertAndAnswer() async {
        let p = ScriptedAIProvider { _, _ in [.text("Resumo curto.")] }
        let s = AISuggestion(action: .resumir, range: NSRange(location: 0, length: 5), original: "Texto", provider: p)
        s.start()
        await s.wait()
        let r = try! #require(s.acceptAllEdits())
        #expect(TextEdit.apply(r.edits, to: "Texto\nresto") == "Texto\n\n> [!summary] Resumo (IA)\n> Resumo curto.\nresto")
        let e = AISuggestion(action: .explicar, range: NSRange(location: 0, length: 5), original: "Texto", provider: p)
        e.start()
        await e.wait()
        #expect(e.phase == .ready)
        #expect(e.acceptAllEdits() == nil)
        #expect(e.insertBelowEdits() != nil)
    }

    @Test("the note changed under the proposal: re-located once, refused when gone or ambiguous")
    func locate() {
        #expect(AISuggestion.locate("abc", in: "xxabc", near: NSRange(location: 2, length: 3)) == 2)
        #expect(AISuggestion.locate("abc", in: "new line\nxxabc", near: NSRange(location: 2, length: 3)) == 11)
        #expect(AISuggestion.locate("abc", in: "abc abc", near: NSRange(location: 9, length: 3)) == nil)
        #expect(AISuggestion.locate("abc", in: "zzz", near: NSRange(location: 0, length: 3)) == nil)
        #expect(AISuggestion.rebase([TextEdit(location: 5, length: 1, replacement: "x")], from: 2, to: 11)
                == [TextEdit(location: 14, length: 1, replacement: "x")])
    }

    @Test("guardrail errors surface as calm pt-BR; Esc cancels the stream")
    func errorsAndCancel() async {
        struct Failing: AIModelProvider {
            let kind: AIProviderKind = .apple
            let contextTokens = 4_096
            let handlesToolsNatively = true
            func availability() async -> AIAvailability { .available }
            func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, Error> {
                AsyncThrowingStream { $0.finish(throwing: AIProviderError.guardrail) }
            }
        }
        let s = AISuggestion(action: .reescrever, range: NSRange(location: 0, length: 3), original: "abc", provider: Failing())
        s.start()
        await s.wait()
        #expect(s.phase == .failed(AIProviderError.guardrail.messagePT))

        let slow = ScriptedAIProvider { _, _ in Array(repeating: AIEvent.text("x"), count: 200) }
        slow.delay = .milliseconds(5)
        let c = AISuggestion(action: .reescrever, range: NSRange(location: 0, length: 3), original: "abc", provider: slow)
        c.start()
        try? await Task.sleep(for: .milliseconds(30))
        c.cancel()
        #expect(c.phase == .failed("Cancelado."))
        #expect(c.acceptAllEdits() == nil)
    }

    @Test("long selection on the small window: chunked, every request fits")
    func chunkedRewrite() async {
        let para = String(repeating: "Uma frase de exemplo com palavras. ", count: 40)
        let original = (0..<8).map { "\(para)\($0)" }.joined(separator: "\n\n")
        let p = ScriptedAIProvider(contextTokens: 4_096) { req, _ in
            // Echo the piece back in upper case.
            let prompt = req.messages.last!.text
            let body = prompt.components(separatedBy: "<texto>\n").last!.components(separatedBy: "\n</texto>").first!
            return [.text(body.uppercased())]
        }
        let s = AISuggestion(action: .reescrever, range: NSRange(location: 0, length: (original as NSString).length),
                             original: original, provider: p)
        s.start()
        await s.wait()
        #expect(p.requests.count > 1)
        for r in p.requests {
            #expect(AIText.estimateTokens(r.system + r.messages.map(\.text).joined()) + r.maxOutputTokens <= 4_096)
        }
        #expect(s.proposal == original.uppercased())
    }

    @Test("menu keys: letters and 1–6")
    func keys() {
        #expect(AISelectionAction.from(key: "r") == .reescrever)
        #expect(AISelectionAction.from(key: "1") == .resumir)
        #expect(AISelectionAction.from(key: "6") == .corrigir)
        #expect(AISelectionAction.from(key: "z") == nil)
        #expect(Set(AISelectionAction.menu.map(\.key)).count == 6)
    }
}

// MARK: - Text

@Suite("AI text: estimate, chunks, diff")
struct AITextTests {
    @Test("chunks rebuild the text and respect the budget")
    func chunks() {
        let text = (0..<50).map { "Parágrafo \($0) com acentuação e emoji 🎉. " + String(repeating: "palavra ", count: $0 % 7 * 10) }
            .joined(separator: "\n\n") + String(repeating: "x", count: 5_000)
        let pieces = AIText.chunks(text, maxTokens: 300)
        #expect(pieces.joined() == text)
        #expect(pieces.allSatisfy { AIText.estimateTokens($0) <= 300 })
        #expect(AIText.chunks("", maxTokens: 10).isEmpty)
        #expect(AIText.chunks("curto", maxTokens: 100) == ["curto"])
    }

    @Test("tail and clip")
    func tailClip() {
        let t = (0..<200).map { "linha \($0)" }.joined(separator: "\n")
        let tail = AIText.tail(t, maxTokens: 50)
        #expect(t.hasSuffix(tail))
        #expect(AIText.estimateTokens(tail) <= 50)
        let c = AIText.clip(t, maxTokens: 20)
        #expect(c.contains("[cortado"))
        #expect(AIText.clip("ok", maxTokens: 20) == "ok")
    }

    @Test("diff: hunks re-create the proposal, emoji-safe", arguments: [
        ("O gato dorme.", "O gato preto dorme."),
        ("abc", "abd"),
        ("Olá 🎉 mundo", "Olá 🎊 mundo novo"),
        ("linha 1\nlinha 2\n", "linha 1\nlinha dois\n"),
        ("tudo diferente", "nada igual aqui"),
        ("", "novo"),
    ])
    func diff(_ pair: (String, String)) {
        let hunks = AIDiff.hunks(old: pair.0, new: pair.1)
        #expect(TextEdit.apply(AIDiff.edits(hunks), to: pair.0) == pair.1)
        let segs = AIDiff.segments(old: pair.0, hunks: hunks)
        var rebuilt = ""
        for s in segs { if case let .same(t) = s { rebuilt += t } else if case let .added(t, _) = s { rebuilt += t } }
        #expect(rebuilt == pair.1)
    }

    @Test("diff: no change, no hunks")
    func noChange() { #expect(AIDiff.hunks(old: "igual", new: "igual").isEmpty) }
}

// MARK: - Gate, consent, settings

@Suite("AI gate: policy, sealed, consent")
struct AIGateTests {
    func bound(_ effective: AIPolicy, shared: Bool) -> AIBookContext {
        AIBookContext(id: "b", kind: .bound, vaultID: "V1", policy: AIPolicyView(policy: nil, effective: effective, shared: shared))
    }

    @Test("policy ceiling")
    func policy() {
        #expect(AIInAppGate.evaluate(personal(), provider: .anthropic) == .allowed(.write))
        #expect(AIInAppGate.evaluate(bound(.allowed, shared: false), provider: .apple) == .allowed(.write))
        #expect(AIInAppGate.evaluate(bound(.read, shared: true), provider: .apple) == .allowed(.read))
        #expect(AIInAppGate.evaluate(bound(.off, shared: true), provider: .apple).reasonPT?.contains("administrador") == true)
        // Unknown policy fails closed.
        #expect(AIInAppGate.evaluate(AIBookContext(id: "b", kind: .bound), provider: .apple).access == nil)
        #expect(AIInAppGate.permits(.read, read: true) && !AIInAppGate.permits(.read, read: false))
    }

    @Test("sealed books: on-device only unless the per-book override")
    func sealed() {
        var b = personal()
        b.sealed = true
        #expect(AIInAppGate.evaluate(b, provider: .apple) == .allowed(.write))
        #expect(AIInAppGate.evaluate(b, provider: .ollama) == .allowed(.write))
        #expect(AIInAppGate.evaluate(b, provider: .anthropic).access == nil)
        b.sealedCloudOverride = [.anthropic]
        #expect(AIInAppGate.evaluate(b, provider: .anthropic) == .allowed(.write))
    }

    @Test("consent precedence: book row over all-books; never; once expires")
    func consent() {
        let now = Date()
        let all = AIConsent(provider: "apple", vaultID: nil, scope: .always)
        let never = AIConsent(provider: "apple", vaultID: "v1", scope: .never)
        #expect(AIInAppGate.consent(rows: [], provider: .apple, vaultID: "v1") == .required)
        #expect(AIInAppGate.consent(rows: [all], provider: .apple, vaultID: "v1") == .allowed)
        #expect(AIInAppGate.consent(rows: [all, never], provider: .apple, vaultID: "V1") == .denied)
        #expect(AIInAppGate.consent(rows: [all], provider: .anthropic, vaultID: "v1") == .required)
        let once = AIConsent(provider: "ollama", vaultID: "v1", scope: .once, expiresAt: now.addingTimeInterval(60))
        #expect(AIInAppGate.consent(rows: [once], provider: .ollama, vaultID: "v1", now: now) == .allowed)
        #expect(AIInAppGate.consent(rows: [once], provider: .ollama, vaultID: "v1", now: now.addingTimeInterval(3_700)) == .required)
        #expect(AIInAppGate.consentBody(.apple).contains("neste Mac"))
    }

    @Test("confirmation rule (§6.3)")
    func confirmation() {
        #expect(AIInAppGate.needsConfirmation(destructive: true, read: false, tainted: false))
        #expect(AIInAppGate.needsConfirmation(destructive: false, read: false, tainted: true))
        #expect(!AIInAppGate.needsConfirmation(destructive: false, read: false, tainted: false))
        #expect(!AIInAppGate.needsConfirmation(destructive: false, read: true, tainted: true))
    }

    @Test("settings: off by default, Apple default, round trip, local consents")
    func settings() throws {
        var s = AIInAppSettings()
        #expect(!s.enabled && s.provider == .apple)
        #expect(!s.helperTitleTags && !s.helperCardSummary && !s.helperCardsFromText && !s.helperSprintSummary)
        s.enabled = true
        s.provider = .ollama
        s.setLocalConsent(bookID: "b1", provider: .apple, scope: .always)
        s.sealedOverrides["b2"] = ["anthropic"]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ai-mac-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try s.save(to: url)
        let back = AIInAppSettings.load(from: url)
        #expect(back == s)
        #expect(AIInAppGate.consent(rows: back.localConsentRows(bookID: "b1"), provider: .apple, vaultID: "b1") == .allowed)
        #expect(back.sealedOverride(bookID: "b2") == [.anthropic])
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("Ollama: loopback only")
    func ollamaHost() {
        #expect(AIInAppSettings.ollamaBase("http://127.0.0.1:11434") != nil)
        #expect(AIInAppSettings.ollamaBase("http://localhost:11434") != nil)
        #expect(AIInAppSettings.ollamaBase("http://[::1]:11434") != nil)
        #expect(AIInAppSettings.ollamaBase("http://192.168.0.2:11434") == nil)
        #expect(AIInAppSettings.ollamaBase("http://localhost.evil.com") == nil)
        #expect(AIInAppSettings.ollamaBase("http://user:pw@localhost:1") == nil)
        #expect(AIInAppSettings.ollamaBase("ftp://localhost") == nil)
        #expect(OllamaProvider(baseURL: "http://10.0.0.1:11434", model: "x") == nil)
    }

    @Test("Anthropic key: shape check, secret store only, masked")
    func key() {
        let store = MemoryAISecretStore()
        #expect(AIAnthropicKey.save("not a key", in: store) != nil)
        #expect(AIAnthropicKey.read(store) == nil)
        #expect(AIAnthropicKey.save("  sk-ant-api03-abcdefghijklmnop1234  ", in: store) == nil)
        #expect(AIAnthropicKey.read(store) == "sk-ant-api03-abcdefghijklmnop1234")
        #expect(AIAnthropicKey.masked(AIAnthropicKey.read(store)) == "sk-ant-…1234")
        AIAnthropicKey.clear(store)
        #expect(AIAnthropicKey.read(store) == nil)
    }

    @Test("agent credentials: runtime mac, provider, minted once then reused")
    func credentials() async throws {
        let store = MemoryAISecretStore()
        let key = AccountKey(serverURL: "https://lumi.test", username: "Ana")
        let req = AIAgentCredentials.mintRequest(.apple)
        #expect(req.runtime == "mac" && req.provider == "apple" && req.scope == ["read", "write", "destructive"])
        final class Count: @unchecked Sendable { var n = 0 }
        let c = Count()
        let mint: @Sendable (MintAgentTokenRequest) async throws -> MintedAgentToken = { _ in
            c.n += 1
            let json = #"{"token":"lpk_abc","agent_token":{"id":"8f8f8f8f-1111-2222-3333-444444444444","name":"x"}}"#
            return try JSONDecoder().decode(MintedAgentToken.self, from: Data(json.utf8))
        }
        #expect(try await AIAgentCredentials.token(key, .apple, in: store, mint: mint) == "lpk_abc")
        #expect(try await AIAgentCredentials.token(key, .apple, in: store, mint: mint) == "lpk_abc")
        #expect(c.n == 1)
        AIAgentCredentials.forget(key, .apple, in: store)
        #expect(AIAgentCredentials.stored(key, .apple, in: store) == nil)
    }
}

// MARK: - Tool catalog

@Suite("AI tool catalog (the embedded ops registry)")
struct AIToolCatalogTests {
    @Test("one tool per registry op, MCP alias names, byte-stable, $defs inlined")
    func catalog() {
        #expect(AIToolCatalog.all.count == OpsRegistry.entries.count)
        // The registry version is pinned in one place: the drift test
        // (OpsRegistryTests) against lumi-spec ops/registry.json.
        #expect(OpsRegistry.version.hasPrefix("1."))
        #expect(AIToolCatalog.spec(named: "lumi_read_note")?.op == "note.read")
        let again = OpsRegistry.entries.map(AIToolCatalog.spec)
        #expect(again == AIToolCatalog.all)
        for t in AIToolCatalog.all {
            #expect(!t.inputSchema.contains("$ref"))
            #expect(t.inputSchema.contains("\"additionalProperties\":false"))
            #expect(!t.inputSchema.contains("\"book\":{"))
            if t.scope == "note" { #expect(t.inputSchema.contains("\"required\":[\"note\"")) }
        }
    }

    @Test("read-only books get read tools only; the on-device list is short")
    func filters() {
        let ro = AIToolCatalog.tools(access: .read, compact: false)
        #expect(!ro.isEmpty && ro.allSatisfy { $0.read })
        let compact = AIToolCatalog.tools(access: .write, compact: true)
        #expect(Set(compact.map(\.op)) == Set(AIToolCatalog.compactOps))
        let tokens = compact.reduce(0) { $0 + AIText.estimateTokens($1.description + $1.inputSchema) }
        #expect(tokens < 1_200)
        // Compact keeps every required arg of the full spec.
        for c in compact {
            let full = try? #require(AIToolCatalog.spec(named: c.name))
            let req = (try? JV.parse(full?.inputSchema ?? ""))?["required"]?.arr.map { $0.s.str } ?? []
            for r in req { #expect(c.inputSchema.contains("\"\(r)\"")) }
            #expect(c.inputSchema.contains("\"required\""))
        }
    }

    @Test("split: note selector out, args in")
    func split() throws {
        let spec = try #require(AIToolCatalog.spec(named: "lumi_insert"))
        let r = try AIToolCatalog.split(#"{"note":"inbox","text":"oi","book":"x"}"#, spec: spec)
        #expect(r.note == "inbox")
        #expect(JSONText.stringify(r.args, indent: "").str == #"{"text":"oi"}"#)
        #expect(throws: OpError.self) { try AIToolCatalog.split(#"{"text":"oi"}"#, spec: spec) }
    }
}

// MARK: - Conversation loop

@Suite("AI conversation: tool loop, limit, gating")
@MainActor
struct AIConversationTests {
    @Test("tool call → local planner → result back to the model → answer")
    func loop() async {
        let host = FakeLocalBook(["inbox.md": "# Inbox\n\n- [ ] leite\n"])
        let exec = LocalPlannerExecutor(host: host)
        let p = ScriptedAIProvider(kind: .anthropic, contextTokens: 200_000) { req, n in
            switch n {
            case 0: return [.text("Vou ler."), toolUse("lumi_read_note", #"{"note":"inbox"}"#), .end(.toolUse)]
            case 1:
                // The tool result is in the last user turn.
                guard case let .toolResult(_, content, false)? = req.messages.last?.parts.first, content.contains("leite") else {
                    return [.text("sem resultado")]
                }
                return [toolUse("lumi_task_add", #"{"note":"inbox","text":"pão"}"#, id: "t2"), .end(.toolUse)]
            default: return [.text("Pronto: adicionei pão [[inbox#L3-L4]]."), .end(.endTurn)]
            }
        }
        let c = AIConversation(provider: p, executor: exec, book: personal(), bookName: "Casa", access: .write,
                               scope: .note(path: "inbox.md", title: "Inbox"))
        var changed: [String] = []
        c.onNotesChanged = { changed += $0 }
        c.send("adicione pão")
        await c.wait()
        #expect(host.notes["inbox.md"]!.contains("- [ ] pão"))
        #expect(changed == ["inbox.md"])
        let tools = c.entries.compactMap { if case let .tool(a) = $0.kind { return a } else { return nil } }
        #expect(tools.map(\.op) == ["note.read", "task.add"])
        #expect(tools.allSatisfy { $0.status == .ok($0.read ? "lido" : "feito") })
        guard case let .assistant(last, false)? = c.entries.last?.kind else { Issue.record("no answer"); return }
        #expect(last.contains("Pronto"))
        // The model saw the byte-stable tool list and the system prompt.
        #expect(p.requests.allSatisfy { $0.tools == p.requests[0].tools && $0.system == p.requests[0].system })
        #expect(!c.isRunning)
    }

    @Test("at most 20 tool calls per run")
    func limit() async {
        let host = FakeLocalBook(["a.md": "x"])
        let p = ScriptedAIProvider(kind: .anthropic, contextTokens: 200_000) { _, n in
            [toolUse("lumi_read_note", #"{"note":"a"}"#, id: "t\(n)"), .end(.toolUse)]
        }
        let c = AIConversation(provider: p, executor: LocalPlannerExecutor(host: host), book: personal(), bookName: "B",
                               access: .write, scope: .book)
        c.send("loop")
        await c.wait()
        let tools = c.entries.filter { if case .tool = $0.kind { return true } else { return false } }
        #expect(tools.count == AIConversation.maxToolCalls)
        #expect(c.entries.contains { if case let .notice(t, true) = $0.kind { return t.contains("20") } else { return false } })
        #expect(p.requests.count == AIConversation.maxToolCalls + 1)
    }

    @Test("the executor keeps its host alive (LUMI-201: weak host closed the book)")
    func hostRetained() async {
        // Nothing but the executor holds the host, as in the app.
        let exec = LocalPlannerExecutor(host: FakeLocalBook(["a.md": "# A\n\nleite\n"]))
        let p = ScriptedAIProvider(kind: .apple, contextTokens: 200_000) { _, n in
            n == 0 ? [toolUse("lumi_read_note", #"{"note":"a"}"#), .end(.toolUse)] : [.text("ok"), .end(.endTurn)]
        }
        let c = AIConversation(provider: p, executor: exec, book: personal(), bookName: "B", access: .write, scope: .book)
        c.send("leia")
        await c.wait()
        let tools = c.entries.compactMap { if case let .tool(a) = $0.kind { return a } else { return nil } }
        #expect(tools.count == 1)
        #expect(tools.first?.status == .ok("lido"))
    }

    @Test("the same failure twice stops the run (LUMI-202)")
    func sameFailureStops() async {
        let host = FakeLocalBook(["a.md": "x"])
        let p = ScriptedAIProvider(kind: .apple, contextTokens: 200_000) { _, n in
            [toolUse("lumi_read_note", #"{"note":"missing"}"#, id: "t\(n)"), .end(.toolUse)]
        }
        let c = AIConversation(provider: p, executor: LocalPlannerExecutor(host: host), book: personal(), bookName: "B",
                               access: .write, scope: .book)
        c.send("leia")
        await c.wait()
        let tools = c.entries.filter { if case .tool = $0.kind { return true } else { return false } }
        #expect(tools.count == AIConversation.maxSameFailures)
        #expect(c.entries.contains { if case .notice(_, true) = $0.kind { return true } else { return false } })
        #expect(!c.isRunning)
    }

    @Test("system prompt follows the app language")
    func promptLanguage() {
        let host = FakeLocalBook(["a.md": "x"])
        func prompt(_ l: ResolvedLanguage, tokens: Int) -> String {
            let p = ScriptedAIProvider(kind: .apple, contextTokens: tokens) { _, _ in [.end(.endTurn)] }
            return AIConversation(provider: p, executor: LocalPlannerExecutor(host: host), book: personal(), bookName: "B",
                                  access: .write, scope: .book, language: l).systemPrompt
        }
        for tokens in [4_096, 200_000] {
            #expect(prompt(.en, tokens: tokens).contains("Answer in English"))
            #expect(!prompt(.en, tokens: tokens).contains("Brazilian"))
            #expect(prompt(.ptBR, tokens: tokens).contains("Answer in Brazilian Portuguese"))
        }
        L10n.$override.withValue(.en) {
            let p = ScriptedAIProvider(kind: .apple, contextTokens: 4_096) { _, _ in [.end(.endTurn)] }
            let c = AIConversation(provider: p, executor: nil, book: personal(), bookName: "B", access: .write, scope: .book)
            #expect(c.systemPrompt.contains("English"))
        }
    }

    @Test("panel header, provider and tool copy follow the app language")
    func headerCopy() {
        L10n.$override.withValue(.ptBR) {
            #expect(L("ai.chat.title_note", "Comece aqui") == "IA · Comece aqui")
            #expect(AIProviderKind.apple.label == "Apple Intelligence (neste Mac)")
            #expect(L("ai.chat.status.failed") == "falhou")
            #expect(AIConversation.toolTitle(OpsRegistry.entry("note.read"), op: "note.read") == "Ler nota")
        }
        L10n.$override.withValue(.en) {
            #expect(L("ai.chat.title_note", "Start here") == "AI · Start here")
            #expect(AIProviderKind.apple.label == "Apple Intelligence (on this Mac)")
            #expect(L("ai.chat.status.failed") == "failed")
            #expect(AIConversation.toolTitle(OpsRegistry.entry("note.read"), op: "note.read") != "Ler nota")
        }
    }

    @Test("open note text goes in the prompt, clipped with a marker")
    func noteContext() {
        let p = ScriptedAIProvider(kind: .apple, contextTokens: 4_096) { _, _ in [.end(.endTurn)] }
        let big = String(repeating: "a", count: AIConversation.noteContextChars + 50)
        let c = AIConversation(provider: p, executor: nil, book: personal(), bookName: "B", access: .write,
                               scope: .note(path: "comece.md", title: "Comece aqui"), noteID: "n1", noteText: big)
        #expect(c.systemPrompt.contains("id: \"n1\""))
        #expect(c.systemPrompt.contains("Comece aqui"))
        #expect(c.systemPrompt.contains("truncated"))
        #expect(!c.systemPrompt.contains(big))
    }

    @Test("note.read with an invented id falls back to the open note")
    func readFallback() async {
        let host = FakeLocalBook(["comece.md": "# Comece aqui\n\nolá mundo\n"])
        let p = ScriptedAIProvider(kind: .apple, contextTokens: 4_096) { req, n in
            if n == 0 { return [toolUse("lumi_read_note", #"{"note":"abrir"}"#), .end(.toolUse)] }
            guard case let .toolResult(_, content, false)? = req.messages.last?.parts.first,
                  content.contains("was not found"), content.contains("olá mundo") else { return [.text("falhou")] }
            return [.text("ok"), .end(.endTurn)]
        }
        let c = AIConversation(provider: p, executor: LocalPlannerExecutor(host: host), book: personal(), bookName: "B",
                               access: .write, scope: .note(path: "comece.md", title: "Comece aqui"))
        c.send("consegue resumir")
        await c.wait()
        guard case let .assistant(last, false)? = c.entries.last?.kind else { Issue.record("no answer"); return }
        #expect(last == "ok")
    }

    @Test("note ref resolution: id, path, title (case-insensitive), resolver")
    func refResolution() {
        let p = ScriptedAIProvider(kind: .apple, contextTokens: 4_096) { _, _ in [.end(.endTurn)] }
        let c = AIConversation(provider: p, executor: nil, book: personal(), bookName: "B", access: .write,
                               scope: .note(path: "comece.md", title: "Comece aqui"), noteID: "n1")
        c.resolveTitle = { $0 == "Outra" ? "n2" : nil }
        #expect(c.resolveNoteRef("n1") == "n1")
        #expect(c.resolveNoteRef("comece.md") == "n1")
        #expect(c.resolveNoteRef("COMECE AQUI") == "n1")
        #expect(c.resolveNoteRef("Outra") == "n2")
        #expect(c.resolveNoteRef("abrir") == nil)
    }

    @Test("native provider (Foundation Models shape): tools through invoke")
    func native() async {
        let host = FakeLocalBook(["a.md": "# A\nconteúdo"])
        let p = ScriptedAIProvider(kind: .apple, native: true) { _, _ in
            [toolUse("lumi_read_note", #"{"note":"a"}"#), .text("A nota fala de conteúdo.")]
        }
        let c = AIConversation(provider: p, executor: LocalPlannerExecutor(host: host), book: personal(), bookName: "B",
                               access: .write, scope: .book)
        // The on-device list is the compact one.
        #expect(c.tools.map(\.op).allSatisfy { AIToolCatalog.compactOps.contains($0) })
        c.send("do que fala?")
        await c.wait()
        #expect(p.requests.count == 1)
        #expect(c.entries.contains { if case let .tool(a) = $0.kind { return a.op == "note.read" && a.status == .ok("lido") } else { return false } })
    }

    @Test("read-only book: write tools are not offered, and refused if called")
    func readOnly() async {
        let host = FakeLocalBook(["a.md": "x"])
        let p = ScriptedAIProvider(kind: .anthropic, contextTokens: 200_000) { _, n in
            n == 0 ? [toolUse("lumi_insert", #"{"note":"a","text":"y"}"#), .end(.toolUse)] : [.text("ok")]
        }
        let c = AIConversation(provider: p, executor: LocalPlannerExecutor(host: host), book: personal(), bookName: "B",
                               access: .read, scope: .book)
        #expect(c.tools.allSatisfy { $0.read })
        c.send("escreva")
        await c.wait()
        #expect(host.notes["a.md"] == "x")
        #expect(host.writes.isEmpty)
    }

    @Test("destructive op on a local book waits for a person: deny keeps the note, approve applies")
    func localConfirmation() async {
        for approve in [false, true] {
            let host = FakeLocalBook(["a.md": "- [ ] um\n- [ ] dois\n"])
            let approval = AIInlineApproval(armDelay: 0)
            let exec = LocalPlannerExecutor(host: host) { wait in await approval.ask(wait) }
            let addr = OpsLive.taskAddress("- [ ] um\n- [ ] dois\n", markerOffset: 2)!
            let input = #"{"note":"a","task":"# + JSONText.stringify(addr, indent: "").str + "}"
            let p = ScriptedAIProvider(kind: .anthropic, contextTokens: 200_000) { _, n in
                n == 0 ? [toolUse("lumi_task_delete", input), .end(.toolUse)] : [.text("fim")]
            }
            let c = AIConversation(provider: p, executor: exec, book: personal(), bookName: "B", access: .write, scope: .book)
            c.send("apague a primeira")
            // Wait until the approval is pending.
            for _ in 0..<200 where approval.pending == nil { try? await Task.sleep(for: .milliseconds(5)) }
            #expect(approval.pending?.reasons == ["destructive"])
            #expect(c.entries.contains { if case let .tool(a) = $0.kind { return a.isWaiting } else { return false } })
            // Keys never approve.
            #expect(approval.handleKey(.return) == .swallowed)
            #expect(approval.pending != nil)
            if approve { #expect(approval.approve()) } else { approval.deny() }
            await c.wait()
            #expect(host.notes["a.md"] == (approve ? "- [ ] dois\n" : "- [ ] um\n- [ ] dois\n"))
        }
    }

    @Test("cancel stops the run and denies a pending approval")
    func cancel() async {
        let host = FakeLocalBook(["a.md": "- [ ] um\n"])
        let approval = AIInlineApproval(armDelay: 0)
        let exec = LocalPlannerExecutor(host: host) { wait in await approval.ask(wait) }
        let addr = OpsLive.taskAddress("- [ ] um\n", markerOffset: 2)!
        let input = #"{"note":"a","task":"# + JSONText.stringify(addr, indent: "").str + "}"
        let p = ScriptedAIProvider(kind: .anthropic, contextTokens: 200_000) { _, n in
            n == 0 ? [toolUse("lumi_task_delete", input), .end(.toolUse)] : [.text("fim")]
        }
        let c = AIConversation(provider: p, executor: exec, book: personal(), bookName: "B", access: .write, scope: .book)
        c.send("apague")
        for _ in 0..<200 where approval.pending == nil { try? await Task.sleep(for: .milliseconds(5)) }
        c.cancel()
        await c.wait()
        #expect(host.notes["a.md"] == "- [ ] um\n")
        #expect(approval.pending == nil)
        #expect(!c.isRunning)
        #expect(p.requests.count == 1)
    }

    @Test("inline approval arms after the delay")
    func arming() async {
        let a = AIInlineApproval(armDelay: 0.8)
        let t0 = Date()
        let task = Task { await a.ask(AIApprovalWait(confirmationID: nil, reasons: ["destructive"], expiresAt: nil), now: t0) }
        for _ in 0..<100 where a.pending == nil { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(!a.approve(now: t0.addingTimeInterval(0.3)))
        #expect(a.approve(now: t0.addingTimeInterval(0.9)))
        #expect(await task.value)
    }
}

// MARK: - Server executor (lpk_)

@Suite("AI server executor: lpk_, run header, needs_confirmation")
@MainActor
struct AIServerExecutorTests {
    let ok = #"{"changeset_id":"cs1","results":[{"ok":true,"op":"task.delete","note":"inbox","result":{"deleted":1}}]}"#
    let needs = #"{"error":"needs_confirmation","message_pt":"A IA quer apagar conteúdo.","details":{"confirmation_id":"lcf_1","confirm_token":"lct_secret","expires_at":"2099-01-01T00:00:00Z","reasons":["destructive"],"approve":"session"},"results":[]}"#

    func call() -> AIOpCall {
        AIOpCall(op: "task.delete", note: "inbox", args: #"{"task":{"h":"abcd0123"}}"#, read: false, destructive: true)
    }

    @Test("approved: same request re-sent once with the confirm token; token never in the result")
    func approved() async throws {
        let needs = self.needs, ok = self.ok
        let http = FakeHTTP { req, n in
            if req.httpMethod == "GET" { return (200, n < 2 ? #"{"id":"lcf_1","status":"pending"}"# : #"{"id":"lcf_1","status":"approved"}"#) }
            return n == 0 ? (409, needs) : (200, ok)
        }
        let exec = ServerAgentExecutor(baseURL: URL(string: "https://lumi.test")!, vaultID: "V1", token: "lpk_tok",
                                       runID: "RUN1", transport: http, pollInterval: .milliseconds(1))
        var waited: AIApprovalWait?
        let status = await exec.execute(call(), tainted: false) { waited = $0 }
        guard case let .ok(result, cs, notes) = status else { Issue.record("not ok: \(status)"); return }
        #expect(cs == "cs1" && notes == ["inbox"])
        #expect(!result.contains("lct_"))
        #expect(waited?.confirmationID == "lcf_1")
        let posts = http.all.filter { $0.httpMethod == "POST" }
        #expect(posts.count == 2)
        for r in http.all {
            #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer lpk_tok")
            #expect(r.value(forHTTPHeaderField: "Lumi-Agent-Run") == "RUN1")
            #expect(r.value(forHTTPHeaderField: "X-Lumi-Token") == nil)
        }
        let first = try JV.parse(data: posts[0].httpBody!)
        let second = try JV.parse(data: posts[1].httpBody!)
        #expect(first["idempotency_key"]?.s == second["idempotency_key"]?.s)
        #expect(first["confirm_token"] == nil)
        #expect(second["confirm_token"]?.s.str == "lct_secret")
        #expect(posts[0].url?.path == "/api/vaults/v1/ops")
    }

    @Test("denied: nothing applied, no re-send")
    func denied() async {
        let needs = self.needs
        let http = FakeHTTP { req, _ in req.httpMethod == "GET" ? (200, #"{"status":"denied"}"#) : (409, needs) }
        let exec = ServerAgentExecutor(baseURL: URL(string: "https://lumi.test")!, vaultID: "v1", token: "lpk_tok",
                                       transport: http, pollInterval: .milliseconds(1))
        let status = await exec.execute(call(), tainted: false) { _ in }
        #expect(status == .denied)
        #expect(http.all.filter { $0.httpMethod == "POST" }.count == 1)
    }

    @Test("policy refusal and 401 surface as failures")
    func failures() async {
        let http = FakeHTTP { _, n in n == 0 ? (403, #"{"error":"ai_policy_read_only","message_pt":"Só leitura."}"#) : (401, "") }
        let exec = ServerAgentExecutor(baseURL: URL(string: "https://lumi.test")!, vaultID: "v1", token: "lpk_tok", transport: http)
        var unauthorized = false
        exec.onUnauthorized = { unauthorized = true }
        let a = await exec.execute(call(), tainted: false) { _ in }
        #expect(a == .failed("Só leitura.", code: "ai_policy_read_only"))
        let b = await exec.execute(call(), tainted: false) { _ in }
        if case .failed(_, "unauthorized") = b {} else { Issue.record("expected unauthorized") }
        #expect(unauthorized)
    }
}

// MARK: - Provider wire formats

@Suite("AI providers: Anthropic and Ollama wire")
struct AIProviderWireTests {
    @Test("Anthropic body: models, adaptive thinking, cached byte-stable tools")
    func anthropicBody() throws {
        let tools = AIToolCatalog.tools(access: .write, compact: false)
        let r = AIRequest(system: "sys", messages: [.user("oi")], tools: tools, task: .agentic, maxOutputTokens: 16_000)
        let a = try JV.parse(data: AnthropicProvider.body(r))
        #expect(a["model"]?.s.str == "claude-opus-5-5")
        #expect(a["thinking"]?["type"]?.s.str == "adaptive")
        #expect(a["output_config"]?["effort"]?.s.str == "medium")
        #expect(a["tools"]?.arr.last?["cache_control"] != nil)
        #expect(a["tools"]?.arr.first?["cache_control"] == nil)
        #expect(a["temperature"] == nil)
        let q = try JV.parse(data: AnthropicProvider.body(AIRequest(system: "s", messages: [.user("x")], task: .quick)))
        #expect(q["model"]?.s.str == "claude-haiku-5-5")
        #expect(q["fallbacks"] == nil)
        // The tools prefix is byte-identical across requests.
        let r2 = AIRequest(system: "sys", messages: [.user("outra"), .assistant("x"), .user("y")], tools: tools, task: .agentic)
        let t1 = JSONText.stringify(a["tools"]!, indent: "").str
        let t2 = JSONText.stringify(try JV.parse(data: AnthropicProvider.body(r2))["tools"]!, indent: "").str
        #expect(t1 == t2)
    }

    @Test("Anthropic: replays its own content array unchanged")
    func replay() throws {
        let content = #"[{"type":"thinking","thinking":"","signature":"sig"},{"type":"tool_use","id":"t1","name":"lumi_read_note","input":{"note":"a"}}]"#
        let m = AIMessage(role: .assistant, parts: [.opaque(provider: .anthropic, json: content), .text("ignored")])
        let j = AnthropicProvider.message(m)
        #expect(JSONText.stringify(j["content"]!, indent: "").str == content)
    }

    @Test("Anthropic SSE: text deltas, tool use, opaque content, refusal")
    func sse() throws {
        var p = AnthropicSSEParser()
        var out: [AIEvent] = []
        let lines = [
            "event: message_start", #"data: {"type":"message_start","message":{}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Olá"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"lumi_read_note","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"note\":"}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\"a\"}"}}"#,
            #"data: {"type":"content_block_stop","index":1}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#,
            #"data: {"type":"message_stop"}"#,
        ]
        for l in lines { out += try p.feed(l) }
        #expect(out.first == .text("Olá"))
        #expect(out.contains(.toolUse(AIToolUse(id: "t1", name: "lumi_read_note", input: #"{"note":"a"}"#))))
        #expect(out.last == .end(.toolUse))
        guard case let .opaque(json) = out[out.count - 2] else { Issue.record("no opaque"); return }
        #expect(json.contains(#""text":"Olá""#) && json.contains(#""input":{"note":"a"}"#))

        var r = AnthropicSSEParser()
        #expect(throws: AIProviderError.refusal) { try r.feed(#"data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}"#) }
        var bad = AnthropicSSEParser()
        _ = try bad.feed(#"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"x"}}"#)
        _ = try bad.feed(#"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"no"}}"#)
        #expect(throws: AIProviderError.invalidResponse) { try bad.feed(#"data: {"type":"content_block_stop","index":0}"#) }
    }

    @Test("Ollama: chat body and NDJSON")
    func ollama() throws {
        let tools = AIToolCatalog.tools(access: .write, compact: true)
        let r = AIRequest(system: "s", messages: [.user("oi"), AIMessage(role: .assistant, parts: [.toolUse(id: "1", name: "lumi_read_note", input: #"{"note":"a"}"#)]),
                                                  AIMessage(role: .user, parts: [.toolResult(id: "1", content: "texto", isError: false)])],
                          tools: tools)
        let b = try JV.parse(data: OllamaProvider.body(r, model: "llama3.2", contextTokens: 8_192))
        #expect(b["messages"]?.arr.map { $0["role"]!.s.str } == ["system", "user", "assistant", "tool"])
        #expect(b["tools"]?.arr.count == tools.count)
        var n = 0
        #expect(try OllamaProvider.parse(#"{"message":{"role":"assistant","content":"Oi"},"done":false}"#, callIndex: &n) == [.text("Oi")])
        let calls = try OllamaProvider.parse(#"{"message":{"role":"assistant","content":"","tool_calls":[{"function":{"name":"lumi_read_note","arguments":{"note":"a"}}}]},"done":true}"#, callIndex: &n)
        #expect(calls == [.toolUse(AIToolUse(id: "ollama-1", name: "lumi_read_note", input: #"{"note":"a"}"#)), .end(.toolUse)])
    }

    @Test("Apple provider: availability has a pt-BR reason when unavailable")
    func apple() {
        let a = AppleFoundationProvider.currentAvailability()
        if case let .unavailable(r) = a { #expect(!r.isEmpty) }
        #expect(AppleFoundationProvider().contextTokens >= 2_048)
        let prompt = AppleFoundationProvider.prompt([.user("a"), .assistant("b"), .user("c")], budget: 100)
        #expect(prompt.hasSuffix("Pedido atual:\nc"))
    }
}

// MARK: - Helpers

@Suite("AI helpers")
struct AIHelpersTests {
    @Test("JSON is found inside prose and fences")
    func json() {
        let t = AIHelpers.parseTitleTags("Claro! ```json\n{\"title\": \"Plano de viagem\", \"tags\": [\"#Viagem\", \"férias 2027\", \"viagem\"]}\n```")
        #expect(t == AIHelpers.TitleTags(title: "Plano de viagem", tags: ["viagem", "férias-2027"]))
        #expect(AIHelpers.parseCards("[\"Comprar passagem\", \"Reservar hotel\"]") == ["Comprar passagem", "Reservar hotel"])
        #expect(AIHelpers.parseCards("- Um\n- [ ] Dois\n") == ["Um", "Dois"])
        #expect(AIHelpers.parseTitleTags("nada") == nil)
    }

    @Test("title and tags from a fake model; one chunk only on the small window")
    func titleTags() async throws {
        let p = ScriptedAIProvider { _, _ in [.text(#"{"title":"Notas","tags":["a"]}"#)] }
        let r = try await AIHelpers.titleTags(String(repeating: "texto longo ", count: 4_000), provider: p)
        #expect(r.title == "Notas")
        let sent = p.requests[0].messages[0].text
        #expect(AIText.estimateTokens(sent) < 4_096)
    }
}

// MARK: - Keys (SPEC-KEYMAP ai.operator / ai.ask)

@Suite("AI keys in the vim engine")
struct AIVimKeyTests {
    func run(_ keys: String, text: String = "uma frase curta\noutra linha") -> (VimEffect?, VimState) {
        var st = VimState(), b = TextBuffer(text: text)
        var last: VimEffect?
        for k in VimInput.parse(notation: keys)! {
            let r = VimEngine.handle(k, state: st, buffer: b)
            st = r.state; b = r.buffer
            if let e = r.effect { last = e }
        }
        return (last, st)
    }

    @Test("ga on a visual selection keeps the selection for the host")
    func visual() {
        let (e, st) = run("vega")
        #expect(e == .host("ai-selection"))
        if case .visual = st.mode {} else { Issue.record("visual mode lost: \(st.mode)") }
    }

    @Test("gaa line, gaiw / gaip objects, gA ask; vim keys around them untouched")
    func normal() {
        #expect(run("gaa").0 == .host("ai-line"))
        #expect(run("gaiw").0 == .host("ai-object iw"))
        #expect(run("gaip").0 == .host("ai-object ip"))
        #expect(run("gA").0 == .host("ai-ask"))
        #expect(run("gt").0 == .host("task-toggle"))
        #expect(run("gf").0 == .host("follow"))
        #expect(run("gax").0 == nil)
    }
}

@Suite("AI keys in the shell and the leader tree")
struct AIShellKeyTests {
    @Test("reader / preview: ga and gA; the explorer keeps its keys")
    func reader() {
        for ctx in [ShellKeymap.Context.reader, .preview] {
            var map = ShellKeymap()
            #expect(map.feed(.char("g"), context: ctx, now: 0) == .pending)
            #expect(map.feed(.char("a"), context: ctx, now: 0.1) == .aiSelection)
            #expect(map.feed(.char("g"), context: ctx, now: 1) == .pending)
            #expect(map.feed(.char("A"), context: ctx, now: 1.1) == .aiAsk)
        }
        var ex = ShellKeymap()
        _ = ex.feed(.char("g"), context: .explorer, now: 0)
        #expect(ex.feed(.char("a"), context: .explorer, now: 0.1) != .aiSelection)
    }

    @Test("Space a a / a s / a k")
    func leader() {
        #expect(LeaderCommand.forPaletteQuery("aa") == .aiAsk)
        #expect(LeaderCommand.forPaletteQuery("as") == .aiSummarize)
        #expect(LeaderCommand.forPaletteQuery("ak") == .aiCards)
        #expect(LeaderCommand.aiAsk.readOnly && !LeaderCommand.aiAsk.needsCreate)
        #expect(LeaderCommand.aiCards.editorOnly && !LeaderCommand.aiCards.needsCreate)
        #expect(LeaderCommand.allCases.filter(\.isAI).count == 6)
    }
}

/// Live Apple Intelligence, only with `LUMI_LIVE_FM=1` on a Mac where the
/// model is available (never in CI): the real provider end to end — a
/// streamed correction and a native tool call through the gate.
@Suite("Foundation Models live (LUMI_LIVE_FM=1)", .enabled(if: ProcessInfo.processInfo.environment["LUMI_LIVE_FM"] == "1"))
@MainActor
struct FoundationModelsLiveTests {
    @Test("corrigir streams a proposal with hunks")
    func suggestion() async {
        let p = AppleFoundationProvider()
        guard await p.availability() == .available else { return }
        let original = "O lumi guarda as notas em markdown, num servidor proprio."
        let s = AISuggestion(action: .corrigir, range: NSRange(location: 0, length: (original as NSString).length),
                             original: original, provider: p)
        s.start()
        await s.wait()
        print("FM proposal:", s.proposal, s.phase)
        #expect(s.phase == .ready)
        #expect(!s.hunks.isEmpty)
    }

    @Test("the panel reads a note through a native tool call")
    func toolCall() async {
        let p = AppleFoundationProvider()
        guard await p.availability() == .available else { return }
        let host = FakeLocalBook(["compras.md": "# Compras\n\n- [ ] leite\n- [ ] pão\n- [ ] café\n"])
        let c = AIConversation(provider: p, executor: LocalPlannerExecutor(host: host), book: personal(), bookName: "Casa",
                               access: .write, scope: .note(path: "compras.md", title: "Compras"))
        c.send("Use a ferramenta lumi_read_note na nota \"compras\" e me diga quantos itens há na lista.")
        await c.wait()
        for e in c.entries { print("FM entry:", e.kind) }
        #expect(c.entries.contains { if case let .tool(a) = $0.kind { return a.op == "note.read" } else { return false } })
    }
}
