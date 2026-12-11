import Foundation

// The "Quadro vivo" hands of the projects v2 screen (SPEC-QUADRO-VIVO
// §4, §9, §10, §11, §12): flow moves (H/L/J/K resolution, the reopen
// fallback, the policy toasts and the inline confirm), the flow-aware move
// picker, `x` advancing the card's next task, `X` cancelling it, and the
// panel's rows (fields, tasks, comments) with the comment composer. Every
// write goes through the ProjectBackend: the executor's `/ops` on a bound
// book (trail, follow and comment authorship are planned there), the
// local planners on a local book.

/// A return in flow just happened: the board pulses that arrow once (§13).
public struct P2ReturnPulse: Equatable, Sendable {
    public var from: String
    public var to: String
    public var seq: Int
}

/// One task line of the panel (§11).
public struct P2PanelTask: Equatable, Sendable, Identifiable {
    public var id: Int
    /// 1-based line in the panel's text.
    public var line: Int
    public var symbol: String
    public var text: String
    public var due: String
    public var late: Bool
    /// done | doing | todo | canceled | none
    public var category: String
    /// UTF-16 offset of the status character.
    public var offset: Int
    /// Nesting depth in the body (0 = top level).
    public var depth = 0
    /// Date / recurrence / priority chips (the tokens left the text).
    public var chips: [PanelDateChip] = []
    /// The status symbol and modifier apart (the glyph).
    public var marker = " "
    public var modifier = ""
}

/// What the panel derives from the issue note's text.
public struct P2PanelInfo: Equatable, Sendable {
    public var progress: QVProgress?
    public var tasks: [P2PanelTask] = []
    public var comments: [QVComment] = []
    public var threads: [QVCommentThread] = []
    /// The body as the panel draws it: prose and task rows in order
    /// (comment callouts and their heading left out, §11).
    public var segments: [PanelBodySegment] = []
    public init() {}
}

/// A row of the panel's one list (§11): `j`/`k` walk them all.
public enum P2PanelRow: Equatable, Sendable {
    case field(Int)
    case task(Int)
    /// The note body itself (the live editor, §11): `e` / `i` / `Enter`
    /// put the keyboard in it.
    case body
    /// A target of "daqui vai para" (a status id): `x` / `Enter` moves there.
    case flow(String)
    /// A comment by id; a folded (resolved) thread is its root's row.
    case comment(String)

    public var kind: String {
        switch self {
        case .field: return "field"
        case .task: return "task"
        case .body: return "body"
        case .flow: return "flow"
        case .comment: return "comment"
        }
    }
}

extension P2ViewModel {
    // MARK: flow data

    var flowPolicy: String { book?.config.flowPolicy ?? QVFlowPolicy.free }
    var statusList: [P2Status] { registry.statuses }

    func statusName(_ id: String) -> String { registry.status(id)?.name ?? id }
    public func statusLabel(_ id: String) -> String { statusName(id) }

    /// A click on an empty stage: the cursor rests there (one stop, §12).
    public func focusStage(_ c: Int) {
        guard columns.indices.contains(c) else { return }
        boardCol = c
        cursorPath = columns[c].rows.first?.path
    }

    /// The stage tone of a status id (arrows, dots, pills).
    public func tone(ofStatus id: String) -> String {
        registry.status(id).map(Self.stageTone) ?? "muted"
    }

    /// The board's drawn arrows (branch inside a step, returns under it; §3).
    public var flowArrows: [QVFlowArrow] { view == .board ? QVFlow.arrows(statusList) : [] }

    /// The focused card's stage (arrows leaving it are drawn hot).
    public var focusedStage: String? {
        if let r = selectedRow { return registry.status(r.status)?.id }
        return columns.indices.contains(boardCol) ? columns[boardCol].id : nil
    }

    /// "daqui vai para" of the panel (§11): forward (L), branch (J), returns (H).
    public var panelTargets: (forward: [String], branch: [String], ret: [String], start: Bool)? {
        guard let r = panelRow, let id = registry.status(r.status)?.id else { return nil }
        let (all, _) = QVFlow.transitions(statusList)
        guard let t = all[id] else { return nil }
        return (t.forward, t.branch, t.ret, QVFlow.step(of: id, in: statusList) == QVFlow.columns(statusList).indices.first)
    }

    /// The panel's "caminho" (§5.2).
    public var panelTrail: QVTrailView? {
        guard let r = panelRow else { return nil }
        return QVTrail.display(statusList, trail: r.extras.trail)
    }

    // MARK: moves

