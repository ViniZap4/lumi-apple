import Testing
import Foundation
@testable import LumiKit

/// Projects v2b on the Mac: card chips from the issue note, the issue
/// panel and "Converter cartões em issues" on project boards, and the
/// project tabs' verbs (x, dd, u, .) over the demo book.
@Suite("Projects v2b", .serialized)
@MainActor
struct ProjectV2bTests {
    static let today = "2026-12-03"
    static let P = "Projetos/Lumi App"

    static func issue(_ path: String, key: String, due: String? = nil, assignee: String? = nil, est: Double = 1,
                      priority: String? = nil, labels: [String] = []) -> PMIssue {
        PMIssue(path: path, key: key, title: key, est: est, assignee: assignee, due: due, priority: priority, labels: labels)
    }

    // MARK: Chips

    @Test("a card links its issue by markdown or wiki link, resolved from the board")
    func issueOfCard() {
        let a = Self.issue("P/notas/APP-1 Login.md", key: "APP-1")
        let issues = [a.path: a]
        #expect(ProjectBoardIssues.issue(ofCard: "[APP-1 Login](<notas/APP-1 Login.md>) ^b1", board: "P/backlog.md", issues: issues) == a)
        #expect(ProjectBoardIssues.issue(ofCard: "[APP-1 Login](<../notas/APP-1 Login.md>)", board: "P/sprints/S2.md", issues: issues) == a)
        #expect(ProjectBoardIssues.issue(ofCard: "[[APP-1 Login|Login]] #x", board: "P/backlog.md", issues: issues) == a)
        #expect(ProjectBoardIssues.issue(ofCard: "Solto [est:: 2]", board: "P/backlog.md", issues: issues) == nil)
        #expect(ProjectBoardIssues.issue(ofCard: "[site](https://x.dev)", board: "P/backlog.md", issues: issues) == nil)
    }

    @Test("chips come from the issue note; the card's own tokens win; ^id stays last")
    func displayText() {
        let iss = Self.issue("P/notas/APP-3 Perfil.md", key: "APP-3", due: "2026-12-07", assignee: "bruno", est: 5, priority: "p2", labels: ["ui"])
        let shown = ProjectBoardIssues.displayText("[APP-3 Perfil](<../notas/APP-3 Perfil.md>) ^s3", issue: iss)
        #expect(shown.hasSuffix(" ^s3"))
        let meta = KanbanCardMeta.parse(shown)
        #expect(meta.due == "2026-12-07")
        #expect(meta.assignees == ["bruno"])
        #expect(meta.estimate == 5)
        #expect(meta.priority == "p2")
        #expect(meta.tags == ["ui"])
        // An inline due on a legacy card wins over the note's.
        let legacy = KanbanCardMeta.parse(ProjectBoardIssues.displayText("[APP-3 Perfil](<x.md>) @{2026-12-20}", issue: iss))
        #expect(legacy.due == "2026-12-20")
        #expect(ProjectBoardIssues.displayText("Solto", issue: nil) == "Solto")
    }

    static let board = """
    ---
    kanban-plugin: board
    ---

    ## A fazer

    - [ ] [APP-1 Login](<notas/APP-1 Login.md>) ^a1
    - [ ] Solto
    - [ ] Outro solto

    ## Feito


    """

