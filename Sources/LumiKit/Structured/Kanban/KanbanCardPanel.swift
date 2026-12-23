import Foundation

// The card panel (SPEC-QUADRO-VIVO §11, second shape: an item without its
// own note, docs/briefs/issue-model.md): the same panel as a note issue,
// with the same power as a project board's — header (kind icon, the lane
// as the status pill, title, progress), the properties as compact chips
// (`Enter` edits one in place), "Daqui vai para" (the lane's flow targets,
// `lumi-flow`), the card's description as the live editor, then "Notas de
// apoio", the actions ("Promover a nota" with a preview) and the card's
// activity. `j`/`k` walk one list of rows, `x` / `Enter` act on the row
// under the cursor, `e` / `i` go into the description.

/// An inline ask of the card panel.
public enum CardPanelAsk: Equatable, Sendable {
    /// "Promover a nota": the preview, confirmed with `y` / `Enter`.
    case promote
    /// "Vincular nota": the picker over the book's notes.
    case link
    /// "Nova nota de apoio": its title.
    case create
    /// A property edited in place (`due`, `time`, `remind`, `recurrence`,
    /// `priority`, `labels`, `assignee`, `est`).
    case field(String)
}

/// A row of the card panel's one list.
public enum CardPanelRow: Equatable, Sendable {
    /// A property chip by key (`status`, `due`, …).
    case field(String)
    /// A target of "Daqui vai para" (a lane title).
    case flow(String)
    /// The description: the live editor (`Enter` / `e` / `i` go in).
    case body
    /// A task of the rendered description (boards that move cards but do
    /// not edit text).
    case task(Int)
    /// A supporting note by its link target (as written in the card).
    case note(String)
    /// `link` | `create` | `promote`
    case action(String)

    public var kind: String {
        switch self {
        case .field: return "field"
        case .flow: return "flow"
        case .body: return "body"
        case .task: return "task"
        case .note: return "note"
        case .action: return "action"
        }
    }
}

/// The host creates a supporting note for a card: a title, beside the board.
public struct LinkedNoteRequest: Sendable {
    public var boardText: String
    public var title: String
    public init(boardText: String, title: String) {
        self.boardText = boardText
        self.title = title
    }
}

@MainActor
public enum CardPanelHooks {
    /// Create a note titled `title` next to the board whose text is
    /// `boardText`; the completion gets its book path (nil: not created).
    public static var onCreateLinkedNote: ((LinkedNoteRequest, @escaping @MainActor (String?) -> Void) -> Void)?
}

extension KanbanBoardModel {
    /// The card's text below its first line, as the panel draws it.
    public static func panelText(_ vm: CardVM) -> String { cardTasksText(vm.card) }

    /// The tasks of a card (display text without date tokens, chips, depth).
    public func panelTasks(_ vm: CardVM) -> [P2PanelTask] {
        let text = Self.panelText(vm)
        return PanelText.tasks(text, today: todayProvider(), statuses: OpsLive.activeStatuses)
    }

    /// The body segments of a card: its continuation prose and task rows.
    public func panelSegments(_ vm: CardVM, tasks: [P2PanelTask]) -> [PanelBodySegment] {
        var lines: [Int: Int] = [:]
        for (i, t) in tasks.enumerated() { lines[t.line] = i }
        return PanelText.segments(Self.panelText(vm), taskLines: lines)
    }

    /// The notes a card links (title line included), in order.
    public func supportNotes(_ vm: CardVM) -> [String] { PanelText.links(vm.card.text) }

    /// The note a card is only a link to (`[[nota]]`, `![[nota]]`,
    /// `[t](nota.md)`; LUMI-235): its target as written, else nil.
    public func linkedNote(_ vm: CardVM) -> String? { Self.soleLink(vm.card.text) }