    /// `H`/`L`/`J`/`K` on the focused card (§4.1). Reordering inside a stage
    /// stays `rank` only; J/K past the stage's edge cross into the stacked
    /// stage.
    func cardMove(_ dir: String) {
        guard let r = selectedRow else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        switch dir {
        case "left", "right":
            let key = dir == "left" ? "H" : "L"
            let out = QVFlow.resolve(statusList, policy: flowPolicy, status: registry.status(r.status)?.id ?? r.status, key: key,
                                     trail: r.extras.trail)
            applyOutcome(out, row: r)
        default:
            let sibs = siblings(of: r)
            guard let i = sibs.firstIndex(where: { $0.path == r.path }) else { return }
            let up = dir == "up"
            if up ? i > 0 : i + 1 < sibs.count {
                let c = up ? call("issue.move", [("issue", .str(GS(r.path))), ("before", .str(GS(sibs[i - 1].path)))])
                    : call("issue.move", [("issue", .str(GS(r.path))), ("after", .str(GS(sibs[i + 1].path)))])
                Task { await write([c], L("projects2.toast.reordered"), select: r.path) }
                return
            }
            guard view == .board else { return }
            // past the edge: into the next / previous stacked stage (§4.1)
            let out = QVFlow.resolve(statusList, policy: flowPolicy, status: registry.status(r.status)?.id ?? r.status,
                                     key: up ? "K" : "J", trail: r.extras.trail)
            guard out.action == "move" || out.action == "confirm" else {
                if out.action == "refuse" { flowRefused(r, out.to) }
                return
            }
            let dest = columns.first { $0.id == out.to }?.rows ?? []
            var pairs: [(String, JV)] = [("issue", .str(GS(r.path))), ("status", .str(GS(out.to)))]
            if up, let last = dest.last { pairs.append(("after", .str(GS(last.path)))) }
            if !up, let first = dest.first { pairs.append(("before", .str(GS(first.path)))) }
            if out.action == "confirm" { mode = .confirmFlow(path: r.path, to: out.to); return }
            runFlowMove(r, to: out.to, outcome: out, calls: [call("issue.move", pairs)])
        }
    }

    /// Apply a resolution (§4.1): move, ask, refuse, pick or a notice.
    func applyOutcome(_ out: QVFlowOutcome, row r: P2Row) {
        switch out.action {
        case "move": runFlowMove(r, to: out.to, outcome: out)
        case "confirm": mode = .confirmFlow(path: r.path, to: out.to)
        case "refuse": flowRefused(r, out.to)
        case "pick": openFlowPicker(limit: out.targets)
        default:
            let msg: String
            switch out.reason {
            case "start": msg = L("projects2.flow.start")
            case "unknown_status": msg = L("projects2.flow.outside")
            case "stack_edge", "unknown_key": return
            default: msg = L("projects2.flow.no_next")
            }
            onFlash?(msg, false, nil)
        }
    }

    func flowRefused(_ r: P2Row, _ to: String) {
        onFlash?(L("projects2.flow.blocked", statusName(registry.status(r.status)?.id ?? r.status), statusName(to)), true, nil)
    }

    /// `y` on the inline confirm.
    func confirmFlowMove(_ path: String, _ to: String) {
        guard let r = row(path) else { return }
        let out = QVFlow.check(statusList, policy: QVFlowPolicy.free, from: registry.status(r.status)?.id ?? r.status, to: to)
        runFlowMove(r, to: to, outcome: out)
    }

    /// A status change any gesture makes, checked against the flow (§4.1
    /// scope): the picker, `x` on a card without tasks, the panel.
    func flowStatusChange(_ r: P2Row, to: String) {
        let from = registry.status(r.status)?.id ?? r.status
        let out = QVFlow.check(statusList, policy: flowPolicy, from: from, to: to)
        applyOutcome(out, row: r)
    }

    /// One move: `issue.move` (status, closed_at, rank and trail in one
    /// patch, planned by the executor or the local planner), its toast and
    /// the return pulse.
    func runFlowMove(_ r: P2Row, to: String, outcome out: QVFlowOutcome, calls: [ProjectVerbCall]? = nil) {
        let from = registry.status(r.status)?.id ?? r.status
        guard from != to else { return }
        let key = r.key.isEmpty ? r.title : r.key
        let text: String
        let warn = out.warn == true
        let isReturn = out.isReturn == true
        if warn && isReturn || out.fallback {
            text = L("projects2.flow.reopened", key, statusName(from), statusName(to))
        } else if warn {
            text = L("projects2.flow.off_moved", statusName(from), statusName(to))
        } else if isReturn {
            text = L("projects2.flow.returned", key, statusName(to), r.extras.returns + 1)
        } else {
            text = L("projects2.toast.moved", statusName(to))
        }
        let cs = calls ?? moveStatusCalls([r], status: to)
        finishSelection()
        Task {
            await write(cs, text, select: r.path)
            if isReturn, out.inFlow == true {
                returnPulse = P2ReturnPulse(from: from, to: to, seq: (returnPulse?.seq ?? 0) + 1)
            }
        }
    }

