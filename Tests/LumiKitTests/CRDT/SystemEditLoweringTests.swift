import Testing
import Foundation
@testable import LumiKit

/// Writing Tools / system text services → minimal ranged ops (Phase 3
/// vector V10, CRDT-CLIENT-PROTOCOL §3). The canonical JSON vector lives
/// in the shared spec repo; the inline case below is its equivalent.
@Suite("RangedEdits.lowerReplacement — system text services (V10)")
struct SystemEditLoweringTests {
    static let paragraph = "O relatório trimestral mostra que as vendas cresceram bastante no último período, apesar da crise."
    static let note = "# Notas\n\n" + paragraph + "\n\nOutro parágrafo fica igual.\n"

    @Test("V10: a paragraph rewrite that changes 3 words lowers to 3 word-sized ops")
    func v10ThreeWords() throws {
        let text = Self.note
        let range = (text as NSString).range(of: Self.paragraph)
        let rewritten = "O relatório trimestral indicou que as vendas cresceram muito no último trimestre, apesar da crise."
        // What Writing Tools hands the text view: the whole paragraph.
        let wt = TextEdit(location: range.location, length: range.length, replacement: rewritten)
        let edits = RangedEdits.lowerReplacement(wt, in: text)
        #expect(edits.count == 3)
        #expect(RangedEdits.isDisjoint(edits))
        #expect(RangedEdits.apply(edits, to: text) == TextEdit.apply([wt], to: text))
        // Each op covers only its changed word (trimmed to the differing
        // characters), never the paragraph.
        let deleted = edits.map { (text as NSString).substring(with: NSRange(location: $0.from, length: $0.to - $0.from)) }
        #expect(deleted == ["mostra", "bastante", "período"])
        #expect(edits.map(\.insert) == ["indicou", "muito", "trimestre"])
        #expect(RangedEdits.cost(edits) < RangedEdits.cost([wt]) / 4)
        // Applied sequentially (right to left), exactly as the editor
        // commits them to the CRDT.
        #expect(TextEdit.apply(RangedEdits.sortedDescending(edits), to: text) == TextEdit.apply([wt], to: text))
    }

    @Test("a peer's concurrent insert in an unchanged word survives the rewrite in place")
    func peerInsertSurvives() {
        let text = Self.paragraph
        let rewritten = text.replacingOccurrences(of: "bastante", with: "muito")
        let wt = TextEdit(location: 0, length: (text as NSString).length, replacement: rewritten)
        let local = RangedEdits.lowerReplacement(wt, in: text)
        // A peer typed "!" right after "crise" before seeing the rewrite.
        let peerAt = (text as NSString).range(of: "crise").location + 5
        // Rebase the peer's insert through the local ops (they are all
        // before it, so it only shifts), as Yjs would.
        let shifted = PositionMapper.map(peerAt, through: RangedEdits.sortedDescending(local))
        let merged = TextEdit.apply([TextEdit(location: shifted, length: 0, replacement: "!")],
                                    to: RangedEdits.apply(local, to: text))
        #expect(merged == rewritten.replacingOccurrences(of: "crise.", with: "crise!."))
        // The local op never spans the peer's position.
        #expect(local.allSatisfy { $0.to <= peerAt })
    }

    @Test("an untouched paragraph between two rewritten ones is never part of an op")
    func multiParagraph() {
        let a = "Primeiro parágrafo com algumas palavras longas o bastante.\n\nMeio intocado.\n\nTerceiro parágrafo também com palavras longas o bastante.\n"
        let b = "Primeiro parágrafo com várias palavras longas o bastante.\n\nMeio intocado.\n\nTerceiro parágrafo também com termos longos o bastante.\n"
        let wt = TextEdit(location: 0, length: (a as NSString).length, replacement: b)
        let edits = RangedEdits.lowerReplacement(wt, in: a)
        #expect(RangedEdits.apply(edits, to: a) == b)
        let middle = (a as NSString).range(of: "Meio intocado.")
        #expect(edits.allSatisfy { $0.to <= middle.location || $0.from >= NSMaxRange(middle) })
        // "algumas" → "várias", and "palavras longas" → "termos longos"
        // (two adjacent words merge across the one kept space).
        #expect(edits.count == 2)
    }

