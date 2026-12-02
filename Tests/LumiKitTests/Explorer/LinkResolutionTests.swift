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

    @Test("percent-encoded targets decode (once or twice)")
    func percentDecoding() {
        #expect(LinkRouting.resolveLinkPath("Texto%20e%20citações.md", from: "Comece aqui.md", paths: paths)
                == "Formatação/Texto e citações.md")
        #expect(LinkRouting.resolveLinkPath("Texto%2520e%2520cita%C3%A7%C3%B5es.md", from: "Comece aqui.md", paths: paths)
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

    @Test("markdown hrefs: exact relative, then shortest path; missing paths are decoded")
    func markdownHrefs() {
        let n = LinkRouting.classify(notes, from: "Comece aqui.md", href: "Texto%20e%20cita%C3%A7%C3%B5es.md")
        #expect(n == .note(ExplorerNote(id: "Formatação/Texto e citações.md", path: "Formatação/Texto e citações.md")))
        let m = LinkRouting.classify(notes, from: "Comece aqui.md", href: "Sem%20nota.md")
        #expect(m == .missing("Sem nota.md"))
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
