import Foundation

// run.go: the dispatcher.

extension Ops {
    typealias Planner = @Sendable (GS, JV?, OpCtx) throws -> Plan
    typealias MultiPlanner = @Sendable (MultiIn, JV?, OpCtx) throws -> ([RawStep], JV?)

    /// Single-note planners, by registry name.
    static let planners: [String: Planner] = [
        "note.read": planNoteRead,
        "note.outline": planNoteOutline,
        "note.append": planNoteAppend,
        "note.edit": planNoteEdit,
        "note.meta.set": planNoteMetaSet,
        "task.toggle": planTaskToggle,
        "task.add": planTaskAdd,
        "task.edit": planTaskEdit,
        "task.delete": planTaskDelete,
        "board.read": planBoardRead,
        "card.add": planCardAdd,
        "card.edit": planCardEdit,
        "card.toggle": planCardToggle,
        "card.move": planCardMove,
        "card.delete": planCardDelete,
        "card.archive": planCardArchive,
        "card.setMeta": planCardSetMeta,
        "lane.add": planLaneAdd,
        "lane.rename": planLaneRename,
        "lane.move": planLaneMove,
        "lane.delete": planLaneDelete,
        "lane.setWip": planLaneSetWip,
        "board.settings.set": planBoardSettingsSet,
        "sprint.status": planSprintStatus,
        "canvas.read": planCanvasRead,
        "canvas.node.add": planCanvasNodeAdd,
        "canvas.node.update": planCanvasNodeUpdate,
        "canvas.node.remove": planCanvasNodeRemove,
        "canvas.edge.add": planCanvasEdgeAdd,
        "canvas.edge.remove": planCanvasEdgeRemove,
        "canvas.group": planCanvasGroup,
        "canvas.layout": planCanvasLayout,
        "outline.add": planOutlineAdd,
        "outline.indent": { t, r, c in try planOutlineIndent(t, r, c, false) },
        "outline.outdent": { t, r, c in try planOutlineIndent(t, r, c, true) },
        "outline.move": planOutlineMove,
        // SPEC-DATES
        "date.set": planDateSet,
        // SPEC-TEMPLATES
        "template.insert": planTemplateInsert,
        // SPEC-PROJECTS
        "task.setStatus": planTaskSetStatus,
        "card.setStatus": planCardSetStatus,
        // SPEC-QUADRO-VIVO §6, §2.2, §14 (Quadro/QV*.swift)
        "task.progress": planTaskProgress,
        "card.task.setStatus": planCardTaskSetStatus,
        "board.flow.set": planBoardFlowSet,
        // SPEC-QUADRO-VIVO §10: comments (QVComments.swift)
        "comment.list": QVComments.planList,
        "comment.add": QVComments.planAdd,
        "comment.reply": QVComments.planReply,
        "comment.resolve": { t, r, c in try QVComments.planFold(t, r, c, true) },
        "comment.reopen": { t, r, c in try QVComments.planFold(t, r, c, false) },
        "comment.edit": QVComments.planEdit,
        "comment.delete": QVComments.planDelete,
        // SPEC-PROJECTS §3.4: issue links (1.12.0, OpsIssueLinks.swift)
        "issue.link.add": IssueLinks.planAdd,
        "issue.link.remove": IssueLinks.planRemove,
    ]

    /// Multi-note planners, by registry name.
    static let multiPlanners: [String: MultiPlanner] = [
        "note.create": planNoteCreate,
        "note.move": planNoteMoveAliased,
        "links.convert": planLinksConvert,
        "board.create": planBoardCreate,
        "canvas.create": planCanvasCreate,
        "card.promote": planCardPromote,
        "sprint.create": planSprintCreate,
        "sprint.plan": planSprintPlan,
        "sprint.close": planSprintClose,
        "project.create": planProjectCreate,
        "project.list": planProjectList,
        "project.status": planProjectStatus,
        // SPEC-DATES
        "agenda.read": planAgendaRead,
        "daily.open": planDailyOpen,
        // SPEC-TEMPLATES
        "template.list": planTemplateList,
        "task.promote": planTaskPromote,
        // SPEC-PROJECTS
        "milestone.create": planMilestoneCreate,
        "epic.create": planEpicCreate,
        "issue.create": planIssueCreate,
        "issue.set": planIssueSet,
        "issue.move": planIssueMove,
        "roadmap.read": planRoadmapRead,
        "issue.list": planIssueList,
    ]

