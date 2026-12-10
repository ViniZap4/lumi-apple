import Foundation

// Quadro vivo glue in the existing planners (docs/SPEC-QUADRO-VIVO.md
// §4.1, §5, §8.3): the status write of an issue carries its `trail` and
// obeys flow_policy block; task gestures on a `lumi: issue` note (or a
// note board with lumi-flow.follow) carry the follow step in the same
// plan; card.task.setStatus sets the n-th task line inside a card.
// Port of lumi-spec go/ops/quadro_ops.go.

/// An issue status change (quadro_ops.go `statusWrite`): status,
/// closed_at, the trail (when issues.trail is on and the clock is known)
/// and the block policy ("" when the caller already decided it: follow
/// rules decide block themselves).
enum QVStatusWrite {
    static func apply(statuses: [P2Status], policy: String, trailOn: Bool, now: Date?, tz: TimeZone,
                      meta: JV?, pt: P2Patch, cur: String, to: P2Status, registry: P2Registry, today: String) throws {
        let from = registry.status(cur)?.id ?? cur
        if from != to.id, let e = QVFlow.moveCheck(statuses, policy: policy, from: from, to: to.id) { throw e }
        pt.str("status", to.id)
        if P2Category.isClosed(to.category) {
            if Ops.metaString(.obj(["v": pt.get("closed_at") ?? .null]), "v").isEmpty { pt.str("closed_at", today) }
        } else {
            pt.put("closed_at", nil)
        }
        if from == to.id || !trailOn { return }
        guard let now else { return }
        let t = QVTrail.record(statuses, trail: meta?["trail"], status: from, to: to.id, now: now, tz: tz)
        if !t.isNull { pt.put("trail", t) }
    }
}

extension OpCtx {
    /// ctx.now as an instant in the book zone (nil without a clock).
    var instant: Date? {
        if GoStr.trimSpace(now).isEmpty { return nil }
        return QVTime.parseInstant(now.str, tz: tz.str)
    }

    var bookZone: TimeZone { QVTime.zone(tz.str) }

    var trailOn: Bool { trail ?? p2?.trail ?? true }

    var followRule: QVFollowRule { follow ?? p2?.follow ?? .default }

    var flowPolicyOrBook: String { flowPolicy.isEmpty ? (p2?.flowPolicy ?? "") : flowPolicy.str }
}

extension Ops {
    /// The optional `follow` arg every task gesture accepts (default true).
    static func followArg(_ a: OpArgs) throws -> Bool { try a.optBool("follow") ?? true }

    /// Add the follow step to a task gesture's plan on a `lumi: issue` note
    /// of a projects.model 2 book (§8.3): the status meta patch (with
    /// closed_at and trail) in the same plan, and result.follow.
    static func issueFollow(_ text: GS, _ plan: Plan, _ ctx: OpCtx, _ on: Bool) throws {
        guard on, let cfg = ctx.p2, cfg.isModel2, !plan.edits.isEmpty else { return }
        let meta = currentMeta(text, ctx)
        if metaString(meta, "lumi") != "issue" { return }
        let (reg0, msg) = P2Registry.make(statuses: cfg.statuses, types: cfg.types)
        guard let reg = reg0 else { throw errf(errInvalidArgs, "ctx.issue_statuses: \(msg)") }
        let cur = metaString(meta, "status").str
        let id = reg.status(cur)?.id ?? cur
        let today = ctx.todayDate.str
        let before = QVTasks.progress(text, ctx.taskStatuses, today: today).0.counts
        let after = QVTasks.progress(OpsEdits.apply(text, mustNorm(text, plan.edits)), ctx.taskStatuses, today: today).0.counts
        let f = QVTasks.follow(reg.statuses, rule: ctx.followRule, policy: ctx.flowPolicyOrBook, status: id, before: before, after: after)
        if f.to.isEmpty { return }
        guard let st = reg.status(f.to) else { return }
        let pt = P2Patch(meta)
        try QVStatusWrite.apply(statuses: reg.statuses, policy: "", trailOn: ctx.trailOn, now: ctx.instant, tz: ctx.bookZone,
                                meta: meta, pt: pt, cur: cur, to: st, registry: reg, today: today)
        if let step = pt.step("") { withMeta(text, ctx, plan, step.patch) }
        if let res = plan.result, res.isObj {
            res.set("follow", .obj(pairs: [(GS("from"), .str(id)), (GS("to"), .str(f.to)), (GS("trigger"), .str(f.trigger))]))
        }
    }

    /// The indexes (into ls) of the task lines inside card c, its first
    /// line excluded, document order.
    static func cardTaskLines(_ ls: [MdLine], _ c: Card) -> [Int] {
        ls.indices.filter { ls[$0].start > c.start && ls[$0].start < c.end && isTask(ls[$0]) }
    }

    /// A card's own continuation tasks, counted.
    static func cardTaskCounts(_ b: Board, _ c: Card, _ ctx: OpCtx) -> QVTaskCounts {
        let next = lineAt(b.text, c.start).next
        if next >= c.end { return QVTaskCounts() }
        return QVTasks.progress(dedentCard(b.text.s(next, c.end)), ctx.taskStatuses, today: ctx.todayDate.str).0.counts
    }

