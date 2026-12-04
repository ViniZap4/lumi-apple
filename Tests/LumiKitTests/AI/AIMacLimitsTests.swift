import Foundation
import Testing
@testable import LumiKit

// Two former limits of the Mac's AI:
// - an accepted proposal on a server note goes to the executor as
//   `note.edit` (origin `ai:mac` from the `lpk_`), never as a WS edit;
// - `Space a d / a c / a r`.

// MARK: - Accept on a server note: note.edit spans

@Suite("AI accept on server notes: note.edit")
struct AIAcceptWireTests {
    /// Plan the args with the shared `note.edit` planner (the server's
    /// executor runs the same one) and apply its edits.
    func planned(_ text: String, _ args: JV) throws -> String {
        let ctx = OpsLive.context(kind: "markdown", frontmatter: "external")
        let out = try Ops.run("note.edit", GS(text), args, ctx)
        return try OpsEdits.applyWire(text, out.edits)
    }

    func roundTrip(_ text: String, _ edits: [TextEdit], sourceLocation: SourceLocation = #_sourceLocation) throws {
        let want = TextEdit.apply(edits, to: text)
        let args = try #require(AIAcceptWire.noteEditArgs(text: text, edits: edits), sourceLocation: sourceLocation)
        #expect(try planned(text, args) == want, sourceLocation: sourceLocation)
    }

    @Test("replace, insert, delete, at the edges, around emoji, CRLF")
    func basics() throws {
        let t = "# Título\n\nUma frase com erro.\n- [ ] tarefa\n"
        try roundTrip(t, [TextEdit(location: 21, length: 4, replacement: "acerto")])
        try roundTrip(t, [TextEdit(location: 0, length: 0, replacement: "Antes\n")])
        try roundTrip(t, [TextEdit(location: (t as NSString).length, length: 0, replacement: "\n> [!summary] Resumo (IA)\n> ok")])
        try roundTrip(t, [TextEdit(location: 10, length: 4, replacement: "")])
        let e = "olá 👋🏽 mundo 🌍 fim"
        let at = (e as NSString).range(of: "mundo").location
        try roundTrip(e, [TextEdit(location: at, length: 5, replacement: "planeta")])
        try roundTrip(e, [TextEdit(location: at, length: 0, replacement: "🎉 ")])
        try roundTrip("a\r\nb\r\nc", [TextEdit(location: 3, length: 1, replacement: "B")])
    }

    @Test("several hunks, sequential and descending (acceptAllEdits' order)")
    func hunks() throws {
        let t = "um dois três quatro cinco seis sete oito"
        // Descending: each edit's offsets are still the original ones.
        try roundTrip(t, [TextEdit(location: 31, length: 4, replacement: "SETE"),
                          TextEdit(location: 13, length: 6, replacement: "QUATRO"),
                          TextEdit(location: 0, length: 2, replacement: "UM")])
        // Ascending sequential: later offsets already moved.
        try roundTrip(t, [TextEdit(location: 0, length: 2, replacement: "um,"),
                          TextEdit(location: 8, length: 0, replacement: "!")])
    }

    @Test("repeated text gets context until unique; occurrence only when it never is")
    func unique() throws {
        let t = "item\nitem\nitem\nfim item\n"
        let edit = TextEdit(location: 5, length: 4, replacement: "ITEM")
        let spans = try #require(AIAcceptWire.spans(text: t, edits: [edit]))
        #expect(spans.count == 1)
        #expect(spans[0].occurrence == nil)
        #expect(AIAcceptWire.occurrences(of: spans[0].oldText, in: t as NSString, upTo: 0).total == 1)
        try roundTrip(t, [edit])
        // A text that repeats past the context cap: pinned by occurrence.
        let block = String(repeating: "abc ", count: 200)
        let r = block + "|" + block
        let mid = (block as NSString).length + 1 + 400
        let s = try #require(AIAcceptWire.spans(text: r, edits: [TextEdit(location: mid, length: 3, replacement: "XYZ")]))
        #expect(s[0].occurrence != nil)
        try roundTrip(r, [TextEdit(location: mid, length: 3, replacement: "XYZ")])
    }

    @Test("a concurrent edit elsewhere does not move the hunk; one of its text is stale")
    func concurrent() throws {
        let t = "Primeiro parágrafo.\n\nSegundo parágrafo com um erro aqui.\n"
        let at = (t as NSString).range(of: "erro").location
        let args = try #require(AIAcceptWire.noteEditArgs(text: t, edits: [TextEdit(location: at, length: 4, replacement: "acerto")]))
        let moved = "Linha nova no topo.\n" + t
        #expect(try planned(moved, args) == "Linha nova no topo.\n" + t.replacingOccurrences(of: "erro", with: "acerto"))
        let touched = t.replacingOccurrences(of: "um erro aqui", with: "um equívoco aqui")
        #expect(throws: OpError.self) { _ = try planned(touched, args) }
    }

