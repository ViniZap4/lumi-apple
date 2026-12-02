import Testing
import Foundation
@testable import LumiKit

/// Batch 2026-12-02 follow-up #6: the detail panel's title hides every
/// inline token (like the card), and editing it keeps the tokens where
/// they are in the raw text.
@Suite("Kanban card title edits keep tokens in place")
@MainActor
struct KanbanTitleTests {
    static let line = "Revisar #design tokens @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28"

    @Test("the displayed title has no tokens, mid-sentence ones included")
    func shown() {
        #expect(KanbanCardMeta.parse(Self.line).title == "Revisar tokens")
    }

    @Test("a word changed: only that word changes in the raw line")
    func changeWord() {
        #expect(KanbanCardMeta.retitle(Self.line, to: "Rever tokens")
            == "Rever #design tokens @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28")
        #expect(KanbanCardMeta.retitle(Self.line, to: "Revisar tokens de cor")
            == "Revisar #design tokens de cor @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28")
        #expect(KanbanCardMeta.retitle(Self.line, to: "Revisar os tokens")
            == "Revisar #design os tokens @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28")
    }

    @Test("words removed or replaced around a token: the token stays")
    func tokenKept() {
        #expect(KanbanCardMeta.retitle(Self.line, to: "Revisar")
            == "Revisar #design @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28")
        let all = KanbanCardMeta.retitle(Self.line, to: "Outra coisa")!
        #expect(all == "Outra coisa #design @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28")
        let m = KanbanCardMeta.parse(all)
        #expect(m.title == "Outra coisa" && m.tags == ["design"] && m.priority == "p1")
    }

    @Test("unchanged → nil; non-ASCII titles cut on character boundaries; token-only lines")
    func edges() {
        #expect(KanbanCardMeta.retitle(Self.line, to: "Revisar  tokens ") == nil)
        #expect(KanbanCardMeta.retitle("Ação #x rápida", to: "Ação lenta") == "Ação #x lenta")
        #expect(KanbanCardMeta.retitle("Ação #x rápida", to: "Ações rápida") == "Ações #x rápida")
        #expect(KanbanCardMeta.retitle("@{2026-12-10} #p1", to: "Novo") == "Novo @{2026-12-10} #p1")
        #expect(KanbanCardMeta.retitle("Simples", to: "Simples, renomeado") == "Simples, renomeado")
    }

    @Test("the board's setTitle edits the displayed title: one op, tokens in place, one undo step")
    func board() throws {
        let lt = MemoryLiveText(KanbanBoardUXTests.rich)
        let m = KanbanBoardModel(doc: lt)
        var writes = 0
        let sub = lt.subscribe { if !$0 { writes += 1 } }
        defer { sub.cancel() }
        let vm = m.lanes[0].cards[0]
        #expect(!m.setTitle(vm, "Revisar tokens"), "same title: nothing written")
        #expect(m.setTitle(vm, "Revisar os tokens"))
        #expect(writes == 1)
        let first = m.lanes[0].cards[0].card.text.components(separatedBy: "\n")[0]
        #expect(first == "Revisar #design os tokens @{2026-12-10} @@{14:00} #p1 [est:: 3] @ana.souza ➕ 2026-11-28")
        #expect(m.lanes[0].cards[0].meta.title == "Revisar os tokens")
        lt.undo()
        #expect(lt.read() == KanbanBoardUXTests.rich)
    }
}
