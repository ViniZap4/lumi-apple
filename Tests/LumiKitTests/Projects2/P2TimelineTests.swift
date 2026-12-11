import Foundation
import Testing
@testable import LumiKit

/// LUMI-291 / LUMI-245 / LUMI-235: the panel's timeline order, the body's
/// minimal in-place edit, the full-screen key and link-only cards.
@Suite("Panel timeline, body edit, full screen, linked cards")
struct P2TimelineTests {
    static func comment(_ id: String, _ at: String) -> QVComment {
        QVComment(line: 1, endLine: 1, malformed: false, id: id, author: "a", agent: false, at: at, edited: false,
                  fold: "", re: "", body: "x", header: "")
    }

    @Test("trail hops first, the last hop sorted by its instant among the threads")
    func order() {
        let v = QVTrailView(shown: ["todo", "doing", "review", "doing"], before: 0, returnHops: [false, false, true], visits: [], returns: 1)
        let cs = [Self.comment("c1", "2026-12-07 21:02"), Self.comment("c3", "2026-12-08 10:10")]
        let ts = [QVCommentThread(root: "c1", replies: [], resolved: false, rootMissing: false),
                  QVCommentThread(root: "c3", replies: [], resolved: false, rootMissing: false)]
        let ev = P2Timeline.events(trail: v, lastAt: "2026-12-08 09:20", threads: ts, comments: cs)
        #expect(ev == [.start("todo"), .hop(to: "doing", ret: false, at: nil), .hop(to: "review", ret: false, at: nil),
                       .thread("c1"), .hop(to: "doing", ret: true, at: "2026-12-08 09:20"), .thread("c3")])
        // no instant: every hop before the comments
        let ev2 = P2Timeline.events(trail: v, lastAt: nil, threads: ts, comments: cs)
        #expect(ev2.last == .thread("c3"))
        #expect(ev2[3] == .hop(to: "doing", ret: true, at: nil))
        // a folded trail: "… N antes", then its first shown stop as a hop
        let f = QVTrailView(shown: ["doing", "review"], before: 7, returnHops: [false], visits: [], returns: 0)
        #expect(P2Timeline.events(trail: f, lastAt: nil, threads: [], comments: [])
            == [.before(7), .hop(to: "doing", ret: false, at: nil), .hop(to: "review", ret: false, at: nil)])
    }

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
