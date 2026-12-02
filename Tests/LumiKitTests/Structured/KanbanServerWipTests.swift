import Testing
import Foundation
@testable import LumiKit

/// Batch 2026-12-02 follow-up #3: a server board's WIP limits come from
/// the note's frontmatter (`/content`), and a limit change leaves as a
/// `note.meta.set` patch — never as text in the CRDT body.
@Suite("Kanban WIP limits on server boards")
@MainActor
struct KanbanServerWipTests {
    /// A server body: no frontmatter.
    static let body = """
    ## A fazer

    - [ ] Revisar tokens

    ## Fazendo

    - [ ] Kanban parser
    - [ ] Over the limit

    """

    static let content = #"""
    {"id":"q.md","vault_id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","path":"Quadros/q.md","body":"x",
     "frontmatter":{"kanban-plugin":"board","lumi-wip":{"Fazendo":1},"tags":["a"]}}
    """#

    func board(meta: Bool = true) throws -> (KanbanBoardModel, MemoryLiveText) {
        let lt = MemoryLiveText(Self.body)
        lt.opsFrontmatter = "external"
        let m = KanbanBoardModel(doc: lt)
        if meta {
            let c = try JSONDecoder().decode(RemoteNoteContent.self, from: Data(Self.content.utf8))
            m.externalMeta = c.frontmatter?.jv
        }
        return (m, lt)
    }

    @Test("/content keeps the whole frontmatter; the board reads lumi-wip from it")
    func reads() throws {
        let c = try JSONDecoder().decode(RemoteNoteContent.self, from: Data(Self.content.utf8))
        #expect(c.kanbanPlugin == "board")
        guard case let .object(o)? = c.frontmatter else { Issue.record("no frontmatter"); return }
        #expect(o["lumi-wip"] == .object(["Fazendo": .number(1)]))
        let (m, _) = try board()
        #expect(m.lanes[1].wip == 1 && m.lanes[0].wip == nil)
        #expect(KanbanBoardModel.wipLevel(count: m.lanes[1].total, limit: m.lanes[1].wip) == .over)
    }

    @Test("without a meta path the limit cannot change (notice), the text is untouched")
    func noPath() throws {
        let (m, lt) = try board()
        m.setWip(lane: 0, limit: 3)
        #expect(m.notice?.contains("lumi-wip") == true)
        #expect(m.lanes[0].wip == nil && lt.read() == Self.body)
    }

    @Test("setWip: one note.meta.set patch, applied at once, no text edit")
    func writes() throws {
        let (m, lt) = try board()
        var patches: [MetaPatch] = []
        m.onMetaPatch = { patches.append($0) }
        var writes = 0
        let sub = lt.subscribe { if !$0 { writes += 1 } }
        defer { sub.cancel() }
        m.setWip(lane: 0, limit: 3)
        #expect(patches.count == 1)
        let p = try #require(patches.first)
        #expect(p.unset.isEmpty)
        #expect(p.jv.jsonEqual(try JV.parse(#"{"set":{"lumi-wip":{"A fazer":3,"Fazendo":1}}}"#)))
        #expect(m.lanes[0].wip == 3 && m.lanes[1].wip == 1)
        #expect(writes == 0 && lt.read() == Self.body)
        // Clearing the last limits unsets the key.
        m.setWip(lane: 0, limit: nil)
        m.setWip(lane: 1, limit: nil)
        #expect(patches.count == 3)
        #expect(patches[2].unset == ["lumi-wip"])
        #expect(m.lanes.allSatisfy { $0.wip == nil })
        // Same limit again: nothing to write.
        m.setWip(lane: 0, limit: nil)
        #expect(patches.count == 3)
    }

    @Test("renaming a lane with a limit moves the limit through the meta path too")
    func rename() throws {
        let (m, lt) = try board()
        var patches: [MetaPatch] = []
        m.onMetaPatch = { patches.append($0) }
        #expect(m.exec { _ in .renameLane(lane: 1, title: "Em curso") })
        #expect(lt.read().contains("## Em curso"))
        #expect(patches.count == 1)
        #expect(patches.first?.jv.jsonEqual(try JV.parse(#"{"set":{"lumi-wip":{"Em curso":1}}}"#)) == true)
        #expect(m.lanes[1].wip == 1)
    }

    @Test("the store's optimistic patch keeps other keys")
    func storePatch() {
        let before: AuditJSONValue = .object(["kanban-plugin": .string("board"), "lumi-wip": .object(["A": .number(2)])])
        let p = MetaPatch(set: .obj(["lumi-wip": .obj(["B": .int(1)])]))
        let set = Dictionary(p.sets.obj.map { ($0.k.str, AuditJSONValue(jv: $0.v)) }, uniquingKeysWith: { _, b in b })
        guard case var .object(o) = before else { return }
        for (k, v) in set { o[k] = v }
        #expect(o["lumi-wip"] == .object(["B": .number(1)]) && o["kanban-plugin"] == .string("board"))
    }
}
