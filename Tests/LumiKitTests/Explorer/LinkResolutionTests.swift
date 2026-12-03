import Foundation
import Testing
@testable import LumiKit

/// Obsidian shortest-path link resolution (batch 2026-12-02 #14–16):
/// exact relative → book root → unique path suffix, case-sensitive then
/// not, percent-decoded; shared by every link surface.
@Suite("Link resolution — shortest path")
struct LinkResolutionTests {
    private let paths = [
        "Comece aqui.md",
        "Formatação/Texto e citações.md",
        "Formatação/Alinhamento e mídia.md",
        "Componentes/Blocos reutilizáveis.md",
        "Componentes/Usando componentes.md",
        "Projetos/Quadro do projeto.md",
        "Projetos/Mapa.canvas",
        "a/Dup.md",
        "b/c/Dup.md",
        "b/Nota.md",
        "Nota.md",
        "attachments/foto.png",
    ]
    private var notes: [ExplorerNote] {
        paths.filter { !$0.hasSuffix(".png") }.map { ExplorerNote(id: $0, path: $0) }
    }

    @Test("a basename from the book root resolves across folders")
    func basenameAcrossFolders() {
        #expect(LinkRouting.resolveLinkPath("Texto e citações", from: "Comece aqui.md", paths: paths)
                == "Formatação/Texto e citações.md")
        #expect(LinkRouting.resolveLinkPath("Blocos reutilizáveis", from: "Comece aqui.md", paths: paths)
                == "Componentes/Blocos reutilizáveis.md")
        #expect(LinkRouting.resolveLinkPath("Mapa", from: "Comece aqui.md", paths: paths) == "Projetos/Mapa.canvas")
    }

    @Test("percent-encoded targets decode once (the renderer no longer double-encodes)")
    func percentDecoding() {
        #expect(LinkRouting.resolveLinkPath("Texto%20e%20citações.md", from: "Comece aqui.md", paths: paths)
                == "Formatação/Texto e citações.md")
    }

    @Test("relative to the note's folder wins over the root, the root over a suffix")
    func order() {
        #expect(LinkRouting.resolveLinkPath("Nota", from: "b/x.md", paths: paths) == "b/Nota.md")
        #expect(LinkRouting.resolveLinkPath("Nota", from: "a/x.md", paths: paths) == "Nota.md")
        #expect(LinkRouting.resolveLinkPath("/Nota", from: "b/x.md", paths: paths) == "Nota.md")
        #expect(LinkRouting.resolveLinkPath("c/Dup", from: "Comece aqui.md", paths: paths) == "b/c/Dup.md")
        #expect(LinkRouting.resolveLinkPath("../Nota", from: "b/x.md", paths: paths) == "Nota.md")
    }

    @Test("case-sensitive first, then case-insensitive")
    func caseFolding() {
        #expect(LinkRouting.resolveLinkPath("texto E CITAÇÕES", from: "Comece aqui.md", paths: paths)
                == "Formatação/Texto e citações.md")
        let both = ["x/Plan.md", "y/plan.md"]
        #expect(LinkRouting.resolveLinkPath("plan", from: "z.md", paths: both) == "y/plan.md")
        #expect(LinkRouting.resolveLinkPath("Plan", from: "z.md", paths: both) == "x/Plan.md")
    }

    @Test("an ambiguous basename picks the closest note, deterministically")
    func ambiguous() {
        #expect(LinkRouting.resolveLinkPath("Dup", from: "b/c/z.md", paths: paths) == "b/c/Dup.md")
        #expect(LinkRouting.resolveLinkPath("Dup", from: "a/z.md", paths: paths) == "a/Dup.md")
        #expect(LinkRouting.resolveLinkPath("Dup", from: "Comece aqui.md", paths: paths) == "a/Dup.md")
    }

    @Test("NFD file names (APFS) match NFC link text")
    func unicodeNormalization() {
        let nfd = "Formatac\u{0327}a\u{0303}o/Texto e citac\u{0327}o\u{0303}es.md"
        #expect(LinkRouting.resolveLinkPath("Texto e citações", from: "", paths: [nfd]) == nfd)
    }

    @Test("attachments resolve with their extension")
    func attachments() {
        #expect(LinkRouting.resolveLinkPath("foto.png", from: "Formatação/Texto e citações.md", paths: paths, extensions: [])
                == "attachments/foto.png")
        #expect(LinkRouting.resolveLinkPath("nada.png", from: "", paths: paths, extensions: []) == nil)
    }

    @Test("wiki links: headings, blocks, aliases; the same note")
    func wikiForms() {
        for raw in ["Texto e citações", "Texto e citações#Citações", "Texto e citações#^abc123",
                    "Texto e citações#Citações|veja", "Texto e citações|alias", "Formatação/Texto e citações"] {
            let t = LinkRouting.classify(notes, from: "Comece aqui.md", href: raw, wiki: true)
            #expect(t == .note(ExplorerNote(id: "Formatação/Texto e citações.md", path: "Formatação/Texto e citações.md")), "\(raw)")
        }
        #expect(LinkRouting.anchor(of: "Texto e citações#Citações|veja", wiki: true) == "Citações")
        #expect(LinkRouting.anchor(of: "Texto e citações#^abc123", wiki: true) == "^abc123")
        #expect(LinkRouting.classify(notes, from: "Comece aqui.md", href: "Inexistente", wiki: true) == .missing("Inexistente"))
    }

    @Test("markdown hrefs are exact (CONTRACT links §1): note folder, `/` = root, `../`; no shortest path")
    func markdownHrefs() {
        let texto = LinkTarget.note(ExplorerNote(id: "Formatação/Texto e citações.md", path: "Formatação/Texto e citações.md"))
        #expect(LinkRouting.classify(notes, from: "Comece aqui.md", href: "Formata%C3%A7%C3%A3o/Texto%20e%20cita%C3%A7%C3%B5es.md") == texto)
        #expect(LinkRouting.classify(notes, from: "Comece aqui.md", href: "Formatação/Texto e citações.md#Citações") == texto)
        #expect(LinkRouting.classify(notes, from: "Componentes/Usando componentes.md",
                                     href: "../Formatação/Texto e citações.md") == texto)
        #expect(LinkRouting.classify(notes, from: "Componentes/Usando componentes.md",
                                     href: "/Formatação/Texto e citações.md") == texto)
        // A bare basename from another folder is not searched for.
        #expect(LinkRouting.classify(notes, from: "Comece aqui.md", href: "Texto%20e%20cita%C3%A7%C3%B5es.md")
                == .missing("Texto e citações.md"))
        // Relative to the note's folder first: `Nota.md` from `b/` is `b/Nota.md`.
        #expect(LinkRouting.classify(notes, from: "b/x.md", href: "Nota.md") == .note(ExplorerNote(id: "b/Nota.md", path: "b/Nota.md")))
        #expect(LinkRouting.classify(notes, from: "b/x.md", href: "/Nota.md") == .note(ExplorerNote(id: "Nota.md", path: "Nota.md")))
        // No extension: `.md`, then `.canvas`.
        #expect(LinkRouting.classify(notes, from: "Projetos/x.md", href: "Mapa")
                == .note(ExplorerNote(id: "Projetos/Mapa.canvas", path: "Projetos/Mapa.canvas")))
        let m = LinkRouting.classify(notes, from: "Comece aqui.md", href: "Sem%20nota.md")
        #expect(m == .missing("Sem nota.md"))
    }

    @Test("ambiguous wikilinks: every candidate at the winning tier (CONTRACT links §1)")
    func ambiguity() {
        let c = LinkRouting.resolveLinkCandidates("Dup", from: "Comece aqui.md", paths: paths)
        #expect(c.path == "a/Dup.md")
        #expect(Set(c.candidates) == ["a/Dup.md", "b/c/Dup.md"])
        // An exact relative / root hit is never ambiguous.
        #expect(LinkRouting.resolveLinkCandidates("Nota", from: "b/x.md", paths: paths).candidates == ["b/Nota.md"])
        #expect(LinkRouting.resolveLinkCandidates("Nota", from: "", paths: paths).candidates == ["Nota.md"])
        #expect(LinkRouting.resolveLinkCandidates("c/Dup", from: "", paths: paths).candidates == ["b/c/Dup.md"])
        var idx = LinkBookIndex(paths: paths)
        #expect(idx.notice("Dup#Título|alias", from: "") == "Ambíguo: 2 notas com este nome — converter em link explícito")
        #expect(idx.notice("Texto e citações", from: "") == nil)
        #expect(idx.notice("Inexistente", from: "") == nil)
    }

    @Test("rendered wiki destinations resolve to URLs without double encoding")
    func rendererURLs() {
        let dest = MarkdownParser.wikiDestination("Texto e citações#Citações")
        let rel = MarkdownParser.resolve(source: dest, baseURL: nil)
        #expect(rel?.absoluteString == "Texto%20e%20cita%C3%A7%C3%B5es.md#Cita%C3%A7%C3%B5es")
        let file = MarkdownParser.resolve(source: MarkdownParser.wikiDestination("Texto e citações"),
                                          baseURL: URL(fileURLWithPath: "/tmp/book/", isDirectory: true))
        #expect(file?.path == "/tmp/book/Texto e citações.md")
    }
}