    /// The target when the whole (trimmed) text is one note link or embed.
    public nonisolated static func soleLink(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains("\n") else { return nil }
        let wiki = #"^!?\[\[([^\]|#^]+)(?:[#^][^\]|]*)?(?:\|[^\]]*)?\]\]$"#
        if let r = t.range(of: wiki, options: .regularExpression), r == t.startIndex..<t.endIndex,
           let m = try? NSRegularExpression(pattern: wiki).firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let g = Range(m.range(at: 1), in: t) {
            return String(t[g]).trimmingCharacters(in: .whitespaces)
        }
        let md = #"^!?\[[^\]]*\]\(<?([^)>#]+\.md)(?:#[^)>]*)?>?\)$"#
        if let m = try? NSRegularExpression(pattern: md).firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let g = Range(m.range(at: 1), in: t) {
            let raw = String(t[g])
            return raw.removingPercentEncoding ?? raw
        }
        return nil
    }

    /// A supporting note's book path, when it resolves.
    public func supportPath(_ target: String) -> String? { PanelText.resolve(target, paths: notes.map(\.path)) }

    /// Every property of a card, the lane first (SPEC-QUADRO-VIVO §11):
    /// key, localized label, display value ("" = empty).
    public func cardAllFields(_ vm: CardVM) -> [P2PanelField] {
        let m = vm.meta
        let d = dates(vm)
        let today = todayProvider()
        let lane = lanes.indices.contains(vm.card.lane) ? lanes[vm.card.lane].lane.title : ""
        func f(_ k: String, _ v: String?) -> P2PanelField { P2PanelField(key: k, value: v ?? "", primary: !(v ?? "").isEmpty) }
        var out = [P2PanelField(key: "status", value: lane, primary: true)]
        out.append(f("due", m.due.map { KanbanCardMeta.dueLabel($0, today: today) }))
        out.append(f("time", m.time))
        let r = d.remind.str
        out.append(f("remind", r.isEmpty ? nil : KanbanCardMeta.dueLabel(String(r.prefix(10)), today: today) + (r.count > 11 ? " " + r.dropFirst(11) : "")))
        out.append(f("recurrence", d.recurrence.str.isEmpty ? nil : CardFieldInput.ruleLabel(d.recurrence.str)))
        out.append(f("priority", m.priority?.uppercased()))
        out.append(f("assignee", m.assignees.isEmpty ? nil : m.assignees.map { "@" + $0 }.joined(separator: " ")))
        out.append(f("labels", m.tags.isEmpty ? nil : m.tags.map { "#" + $0 }.joined(separator: " ")))
        out.append(f("est", m.estimate.map { KanbanCardMeta.estimateLabel($0) }))
        return out
    }

    /// The chips on screen: the lane and every property with a value; the
    /// empty ones too while "+N" is open (`z a`).
    public func cardFields(_ vm: CardVM) -> [P2PanelField] {
        let all = cardAllFields(vm)
        return detailPropsExpanded ? all : all.filter(\.primary)
    }

    /// How many empty properties fold behind "+N".
    public func cardHiddenFields(_ vm: CardVM) -> Int {
        detailPropsExpanded ? 0 : cardAllFields(vm).filter { !$0.primary }.count
    }

    /// "Daqui vai para" of the card's lane: the `lumi-flow` transitions
    /// (§2.2), else the lanes beside it (next forward, previous back).
    public func cardFlowTargets(_ vm: CardVM) -> (forward: [String], branch: [String], ret: [String], start: Bool)? {
        guard lanes.indices.contains(vm.card.lane) else { return nil }
        let title = lanes[vm.card.lane].lane.title
        if flow != nil {
            guard let t = QVFlow.transitions(flowStages).0[title] else { return nil }
            let start = QVFlow.step(of: title, in: flowStages) == QVFlow.columns(flowStages).indices.first
            return (t.forward, t.branch, t.ret, start)
        }
        let li = vm.card.lane
        let fwd = lanes.indices.contains(li + 1) ? [lanes[li + 1].lane.title] : []
        let back = li > 0 ? [lanes[li - 1].lane.title] : []
        return (fwd, [], back, li == 0)
    }

    /// A "Daqui vai para" row: the card moves to that lane (on top), a
    /// return pulses its arrow; the panel stays on the card.
    public func moveCardToStage(_ vm: CardVM, _ title: String) {
        guard canMoveCards else { flash(readOnlyNotice); return }
        guard let to = laneIndex(title), to != vm.card.lane else { return }
        let from = lanes.indices.contains(vm.card.lane) ? lanes[vm.card.lane].lane.title : ""
        let isReturn = cardFlowTargets(vm)?.ret.contains(title) == true
        let keep = detailKey == vm.id
        moveCard(key: vm.id, toLane: to, toIndex: 0)
        if flow != nil, isReturn {
            flash(L("board.flow.returned", title))
            flowPulse = P2ReturnPulse(from: from, to: title, seq: (flowPulse?.seq ?? 0) + 1)
        }
        if keep, let k = focusKey { detailKey = k }
    }

