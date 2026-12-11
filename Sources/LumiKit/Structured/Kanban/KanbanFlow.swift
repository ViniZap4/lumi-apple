import Foundation

// Note boards with `lumi-flow` (SPEC-QUADRO-VIVO §2.2, §4): H/L follow
// the transitions between lanes (the reopen fallback without a trail),
// the policy (free toasts, confirm asks inline, block refuses), and a
// return pulses its arrow once. The file order of the lanes never changes.

extension KanbanBoardModel {
    /// The lane index of a stage id (lane title).
    func laneIndex(_ title: String) -> Int? { board.lanes.firstIndex { $0.title == title } }

    /// The drawn arrows of the flow (branch inside a step, returns).
    public var flowArrows: [QVFlowArrow] { flow == nil ? [] : QVFlow.arrows(flowStages) }

    /// A stage's tone: `lumi-flow.tones`, else the category default.
    public func flowTone(_ title: String) -> String {
        if let t = flow?.tones[title], KindStyle.validTone(t) { return t }
        return flowStages.first { $0.id == title }.map { $0.category == P2Category.done ? "success" : "muted" } ?? "muted"
    }

    func flowMove(_ vm: CardVM, key: String) {
        guard canMoveCards else { flash(readOnlyNotice); return }
        guard let li = board.lanes.firstIndex(where: { l in l.cards.contains { $0.start == vm.card.start } }) else { return }
        let from = board.lanes[li].title
        let policy = flow?.policy.isEmpty == false ? flow!.policy : QVFlowPolicy.free
        let out = QVFlow.resolve(flowStages, policy: policy, status: from, key: key, trail: nil)
        switch out.action {
        case "move", "confirm":
            guard let to = laneIndex(out.to) else { return }
            if out.action == "confirm" {
                flowConfirm = (vm.id, to)
                flash(L("projects2.flow.confirm", from, out.to) + " y/n")
                return
            }
            moveCard(key: vm.id, toLane: to, toIndex: 0)
            if out.warn == true {
                flash(out.fallback || out.isReturn == true ? L("board.flow.reopened", from, out.to) : L("projects2.flow.off_moved", from, out.to))
            } else if out.isReturn == true {
                flash(L("board.flow.returned", out.to))
                flowPulse = P2ReturnPulse(from: from, to: out.to, seq: (flowPulse?.seq ?? 0) + 1)
            }
        case "refuse": flash(L("projects2.flow.blocked", from, out.to))
        case "pick":
            flash(L("board.flow.pick", out.targets.joined(separator: " · ")))
        default:
            flash(out.reason == "start" ? L("projects2.flow.start") : L("projects2.flow.no_next"))
        }
    }
}

// MARK: - Card tasks, the move picker, the panel (SPEC-QUADRO-VIVO §6, §12)

/// One row of the note board's move picker (`m`): in-flow targets first.
public struct KanbanPickRow: Equatable, Sendable {
    public var lane: Int
    public var title: String
    public var inFlow: Bool
}

extension KanbanBoardModel {
    /// The task lines inside a card (its first line is the card itself).
    public static func cardTasksText(_ card: KanbanCard) -> String {
        guard let nl = card.text.firstIndex(of: "\n") else { return "" }
        return String(card.text[card.text.index(after: nl)...])
    }

    /// Progress of the task lines inside a card; nil without any.
    public func cardProgress(_ vm: CardVM) -> QVProgress? {
        if let hit = progressCache[vm.card.text] { return hit.counts.total > 0 ? hit : nil }
        let p = QVTasks.progress(Self.cardTasksText(vm.card), today: todayProvider())
        progressCache[vm.card.text] = p
        return p.counts.total > 0 ? p : nil
    }

    /// `x` / `gt` (E16): the card's next task advances one step; a card
    /// with no task keeps concluir / reabrir.
    func cardAdvance(_ vm: CardVM, cancel: Bool = false) {
        guard canMoveCards else { flash(readOnlyNotice); return }
        guard let p = cardProgress(vm) else {
            if cancel { flash(L("projects2.flow.no_next")) } else { toggle(vm) }
            return
        }
        guard let next = p.next else { flash(L("projects2.flow.all_done")); return }
        // the n-th task line inside the card (0-based)
        let lines = Self.cardTasksText(vm.card).components(separatedBy: "\n")
        let n = lines.prefix(next.line).filter { Self.isTaskLine($0) }.count
        let text = doc.read()
        let b = Kanban.parse(text)
        guard let c = findByKey(b, vm.id), let addr = OpsLive.cardAddress(text, lane: c.lane, index: c.index) else { return }
        let args = JV.obj(["card": addr, "n": .int(n)])
        if cancel { args.set("symbol", .str("-")) } else { args.set("cycle", .bool(true)) }
        do {
            let r = try applyOps([OpRequest("card.task.setStatus", args)])
            if r.changed { flash(cancel ? L("projects2.flow.task_canceled") : L("projects2.flow.task_advanced")) }
        } catch let e as OpError {
            flash(e.localizedMessage)
        } catch {}
    }