    /// The card's continuation indent stripped so nested tasks read as list items.
    static func dedentCard(_ s: GS) -> GS {
        let lines = GoStr.split(s, "\n")
        let ind = commonIndent(lines)
        return GoStr.join(lines.map { GoStr.trimPrefix($0, ind) }, "\n")
    }

    /// A card gesture plus card.move when the board's lumi-flow.follow fires
    /// on the card's own tasks (§8.1): the card's lines are deleted and
    /// re-inserted, already edited, at the end of the target lane. `es` are
    /// the gesture's edits (inside the card).
    static func boardFollow(_ text: GS, _ b: Board, _ c: Card, _ es: [OpEdit], _ res: JV, _ ctx: OpCtx, _ on: Bool) -> [OpEdit] {
        if !on || es.isEmpty { return es }
        guard let f = boardFlowOf(text, b, ctx), let rule = f.rule else { return es }
        let (df, dt) = cardDeleteRange(b, c)
        for e in es where e.from < c.start || e.to > dt { return es } // a gesture outside the card's lines never moves it
        let (lanes, complete) = boardLanes(b)
        let after = OpsEdits.apply(text, mustNorm(text, es))
        let b2 = parseKanban(after)
        if c.lane >= b2.lanes.count || c.index >= b2.lanes[c.lane].cards.count { return es }
        let c2 = b2.lanes[c.lane].cards[c.index]
        let before = cardTaskCounts(b, c, ctx)
        let now = cardTaskCounts(b2, c2, ctx)
        let from = b.lanes[c.lane].title.str
        let fl = QVTasks.follow(f.stages(lanes: lanes, complete: complete), rule: rule, policy: f.policy, status: from, before: before, after: now)
        if fl.to.isEmpty { return es }
        guard let dest = b.lanes.first(where: { $0.title.str == fl.to }) else { return es }
        let idx = laneIndexAfter(b, dest, 1 << 30, c)
        let ins = cardInsertion(b, dest, idx, c)
        let body = movedBody(b2, c2, b2.lanes[c.lane], b2.lanes[dest.index], ctx)
        res.set("follow", .obj(pairs: [(GS("from"), .str(from)), (GS("to"), .str(fl.to)), (GS("trigger"), .str(fl.trigger))]))
        let out = [OpEdit(df, dt, ""), OpEdit(ins.at, ins.at, ins.before + body + ins.after)]
        res.set("card", cardAddrIn(OpsEdits.apply(text, mustNorm(text, out)), dest.title, dest.index, idx).jv)
        return out
    }

    /// card.task.setStatus {card, n, symbol? | cycle?, modifier?, follow?}:
    /// the n-th (0-based) task line inside a card, same rules as task.setStatus.
    static func planCardTaskSetStatus(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card", "n", "follow"] + StatusArgs.keys)
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let n = try a.optInt("n") ?? 0
        let sa = try StatusArgs(a)
        let on = try followArg(a)
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        let ls = scanMarkdown(text)
        let tasks = cardTaskLines(ls, c)
        if n < 0 || n >= tasks.count { throw staleBoard(b, ctx, "the card has \(tasks.count) task lines (n=\(n))") }
        let i = tasks[n]
        let (sym, mod) = try sa.target(ctx.statuses, ls[i].status)
        let plan = try planTaskStatusChange(text, ls, i, sym, mod, ctx)
        let res = plan.result.flatMap { $0.isObj ? $0 : nil } ?? .emptyObj()
        res.del("task")
        res.set("n", .int(n))
        if res["card"] == nil {
            res.set("card", cardAddrIn(OpsEdits.apply(text, mustNorm(text, plan.edits)), b.lanes[c.lane].title, c.lane, c.index).jv)
        }
        plan.edits = boardFollow(text, b, c, plan.edits, res, ctx, on)
        plan.result = res
        return plan
    }

    /// The follow step of a task gesture: the issue's status on a `lumi:
    /// issue` note, or the card move when the task line lies inside a card
    /// of a board with lumi-flow.follow.
    static func withTaskFollow(_ text: GS, _ ls: [MdLine], _ i: Int, _ ctx: OpCtx, _ on: Bool, _ plan: Plan) throws -> Plan {
        if ctx.kind == "board" || isKanbanText(text) {
            let b = parseKanban(text)
            for l in b.lanes {
                for c in l.cards where ls[i].start > c.start && ls[i].start < c.end {
                    let res = plan.result.flatMap { $0.isObj ? $0 : nil } ?? .emptyObj()
                    plan.edits = boardFollow(text, b, c, plan.edits, res, ctx, on)
                    plan.result = res
                    return plan
                }
            }
            return plan
        }
        try issueFollow(text, plan, ctx, on)
        return plan
    }

    /// The follow step of card.toggle / card.setStatus. A card's own
    /// checkbox is not one of its continuation tasks, so the board rule
    /// rarely fires here; the call keeps the arg's contract uniform.
    static func withCardFollow(_ text: GS, _ b: Board, _ c: Card, _ ctx: OpCtx, _ on: Bool, _ plan: Plan) -> Plan {
        guard let res = plan.result, res.isObj else { return plan }
        plan.edits = boardFollow(text, b, c, plan.edits, res, ctx, on)
        return plan
    }
}
