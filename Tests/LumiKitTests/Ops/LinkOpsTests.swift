import Foundation
import Testing
@testable import LumiKit

/// The client wrappers of links.convert / note.move (CONTRACT links §3,
/// §4): live / local plans over Swift strings, applied as sequential edits.
@Suite("Link ops — convert and move on the client")
struct LinkOpsTests {
    static let paths = ["Comece aqui.md", "Formatação/Texto e citações.md", "Arquivo/Texto e citações.md",
                        "Componentes/Blocos reutilizáveis.md"]

    @Test("convert one note: titles from stand-ins (inline), ambiguous and missing skipped, one hunk per link")
    func convertNote() throws {
        let text = "---\ntitle: Comece\n---\n# Oi\nVeja [[Blocos reutilizáveis#Regra|a regra]], [[Blocos reutilizáveis]], [[Texto e citações]] e [[Nada]].\n"
        var texts: [String: (text: String, meta: JV?)] = ["Comece aqui.md": (text, nil)]
        texts["Componentes/Blocos reutilizáveis.md"] = LinkOps.titleOnly("Blocos", inline: true)
        let plan = try LinkOps.convert(note: "Comece aqui.md", texts: texts, paths: Self.paths, inline: true)
        #expect(plan.converted == 2)
        #expect(plan.skipped.map(\.reason) == ["ambiguous", "missing"])
        let n = try #require(plan.changed.first)
        #expect(n.edits.count == 2)
        let after = TextEdit.apply(n.edits, to: text)
        #expect(after == n.after)
        #expect(after.contains("[a regra](<Componentes/Blocos reutilizáveis.md#Regra>)"))
        #expect(after.contains("[Blocos](<Componentes/Blocos reutilizáveis.md>)"))
        #expect(after.contains("[[Texto e citações]]"))
        #expect(TextEdit.apply(n.inverse, to: after) == text)
    }

    @Test("move: inbound markdown and wiki links follow the note; the moved note's own relative links too")
    func move() throws {
        let texts: [String: (text: String, meta: JV?)] = [
            "Comece aqui.md": ("[x](<Componentes/Blocos reutilizáveis.md#H>) e [[Blocos reutilizáveis]]\n", nil),
            "Componentes/Blocos reutilizáveis.md": ("[home](<../Comece aqui.md>)\n", nil),
        ]
        let plan = try LinkOps.move("Componentes/Blocos reutilizáveis.md", to: "Arquivo/Velho/Blocos.md",
                                    texts: texts, paths: Self.paths, inline: true)
        #expect(plan.rewrittenNotes == 2)
        let moved = try #require(plan.notes.first { $0.moveTo != nil })
        #expect(moved.moveTo == "Arquivo/Velho/Blocos.md")
        #expect(moved.after == "[home](<../../Comece aqui.md>)\n")
        let home = try #require(plan.notes.first { $0.path == "Comece aqui.md" })
        #expect(home.after == "[x](<Arquivo/Velho/Blocos.md#H>) e [[Blocos]]\n") // `<…>` as written
    }

    static let book: [String: (text: String, meta: JV?)] = [
        "Início.md": ("[p](Notas/Plano.md) ![](<Notas/img/a b.png>) [[Plano]] [fora](./Outra.md) [x](https://x.test)\n", nil),
        "Outra.md": ("nada\n", nil),
        "Notas/Plano.md": ("---\ntitle: Plano\n---\n![](<img/a b.png>) ![](../capa.png) [o](./Ata.md) [i](../Início.md)\n", nil),
        "Notas/Ata.md": ("[p](Plano.md#Fim) ![](../capa.png)\n", nil),
        "Notas/q.canvas": ("{\"nodes\":[{\"file\":\"Notas/Plano.md\"},{\"file\":\"capa.png\"}]}", nil),
        "fora.canvas": ("{\"nodes\":[{\"file\":\"Notas/img/a b.png\"}]}", nil),
    ]
    static let bookPaths = book.keys.sorted() + ["Notas/img/a b.png", "capa.png"]

    @Test("move with the box unticked: the note's own images and links keep working, other notes stay as written and are counted")
    func moveOwn() throws {
        let plan = try LinkOps.move("Notas/Plano.md", to: "Arquivo/Velho/Plano.md", relink: .own, texts: Self.book, paths: Self.bookPaths, inline: true)
        #expect(plan.notes.map(\.path) == ["Notas/Plano.md"])
        #expect(plan.notes[0].after == "---\ntitle: Plano\n---\n![](<../../Notas/img/a b.png>) ![](../../capa.png) [o](../../Notas/Ata.md) [i](../../Início.md)\n")
        #expect(plan.leftNotes == 3 && plan.leftLinks == 3, "Início.md, Ata.md and the canvas")
        let all = try LinkOps.move("Notas/Plano.md", to: "Arquivo/Velho/Plano.md", texts: Self.book, paths: Self.bookPaths, inline: true)
        #expect(all.leftNotes == 0 && all.notes.count == 4 && all.notes[0].after == plan.notes[0].after)
    }

