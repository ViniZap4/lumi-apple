import Foundation

// issue.move (SPEC-PROJECTS §3.1, registry 1.6.0) — port of lumi-spec
// go/ops/issuemove.go: a card move on a project board that also sets the
// issue note's `status` to the destination lane's title, in one plan (one
// changeset, one undo). Within a board it is card.move; across boards
// (backlog ↔ sprint) it is sprint.plan's insert-before-delete with
// relinked card links. A card that links no issue moves like a plain card.

extension Ops {
    static func planIssueMove(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["issue", "card", "from", "board", "to_lane", "to_index"])
        let aIssue = GoStr.trimSpace(try a.str("issue")), aFrom = GoStr.trimSpace(try a.str("from"))
        let aBoard = GoStr.trimSpace(try a.str("board"))
        let cardRaw = a.raw("card").flatMap { $0.isNull ? nil : $0 }
        let aCard = try cardRaw.map { try CardAddr.decode($0, "card") }
        let toLane = try LaneRef.decode(a.raw("to_lane"), "to_lane", pointer: true)
        let toIndex = try a.optInt("to_index")
        if aIssue.isEmpty == (aCard == nil) { throw errf(errInvalidArgs, "pass issue or card (with from)") }
        if aCard != nil && aFrom.isEmpty { throw errf(errInvalidArgs, "card needs from (the board holding it)") }
        if let toIndex, toIndex < 0 { throw errf(errInvalidArgs, "to_index must be ≥ 0") }

        // the source: the issue's card, or the addressed card
        var ip: GS = "", anchor = aFrom
        if !aIssue.isEmpty {
            ip = aIssue
            if !GoStr.hasSuffix(ip, ".md") { ip += ".md" }
            _ = try note(input, ip)
            anchor = ip
        }
        var p: PmProject?
        var m: PmModel?
        let root = projectRoot(input, anchor)
        if !root.isEmpty {
            let pp = try loadProject(input, root, ctx)
            if !ip.isEmpty && !pp.issues.contains(ip) { pp.issues.append(ip) }
            p = pp
            m = buildModel(input, pp, ctx)
        } else if !ip.isEmpty {
            throw errf(errInvalidArgs, "\(ip) is not inside a project")
        }
        var issue: PmIssue?
        var src: GS = ""
        var sb: Board?
        var sc: Card?
        if !ip.isEmpty {
            issue = m?.byPath[ip]
            if let c = issue?.card { src = c.board; sb = c.b; sc = c.card }
        } else if let aCard {
            let (b, _, bctx) = try boardOf(input, aFrom, ctx)
            let c = try resolveCard(b, bctx, aCard)
            src = aFrom; sb = b; sc = c
            issue = m?.issueOfCard(aFrom, b, c)
        }

        // the destination board and lane
        var dest = src
        if !aBoard.isEmpty {
            dest = aBoard
            if input.notes[dest] == nil {
                if input.notes[dest + ".md"] != nil {
                    dest += ".md"
                } else if let p {
                    dest = p.findBoard(input, ctx, aBoard)
                }
            }
            if dest.isEmpty { throw errf(errNotFound, "board \"\(aBoard)\" not found") }
        }
        if dest.isEmpty {
            dest = p?.backlog ?? ""
            if dest.isEmpty { throw errf(errNotFound, "\(ip) has no card and \(p?.file ?? "") has no backlog.md; pass board") }
        }
        let (db, dn, dctx) = try boardOf(input, dest, ctx)
        if db.lanes.isEmpty { throw errf(errInvalidArgs, "\(dest) has no lanes") }
        let lane: Lane
        if let toLane {
            lane = try resolveLane(db, dctx, toLane)
        } else if let sc, dest == src {
            lane = db.lanes[sc.lane]
        } else {
            lane = db.lanes[0]
        }

