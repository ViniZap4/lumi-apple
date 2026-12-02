import Testing
import Foundation
@testable import LumiKit

/// Batch 2026-12-02 follow-up #4: a heading / block hover card shows the
/// whole note and the line to scroll to (and flash), not only the section.
@Suite("Hover card for heading and block links")
struct HoverAnchoredTests {
    static let note = """
    ---
    title: Texto e citações
    ---

    # Texto e citações

    Introdução antes de tudo.

    ## Citações

    > Uma citação.

    ## Outra seção

    Um parágrafo com id. ^resumo

    Fim.
    """

    @Test("heading: the whole note (frontmatter dropped) and the heading's line in it")
    func heading() {
        let a = HoverPreview.anchored(Self.note, subpath: "Citações")
        #expect(a.text.hasPrefix("# Texto e citações"))
        #expect(a.text.contains("Introdução antes de tudo.") && a.text.hasSuffix("Fim."))
        #expect(!a.truncated)
        let lines = a.text.components(separatedBy: "\n")
        #expect(a.line.map { lines[$0] } == "## Citações")
    }

    @Test("block id: the line of the block; a missing target shows the note from the top")
    func block() {
        let a = HoverPreview.anchored(Self.note, subpath: "^resumo")
        let lines = a.text.components(separatedBy: "\n")
        #expect(a.line.map { lines[$0] } == "Um parágrafo com id. ^resumo")
        let missing = HoverPreview.anchored(Self.note, subpath: "Nada aqui")
        #expect(missing.line == nil && missing.text.hasPrefix("# Texto e citações"))
    }

    @Test("a long note is cut past the target, never before it; an open fence at the cut is closed")
    func long() {
        var body = (0..<1_700).map { "linha \($0)" }
        body[1_600] = "## Lá embaixo"
        body.insert("```", at: 1_650)
        let a = HoverPreview.anchored(body.joined(separator: "\n"), subpath: "Lá embaixo")
        let lines = a.text.components(separatedBy: "\n")
        #expect(a.line == 1_600 && lines[1_600] == "## Lá embaixo")
        #expect(a.truncated && lines.count == 1_681 && lines.last == "```")
        #expect(HoverPreview.excerpt(Self.note).text.hasPrefix("# Texto e citações"), "excerpt unchanged")
    }
}
