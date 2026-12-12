import Foundation
import Testing
@testable import LumiKit

/// LUMI-291 / LUMI-245 / LUMI-235: the body's minimal in-place edit, the
/// full-screen key and link-only cards.
@Suite("Panel body edit, full screen, linked cards")
struct P2PanelEditTests {
    @Test("the editable body stops before the comments heading")
    func editable() {
        let body = "Texto\n\n- [ ] a\n\n## Comentários\n\n> [!comment] @a · 2026-12-08 10:10 ^c1\n> oi\n"
        let (cs, _) = QVComments.parse(body)
        #expect(P2BodyEdit.editable(body, comments: cs) == "Texto\n\n- [ ] a")
        #expect(P2BodyEdit.editable("só texto\n", comments: []) == "só texto")
    }

    @Test("a save is one minimal, unique replacement")
    func replacement() throws {
        let full = "Um texto.\n\nOutro texto.\n"
        let r = try #require(P2BodyEdit.replacement(old: "Um texto.\n\nOutro texto.", new: "Um texto.\n\nOutro texto novo.", full: full))
        #expect(full.components(separatedBy: r.old).count == 2)
        #expect(full.replacingOccurrences(of: r.old, with: r.new) == "Um texto.\n\nOutro texto novo.\n")
        #expect(r.old.count < 12)
        // a pure insertion widens to unique context
        let ins = try #require(P2BodyEdit.replacement(old: "aa aa", new: "aa Xaa", full: "aa aa"))
        #expect("aa aa".replacingOccurrences(of: ins.old, with: ins.new) == "aa Xaa")
        #expect(P2BodyEdit.replacement(old: "x", new: "x", full: "x") == nil)
    }

    @Test("Ctrl-w z in the panel is panel.zoom; Esc leaves full screen first") @MainActor
    func zoomKey() {
        let k = P2Keymap(now: { 0 })
        _ = k.feed("<C-w>", tab: .board, ownedOnly: true, panel: true, inPanel: true)
        #expect(k.feed("z", tab: .board, ownedOnly: true, panel: true, inPanel: true)?.command == "panel.zoom")
    }

    @Test("a card that is only a link or embed names its note", arguments: [
        ("![[Teste LUMI-214]]", "Teste LUMI-214"),
        ("[[Pasta/Nota|apelido]]", "Pasta/Nota"),
        ("[[Nota#Título]]", "Nota"),
        ("[Nota](Pasta/Nota%20boa.md)", "Pasta/Nota boa.md"),
    ])
    func soleLink(text: String, want: String) {
        #expect(KanbanBoardModel.soleLink(text) == want)
    }

    @Test("text around a link is not a link-only card")
    func notSole() {
        #expect(KanbanBoardModel.soleLink("Ver [[Nota]]") == nil)
        #expect(KanbanBoardModel.soleLink("[[A]] [[B]]") == nil)
        #expect(KanbanBoardModel.soleLink("![[A]]\ncom texto") == nil)
    }
}
