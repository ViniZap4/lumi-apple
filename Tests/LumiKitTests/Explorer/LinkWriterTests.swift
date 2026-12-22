import Foundation
import Testing
@testable import LumiKit

/// Writing links (CONTRACT links §2): markdown by default, the explicit
/// relative path in `<…>` when needed; wiki = shortest unambiguous path;
/// transclusions always the full path.
@Suite("Link writer — link_format")
struct LinkWriterTests {
    let paths = [
        "Comece aqui.md",
        "Formatação/Texto e citações.md",
        "Arquivo/Texto e citações.md",
        "Componentes/Blocos reutilizáveis.md",
        "Projetos/Mapa.canvas",
        "a/b/c.md",
        "x (1).md",
    ]

    @Test("markdown: relative to the linking note's folder, <…> around spaces and parens, .md kept")
    func markdown() {
        #expect(LinkWriter.link(.markdown, path: "Formatação/Texto e citações.md", title: "Texto e citações",
                                from: "Comece aqui.md", paths: paths)
                == "[Texto e citações](<Formatação/Texto e citações.md>)")
        #expect(LinkWriter.link(.markdown, path: "Componentes/Blocos reutilizáveis.md", title: "Blocos",
                                fragment: "Regra de ouro", from: "Formatação/Texto e citações.md", paths: paths)
                == "[Regra de ouro](<../Componentes/Blocos reutilizáveis.md#Regra de ouro>)")
        #expect(LinkWriter.link(.markdown, path: "a/b/c.md", title: "C", fragment: "^abc", from: "a/x.md", paths: paths)
                == "[C](b/c.md#^abc)")
        #expect(LinkWriter.link(.markdown, path: "a/b/c.md", title: "C", alias: "veja", from: "a/b/d.md", paths: paths)
                == "[veja](c.md)")
        #expect(LinkWriter.link(.markdown, path: "x (1).md", title: "x", from: "", paths: paths) == "[x](<x (1).md>)")
        // The pasteboard: rooted at the book.
        #expect(LinkWriter.link(.markdown, path: "a/b/c.md", title: "C", from: nil, paths: paths) == "[C](/a/b/c.md)")
        #expect(LinkWriter.markdown(label: "a [b]", path: "q.md", from: "") == "[a \\[b\\]](q.md)")
        #expect(LinkWriter.destination("a<b>.md") == "<a\\<b\\>.md>")
    }

    @Test("wiki: the shortest unambiguous path, like Obsidian")
    func wiki() {
        #expect(LinkWriter.wikiTarget("Componentes/Blocos reutilizáveis.md", paths: paths) == "Blocos reutilizáveis")
        #expect(LinkWriter.wikiTarget("Formatação/Texto e citações.md", paths: paths) == "Formatação/Texto e citações")
        #expect(LinkWriter.wikiTarget("Projetos/Mapa.canvas", paths: paths) == "Mapa.canvas")
        #expect(LinkWriter.link(.wiki, path: "Formatação/Texto e citações.md", title: "Texto e citações",
                                fragment: "Cita|ções #1", from: "Comece aqui.md", paths: paths)
                == "[[Formatação/Texto e citações#Citações 1]]")
        #expect(LinkWriter.link(.wiki, path: "a/b/c.md", title: "C", alias: "veja", from: nil, paths: paths) == "[[c|veja]]")
        #expect(LinkWriter.link(.wiki, path: "a/b/c.md", title: "C", alias: "c", from: nil, paths: paths) == "[[c]]")
    }

    @Test("transclusions: always the full book path without .md")
    func embed() {
        #expect(LinkWriter.embed(path: "Componentes/Blocos reutilizáveis.md", fragment: "^regra")
                == "![[Componentes/Blocos reutilizáveis#^regra]]")
        #expect(LinkWriter.embed(path: "a/b/c.md", fragment: "Título #x") == "![[a/b/c#Título x]]")
        #expect(LinkWriter.embed(path: "Projetos/Mapa.canvas") == "![[Projetos/Mapa.canvas]]")
    }

    @Test("written markdown links resolve back to their note (round trip)")
    func roundTrip() {
        let notes = paths.map { ExplorerNote(id: $0, path: $0) }
        for from in ["Comece aqui.md", "a/b/c.md", "Formatação/Texto e citações.md"] {
            for to in paths where to != from {
                let link = LinkWriter.link(.markdown, path: to, title: "t", fragment: "H 1", from: from, paths: paths)
                let href = LinkRouting.linkAt(link, 1)?.href ?? ""
                let got = LinkRouting.classify(notes, from: from, href: href)
                #expect(got == .note(ExplorerNote(id: to, path: to)), "\(from) → \(link)")
                #expect(LinkRouting.anchor(of: href) == "H 1")
                let wiki = LinkWriter.link(.wiki, path: to, title: "t", from: from, paths: paths)
                let w = LinkRouting.linkAt(wiki, 3)?.href ?? ""
                #expect(LinkRouting.classify(notes, from: from, href: w, wiki: true) == .note(ExplorerNote(id: to, path: to)), "\(wiki)")
            }
        }
    }

    @Test("eb8598e L6: a name with %, # or ? resolves back to its file, and only what would change it is escaped")
    func escapes() {
        #expect(LinkWriter.attachment("attachments/a#b.png", from: "p/n.md") == "![a#b.png](../attachments/a%23b.png)")
        #expect(LinkWriter.attachment("attachments/a #b.png", from: "p/n.md") == "![a #b.png](<../attachments/a %23b.png>)")
        #expect(LinkWriter.attachment("attachments/100%.png", from: "n.md") == "![100%.png](attachments/100%.png)")
        #expect(LinkWriter.markdown(label: "n", path: "C#/n.md", fragment: "Fim", from: nil) == "[n](/C%23/n.md#Fim)")
        for n in ["x.png", "a b (1).png", "a#b.png", "o que?.png", "a%20b.png", "100%.png", "100% de #1.png", "%zz %20.png", "C# notas/x.png", "a<b>.png"] {
            // the decoded twin must not capture the link
            let ix = Ops.LinkIndex([GS(n), "a b.png"])
            for from in ["n.md", "p/q/n.md"] {
                let dest = Ops.scanLinks(GS(LinkWriter.attachment(n, from: from)), 0).first?.dest ?? ""
                #expect(ix.resolveMarkdown(GS(from), dest)?.str == n, "\(n) from \(from): \(dest.str)")
            }
        }
    }
}