    static func isTaskLine(_ l: String) -> Bool {
        let t = l.drop { $0 == " " || $0 == "\t" }
        guard let f = t.first, "-*+".contains(f) else { return false }
        let r = t.dropFirst()
        return r.hasPrefix(" [") && r.dropFirst(2).dropFirst().hasPrefix("]") || r.hasPrefix(" [") && r.dropFirst(3).hasPrefix("!]")
    }

    /// `m`: lanes to move the focused card to; with a flow, the in-flow
    /// targets first, tagged.
    func openPicker() {
        guard let vm = focusedCard else { return }
        guard canMoveCards else { flash(readOnlyNotice); return }
        let here = cur.lane
        var rows: [KanbanPickRow] = []
        if flow != nil, board.lanes.indices.contains(here) {
            let t = QVFlow.transitions(flowStages).0[board.lanes[here].title]
            let ins = (t?.forward ?? []) + (t?.branch ?? []) + (t?.ret ?? [])
            for id in ins { if let li = laneIndex(id), li != here, !rows.contains(where: { $0.lane == li }) { rows.append(.init(lane: li, title: id, inFlow: true)) } }
        }
        for (li, l) in board.lanes.enumerated() where li != here && !rows.contains(where: { $0.lane == li }) {
            rows.append(.init(lane: li, title: l.title, inFlow: flow == nil))
        }
        pickerKey = vm.id
        pickerRows = rows
        pickerIndex = 0
    }

    /// Keys while the picker is open; true when consumed.
    func pickerHandle(_ e: StructuredKey) -> Bool {
        guard let key = pickerKey else { return false }
        switch e.key {
        case "j", "ArrowDown": pickerIndex = min(pickerRows.count - 1, pickerIndex + 1)
        case "k", "ArrowUp": pickerIndex = max(0, pickerIndex - 1)
        case "Escape", "q": closePicker()
        case "d":
            // `m d` keeps opening the card's issue (project boards)
            closePicker()
            if project != nil, let vm = focusedCard { cardClicked(vm) }
        case "Enter": pickLane(key, pickerIndex)
        default:
            if let d = Int(e.key), (1...9).contains(d) { pickLane(key, d - 1) }
        }
        return true
    }

    public func pickLane(_ key: String, _ i: Int) {
        guard pickerRows.indices.contains(i) else { closePicker(); return }
        let r = pickerRows[i]
        closePicker()
        let from = lanes.indices.contains(cur.lane) ? lanes[cur.lane].lane.title : ""
        if flow != nil, !r.inFlow {
            let policy = flow?.policy ?? ""
            if policy == QVFlowPolicy.block { flash(L("projects2.flow.blocked", from, r.title)); return }
            if policy == QVFlowPolicy.confirm { flowConfirm = (key, r.lane); flash(L("projects2.flow.confirm", from, r.title) + " y/n"); return }
            moveCard(key: key, toLane: r.lane, toIndex: 0)
            flash(L("projects2.flow.off_moved", from, r.title))
            return
        }
        moveCard(key: key, toLane: r.lane, toIndex: 0)
    }

    public func closePicker() {
        pickerKey = nil
        pickerRows = []
    }

    /// `Tab`: the floating panel (the linked issue's, else the card detail).
    func togglePanel() {
        if issuePanelKey != nil { closeIssuePanel(); return }
        if detailKey != nil { detailFocused.toggle(); return }
        guard let vm = focusedCard else { return }
        if vm.issue != nil, project != nil { openIssuePanel(vm) } else if isEditable || linkedNote(vm) != nil { openDetail(vm) }
    }

    /// `C`: comments live in the issue note; a linked card opens its panel.
    func commentOnCard() {
        guard let vm = focusedCard else { return }
        if vm.issue != nil, project != nil {
            openIssuePanel(vm)
        } else {
            flash(L("board.flow.comment_issue_only"))
        }
    }
}
