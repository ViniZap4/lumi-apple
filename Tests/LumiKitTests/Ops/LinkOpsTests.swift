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
}