    @Test("a fully rewritten sentence is one op, not one per word with the spaces kept")
    func wholeSentenceMerges() {
        let a = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho"
        let b = "um dois três quatro cinco seis sete oito nove dez onze doze treze catorze quinze dezesseis"
        let edits = RangedEdits.lowerReplacement(TextEdit(location: 0, length: (a as NSString).length, replacement: b), in: a)
        #expect(edits.count == 1)
        #expect(RangedEdits.apply(edits, to: a) == b)
    }

    @Test("short replacements (typing, accents, one autocorrect) pass through untouched")
    func belowThreshold() {
        let e = TextEdit(location: 6, length: 5, replacement: "mundo")
        #expect(RangedEdits.lowerReplacement(e, in: "hello world") == [e])
        #expect(RangedEdits.lowerReplacement(TextEdit(location: 0, length: 0, replacement: ""), in: "x").isEmpty)
    }

    @Test("a long replacement identical to the original is no op at all")
    func identical() {
        let p = Self.paragraph
        let e = TextEdit(location: 0, length: (p as NSString).length, replacement: p)
        #expect(RangedEdits.lowerReplacement(e, in: p).isEmpty)
    }

    @Test("surrogate pairs and combining marks are never split")
    func surrogates() {
        let a = String(repeating: "texto 😀 com emoji e acentuação ", count: 3)
        let b = a.replacingOccurrences(of: "😀", with: "😁")
        let edits = RangedEdits.lowerReplacement(TextEdit(location: 0, length: (a as NSString).length, replacement: b), in: a)
        #expect(RangedEdits.apply(edits, to: a) == b)
        for e in edits {
            let ins = Array(e.insert.utf16)
            if let f = ins.first { #expect(!RangedEdits.isLow(f)) }
            if let l = ins.last { #expect(!RangedEdits.isHigh(l)) }
        }
    }

    @Test("random rewrites: edits are disjoint, in original coordinates, and reproduce the target")
    func fuzz() {
        var seed = 11
        func r() -> Double {
            seed = (seed &* 1_103_515_245 &+ 12345) % 2_147_483_648
            if seed < 0 { seed += 2_147_483_648 }
            return Double(seed) / 2_147_483_648
        }
        let words = ["casa", "rio", "ação", "😀", "x", " ", "  ", "\n", ",", ".", "foo_bar", "42", "é"]
        for _ in 0..<1500 {
            func mk() -> String { (0..<Int(r() * 60)).map { _ in words[Int(r() * Double(words.count))] }.joined(separator: r() < 0.7 ? " " : "") }
            let prefix = mk(), mid = mk(), suffix = mk()
            let text = prefix + mid + suffix
            let replacement: String = r() < 0.5 ? mk() : mid.split(separator: " ").map { r() < 0.25 ? "Z" + $0 : String($0) }.joined(separator: " ")
            let e = TextEdit(location: (prefix as NSString).length, length: (mid as NSString).length, replacement: replacement)
            let edits = RangedEdits.lowerReplacement(e, in: text, threshold: r() < 0.5 ? 0 : 64, maxD: r() < 0.2 ? 2 : 400)
            let want = TextEdit.apply([e], to: text)
            #expect(RangedEdits.isDisjoint(edits))
            #expect(RangedEdits.apply(edits, to: text) == want)
            #expect(TextEdit.apply(RangedEdits.sortedDescending(edits), to: text) == want)
            #expect(edits.allSatisfy { $0.from >= e.from && $0.to <= e.to })
        }
    }
}
