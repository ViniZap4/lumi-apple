import Testing
import Foundation
@testable import LumiKit

/// Port of web `text-diff.test.ts` (`diffEdits`).
@Suite("RangedEdits.diffEdits — multi-hunk ranged edits")
struct DiffEditsTests {
    @Test("two distant line changes become two small edits, not one span")
    func twoHunks() {
        let lines = (0..<8).map { "{\"id\":\"n\($0)\",\"x\":\($0 * 10)}" }
        let a = lines.joined(separator: "\n") + "\n"
        let b = a.replacingOccurrences(of: "\"x\":0}", with: "\"x\":5}").replacingOccurrences(of: "\"x\":70}", with: "\"x\":75}")
        let e = RangedEdits.diffEdits(a, b)
        #expect(e.count == 2)
        #expect(RangedEdits.apply(e, to: a) == b)
        #expect(RangedEdits.cost(e) < RangedEdits.cost([RangedEdits.diff(a, b)!]))
        // Nothing between the two changes is touched.
        #expect(e.allSatisfy { $0.to - $0.from <= 2 })
    }

    @Test("equal texts → no edits; single-line change → the prefix/suffix edit")
    func trivial() {
        #expect(RangedEdits.diffEdits("abc", "abc").isEmpty)
        #expect(RangedEdits.diffEdits("a\nb\nc\n", "a\nB\nc\n") == [RangedEdits.diff("a\nb\nc\n", "a\nB\nc\n")!])
    }

    @Test("random texts: edits are disjoint and reproduce the target exactly")
    func fuzz() {
        var seed = 7
        func r() -> Double {
            seed = (seed &* 1_103_515_245 &+ 12345) % 2_147_483_648
            if seed < 0 { seed += 2_147_483_648 }
            return Double(seed) / 2_147_483_648
        }
        let alpha = ["a\n", "b\n", "c\n", "dd", "e\n", "\n", "x", "{\"y\":1}\n", "😀\n"]
        for _ in 0..<3000 {
            func mk() -> String { (0..<Int(r() * 14)).map { _ in alpha[Int(r() * Double(alpha.count))] }.joined() }
            let a = mk()
            let b: String
            if r() < 0.5 {
                b = mk()
            } else {
                b = a.components(separatedBy: "\n").map { r() < 0.2 ? $0 + "Z" : $0 }.filter { _ in r() > 0.1 }.joined(separator: "\n")
            }
            let e = RangedEdits.diffEdits(a, b, maxD: r() < 0.2 ? 1 : 400)
            #expect(RangedEdits.isDisjoint(e))
            #expect(RangedEdits.apply(e, to: a) == b)
        }
    }
}

@Suite("CanvasRecover — missing commas between array objects")
struct HealMissingCommasTests {
    @Test("adds a comma only between two objects of an array")
    func heals() {
        #expect(CanvasRecover.healMissingCommas("{\"nodes\":[\n\t\t{\"id\":\"a\"}\n\t\n\t\t{\"id\":\"b\"}\n\t]}")
                == "{\"nodes\":[\n\t\t{\"id\":\"a\"},\n\t\n\t\t{\"id\":\"b\"}\n\t]}")
        #expect(CanvasRecover.healMissingCommas(#"{"a":[{"x":1}{"y":2}{"z":3}]}"#) == #"{"a":[{"x":1},{"y":2},{"z":3}]}"#)
    }

    @Test("leaves everything else alone (top-level documents, strings, other errors)")
    func strict() {
        #expect(CanvasRecover.healMissingCommas(#"{"a":1}{"b":2}"#) == nil)
        #expect(CanvasRecover.healMissingCommas(#"{"t":"}{"}"#) == nil)
        #expect(CanvasRecover.healMissingCommas(#"{"a":[1 2]}"#) == nil)
        #expect(CanvasRecover.healMissingCommas(#"{"a":{"b":1}}"#) == nil)
        #expect(Canvas.parse(#"{"nodes":[{"id":"a"} 7]}"#).parsed == nil)
    }
}

@Suite("CanvasRecover — two concatenated documents")
struct CanvasRecoverTests {
    @Test("split, pick the newer, keep it")
    func split() throws {
        let one = #"{"nodes":[{"id":"a"}],"edges":[]}"#
        let two = #"{"nodes":[{"id":"b","text":"}{"}],"edges":[]}"#
        let s = one + two + "\n"
        let docs = try #require(CanvasRecover.splitDocuments(s))
        #expect(docs.0.text == one && docs.1.text == two)
        // The one we last saw valid is old state.
        #expect(CanvasRecover.newerDocument(docs, lastValid: two + "\n").text == one)
        #expect(CanvasRecover.newerDocument(docs, lastValid: nil).text == two)
        #expect(CanvasRecover.keepDocumentText(s, docs.1) == two + "\n")
        #expect(CanvasRecover.splitDocuments(one) == nil)
        #expect(CanvasRecover.splitDocuments(one + one + one) == nil)
        #expect(CanvasRecover.splitDocuments(one + "{\"x\":") == nil)
    }
}

#if canImport(YSwift)
extension YrsSerial {
    /// Port of web `canvas-merge.test.ts`: concurrent canvas commits
    /// through two real replicas, exchanged like the server would.
    @Suite("Concurrent canvas commits (CRDT merge)")
    @MainActor
    struct CanvasMergeTests {
        private func pair(_ initial: String) throws -> (LumiCRDT, LumiCRDT) {
            let a = LumiCRDT()
            if !initial.isEmpty { a.applyLocal(Replica.ins(0, initial)) }
            let b = LumiCRDT()
            try b.applyRemote(update: a.encodeStateAsUpdate())
            return (a, b)
        }

