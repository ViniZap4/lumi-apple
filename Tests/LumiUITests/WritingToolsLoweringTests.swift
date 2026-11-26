import Testing
import Foundation
import LumiKit
@testable import LumiUI

/// The editor end of vector V10: a Writing Tools rewrite arrives from the
/// text view as one paragraph replace (`shouldChangeText` →
/// `applyExternalEdit`) and must reach the CRDT as minimal ranged ops.
@Suite("VimController — Writing Tools rewrites lower to minimal CRDT ops (V10)")
@MainActor
struct WritingToolsLoweringTests {
    static let paragraph = "O relatório trimestral mostra que as vendas cresceram bastante no último período, apesar da crise."

    @Test("a paragraph rewrite changing 3 words commits 3 small ops in one group, not a replace-all")
    func paragraphRewrite() {
        let text = "# Notas\n\n" + Self.paragraph + "\n"
        let doc = FakeDocument(text)
        let c = VimController(document: doc)
        c.bindDocument()
        let surface = FakeSurface(doc.text)
        c.surface = surface
        let range = (text as NSString).range(of: Self.paragraph)
        let rewritten = "O relatório trimestral indicou que as vendas cresceram muito no último trimestre, apesar da crise."
        let wt = TextEdit(location: range.location, length: range.length, replacement: rewritten)
        // AppKit already changed the view; the controller only commits.
        surface.applyEdits([wt])
        c.applyExternalEdit(wt)

        let want = TextEdit.apply([wt], to: text)
        #expect(doc.localOps.count == 1)
        let ops = doc.localOps.first ?? []
        #expect(ops.count == 3)
        #expect(ops.allSatisfy { $0.length <= "bastante".utf16.count })
        // Sequential right to left, exactly as `LumiCRDT.applyLocal` applies.
        #expect(ops.map(\.location) == ops.map(\.location).sorted(by: >))
        #expect(doc.text == want)
        #expect(c.buffer.text == want)
        // The surface is never touched again by the controller.
        #expect(surface.edits == [wt])
        #expect(surface.storage as String == want)
    }

    @Test("a short system edit (accent menu, one autocorrect) still goes through as the same single op")
    func shortEditUnchanged() {
        let doc = FakeDocument("hello world")
        let c = VimController(document: doc)
        c.bindDocument()
        c.surface = FakeSurface(doc.text)
        let e = TextEdit(location: 6, length: 5, replacement: "mundo")
        c.applyExternalEdit(e)
        #expect(doc.localOps == [[e]])
        #expect(doc.text == "hello mundo")
    }

    @Test("marks in untouched words keep their place through a lowered rewrite")
    func marksFollowLoweredOps() {
        let text = Self.paragraph
        let doc = FakeDocument(text)
        let c = VimController(document: doc)
        c.bindDocument()
        c.surface = FakeSurface(doc.text)
        let crise = (text as NSString).range(of: "crise").location
        c.state.marks["a"] = crise
        let rewritten = text.replacingOccurrences(of: "bastante", with: "muito")
        c.applyExternalEdit(TextEdit(location: 0, length: (text as NSString).length, replacement: rewritten))
        #expect(c.state.marks["a"] == (rewritten as NSString).range(of: "crise").location)
    }
}