    @Test("more than 50 hunks fuse into at most 50 spans")
    func many() throws {
        let words = (0..<120).map { "w\($0)" }
        let t = words.joined(separator: " ")
        var edits: [TextEdit] = []
        var pos = 0
        for w in words {
            edits.append(TextEdit(location: pos, length: (w as NSString).length, replacement: w.uppercased()))
            pos += (w as NSString).length + 1
        }
        let spans = try #require(AIAcceptWire.spans(text: t, edits: edits.reversed()))
        #expect(spans.count <= AIAcceptWire.maxSpans)
        try roundTrip(t, edits.reversed())
    }

    @Test("nothing to say: no change, an empty note, overlapping edits")
    func refusals() {
        #expect(AIAcceptWire.noteEditArgs(text: "abc", edits: [TextEdit(location: 1, length: 0, replacement: "")]) == nil)
        #expect(AIAcceptWire.noteEditArgs(text: "", edits: [TextEdit(location: 0, length: 0, replacement: "x")]) == nil)
        #expect(AIAcceptWire.original([TextEdit(location: 0, length: 0, replacement: "abc"),
                                       TextEdit(location: 1, length: 1, replacement: "X")]) == nil)
    }

    @Test("the executor gets note.edit for the note, as the agent (lpk_), never the session")
    @MainActor
    func wire() async throws {
        let http = FakeHTTP { _, _ in (200, #"{"changeset_id":"cs9","results":[{"ok":true,"op":"note.edit","note":"n1","result":{"edits":1}}]}"#) }
        let exec = ServerAgentExecutor(baseURL: URL(string: "https://lumi.test")!, vaultID: "v1", token: "lpk_mac", transport: http)
        let t = "Texto com erro."
        let args = try #require(AIAcceptWire.noteEditArgs(text: t, edits: [TextEdit(location: 10, length: 4, replacement: "acerto")]))
        let call = AIOpCall(op: "note.edit", note: "n1", args: JSONText.stringify(args, indent: "").str, read: false, destructive: false)
        let status = await exec.execute(call, tainted: false) { _ in }
        guard case let .ok(_, cs, _) = status else { Issue.record("not ok: \(status)"); return }
        #expect(cs == "cs9")
        let req = try #require(http.all.first)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer lpk_mac")
        #expect(req.value(forHTTPHeaderField: "X-Lumi-Token") == nil)
        let body = try JV.parse(data: try #require(req.httpBody))
        let op = try #require(body["ops"]?.arr.first)
        #expect(op["op"]?.s.str == "note.edit" && op["note"]?.s.str == "n1")
        #expect(op["args"]?["edits"]?.arr.first?["new_text"]?.s.str.contains("acerto") == true)
    }

    @Test("an s-accept the server refused is open again")
    @MainActor
    func reopen() async {
        let p = ScriptedAIProvider { _, _ in [.text("Um texto certo e outro certo.")] }
        let original = "Um texto errado e outro errado."
        let s = AISuggestion(action: .corrigir, range: NSRange(location: 0, length: (original as NSString).length),
                             original: original, provider: p)
        s.start()
        await s.wait()
        let before = s.pendingHunks.count
        #expect(before > 0)
        let id = s.focusedHunk
        _ = s.acceptFocusedEdits()
        #expect(s.pendingHunks.count == before - 1)
        s.reopen(hunk: id)
        #expect(s.pendingHunks.count == before)
        #expect(s.focusedHunk == id)
    }
}

// MARK: - Space a d / a c / a r

@Suite("AI leader: Space a d / a c / a r")
struct AILeaderTests {
    @Test("the leader tree, the editor maps and the gates")
    func leader() {
        #expect(LeaderCommand.forPaletteQuery("ad") == .aiDocument)
        #expect(LeaderCommand.forPaletteQuery("ac") == .aiCanvas)
        #expect(LeaderCommand.forPaletteQuery("ar") == .aiReview)
        #expect(LeaderCommand.allCases.filter(\.isAI).count == 6)
        // Review only reads; document edits (no create); canvas creates.
        #expect(LeaderCommand.aiReview.readOnly && !LeaderCommand.aiReview.needsCreate)
        #expect(!LeaderCommand.aiDocument.readOnly && !LeaderCommand.aiDocument.needsCreate)
        #expect(LeaderCommand.aiCanvas.needsCreate && !LeaderCommand.aiCanvas.editorOnly)
        let maps = Set(VimState.defaultLeaderMaps.map(\.lhs))
        for k in ["aa", "as", "ad", "ac", "ak", "ar"] { #expect(maps.contains("<Space>" + k)) }
        #expect(VimState.defaultLeaderMaps.first { $0.lhs == "<Space>ad" }?.rhs == ":lumi ad<CR>")
    }

    @Test("documentar: a replace proposal outside the ga menu")
    @MainActor
    func documentar() async {
        #expect(!AISelectionAction.menu.contains(.documentar))
        #expect(AISelectionAction.from(key: "d") == nil)
        #expect(AISelectionAction.documentar.apply == .replace)
        #expect(AISuggestionPrompts.instruction(.documentar, text: "x", extra: nil).contains("structured markdown document"))
        let p = ScriptedAIProvider { _, _ in [.text("# Reunião\n\n## Decisões\n\n- lançar sexta\n")] }
        let original = "reunião: decidimos lançar sexta"
        let s = AISuggestion(action: .documentar, range: NSRange(location: 0, length: (original as NSString).length),
                             original: original, provider: p)
        s.start()
        await s.wait()
        #expect(s.phase == .ready)
        let accepted = s.acceptAllEdits()
        #expect(accepted.map { TextEdit.apply($0.edits, to: original) } == "# Reunião\n\n## Decisões\n\n- lançar sexta")
    }

    @Test("canvas: the model's sketch is cleaned and becomes a JSON Canvas")
    func canvasParse() throws {
        let answer = """
        Aqui está: ```json
        {"nodes":[{"id":1,"text":"Ideia"},{"id":"b","text":"Detalhe"},{"id":"c","text":"  "},{"text":"Solta"}],
         "edges":[{"from":1,"to":"b","label":"explica"},{"from":"b","to":"b"},{"from":1,"to":"zz"},{"from":"1","to":"b"}]}
        ```
        """
        let sk = try #require(AIHelpers.parseCanvas(answer))
        #expect(sk.nodes.map(\.text) == ["Ideia", "Detalhe", "Solta"])
        #expect(sk.nodes.map(\.id) == ["n1", "n2", "n3"])
        #expect(sk.edges == [.init(from: "n1", to: "n2", label: "explica")])
        #expect(AIHelpers.parseCanvas(#"["A","B"]"#)?.nodes.count == 2)
        #expect(AIHelpers.parseCanvas("sem json") == nil)

        let args = AIHelpers.canvasCreateArgs(path: "notas/Plano (mapa).canvas", sk)
        let out = try Ops.runMulti("canvas.create", MultiIn(paths: ["notas/Plano.md"]), args, OpsLive.context(kind: "markdown", frontmatter: "inline"))
        let step = try #require(out.steps.first)
        #expect(step.create && step.note.str == "notas/Plano (mapa).canvas")
        let text = try OpsEdits.applyWire(GS(""), step.edits).str
        let doc = try JV.parse(text)
        #expect(doc["nodes"]?.arr.count == 3)
        #expect(doc["edges"]?.arr.first?["fromNode"]?.s.str == "n1")
    }

    @Test("canvas path: beside the note, numbered when taken")
    func canvasPath() {
        #expect(AIHelpers.canvasPath(beside: "a/b/Plano.md", existing: []) == "a/b/Plano (mapa).canvas")
        #expect(AIHelpers.canvasPath(beside: "Plano.md", existing: ["Plano (mapa).canvas"]) == "Plano (mapa 2).canvas")
        #expect(AIHelpers.canvasPath(beside: "x/Plano.md", existing: ["x/plano (mapa).canvas", "x/Plano (mapa 2).canvas"])
            == "x/Plano (mapa 3).canvas")
    }

    @Test("canvas from text on a fake model, created in a local book")
    @MainActor
    func canvasLocal() async throws {
        let p = ScriptedAIProvider { _, _ in [.text(#"{"nodes":[{"id":"1","text":"A"},{"id":"2","text":"B"}],"edges":[{"from":"1","to":"2"}]}"#)] }
        let sk = try await AIHelpers.canvasFromText("A leva a B", provider: p)
        #expect(sk.nodes.count == 2 && sk.edges.count == 1)
        let book = FakeLocalBook(["Plano.md": "A leva a B"])
        let exec = LocalPlannerExecutor(host: book)
        #expect(exec.supports("canvas.create"))
        let args = AIHelpers.canvasCreateArgs(path: "Plano (mapa).canvas", sk)
        let status = await exec.execute(AIOpCall(op: "canvas.create", note: nil, args: JSONText.stringify(args, indent: "").str,
                                                 read: false, destructive: false), tainted: false) { _ in }
        guard case let .ok(result, _, notes) = status else { Issue.record("not ok: \(status)"); return }
        #expect(notes == ["Plano (mapa).canvas"])
        #expect((try? JV.parse(result))?["result"]?["path"]?.s.str == "Plano (mapa).canvas")
        let text = try #require(book.notes["Plano (mapa).canvas"])
        #expect((try JV.parse(text))["nodes"]?.arr.count == 2)
    }
}
