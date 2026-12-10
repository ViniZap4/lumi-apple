import Foundation

// The projects v2 planners (P2Write: issue.create / issue.set / issue.move)
// behind the generic multi-note runner: on a projects.model 2 ctx,
// `Ops.runMulti` routes these ops here (Go dispatches on ctx.model2()), so
// the lumi-ops/1 vectors of model-2 books (ops/vectors/quadro-issues.json)
// run against the same planners the Mac uses for local books.

extension Ops {
    /// The model-2 planner of `name`, when ctx is a projects.model 2 book.
    static func p2Planner(_ name: String, _ ctx: OpCtx) -> MultiPlanner? {
        guard let cfg = ctx.p2, cfg.isModel2, P2Local.ops.contains(name) else { return nil }
        return { input, raw, ctx in try planP2(name, cfg, input, raw, ctx) }
    }

    static func planP2(_ name: String, _ cfg: P2Config, _ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        var notes: [P2NoteIn] = []
        for p in input.notes.keys.sorted(by: <) where GoStr.hasSuffix(p, ".md") {
            let n = input.notes[p]!
            notes.append(P2NoteIn(path: p.str, meta: noteMeta(n, noteCtx(ctx, p, n))))
        }
        let book = P2Book(notes: notes, paths: input.paths.map(\.str), config: cfg, today: ctx.todayDate.str)
        let pctx = P2Context(today: ctx.todayDate.str, now: ctx.now.str, tz: ctx.tz.str, flowPolicy: ctx.flowPolicy.str, trail: ctx.trail)
        let plan = try book.plan(name, args: raw ?? .emptyObj(), ctx: pctx)
        var steps: [RawStep] = []
        for st in plan.steps {
            let patch = st.patch
            if st.create {
                let body = GS(st.body)
                if ctx.inline {
                    steps.append(RawStep(note: GS(st.path), create: true, edits: [OpEdit(0, 0, OpsEdits.apply(body, planMetaInline(body, patch)))]))
                } else {
                    steps.append(RawStep(note: GS(st.path), create: true, edits: [OpEdit(0, 0, body)], meta: patch))
                }
                continue
            }
            let n = input.notes[GS(st.path)]
            let text = n?.text ?? GS()
            if ctx.inline {
                steps.append(RawStep(note: GS(st.path), text: text, edits: planMetaInline(text, patch)))
            } else {
                steps.append(RawStep(note: GS(st.path), text: text, meta: patch, cur: n.flatMap { noteMeta($0, noteCtx(ctx, GS(st.path), $0)) }))
            }
        }
        return (steps, plan.result)
    }
}