    /// Every op this package plans, sorted.
    public static func plannerNames() -> (single: [String], multi: [String]) {
        (planners.keys.sorted(by: { GS($0) < GS($1) }), multiPlanners.keys.sorted(by: { GS($0) < GS($1) }))
    }

    public static func isMulti(_ name: String) -> Bool { multiPlanners[name] != nil }

    static func asOpError(_ e: Error) -> OpError {
        if let oe = e as? OpError { return oe }
        return OpError(code: "internal", message: "\(e)")
    }

    /// Plan a single-note op against `text`. Throws `OpError`; a failed
    /// plan has no edits.
    public static func run(_ name: String, _ text: GS, _ args: JV?, _ ctxIn: OpCtx) throws -> OpOutput {
        guard let p = planners[name] else { throw errf(errUnknownOp, "unknown op \"\(name)\"") }
        let ctx = ctxIn.copy()
        if ctx.frontmatter.isEmpty { ctx.frontmatter = frontmatterExternal }
        if ctx.frontmatter != frontmatterExternal && ctx.frontmatter != frontmatterInline {
            throw errf(errInvalidArgs, "ctx.frontmatter must be external or inline")
        }
        try checkLinkStyle(ctx)
        if ctx.inline { ctx.text = text }
        let plan: Plan
        do { plan = try p(text, args, ctx) } catch { throw asOpError(error) }
        let es: [OpEdit]
        do { es = try OpsEdits.normalize(text, plan.edits) } catch {
            throw OpError(code: "internal", message: "planner produced bad edits: \(error)")
        }
        var out = OpOutput(edits: OpsEdits.toWire(text, es), inverse: [], result: plan.result)
        out.inverse = OpsEdits.toWire(OpsEdits.apply(text, es), OpsEdits.inverse(text, es))
        if let m = plan.meta, !m.isEmpty {
            out.meta = m
            out.metaInverse = metaInverse(ctx.meta, m)
        }
        return out
    }

    /// Swift-String convenience for live clients.
    public static func run(_ name: String, text: String, args: JV?, ctx: OpCtx) throws -> OpOutput {
        try run(name, GS(text), args, ctx)
    }

    /// Plan a multi-note op.
    public static func runMulti(_ name: String, _ input: MultiIn, _ args: JV?, _ ctxIn: OpCtx) throws -> MultiOutput {
        guard let p = p2Planner(name, ctxIn) ?? multiPlanners[name] else { throw errf(errUnknownOp, "unknown op \"\(name)\"") }
        return try runMulti(input, args, ctxIn, p)
    }

    static func runMulti(_ input: MultiIn, _ args: JV?, _ ctxIn: OpCtx, _ p: (MultiIn, JV?, OpCtx) throws -> ([RawStep], JV?)) throws -> MultiOutput {
        let ctx = ctxIn.copy()
        if ctx.frontmatter.isEmpty { ctx.frontmatter = frontmatterExternal }
        try checkLinkStyle(ctx)
        let steps: [RawStep]
        let res: JV?
        do { (steps, res) = try p(input, args, ctx) } catch { throw asOpError(error) }
        var out = MultiOutput(steps: [], result: res)
        for s in steps {
            let es: [OpEdit]
            do { es = try OpsEdits.normalize(s.text, s.edits) } catch {
                throw OpError(code: "internal", message: "planner produced bad edits for \(s.note): \(error)")
            }
            var st = OpStep(note: s.note, create: s.create, moveTo: s.moveTo, kind: s.kind, edits: OpsEdits.toWire(s.text, es),
                            inverse: OpsEdits.toWire(OpsEdits.apply(s.text, es), OpsEdits.inverse(s.text, es)))
            if let m = s.meta, !m.isEmpty {
                st.meta = m
                if !s.create {
                    let cur = s.cur ?? input.notes[s.note]?.meta
                    st.metaInverse = metaInverse(cur, m)
                }
            }
            out.steps.append(st)
        }
        return out
    }
}