    /// The panel's rows in order: properties → "Daqui vai para" → the
    /// description (the editor; tasks as rows where only cards move) →
    /// supporting notes → actions.
    public func panelRows(_ vm: CardVM) -> [CardPanelRow] {
        var out: [CardPanelRow] = cardFields(vm).map { .field($0.key) }
        if canMoveCards, let t = cardFlowTargets(vm) { out += (t.forward + t.branch + t.ret).map { .flow($0) } }
        // a link-only card: its note is the body's row (Enter / o open it, LUMI-235)
        let linked = linkedNote(vm)
        if let t = linked, !supportNotes(vm).contains(t) { out.append(.note(t)) }
        if linked == nil {
            if isEditable { out.append(.body) } else if canMoveCards { out += panelTasks(vm).indices.map { .task($0) } }
        }
        out += supportNotes(vm).map { .note($0) }
        if isEditable { out += ["link", "create", "promote"].map { .action($0) } }
        return out
    }

    public var detailCurrentRow: CardPanelRow? {
        guard detailFocused, let vm = detailCard else { return nil }
        let rows = panelRows(vm)
        return rows.indices.contains(detailRow) ? rows[detailRow] : nil
    }

    /// A click on a row: the cursor rests there and the panel has the keys.
    public func panelRowClicked(_ row: CardPanelRow) {
        guard let vm = detailCard, let i = panelRows(vm).firstIndex(of: row) else { return }
        detailFocused = true
        detailRow = i
    }

    /// A task the description drew steps, when its line is still in the card.
    public func setCardTask(_ vm: CardVM, drawn task: DrawnTask, _ change: TaskStatusChange) {
        guard let c = findByKey(Kanban.parse(doc.read()), vm.id) else { return }
        // as the panel draws it: the card's own indent left out
        let body = KanbanCardMeta.parse(c.text).body
        guard let at = MarkdownTasks.offset(of: task, in: body) else { flash(L("editor.task_moved")); return }
        // the op counts the card's task lines, drawn or not
        let line = (body as NSString).substring(to: at).utf16.filter { $0 == 10 }.count
        guard let n = Ops.scanMarkdown(GS(body)).filter(Ops.isTask).firstIndex(where: { $0.idx == line }) else {
            flash(L("editor.task_moved"))
            return
        }
        setCardTask(vm, n, change)
    }

    /// The n-th task of the card steps (`card.task.setStatus`, one undo).
    public func setCardTask(_ vm: CardVM, _ n: Int, _ change: TaskStatusChange) {
        guard canMoveCards else { flash(readOnlyNotice); return }
        let text = doc.read()
        guard let c = findByKey(Kanban.parse(text), vm.id), let addr = OpsLive.cardAddress(text, lane: c.lane, index: c.index),
              change != .toggle else { return }
        let args = change.statusArgs ?? .emptyObj()
        args.set("card", addr)
        args.set("n", .int(n))
        let keep = detailKey == vm.id
        do {
            _ = try applyOps([OpRequest("card.task.setStatus", args)])
        } catch let e as OpError {
            flash(e.localizedMessage)
        } catch {}
        focusAfter(c.lane, c.index)
        if keep, let k = focusKey { detailKey = k }
    }

    /// Append a link to `path` on its own line of the card (once).
    @discardableResult
    public func linkNote(_ vm: CardVM, path: String) -> Bool {
        let link = PanelText.wikilink(path)
        guard !supportNotes(vm).contains(where: { supportPath($0) == path }) else {
            flash(L("board.cardpanel.already_linked"))
            return false
        }
        let body = vm.meta.body
        let next = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? link : body + "\n" + link
        return setBody(vm, next)
    }