    @Test("a rename that sets the title too is one edit and one undo")
    func retitle() throws {
        var n = try #require(LinkOps.move("Notas/Plano.md", to: "Notas/x/Novo.md", relink: .own, texts: Self.book, paths: Self.bookPaths, inline: true).notes.first)
        n.retitle("Novo: \"plano\"")
        #expect(n.after.contains("title: \"Novo") && n.after.contains("![](<../img/a b.png>)"))
        #expect(TextEdit.apply(n.edits, to: n.before) == n.after && TextEdit.apply(n.inverse, to: n.after) == n.before)
    }

    /// Each text where the plan leaves it.
    func after(_ plan: LinkPlan, _ from: String, _ to: String) -> [String: String] {
        var out: [String: String] = [:]
        for (p, n) in Self.book { out[p.hasPrefix(from + "/") ? to + p.dropFirst(from.count) : p] = n.text }
        for n in plan.notes { out[n.moveTo ?? n.path] = n.after }
        return out
    }

    @Test("a local folder's rename: images in it, above it and shown from outside all keep working; links that still read right are not touched")
    func folder() throws {
        let plan = try LinkOps.moveFolder("Notas", to: "Arquivo/Notas 2026", texts: Self.book, paths: Self.bookPaths)
        let t = after(plan, "Notas", "Arquivo/Notas 2026")
        #expect(t["Início.md"] == "[p](<Arquivo/Notas 2026/Plano.md>) ![](<Arquivo/Notas 2026/img/a b.png>) [[Plano]] [fora](./Outra.md) [x](https://x.test)\n")
        #expect(t["Arquivo/Notas 2026/Plano.md"] == "---\ntitle: Plano\n---\n![](<img/a b.png>) ![](../../capa.png) [o](./Ata.md) [i](../../Início.md)\n")
        #expect(t["Arquivo/Notas 2026/Ata.md"] == "[p](Plano.md#Fim) ![](../../capa.png)\n")
        #expect(t["Arquivo/Notas 2026/q.canvas"]?.contains("Arquivo/Notas 2026/Plano.md") == true && t["Arquivo/Notas 2026/q.canvas"]?.contains("\"capa.png\"") == true)
        #expect(t["fora.canvas"]?.contains("Arquivo/Notas 2026/img/a b.png") == true)
        #expect(!plan.changed.contains { $0.path == "Outra.md" })
        for n in plan.changed { #expect(TextEdit.apply(n.inverse, to: n.after) == n.before) }
        // the same name, the same depth: only what is outside changes
        let same = try LinkOps.moveFolder("Notas", to: "Textos", texts: Self.book, paths: Self.bookPaths)
        #expect(same.changed.map(\.path) == ["Início.md", "Notas/q.canvas", "fora.canvas"])
        #expect(throws: OpError.self) { try LinkOps.moveFolder("Notas", to: "Notas/x", texts: Self.book, paths: Self.bookPaths) }
        #expect(throws: OpError.self) { try LinkOps.moveFolder("Notas", to: "capa.png", texts: Self.book, paths: Self.bookPaths) }
    }

    @Test("a folder in one pass writes what one note.move per note would", arguments: ["Textos", "A/B/Notas", "Z"])
    func folderLikeMoves(_ to: String) throws {
        // no attachments: note.move leaves those where they are
        let start = Self.book.mapValues { (text: $0.text.replacingOccurrences(of: "./Ata.md", with: "Ata.md"), meta: $0.meta) }.filter { $0.key != "fora.canvas" }
        let files = start.keys.sorted() + ["capa.png"]
        var texts = start, paths = files
        for p in files where p.hasPrefix("Notas/") {
            let np = to + p.dropFirst(5)
            let plan = try LinkOps.move(p, to: np, texts: texts, paths: paths, inline: true)
            for n in plan.notes {
                texts[n.path] = nil
                texts[n.moveTo ?? n.path] = (n.after, nil)
            }
            paths = paths.map { $0 == p ? np : $0 }
        }
        let plan = try LinkOps.moveFolder("Notas", to: to, texts: start, paths: files)
        var once: [String: String] = [:]
        for (p, n) in start { once[p.hasPrefix("Notas/") ? to + p.dropFirst(5) : p] = n.text }
        for n in plan.notes { once[n.moveTo ?? n.path] = n.after }
        #expect(once == texts.mapValues(\.text))
    }

    // MARK: a server book

    func answer(_ json: String, _ status: Int = 200) -> OpsResponse { OpsExecutorClient.decode(RawJSONResponse(status: status, body: Data(json.utf8), headers: [:])) }

    /// A server before 1.14.0: it refuses the argument it does not know.
    @MainActor func old(_ rewritten: String, _ asked: @escaping @MainActor (String?) -> Void) -> @MainActor (OpCall) async throws -> OpsResponse {
        { [self] call in
            asked(call.args["relink"]?.s.str)
            if call.args["relink"] != nil {
                return answer(#"{"error":"invalid_args","details":{"op_index":0,"errors":["relink: unknown argument"]},"results":[]}"#, 422)
            }
            return answer(#"{"dry_run":true,"results":[{"ok":true,"op":"note.move","result":{"from":"a.md","to":"d/a.md","rewritten":\#(rewritten)}}]}"#)
        }
    }

    @Test("a server with relink: other notes' links are what the box offers, and the box off moves with own")
    @MainActor func probeNew() async throws {
        var asked: [String?] = []
        let p = try await NoteMoveProbe.ask("a.md", to: "d/a.md") { c in
            asked.append(c.args["relink"]?.s.str)
            return self.answer(#"{"results":[{"ok":true,"op":"note.move","result":{"from":"a.md","to":"d/a.md","rewritten":[{"note":"d/a.md","count":4}],"left":[{"note":"b.md","count":2},{"note":"c.md","count":1}]}}]}"#)
        }
        #expect(p == NoteMoveProbe(links: 3, notes: 2, leaving: .own) && asked == ["own"])
        #expect(LinkOps.moveCall("a", to: "b").args["relink"] == nil, "an older server never sees it unless it is needed")
    }

    @Test("an older server: the path alone moves only a note with nothing of its own to break; otherwise the person decides")
    @MainActor func probeOld() async throws {
        var asked: [String?] = []
        let free = try await NoteMoveProbe.ask("a.md", to: "d/a.md", dryRun: old(#"[{"note":"b.md","count":2}]"#) { asked.append($0) })
        #expect(free == NoteMoveProbe(links: 2, notes: 1, leaving: .plain) && asked == ["own", nil])
        let held = try await NoteMoveProbe.ask("a.md", to: "d/a.md", dryRun: old(#"[{"note":"d/a.md","count":1},{"note":"b.md","count":2}]"#) { _ in })
        #expect(held == NoteMoveProbe(links: 2, notes: 1, leaving: .impossible))
    }

    @Test("no note.move on the server: nil; a server that did not answer: thrown, never a move that breaks images")
    @MainActor func probeNone() async throws {
        #expect(try await NoteMoveProbe.ask("a", to: "b") { _ in throw LumiAPIError.server(status: 404, code: "not_found", detail: nil) } == nil)
        var asked = 0
        #expect(try await NoteMoveProbe.ask("a", to: "b") { _ in asked += 1; return self.answer(#"{"error":"unknown_op"}"#, 422) } == nil)
        #expect(asked == 1)
        await #expect(throws: LumiAPIError.self) { try await NoteMoveProbe.ask("a", to: "b") { _ in throw LumiAPIError.network(message: "x") } }
    }

    static let notListed = #"{"error":"not_found","results":[{"ok":false,"op":"note.move","error":{"code":"not_found"}}]}"#

    @Test("e143588 M1: an answer that is not `no such op` is shown and nothing moves: a 404 with results is a stale list", arguments: [
        (429, #"{"error":"rate_limited"}"#), (503, ""), (500, #"{"error":"internal"}"#), (403, #"{"error":"forbidden"}"#), (409, #"{"error":"conflict"}"#),
        (404, notListed), (200, #"{"results":[]}"#),
    ])
    @MainActor func probeRefused(_ status: Int, _ body: String) async throws {
        await #expect(throws: OpError.self) { try await NoteMoveProbe.ask("a", to: "b") { _ in self.answer(body, status) } }
        // after a server refused `relink`, whatever stops the second question
        await #expect(throws: OpError.self) {
            try await NoteMoveProbe.ask("a", to: "b") { c in
                c.args["relink"] == nil ? self.answer(body, status) : self.answer(#"{"error":"invalid_args","details":{"errors":["relink: unknown argument"]}}"#, 422)
            }
        }
    }

    @Test("e143588 M1: a server with no executor, as it answers over HTTP: the path alone changes", arguments: [
        (404, "Cannot POST /api/vaults/x/ops"), (404, #"{"error":"not_found"}"#), (405, ""), (501, ""), (422, #"{"error":"unknown_op"}"#),
    ])
    @MainActor func probeNoExecutor(_ status: Int, _ body: String) async throws {
        #expect(try await NoteMoveProbe.ask("a", to: "b") { _ in self.answer(body, status) } == nil)
    }

    @Test("e143588 L5: only a header that opens the file has a title; a title YAML would read as something else is quoted")
    func titles() {
        for t in ["text\n---\ntitle: x\n---\n", "---\ntitle: x\nno end\n"] { #expect(FileOperations.retitled(t, "Novo") == t) }
        func line(_ title: String) -> String { TextLines.split(FileOperations.retitled("---\ntitle: x\nid: a\n---\ntitle: y\n", title))[1] }
        #expect(line("Plano de 2026") == "title: Plano de 2026")
        for t in ["true", "null", "123", "2026-12-22", "*a", "&a", "!x", "% x", "@x", "`x", "{x}", "? x", "'x'", "| x", "a: b", "a #b", "- a"] {
            #expect(line(t) == "title: \"\(t)\"")
        }
        #expect(line(#"a: "b" \c"#) == #"title: "a: \"b\" \\c""#)
        // a title of more than one line goes whole
        #expect(FileOperations.retitled("---\ntitle: >\n  um\n  dois\nid: a\n---\n", "Novo") == "---\ntitle: Novo\nid: a\n---\n")
        #expect(FrontmatterParser.split(FileOperations.retitled("---\ntitle: x\n---\n", #"a: "b" \c"#)).frontmatter.title == #"a: "b" \c"#)
    }

    @Test("the sheet: the box off never means a plain path change, except where the probe says nothing breaks")
    @MainActor func boxOff() throws {
        let f = try LeavingTests.function("moveNoteRewritingLinks(", in: "Shell/AppState+LinkMove.swift")
        #expect(f.contains("{ move($0 ? .all : .own) }") && f.contains("case .own: move(.own)") && f.contains("case .plain: Task { await plain() }"))
        #expect(f.contains("L(\"links.move.own_unsupported\")") && f.components(separatedBy: "await plain()").count == 3, "a local book never takes the plain path")
    }

    @Test("single-link convert writes the picked note even when the name is ambiguous")
    func picked() {
        let text = "a [[Texto e citações|veja]] b [[Texto e citações#Seção]] c ![[Texto e citações]]"
        let edits = LinkOps.convertPicked(in: text, target: "Texto e citações", to: "Formatação/Texto e citações.md",
                                          title: "Texto", from: "Comece aqui.md")
        #expect(edits.count == 2)
        #expect(TextEdit.apply(edits, to: text)
                == "a [veja](<Formatação/Texto e citações.md>) b [Seção](<Formatação/Texto e citações.md#Seção>) c ![[Texto e citações]]")
        #expect(LinkOps.wikiSources(in: text, target: "Texto e citações#x") == ["[[Texto e citações|veja]]", "[[Texto e citações#Seção]]"])
    }

    @Test("a copy in another folder: relative links and images keep pointing at the same files, everything else stays")
    func copy() {
        let paths = ["Projetos/a.md", "Projetos/img/foto 1.png", "Projetos/b.md", "attachments/x.pdf"]
        let body = "![f](<img/foto 1.png>) [b](b.md#Seção) [x](../attachments/x.pdf) [fora](https://e.org/a.png) [nada](sumiu.png) [[b]]\n"
        let out = LinkOps.relinked(body, from: "Projetos/a.md", to: "Outra/Sub/a-copy.md", paths: paths)
        #expect(out == "![f](<../../Projetos/img/foto 1.png>) [b](../../Projetos/b.md#Seção) [x](../../attachments/x.pdf) [fora](https://e.org/a.png) [nada](sumiu.png) [[b]]\n")
        #expect(LinkOps.relinked(body, from: "Projetos/a.md", to: "Projetos/a-copy.md", paths: paths) == body)
        #expect(LinkOps.namesFiles(body))
        #expect(!LinkOps.namesFiles("[b](b.md) [x](/attachments/x.pdf) [f](https://e.org/a.png) ![[foto.png]]"))
    }

    @Test("a local copy: only the links of its body change; the header's bytes stay, and a canvas is left alone")
    func localCopy() throws {
        let root = makeTempDir("copy"); defer { try? FileManager.default.removeItem(at: root) }
        let head = "---\r\nid: a-copy # meu\r\nn: 1e3\r\n---\r\n"
        writeFile(root, "Outra/a-copy.md", head + "![f](img/f.png)\r\n")
        let url = root.appendingPathComponent("Outra/a-copy.md")
        #expect(FileOperations.relink(url, from: "P/a.canvas", to: "Outra/a-copy.md", paths: ["P/img/f.png"]))
        #expect(try String(contentsOf: url, encoding: .utf8) == head + "![f](img/f.png)\r\n")
        #expect(FileOperations.relink(url, from: "P/a.md", to: "Outra/a-copy.md", paths: ["P/img/f.png"]))
        #expect(try String(contentsOf: url, encoding: .utf8) == head + "![f](../P/img/f.png)\r\n")
    }
}