    @Test("project board: chips follow the issue note and refresh; md / click open the issue panel; convert batches the rest")
    func boardHooks() {
        let lt = MemoryLiveText(Self.board)
        let m = KanbanBoardModel(doc: lt)
        var issues = [String: PMIssue]()
        let path = "P/notas/APP-1 Login.md"
        issues[path] = Self.issue(path, key: "APP-1", due: "2026-12-09")
        var promoted: [[JV]] = []
        var split: [String] = []
        m.project = KanbanProjectHooks(move: { _, _, _ in false }, openIssue: { _ in true }, boardPath: "P/backlog.md",
                                       issues: { issues }, openIssueSplit: { split.append($0); return true },
                                       promote: { promoted.append($0) })
        #expect(m.lanes[0].cards[0].issue?.key == "APP-1")
        #expect(m.lanes[0].cards[0].meta.due == "2026-12-09")
        #expect(m.lanes[0].cards[1].issue == nil)
        // The issue note changed: the chips follow, the card pulses.
        let rev = m.projectRev
        issues[path] = Self.issue(path, key: "APP-1", due: "2026-12-12", assignee: "ana")
        m.projectRefreshed()
        #expect(m.projectRev == rev + 1)
        #expect(m.lanes[0].cards[0].meta.due == "2026-12-12")
        #expect(m.lanes[0].cards[0].meta.assignees == ["ana"])
        #expect(m.pulsedKeys == [m.lanes[0].cards[0].id])
        // md on the issue card: the issue panel (not the card detail).
        m.setCursor(KanbanCursor(lane: 0, card: 0))
        #expect(m.handleKey(StructuredKey("m")))
        // `m` opens the lane picker now; `m d` still opens the issue
        // (SPEC-QUADRO-VIVO §12).
        #expect(m.pickerKey == m.lanes[0].cards[0].id)
        #expect(m.handleKey(StructuredKey("d")))
        #expect(m.issuePanelCard?.issue?.path == path)
        #expect(m.detailCard == nil)
        // o beside, Esc closes.
        #expect(m.handleKey(StructuredKey("o")))
        #expect(split.count == 1)
        #expect(m.handleKey(StructuredKey("Escape")))
        #expect(m.issuePanelCard == nil)
        // A click on a plain card: the card detail.
        m.cardClicked(m.lanes[0].cards[1])
        #expect(m.detailCard != nil && m.issuePanelCard == nil)
        m.closeDetail()
        // Converter: one batch with the two plain cards.
        #expect(m.convertibleCount == 2)
        #expect(m.handleKey(StructuredKey(KanbanBoardModel.convertKey)))
        #expect(promoted.count == 1 && promoted[0].count == 2)
        #expect(promoted[0][0]["board"]?.s.str == "P/backlog.md")
        #expect(lt.read() == Self.board) // the host's batch writes, not the board
    }

    // MARK: Verbs

    func model() -> (ProjectSheetModel, MemoryProjectBackend) {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        let m = ProjectSheetModel(backend: b)
        m.embedded = true
        return (m, b)
    }