    /// "Nova nota de apoio": the host creates the note, then it is linked.
    public func createLinkedNote(_ vm: CardVM, title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        guard isEditable else { flash(readOnlyNotice); return }
        guard let hook = CardPanelHooks.onCreateLinkedNote else { flash(L("board.cardpanel.create_unavailable")); return }
        let key = vm.id
        hook(LinkedNoteRequest(boardText: doc.read(), title: t)) { [weak self] path in
            guard let self, let path else { return }
            if !self.notes.contains(where: { $0.path == path }) { self.notes.append(CanvasNoteRef(path: path, title: t)) }
            guard let cur = self.lanes.flatMap(\.cards).first(where: { $0.id == key }) ?? self.detailCard else { return }
            self.linkNote(cur, path: path)
        }
    }

    /// Keys while the card panel has the focus. True = consumed.
    func cardPanelKey(_ e: StructuredKey) -> Bool {
        guard let vm = detailCard, !e.ctrl, !e.meta else { return false }
        // the move picker (`Enter` on the lane chip) owns its keys
        if pickerKey != nil { return pickerHandle(e) }
        if let ask = detailAsk {
            switch ask {
            case .promote:
                detailAsk = nil
                if e.key == "y" || e.key == "Y" || e.key == "Enter" { requestPromote(vm) }
                return true
            case .field("priority"):
                // 1 / 2 / 3 set it, 0 or Backspace clears; any other key leaves
                detailAsk = nil
                switch e.key {
                case "1", "2", "3": setMeta(vm, KanbanMetaChange(priority: .some("p" + e.key)))
                case "0", "Backspace", "-": setMeta(vm, KanbanMetaChange(priority: .some(nil)))
                default: break
                }
                return true
            default:
                // the picker / title / field editors own their keys
                return false
            }
        }
        if detailChord == "z" {
            detailChord = nil
            if e.key == "a" { toggleCardProps(); return true }
        }
        let rows = panelRows(vm)
        let cur = rows.indices.contains(detailRow) ? rows[detailRow] : nil
        switch e.key {
        case "j", "ArrowDown": detailRow = min(max(0, rows.count - 1), detailRow + 1)
        case "k", "ArrowUp": detailRow = max(0, detailRow - 1)
        case "g": detailRow = 0
        case "G": detailRow = max(0, rows.count - 1)
        case "J": detailRow = rows.firstIndex(of: .body) ?? rows.firstIndex { $0.kind != "field" } ?? detailRow
        case "K": detailRow = 0
        case "z": detailChord = "z"
        case "Tab": detailFocused = false
        case "q": closeDetail()
        case "e": editCardBody()
        case "i": editCardBody(mode: cur == .body ? .insert : .normal)
        case "a" where cur == .body: editCardBody(mode: .append)
        case "x", "Enter", "o":
            switch cur {
            case let .field(key)?:
                if e.key == "o" { return true }
                if e.key == "x" { toggleDone(vm); return true }
                editCardField(vm, key)
            case let .flow(title)?:
                if e.key == "o" { return true }
                moveCardToStage(vm, title)
            case .body?:
                if e.key == "x" { return true }
                editCardBody()
            case let .task(i)?:
                if e.key == "o" { return true }
                setCardTask(vm, i, .cycle)
            case let .note(target)?:
                if let p = supportPath(target) { onOpenNote?(p, e.key == "o") } else { flash(L("board.cardpanel.note_missing", target)) }
            case let .action(a)?:
                runPanelAction(vm, a)
            case nil:
                return false
            }
        case "X":
            if case let .task(i)? = cur {
                let t = panelTasks(vm)
                setCardTask(vm, i, .set(symbol: t.indices.contains(i) && t[i].category == "canceled" ? " " : "-", modifier: nil))
            }
        case "p": runPanelAction(vm, "promote")
        default: return false
        }
        return true
    }