    /// The flow-aware move picker (`m`, §4.3); `limit` keeps only those
    /// stages (an `L`/`H` with several targets).
    func openFlowPicker(limit: [String] = []) {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        guard let first = targets.first else { return }
        let cur = registry.status(first.status)?.id ?? first.status
        var rows = QVFlow.picker(statusList, status: cur)
        if !limit.isEmpty { rows = rows.filter { limit.contains($0.id) } }
        let items: [P2PickItem] = rows.compactMap { pr in
            guard let s = registry.status(pr.id) else { return nil }
            let tag = s.category == P2Category.canceled ? "" : (pr.off ? L("projects2.flow.off") : L("projects2.flow.in"))
            return P2PickItem(id: s.id, label: s.name, detail: tag, on: false)
        }
        guard !items.isEmpty else { onFlash?(L("projects2.toast.nothing_to_pick"), true, nil); return }
        var p = P2Picker(kind: .status, title: L("projects2.flow.move_to"), items: items, targets: targets.map(\.path))
        p.flow = true
        picker = p
        mode = .picker
    }

    /// Whether a picker row is "fora do fluxo" (its tag).
    public func pickOff(_ item: P2PickItem) -> Bool { item.detail == L("projects2.flow.off") }

    // MARK: x / X on cards (E16)

    /// `x` / `gt` on a card: advance its next task one step; a card without
    /// tasks keeps concluir / reabrir (§9.1, E16).
    func cardAdvance() {
        guard let r = selectedRow else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        if (r.extras.tasks?.total ?? 0) == 0, (r.extras.tasks?.canceled ?? 0) == 0 { toggleDone(); return }
        taskGesture(r, cancel: false)
    }

    /// `X` on a card: cancel its next task (nothing on a card without tasks).
    func cardCancelTask() {
        guard let r = selectedRow, (r.extras.tasks?.total ?? 0) > 0 else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        taskGesture(r, cancel: true)
    }

