import Foundation
import Testing
@testable import LumiKit

/// SPEC-OPS §8.4 properties (the Go fuzz targets, as a seeded property
/// run): random board, markdown and canvas texts with random ops never
/// trap, yield ascending disjoint edits on UTF-16 boundaries, and their
/// inverse restores the input; `diffEdits` reproduces its target.
@Suite("Ops: planner properties (SPEC-OPS §8.4)")
struct OpsPropertyTests {
    struct RNG: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s ^= s << 13
            s ^= s >> 7
            s ^= s << 17
            return s
        }
    }

    static let boardBits = ["## A fazer", "## Feito", "## ", "**Complete**", "- [ ] um", "- [x] dois 😀", "* três ^k3f9a1",
                            "  continuação", "", "***", "## Archive", "%% kanban:settings", "```", "{\"kanban-plugin\":\"board\"}",
                            "%%", "---", "kanban-plugin: board", "- [ ] @{2026-12-05} #p1 [est:: 3]", "texto solto", "\t- [ ] tab"]
    static let mdBits = ["# Título", "## Seção", "- [ ] tarefa", "- [x] feita ✅ 2026-11-26", "  - [ ] filha", "1. [ ] número",
                         "```", "- [ ] no código", "```", "> [!note] nota", "texto 𝄞", "", "---", "lumi: sprint", "* item"]

    static func text(_ bits: [String], _ rng: inout RNG) -> String {
        let n = Int(rng.next() % 14)
        var lines: [String] = []
        for _ in 0..<n { lines.append(bits[Int(rng.next() % UInt64(bits.count))]) }
        let eol = rng.next() % 4 == 0 ? "\r\n" : "\n"
        var t = lines.joined(separator: eol)
        if rng.next() % 2 == 0 { t += eol }
        return t
    }

    /// True when the op planned (errors are allowed: invalid positions).
    @discardableResult
    static func check(_ name: String, _ text: String, _ args: JV, _ ctx: OpCtx) -> Bool {
        guard let out = try? Ops.run(name, GS(text), args, ctx) else { return false }
        var last = -1
        for e in out.edits {
            #expect(e.from >= last && e.from <= e.to, "\(name) edits not ascending/disjoint on \(text.debugDescription)")
            last = e.to
        }
        guard let after = try? OpsEdits.applyWire(text, out.edits) else {
            Issue.record("\(name): edits do not apply on \(text.debugDescription)")
            return true
        }
        #expect((try? OpsEdits.applyWire(after, out.inverse)) == text, "\(name): inverse does not restore \(text.debugDescription)")
        return !out.edits.isEmpty
    }

    @Test("boards: card and lane ops at every live position")
    func boards() {
        var rng = RNG(s: 0x9E37_79B9_7F4A_7C15)
        var planned = 0
        for _ in 0..<400 {
            let t = Self.text(Self.boardBits, &rng)
            let ctx = OpCtx(kind: "board", frontmatter: rng.next() % 2 == 0 ? "inline" : "external", today: "2026-12-01", seed: "s")
            let b = Ops.parseKanban(GS(t))
            _ = try? Ops.run("board.read", GS(t), nil, ctx)
            for (li, l) in b.lanes.enumerated() {
                let lane = JV.obj(["title": .str(l.title), "i": .int(li)])
                Self.check("card.add", t, .obj(["lane": lane, "text": .str("novo 😀\nlinha")]), ctx)
                Self.check("lane.rename", t, .obj(["lane": lane, "title": .str("Renomeada")]), ctx)
                Self.check("lane.move", t, .obj(["lane": lane, "to_index": .int(Int(rng.next() % 4))]), ctx)
                Self.check("lane.setWip", t, .obj(["lane": lane, "limit": .int(2)]), ctx)
                for ci in l.cards.indices {
                    guard let addr = OpsLive.cardAddress(t, lane: li, index: ci) else { continue }
                    if Self.check("card.toggle", t, .obj(["card": addr]), ctx) { planned += 1 }
                    Self.check("card.edit", t, .obj(["card": addr, "text": .str("editado")]), ctx)
                    Self.check("card.delete", t, .obj(["card": addr]), ctx)
                    Self.check("card.archive", t, .obj(["card": addr]), ctx)
                    Self.check("card.setMeta", t, .obj(["card": addr, "set": .obj(["due": .str("2026-12-24"), "priority": .null])]), ctx)
                    let to = JV.obj(["title": .str(b.lanes[Int(rng.next() % UInt64(b.lanes.count))].title)])
                    Self.check("card.move", t, .obj(["card": addr, "to_lane": to, "to_index": .int(Int(rng.next() % 3))]), ctx)
                }
            }
        }
        #expect(planned > 100)
    }

    @Test("markdown: task and outline ops on every task line")
    func markdown() {
        var rng = RNG(s: 0xD1B5_4A32_D192_ED03)
        var planned = 0
        for _ in 0..<400 {
            let t = Self.text(Self.mdBits, &rng)
            let ctx = OpCtx(kind: "markdown", frontmatter: rng.next() % 2 == 0 ? "inline" : "external", today: "2026-12-01", seed: "s")
            guard let outline = try? Ops.run("note.outline", GS(t), nil, ctx) else { continue }
            Self.check("task.add", t, .obj(["text": .str("nova")]), ctx)
            Self.check("note.append", t, .obj(["text": .str("fim")]), ctx)
            Self.check("note.meta.set", t, .obj(["set": .obj(["status": .str("active")])]), ctx)
            Self.check("outline.add", t, .obj(["text": .str("item")]), ctx)
            for task in outline.result?["tasks"]?.arr ?? [] {
                guard let addr = task["addr"] else { continue }
                if Self.check("task.toggle", t, .obj(["task": addr]), ctx) { planned += 1 }
                Self.check("task.edit", t, .obj(["task": addr, "text": .str("outra")]), ctx)
                Self.check("task.delete", t, .obj(["task": addr]), ctx)
                Self.check("outline.indent", t, .obj(["item": addr]), ctx)
                Self.check("outline.outdent", t, .obj(["item": addr]), ctx)
                Self.check("outline.move", t, .obj(["item": addr, "dir": .str(rng.next() % 2 == 0 ? "up" : "down")]), ctx)
            }
        }
        #expect(planned > 100)
    }

    @Test("canvas: node ops on random canvases (compact, pretty, one missing comma)")
    func canvas() {
        var rng = RNG(s: 0xA076_1D64_78BD_642F)
        var planned = 0
        for _ in 0..<200 {
            let n = Int(rng.next() % 5)
            var nodes: [String] = []
            for i in 0..<n {
                nodes.append("{\"id\":\"n\(i)\",\"type\":\"text\",\"text\":\"t😀\(i)\",\"x\":\(Int(rng.next() % 500)),\"y\":\(Int(rng.next() % 500)),\"width\":250,\"height\":60}")
            }
            var body = nodes.joined(separator: rng.next() % 6 == 0 ? "\n\t\t" : ",\n\t\t")
            if rng.next() % 3 == 0 { body = nodes.joined(separator: ",") }
            let t = "{\n\t\"nodes\":[\n\t\t\(body)\n\t],\n\t\"edges\":[]\n}" + (rng.next() % 2 == 0 ? "\n" : "")
            let ctx = OpCtx(kind: "canvas", seed: "s")
            Self.check("canvas.node.add", t, .obj(["type": .str("text"), "text": .str("novo")]), ctx)
            Self.check("canvas.layout", t, .obj(["algo": .str(["grid", "tree", "radial"][Int(rng.next() % 3)])]), ctx)
            for i in 0..<n {
                Self.check("canvas.node.update", t, .obj(["id": .str("n\(i)"), "set": .obj(["x": .num(Double(rng.next() % 900) / 3)])]), ctx)
                if Self.check("canvas.node.remove", t, .obj(["ids": .strs([GS("n\(i)")])]), ctx) { planned += 1 }
                if i > 0 { Self.check("canvas.edge.add", t, .obj(["from": .str("n0"), "to": .str("n\(i)")]), ctx) }
            }
        }
        #expect(planned > 100)
    }

    @Test("diffEdits reproduces its target and diffRange never splits a pair")
    func diffs() throws {
        var rng = RNG(s: 42)
        let alphabet = ["a", "b", "\n", "😀", "é", "{", "}", "\r\n", "𝄞"]
        for _ in 0..<1000 {
            func s() -> GS { GS((0..<Int(rng.next() % 12)).map { _ in alphabet[Int(rng.next() % UInt64(alphabet.count))] }.joined()) }
            let a = s(), b = s()
            let es = OpsEdits.diffEdits(a, b)
            let norm = try OpsEdits.normalize(a, es)
            #expect(OpsEdits.apply(a, norm) == b)
            if let e = OpsEdits.diffRange(a, b, 0) {
                #expect(OpsEdits.apply(a, [e]) == b)
            }
        }
    }
}
