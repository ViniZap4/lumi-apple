import Foundation
import Testing
@testable import LumiKit

/// LUMI-273: a bound book's kind index learns from what the client holds
/// (projects index, `/content` frontmatter, board bodies) before or
/// without the note list's `meta`; the list's `meta` wins.
@Suite("Kind learning for bound books (LUMI-273)")
struct KindLearningTests {
    static let projectRows: [JV] = [
        .obj(["path": .str("Projetos/Meus testes.md"), "title": .str("Meus testes"), "overview": .bool(true)]),
        .obj(["path": .str("Projetos/Mac.md"), "title": .str("Mac")]),
    ]
    static let issueRows: [JV] = [
        .obj(["path": .str("Issues/LUMI-1 Bug.md"), "key": .str("LUMI-1"), "title": .str("Bug"), "type": .str("bug"),
              "status": .str("todo"), "cycle": .str("Ciclos/2026-12.md")]),
    ]

    static func book() -> P2Book {
        P2Loader.synthesize(rows: issueRows, projects: projectRows, config: P2Config(), today: "2026-12-10", me: "")
    }

    @Test("the projects index names the overview, projects, issues by type and cycles")
    func projectsIndex() {
        let m = KindLearning.metas(book: Self.book())
        #expect(KindStyle.kindOf(path: "Projetos/Meus testes.md", meta: m["Projetos/Meus testes.md"]).lumiIcon == .projectOverview)
        #expect(KindStyle.kindOf(path: "Projetos/Mac.md", meta: m["Projetos/Mac.md"]).lumiIcon == .project)
        let bug = KindStyle.kindOf(path: "Issues/LUMI-1 Bug.md", meta: m["Issues/LUMI-1 Bug.md"])
        #expect(bug.kind == "issue" && bug.type == "bug" && bug.tone == "danger")
        #expect(KindStyle.kindOf(path: "Ciclos/2026-12.md", meta: m["Ciclos/2026-12.md"]).lumiIcon == .cycle)
    }

    @Test("a server body with the board settings block is a board; a plain body says nothing")
    func bodies() {
        let board = "## A fazer\n\n- [ ] um\n\n%% kanban:settings\n```\n{\"kanban-plugin\":\"board\"}\n```\n%%\n"
        let m = KindLearning.meta(text: board)
        #expect(m?.kanbanPlugin == "board")
        #expect(KindStyle.kindOf(path: "Kanban de exemplo.md", meta: m).lumiIcon == .board)
        #expect(KindLearning.meta(text: "# Só texto\n") == nil)
        #expect(KindLearning.meta(text: "---\nlumi: project\nscope: all\n---\n")?.scope == "all")
    }

    @Test("`/content` frontmatter and the kanban flag")
    func frontmatter() {
        let fm = AuditJSONValue.object(["lumi": .string("issue"), "type": .string("feature"), "title": .string("x")])
        #expect(KindLearning.meta(frontmatter: fm)?.type == "feature")
        #expect(KindLearning.meta(frontmatter: nil, kanbanPlugin: "board")?.kanbanPlugin == "board")
        #expect(KindLearning.meta(frontmatter: .object(["title": .string("x")])) == nil)
    }

    @Test("the list's meta wins; learned sources fill the rest")
    func merge() {
        let learned = KindLearning.metas(book: Self.book())
        let list: [(path: String, meta: KindStyle.Meta?)] = [
            ("Projetos/Meus testes.md", nil),
            ("Projetos/Mac.md", KindStyle.Meta()),   // the server says: plain note
            ("Kanban de exemplo.md", nil),
        ]
        let idx = KindLearning.merge(list: list, learned: [learned, ["Kanban de exemplo.md": KindStyle.Meta(kanbanPlugin: "board")]])
        #expect(idx["Projetos/Meus testes.md"]?.overview == true)
        #expect(idx["Projetos/Mac.md"] == KindStyle.Meta())
        #expect(idx["Kanban de exemplo.md"]?.kanbanPlugin == "board")
    }
}
