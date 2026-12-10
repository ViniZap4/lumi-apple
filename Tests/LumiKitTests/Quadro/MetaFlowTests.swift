import Foundation
import Testing
@testable import LumiKit

/// Ops.readFrontmatter keeps nested flow collections whole: lumi-flow's
/// canonical steps `[ [A], [B, C] ]` (SPEC-QUADRO-VIVO §2.2) used to be
/// split at every comma. Mirrors spec go/ops/meta_flow_test.go.
@Suite("Frontmatter flow collections (meta_flow_test.go)")
struct MetaFlowTests {
    static let text = "---\n" +
        "kanban-plugin: board\n" +
        "lumi-flow:\n" +
        "  steps: [ [Backlog], [A fazer], [Revisão, Reprovado], [Concluído] ]\n" +
        "  to: {Revisão: [Concluído, Reprovado], Reprovado: [Fazendo]}\n" +
        "  policy: free\n" +
        "grid: [[1, 2], [3]]\n" +
        "quoted: [\"a, b\", 'c, d', [e]]\n" +
        "tags: [x, y]\n" +
        "tpl: '{{date}}'\n" +
        "raw: {not a map}\n" +
        "---\n\nbody\n"

    static func strs(_ v: JV?) -> [String]? { v?.arr.map { $0.s.str } }

    @Test("nested lists, flow maps, quotes; {{date}} and non-pair braces stay strings")
    func nested() throws {
        let m = try #require(Ops.readFrontmatter(GS(Self.text)))
        let flow = try #require(m["lumi-flow"])
        let steps = try #require(flow["steps"]?.arr)
        #expect(steps.map { $0.arr.map { $0.s.str } } == [["Backlog"], ["A fazer"], ["Revisão", "Reprovado"], ["Concluído"]])
        let to = try #require(flow["to"])
        #expect(to.isObj)
        #expect(Self.strs(to["Revisão"]) == ["Concluído", "Reprovado"])
        #expect(Self.strs(to["Reprovado"]) == ["Fazendo"])
        #expect(to.obj.count == 2)
        let grid = try #require(m["grid"]?.arr)
        #expect(grid.map { $0.arr.map(\.n) } == [[1, 2], [3]])
        let quoted = try #require(m["quoted"]?.arr)
        #expect(quoted.count == 3)
        #expect(quoted[0].s.str == "a, b")
        #expect(quoted[1].s.str == "c, d")
        #expect(Self.strs(quoted[2]) == ["e"])
        #expect(Self.strs(m["tags"]) == ["x", "y"])
        #expect(m["tpl"]?.s.str == "{{date}}")
        #expect(m["raw"]?.s.str == "{not a map}")
        // the external meta validates like the inline reader
        let lanes = ["Backlog", "A fazer", "Fazendo", "Revisão", "Reprovado", "Concluído"]
        let f = try QVBoardFlow.normalize(QVBoardFlow.fromJV(flow), lanes: lanes)
        let g = try #require(QVBoardFlow.read(Self.text, lanes: lanes).flow)
        #expect(f == g)
    }
}