    /// The next open task of the issue note advances (cycle) or is
    /// cancelled, with the follow step in the same request (§8.3).
    func taskGesture(_ r: P2Row, cancel: Bool) {
        let backend = backend
        let path = r.path
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let text = await backend.body(path) else { return }
            let p = QVTasks.progress(text, today: self.backend.today)
            guard let next = p.next else {
                self.onFlash?(L("projects2.flow.all_done"), false, nil)
                return
            }
            let located = MarkdownTasks.located(in: text)
            guard let m = located.first(where: { $0.line == next.line - 1 }),
                  let addr = OpsLive.taskAddress(text, markerOffset: m.offset) else { return }
            let change: TaskStatusChange = cancel ? .set(symbol: "-", modifier: nil) : .cycle
            let req = change.op("task", addr, board: false)
            await self.runTaskOp(path, req, toast: cancel ? L("projects2.flow.task_canceled") : L("projects2.flow.task_advanced"))
        }
    }

    /// Run a task op on an issue note; the result's follow step names the
    /// rule in the toast (§8.3).
    func runTaskOp(_ path: String, _ req: OpRequest, toast: String) async {
        do {
            let res = try await backend.runNote(req.name, path: path, args: req.args)
            let token = backend.undoToken()
            var text = toast
            if let f = res?["follow"], f.isObj, let to = f["to"]?.s.str {
                let trig = f["trigger"]?.s.str ?? ""
                text = L(trig == "all_done" ? "projects2.flow.rule_all_done" : trig == "reopened" ? "projects2.flow.rule_reopened"
                    : "projects2.flow.rule_started", statusName(to))
            }
            await reload()
            if panelPath == path { await loadPanelText(path) }
            onWrote?()
            onFlash?(text, false, token)
        } catch {
            onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
        }
    }

    // MARK: panel rows (§11)

    public var panelRows: [P2PanelRow] {
        var out = panelFields.indices.map { P2PanelRow.field($0) }
        let flows = panelTargets.map { ($0.forward + $0.branch + $0.ret).map { P2PanelRow.flow($0) } } ?? []
        if panelLiveBody {
            // the header holds "daqui vai para"; the body is the note's
            // editor: one row, its tasks inside it (§11)
            out += flows
            out.append(.body)
        } else {
            // the body's tasks in document order (the segments' order)
            for s in panelInfo.segments { if case let .task(i) = s { out.append(.task(i)) } }
            out += flows
        }
        for t in panelInfo.threads {
            let folded = t.resolved && !expandedThreads.contains(t.root)
            if !t.rootMissing { out.append(.comment(t.root)) }
            if !folded || t.rootMissing { out += t.replies.map { .comment($0) } }
        }
        return out
    }

    /// The row kind under the panel cursor (`state.row`), "" off the rows.
    public var panelRowKind: String {
        if let o = keyRowOverride { return o }
        guard panelOpen, panelFocused, !panelInBody else { return "" }
        let rows = panelRows
        return rows.indices.contains(panelField) ? rows[panelField].kind : ""
    }

    public var panelCurrentRow: P2PanelRow? {
        guard panelFocused, !panelInBody else { return nil }
        let rows = panelRows
        return rows.indices.contains(panelField) ? rows[panelField] : nil
    }

    /// Load the panel's note text and derive tasks, progress, comments.
    func loadPanelText(_ path: String) async {
        let body = await backend.body(path) ?? ""
        let meta = await backend.frontmatter(path)
        guard panelPath == path else { return }
        panelMeta = meta
        panelBody = body
        panelText = body
        panelInfo = Self.panelInfo(body, today: backend.today)
    }

    /// Tasks, progress, comments and the body segments of a note text
    /// (pure; tests and renders).
    public static func panelInfo(_ text: String, today: String) -> P2PanelInfo {
        var info = P2PanelInfo()
        let p = QVTasks.progress(text, today: today)
        info.progress = p
        let late = Set(p.lateLines)
        let (cs, threads) = QVComments.parse(text)
        var inComment = Set<Int>()
        for c in cs { for l in c.line...max(c.line, c.endLine) { inComment.insert(l) } }
        info.tasks = PanelText.tasks(text, today: today, skip: inComment).map { t in
            var t = t
            if late.contains(t.line) { t.late = true }
            return t
        }
        info.comments = cs.filter { !$0.malformed }
        info.threads = threads
        var lines: [Int: Int] = [:]
        for (i, t) in info.tasks.enumerated() { lines[t.line] = i }
        info.segments = PanelText.segments(text, taskLines: lines, drop: PanelText.commentLines(text, info.comments))
        return info
    }

    public func comment(_ id: String) -> QVComment? { panelInfo.comments.first { $0.id == id } }
    public func thread(of id: String) -> QVCommentThread? { panelInfo.threads.first { $0.root == id || $0.replies.contains(id) } }

    /// `x` / `Enter` on a "daqui vai para" row: move the issue there
    /// (checked against the flow policy like any status change).
    func panelFlowGo() {
        guard case let .flow(id)? = panelCurrentRow, let r = panelRow else { return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        flowStatusChange(r, to: id)
    }

    /// A click on a "daqui vai para" row.
    public func panelFlowClicked(_ id: String) {
        panelRowClicked(.flow(id))
        panelFlowGo()
    }

    /// `x` on a panel task row: the task's click cycle.
    func panelTaskCycle() {
        guard case let .task(i)? = panelCurrentRow else { return }
        runPanelTask(i, .cycle)
    }

    /// `X` on a panel task row: cancel, or reopen a cancelled one (§9.2).
    func panelTaskCancel() {
        guard case let .task(i)? = panelCurrentRow, panelInfo.tasks.indices.contains(i) else { return }
        let t = panelInfo.tasks[i]
        runPanelTask(i, .set(symbol: t.category == "canceled" ? " " : "-", modifier: nil))
    }

    public func runPanelTask(_ i: Int, _ change: TaskStatusChange) {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        guard let path = panelPath, panelInfo.tasks.indices.contains(i),
              let addr = OpsLive.taskAddress(panelText, markerOffset: panelInfo.tasks[i].offset) else { return }
        let req = change.op("task", addr, board: false)
        Task { await runTaskOp(path, req, toast: L("projects2.flow.task_changed")) }
    }

    // MARK: comments (§10, §11)

    /// `C`: the panel opens focused in the composer.
    func commentNew() {
        guard selectedRow != nil || panelRow != nil else { return }
        if !panelOpen { openPanel() }
        panelFocused = true
        replyTo = nil
        openComposer()
    }

    /// `r` on a comment row: reply to its thread.
    func commentReply() {
        guard case let .comment(id)? = panelCurrentRow else { return }
        replyTo = thread(of: id)?.root ?? id
        openComposer()
    }

    func openComposer() {
        guard canWrite || backend.canComment else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        composerOpen = true
        composerText = panelPath.flatMap { drafts[$0] } ?? composerText
        composerFocused = true
        mode = .composer
    }

    /// `Esc` in the composer: leave it, keeping the draft (per note).
    public func leaveComposer() {
        if let p = panelPath { drafts[p] = composerText }
        composerFocused = false
        if mode == .composer { mode = .normal }
        if composerText.isEmpty { composerOpen = false; replyTo = nil }
    }

    /// A click in the composer.
    public func focusComposer() {
        composerOpen = true
        composerFocused = true
        panelFocused = true
        mode = .composer
    }

    public func cancelReply() { replyTo = nil }

    /// `⌘⏎`: `comment.add` / `comment.reply` (the author comes from the
    /// session on bound books, from `comments.author` on local ones).
    public func sendComment() {
        let body = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let path = panelPath else { return }
        var args: [(String, JV)] = [("body", .str(GS(body)))]
        let op: String
        if let re = replyTo { op = "comment.reply"; args.append(("re", .str(GS(re)))) } else { op = "comment.add" }
        composerText = ""
        drafts[path] = nil
        replyTo = nil
        composerFocused = false
        composerOpen = false
        if mode == .composer { mode = .normal }
        Task { await runCommentOp(path, op, args, toast: L("projects2.comment.sent")) }
    }

    /// `x` on a comment row: resolve or reopen its thread.
    func commentResolveToggle() {
        guard case let .comment(id)? = panelCurrentRow, let t = thread(of: id), let path = panelPath else { return }
        let op = t.resolved ? "comment.reopen" : "comment.resolve"
        Task { await runCommentOp(path, op, [("id", .str(GS(t.root)))], toast: L(t.resolved ? "projects2.comment.reopened" : "projects2.comment.resolved")) }
    }

    /// `Enter` on a folded thread: expand it (or fold it back).
    func commentExpand() {
        guard case let .comment(id)? = panelCurrentRow, let t = thread(of: id), t.resolved else { return }
        if expandedThreads.contains(t.root) { expandedThreads.remove(t.root) } else { expandedThreads.insert(t.root) }
    }

    public func toggleThread(_ root: String) {
        if expandedThreads.contains(root) { expandedThreads.remove(root) } else { expandedThreads.insert(root) }
    }

    public func toggleRawComments() { showRawComments.toggle() }

    public func resolveThread(_ root: String, reopen: Bool) {
        guard let path = panelPath else { return }
        Task { await runCommentOp(path, reopen ? "comment.reopen" : "comment.resolve", [("id", .str(GS(root)))],
                                  toast: L(reopen ? "projects2.comment.reopened" : "projects2.comment.resolved")) }
    }

    public func replyClicked(_ id: String) {
        panelFocused = true
        replyTo = thread(of: id)?.root ?? id
        openComposer()
    }

    func runCommentOp(_ path: String, _ op: String, _ args: [(String, JV)], toast: String) async {
        do {
            _ = try await backend.runNote(op, path: path, args: .obj(pairs: args.map { (GS($0.0), $0.1) }))
            let token = backend.undoToken()
            await reload()
            if panelPath == path { await loadPanelText(path) }
            onWrote?()
            onFlash?(toast, false, token)
        } catch {
            onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
        }
    }

    /// The raw callout text of the comments section ("ver no arquivo").
    public var rawComments: String {
        let lines = panelText.components(separatedBy: "\n")
        return panelInfo.comments.map { c in
            let a = max(0, c.line - 1), b = min(lines.count, c.endLine)
            return a < b ? lines[a..<b].joined(separator: "\n") : ""
        }.joined(separator: "\n\n")
    }
}

/// The comment author of a local book (SPEC-QUADRO-VIVO §10.2):
/// `comments.author` in apple.yaml when set, else the OS login name,
/// sanitised to the username grammar `[A-Za-z0-9._-]{1,64}`.
public enum QVLocalAuthor {
    nonisolated(unsafe) public static var configured = ""

    public static func name() -> String {
        let raw = configured.isEmpty ? NSUserName() : configured
        let ok = raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._-".unicodeScalars.contains($0) }
        let s = String(String.UnicodeScalarView(ok).prefix(64))
        return s.isEmpty ? "eu" : s
    }
}