        let res = JV.obj(["board": .str(dest)])
        var before: [RawStep] = [], after: [RawStep] = []
        if let sc, let sb, dest == src {
            // within the board: card.move
            let mv = JV.obj(["card": addrOf(sb, sc).jv, "to_lane": .obj(["title": .str(lane.title), "i": .int(lane.index)])])
            if let toIndex { mv.set("to_index", .int(toIndex)) }
            let plan = try planCardMove(dn.text, mv, dctx)
            if !plan.edits.isEmpty { before.append(RawStep(note: dest, text: dn.text, edits: plan.edits)) }
            if let r = plan.result, r.isObj { res.set("card", r["card"] ?? .null) }
        } else {
            // across boards (sprint.plan's insert before delete), or a new
            // card for an issue that has none
            let at = laneIndexAfter(db, lane, toIndex ?? (1 << 30), nil)
            var body: GS
            if let sc, let sb {
                body = cardBodyAcross(sb, sc, lane.complete, noteCtx(ctx, src, input.notes[src]!), ctx)
                body = relinkBody(LinkIndex(linkFiles(input)), body, src, dest)
                res.set("from", .str(src))
            } else {
                let label: GS = issue.map { linkLabel($0) } ?? pathBase(ip)
                body = cardLines(promoteLink(input, ctx, dest, ip, label) + " ^" + ctx.nextBlockID(), lane.complete, db.marker, db.indent, db.eol)
            }
            let ins = insertCardAt(db, lane, at, body)
            before.append(RawStep(note: dest, text: dn.text, edits: [ins]))
            if let sc, let sb {
                after.append(RawStep(note: src, text: input.notes[src]!.text, edits: deleteCards(sb, [sc])))
            }
            let na = parseKanban(OpsEdits.apply(dn.text, [ins]))
            let l = na.lanes[lane.index]
            if at < l.cards.count { res.set("card", addrOf(na, l.cards[at]).jv) }
        }

        var steps = before
        if let issue {
            res.set("issue", .str(issue.path))
            res.set("status", .str(lane.title))
            let n = input.notes[issue.path]!
            let ictx = noteCtx(ctx, issue.path, n)
            let cur = noteMeta(n, ictx)
            if !(cur?["status"] ?? .null).jsonEqual(.str(lane.title)) {
                let plan = Plan()
                let patch = MetaPatch()
                patch.sets.set("status", .str(lane.title))
                withMeta(n.text, ictx, plan, patch)
                steps.append(RawStep(note: issue.path, text: n.text, edits: plan.edits, meta: plan.meta, cur: cur))
            }
        }
        steps += after
        return (steps, res)
    }

    /// A card's body moving to a lane of another board: the checkbox
    /// follows a change of Complete-ness (card.move's rule) and the first
    /// line gains a ^id when it has none.
    static func cardBodyAcross(_ b: Board, _ c: Card, _ toComplete: Bool, _ bctx: OpCtx, _ ctx: OpCtx) -> GS {
        var body = cardBody(b, c)
        if b.lanes[c.lane].complete != toComplete {
            let es = checkEdits(b, c, toComplete, bctx)
            if !es.isEmpty {
                let n = mustNorm(b.text, es)
                body = OpsEdits.apply(b.text, n).s(c.start, c.textEnd + deltaOf(n))
            }
        }
        if cardID(b, c).isEmpty { body = appendIDFirstLine(body, ctx.nextBlockID()) }
        return body
    }

    /// Plan inserting one card body at `index` of `lane`.
    static func insertCardAt(_ b: Board, _ lane: Lane, _ index: Int, _ body: GS) -> OpEdit {
        let ins = cardInsertion(b, lane, index, nil)
        return OpEdit(ins.at, ins.at, ins.before + body + ins.after)
    }
}

extension Ops.PmProject {
    /// One of the project's boards: the backlog (its path, "backlog" or
    /// "backlog.md") or a sprint (findSprint).
    func findBoard(_ input: MultiIn, _ ctx: OpCtx, _ v0: GS) -> GS {
        let v = GoStr.trimSpace(v0)
        if !backlog.isEmpty && (v == backlog || v == GoStr.trimSuffix(backlog, ".md") || v == "backlog" || v == "backlog.md") {
            return backlog
        }
        let s = findSprint(input, ctx, v)
        if !s.isEmpty { return s }
        // a sprint name a client completed into a path ("S1" → "S1.md")
        let t = GoStr.trimSuffix(v, ".md")
        if t != v && !GoStr.contains(t, "/") { return findSprint(input, ctx, t) }
        return ""
    }
}