    /// `e` / `i` / `Enter` on the body / a double-click: Reading gives
    /// way to the description's editor and the keyboard goes in
    /// (PANELREAD): the caret at `caret` (UTF-16 in the editor's text),
    /// else where it was last, else on the end of the first paragraph.
    public func editCardBody(caret: Int? = nil, mode: PanelEntryMode = .normal) {
        guard isEditable else { flash(readOnlyNotice); return }
        guard let vm = detailCard, linkedNote(vm) == nil || detailLinkedLive else { return }
        detailFocused = true
        if let i = panelRows(vm).firstIndex(of: .body) { detailRow = i }
        if let caret {
            detailCaretRequest = PanelCaretRequest(offset: caret, exact: true, mode: mode)
        } else if detailBodyMode == .reading {
            if let c = detailCaret {
                detailCaretRequest = PanelCaretRequest(offset: c, exact: true, mode: mode)
            } else if linkedNote(vm) == nil {
                detailCaretRequest = PanelCaretRequest(offset: PanelReading.landing(vm.meta.body, title: vm.meta.title), exact: false, mode: mode)
            } else {
                detailCaretRequest = PanelCaretRequest(offset: detailLinkedLanding, exact: false, mode: mode)
            }
        } else {
            detailCaretRequest = PanelCaretRequest(offset: nil, exact: true, mode: mode)
        }
        detailBodyMode = .editing
        detailEditing = true
        detailEditRequest += 1
    }

    /// The description's editor took the keyboard (a click in it).
    public func cardBodyFocused() {
        if let vm = detailCard, let i = panelRows(vm).firstIndex(of: .body) { detailRow = i }
        detailBodyMode = .editing
        detailEditing = true
        detailCaretRequest = nil
    }

    /// The editor reports its caret: the next `i` puts it back there.
    public func cardBodyCaret(_ offset: Int) { detailCaret = max(0, offset) }

    /// A double-click in the rendered description (`text` is what Reading
    /// parsed, `cut` what it left off the editor's text).
    public func cardBodyDoubleClicked(_ spot: PanelClickSpot, text: String, cut: Int) {
        editCardBody(caret: PanelReading.offset(of: spot, in: text) + cut)
    }

    /// `Esc` in the editor's normal mode: Reading again, the keyboard is
    /// back on the rows (the body row).
    /// The description editor lets go: one `card.edit` when its text
    /// differs from the card's (a no-op otherwise).
    @discardableResult
    public func commitCardBody(_ vm: CardVM, _ body: String) -> Bool {
        guard isEditable, body != vm.meta.body else { return false }
        return setBody(vm, body)
    }

    /// The editor's `Esc` / `Ctrl-w` move: commit, then Reading.
    public func cardBodyLeave(_ vm: CardVM, _ body: String) {
        commitCardBody(vm, body)
        leaveCardBody()
    }

    /// The editor lost the keyboard. After a leave (Reading already) the
    /// unmount's blur writes nothing: one `Esc` is one `card.edit`; a
    /// click elsewhere while editing commits.
    public func cardBodyBlurred(_ vm: CardVM, _ body: String) {
        if detailBodyMode == .editing { commitCardBody(vm, body) }
        detailEditing = false
    }

    public func leaveCardBody() {
        detailEditing = false
        detailBodyMode = .reading
        detailCaretRequest = nil
        detailFocused = detailKey != nil
        if let vm = detailCard, let i = panelRows(vm).firstIndex(of: .body) { detailRow = i }
    }

    /// `Enter` / a click on a property chip: edit it in place (the lane
    /// opens the move picker).
    public func editCardField(_ vm: CardVM, _ key: String) {
        if let i = panelRows(vm).firstIndex(of: .field(key)) { detailRow = i }
        detailFocused = true
        if key == "status" {
            guard canMoveCards else { flash(readOnlyNotice); return }
            openPicker()
            return
        }
        guard isEditable else { flash(readOnlyNotice); return }
        detailAsk = .field(key)
    }

    /// `z a` / "+N": show or fold the card's empty properties.
    public func toggleCardProps() {
        let vm = detailCard
        let cur = detailCurrentRow
        detailPropsExpanded.toggle()
        if let vm, let cur, let i = panelRows(vm).firstIndex(of: cur) { detailRow = i }
    }

    public func runPanelAction(_ vm: CardVM, _ a: String) {
        guard isEditable else { flash(readOnlyNotice); return }
        switch a {
        case "link": detailAsk = .link
        case "create": detailAsk = .create
        case "promote": detailAsk = .promote
        default: break
        }
        if let i = panelRows(vm).firstIndex(of: .action(a)) { detailRow = i }
    }
}