        private func commit(_ d: LumiCRDT, _ op: @escaping CanvasOp) {
            let edits = Canvas.commit(d.text, op)
            d.applyLocal(RangedEdits.sortedDescending(edits))
        }

        private func card(_ id: String, x: Double = 0) -> JSONObject {
            Canvas.textNode(id: id, text: id, x: x, y: 0, width: 200, height: 60)
        }

        private func obsidian(_ n: Int) -> String {
            let nodes = (1...n).map { JSONValue.object(card("n\($0)", x: Double(($0 - 1) * 300))) }
            return Canvas.serialize(CanvasData(top: JSONObject([("nodes", .array(nodes)), ("edges", .array([]))]), nodes: nodes, edges: []))
        }

        @Test("a multi-node move and a concurrent edit of a node in between stay valid JSON")
        func moveAndEdit() throws {
            let (a, b) = try pair(obsidian(5))
            commit(a, Canvas.patchNodes(["n1": [("x", .number(40)), ("y", .number(40))],
                                         "n5": [("x", .number(1240)), ("y", .number(40))]]))
            commit(b, Canvas.patchNodes(["n3": [("text", .string("edited on B"))]]))
            try Replica.sync(a, b)
            #expect(a.text == b.text)
            let p = try #require(Canvas.parse(a.text).parsed)
            let byID = Dictionary(uniqueKeysWithValues: p.nodes.map { ($0.id, $0) })
            #expect(byID["n1"]?.x == 40 && byID["n1"]?.y == 40)
            #expect(byID["n5"]?.x == 1240)
            #expect(byID["n3"]?.text == "edited on B")
            #expect(p.nodes.count == 5)
        }

        @Test("first writes on an EMPTY text from two replicas concatenate two documents; both split out valid")
        func emptyConcatenates() throws {
            let (a, b) = try pair("")
            commit(a, Canvas.addNode(card("fromA")))
            commit(b, Canvas.addNode(card("fromB")))
            try Replica.sync(a, b)
            #expect(Canvas.parse(a.text).parsed == nil)
            let docs = try #require(CanvasRecover.splitDocuments(a.text))
            #expect(Canvas.parse(docs.0.text).parsed != nil && Canvas.parse(docs.1.text).parsed != nil)
            // The banner action keeps one and the canvas is valid again.
            let lt = MemoryLiveText(a.text)
            let m = CanvasBoardModel(doc: lt)
            #expect(m.canKeepNewerDocument)
            #expect(m.keepNewerDocument())
            #expect(m.invalid == nil && m.nodes.count == 1)
            lt.undo()
            #expect(m.invalid != nil)
        }

        @Test("two first cards on the server's single-line empty canvas cannot merge validly (restore path)")
        func serverEmpty() throws {
            // Servers before the multi-line empty canvas.
            let (a, b) = try pair("{\"nodes\":[],\"edges\":[]}\n")
            commit(a, Canvas.addNode(card("fromA")))
            commit(b, Canvas.addNode(card("fromB")))
            try Replica.sync(a, b)
            #expect(Canvas.parse(a.text).parsed == nil)
        }

        @Test("concurrent first cards on the multi-line empty canvas: tolerated on read, healed by the next commit")
        func multiLineEmpty() throws {
            let empty = FileOperations.emptyCanvas
            #expect(empty == "{\n\t\"nodes\":[],\n\t\"edges\":[]\n}")
            #expect(Canvas.parse(empty).parsed?.nodes.isEmpty == true)
            let (a, b) = try pair(empty)
            commit(a, Canvas.addNode(card("fromA")))
            commit(b, Canvas.addNode(card("fromB")))
            try Replica.sync(a, b)
            let merged = a.text
            #expect((try? JSONValue.parse(merged)) == nil)
            #expect(merged.range(of: #"\}\s*\n\s*\{"#, options: .regularExpression) != nil)
            // Read: both cards, no banner.
            let p = try #require(Canvas.parse(merged).parsed)
            #expect(p.nodes.map(\.id).sorted() == ["fromA", "fromB"])
            let m = CanvasBoardModel(doc: MemoryLiveText(merged))
            #expect(m.invalid == nil && m.isEditable)
            // Nothing was written by reading.
            #expect(a.text == merged)
            // A later commit from either side re-serialises valid JSON and
            // the merge with the other replica stays valid.
            for side in 0..<2 {
                let (x, y) = try pair(merged)
                commit(side == 0 ? x : y, Canvas.patchNodes(["fromA": [("x", .number(500))]]))
                try Replica.sync(x, y)
                #expect(x.text == y.text)
                #expect((try? JSONValue.parse(x.text)) != nil)
                #expect(Canvas.parse(x.text).parsed?.nodes.first { $0.id == "fromA" }?.x == 500)
                #expect(x.text.range(of: #",\s*\]"#, options: .regularExpression) == nil)
            }
        }

        @Test("appending cards concurrently to a non-empty canvas stays valid")
        func append() throws {
            let (a, b) = try pair(obsidian(2))
            commit(a, Canvas.addNode(card("fromA")))
            commit(b, Canvas.addNode(card("fromB")))
            try Replica.sync(a, b)
            let p = try #require(Canvas.parse(a.text).parsed)
            #expect(p.nodes.map(\.id).sorted() == ["fromA", "fromB", "n1", "n2"])
        }
    }
}
#endif