    @Test("verbs plan one op: issue status by workflow, plain card toggle / archive, milestone state")
    func plans() {
        let wf = ProjectVerbs.workflow(.obj(["workflow": .arr([.str("Ideias"), .str("Fazendo"), .str("Pronto")])]))
        #expect(wf.open == "Ideias" && wf.close == "Pronto")
        let def = ProjectVerbs.workflow(nil)
        #expect(def.open == "A fazer" && def.close == "Feito")
        let iss = ProjectItem(kind: .issue, path: "a.md", done: false, label: "APP-1")
        #expect(ProjectVerbs.plan(.toggle, iss, workflow: wf)?.args["value"]?.s.str == "Pronto")
        var reopen = iss
        reopen.done = true
        #expect(ProjectVerbs.plan(.toggle, reopen, workflow: wf)?.args["value"]?.s.str == "Ideias")
        #expect(ProjectVerbs.plan(.archive, iss, workflow: wf)?.args["value"]?.s.str == "arquivado")
        let card = ProjectItem(kind: .card, board: "b.md", addr: .obj(["i": .int(0)]), done: false, label: "x")
        #expect(ProjectVerbs.plan(.toggle, card, workflow: wf) == ProjectVerbCall(op: "card.toggle", note: "b.md",
                                                                                   args: .obj(["card": .obj(["i": .int(0)]), "checked": .bool(true)])))
        #expect(ProjectVerbs.plan(.archive, card, workflow: wf)?.op == "card.archive")
        let ms = ProjectItem(kind: .milestone, path: "m.md", done: true, label: "Beta")
        #expect(ProjectVerbs.plan(.toggle, ms, workflow: wf)?.args["set"]?["status"]?.s.str == "aberto")
    }

    @Test("x closes the issue under the cursor, u reverts it, . repeats on the next row")
    func toggleUndoRepeat() async throws {
        let (m, b) = model()
        var flashes: [ProjectFlash] = []
        m.onFlash = { flashes.append($0) }
        await m.start(want: nil, view: .issues)
        let rows = m.issueRows
        let i = try #require(rows.firstIndex { $0.status == "Fazendo" })
        m.issueRow = i
        let path = rows[i].path
        let before = try #require(b.texts[path])
        #expect(m.handleKey("x"))
        try await Task.sleep(for: .milliseconds(150))
        #expect(b.texts[path]?.contains("status: Feito") == true)
        #expect(flashes.last?.undo != nil)
        #expect(m.undoStack.count == 1)
        // u: the changeset is reverted (the whole book as it was).
        #expect(m.handleKey("u"))
        try await Task.sleep(for: .milliseconds(150))
        #expect(b.texts[path] == before)
        #expect(m.undoStack.isEmpty)
        // . repeats the last verb on the row under the cursor.
        #expect(m.handleKey("x"))
        try await Task.sleep(for: .milliseconds(150))
        let j = try #require(m.issueRows.firstIndex { !$0.done && $0.path != path })
        m.issueRow = j
        let other = m.issueRows[j].path
        #expect(m.handleKey("."))
        try await Task.sleep(for: .milliseconds(150))
        #expect(b.texts[other]?.contains("status: Feito") == true)
    }

    @Test("dd asks y / n inline; n cancels, y archives; a plain sprint card archives with card.archive")
    func archive() async throws {
        let (m, b) = model()
        await m.start(want: nil, view: .sprint)
        let cards = try #require(m.sprintData?.cards)
        let ci = try #require(cards.firstIndex { $0.issue != nil })
        m.cursor = ci
        let path = cards[ci].issue!.path
        m.handleKey("d"); m.handleKey("d")
        #expect(m.confirm?.item.path == path)
        #expect(m.confirm?.prompt.contains("y / n") == true)
        m.handleKey("n")
        #expect(m.confirm == nil)
        #expect(b.texts[path]?.contains("arquivado") == false)
        m.handleKey("d"); m.handleKey("d"); m.handleKey("y")
        try await Task.sleep(for: .milliseconds(150))
        #expect(b.texts[path]?.contains("status: arquivado") == true)
        // A plain card (no issue): card.archive on the sprint board.
        let fresh = try #require(m.sprintData?.cards)
        let pi = try #require(fresh.firstIndex { $0.issue == nil && !$0.done })
        m.cursor = pi
        let title = fresh[pi].title
        m.handleKey("d"); m.handleKey("d"); m.handleKey("y")
        try await Task.sleep(for: .milliseconds(150))
        let sprint = try #require(b.texts[m.sprintChosen])
        let archive = try #require(sprint.range(of: "## Archive"))
        #expect(sprint[archive.upperBound...].contains(title))
        #expect(b.log.contains("card.archive"))
    }

    @Test("E12: 1–6 pick a tab at once; 7–9 start a count that later digits continue")
    func counts() async throws {
        let (m, _) = model()
        await m.start(want: nil, view: .issues)
        m.handleKey("7"); m.handleKey("1")
        #expect(m.count == 71)
        m.handleKey("Escape")
        #expect(m.count == 0)
        m.handleKey("2")
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.view == .backlog)
    }

    @Test("a batch is one undo; a failing batch leaves the book as it was")
    func batch() async throws {
        let b = MemoryProjectBackend(texts: ProjectDemoBook.files(today: Self.today), today: Self.today)
        let before = b.texts
        let backlog = "\(Self.P)/backlog.md"
        let calls = ProjectBoardIssues.promoteCalls(text: b.texts[backlog]!, board: backlog, issues: [:])
        // Every card of the backlog is a candidate without the issue index.
        #expect(calls.count == 6)
        let plain = ProjectBoardIssues.promoteCalls(text: "## A\n\n- [ ] Um\n- [ ] Dois\n", board: backlog, issues: [:])
        #expect(plain.count == 2)
        _ = try await b.batch([ProjectVerbCall(op: "note.meta.set", note: "\(Self.P)/milestones/Beta.md", args: .obj(["set": .obj(["status": .str("x")])])),
                               ProjectVerbCall(op: "note.meta.set", note: "\(Self.P)/milestones/1.0.md", args: .obj(["set": .obj(["status": .str("y")])]))])
        let token = try #require(b.undoToken())
        #expect(b.texts != before)
        try await b.revertWrite(token)
        #expect(b.texts == before)
        await #expect(throws: (any Error).self) {
            _ = try await b.batch([ProjectVerbCall(op: "note.meta.set", note: "\(Self.P)/milestones/Beta.md", args: .obj(["set": .obj(["status": .str("x")])])),
                                   ProjectVerbCall(op: "note.meta.set", note: "nope.md", args: .emptyObj())])
        }
        #expect(b.texts == before)
    }
}
