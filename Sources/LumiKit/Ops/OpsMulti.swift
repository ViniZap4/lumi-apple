import Foundation

// multi.go: multi-note ops (SPEC-OPS §4.4) — creates and cross-note
// moves — plus sprint.status and the project reads. canvas.create lives
// with the canvas planners; exists/note/cleanPath/createStep in
// OpsShared.swift.

extension Ops {
    static func noteCtx(_ ctx: OpCtx, _ p: GS, _ n: NoteIn) -> OpCtx {
        let c = ctx.copy()
        c.path = p
        c.kind = n.kind
        if c.kind.isEmpty { c.kind = kindOfPath(p, n.text) }
        c.meta = n.meta
        return c
    }

    public static func kindOfPath(_ p: GS, _ text: GS) -> GS {
        if GoStr.hasSuffix(p, ".canvas") { return "canvas" }
        if isKanbanText(text) { return "board" }
        return "markdown"
    }

    static func noteMeta(_ n: NoteIn, _ ctx: OpCtx) -> JV? {
        if ctx.inline { return readFrontmatter(n.text) }
        return n.meta
    }

    /// A new board for a create: the whole buildKanban file in inline
    /// mode, the text after its frontmatter in external mode.
    static func boardBody(_ lanes: [GS], _ complete: Set<GS>, _ ctx: OpCtx) -> GS {
        let full = buildKanban(lanes, complete)
        if ctx.inline { return full }
        let b = findFrontmatter(full)
        return full.from(b.end)
    }

    // MARK: Go `path` package

    static func pathClean(_ p: GS) -> GS {
        if p.isEmpty { return "." }
        let rooted = p[0] == ch("/")
        var out: [GS] = []
        for part in GoStr.split(p, "/") {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if let last = out.last, last != ".." {
                    out.removeLast()
                } else if !rooted {
                    out.append("..")
                }
                continue
            }
            out.append(part)
        }
        let s = GoStr.join(out, "/")
        if rooted { return "/" + s }
        return s.isEmpty ? "." : s
    }

    static func pathJoin(_ parts: GS...) -> GS {
        let nonEmpty = parts.filter { !$0.isEmpty }
        if nonEmpty.isEmpty { return "" }
        return pathClean(GoStr.join(nonEmpty, "/"))
    }

    static func pathDir(_ p: GS) -> GS {
        let i = GoStr.lastIndexByte(p, ch("/"))
        return pathClean(p.upTo(i + 1))
    }

    static func pathBase(_ p0: GS) -> GS {
        if p0.isEmpty { return "." }
        var p = p0
        while p.count > 0 && p[p.count - 1] == ch("/") { p = p.upTo(p.count - 1) }
        let i = GoStr.lastIndexByte(p, ch("/"))
        if i >= 0 { p = p.from(i + 1) }
        return p.isEmpty ? "/" : p
    }

    // MARK: dates (proleptic Gregorian, UTC)

    /// Days since 1970-01-01.
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromDays(_ z0: Int) -> (Int, Int, Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    /// Days since epoch of a strict YYYY-MM-DD, or nil.
    public static func dayNumber(_ s: GS) -> Int? {
        guard let (y, m, d) = parseISODate(s) else { return nil }
        return daysFromCivil(y, m, d)
    }

    static func formatDay(_ n: Int) -> GS {
        let (y, m, d) = civilFromDays(n)
        var ys = String(y)
        while ys.count < 4 { ys = "0" + ys }
        return GS(ys + "-" + pad2(m).str + "-" + pad2(d).str)
    }

    static func isoWeekName(_ day: Int) -> GS {
        // Monday = 1 … Sunday = 7 (1970-01-01 was a Thursday).
        let wd = ((day % 7 + 7) % 7 + 3) % 7 + 1
        let thursday = day + (4 - wd)
        let (ty, _, _) = civilFromDays(thursday)
        let week = (thursday - daysFromCivil(ty, 1, 1)) / 7 + 1
        return GoStr.itoa(ty) + "-S" + pad2(week)
    }

    static func pad2(_ n: Int) -> GS { n < 10 ? "0" + GoStr.itoa(n) : GoStr.itoa(n) }

    static func cadenceDays(_ c: GS) -> Int {
        if c.count == 2 && c[1] == ch("w") && c[0] >= ch("1") && c[0] <= ch("4") {
            return Int(c[0] - ch("0")) * 7
        }
        return 14
    }

    static func metaStr(_ m: JV?, _ k: GS) -> GS { m?[k]?.strOr("") ?? "" }

    // MARK: creates

    static func planBoardCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["path", "lanes", "complete"])
        let apath = try a.str("path")
        let alanes = try a.strList("lanes")
        let acomplete = try a.str("complete")
        let p = try cleanPath(apath, ".md")
        if exists(input, p) { throw errf(errConflict, "\(p) exists") }
        var lanes = alanes ?? []
        if lanes.isEmpty { lanes = ["A fazer", "Fazendo", "Feito"] }
        for i in lanes.indices {
            lanes[i] = oneLine(lanes[i])
            if lanes[i].isEmpty { throw errf(errInvalidArgs, "lane titles must not be empty") }
        }
        var complete = Set<GS>()
        if !acomplete.isEmpty { complete.insert(acomplete) }
        let meta: JV? = ctx.inline ? nil : .obj(["kanban-plugin": .str("board")])
        let st = createStep(p, "board", boardBody(lanes, complete, ctx), meta, ctx)
        return ([st], .obj(["path": .str(p), "lanes": .strs(lanes)]))
    }

    // MARK: projects and sprints

    static let reProjectKey = GoRegexp(#"^[A-Z][A-Z0-9]{1,9}$"#)

    static func planProjectCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["path", "key", "name", "owner", "cadence", "workflow"])
        let apath = try a.str("path"), key = try a.str("key"), aname = try a.str("name")
        let owner = try a.str("owner")
        var cadence = try a.str("cadence")
        let workflow = try a.strList("workflow")
        let dir = try cleanPath(GoStr.trimSuffix(apath, "/"), "")
        if !reProjectKey.matches(key) {
            throw errf(errInvalidArgs, "key must be 2-10 capitals/digits starting with a letter")
        }
        if cadence.isEmpty { cadence = "2w" }
        if cadence != "1w" && cadence != "2w" && cadence != "3w" && cadence != "4w" {
            throw errf(errInvalidArgs, "cadence is 1w, 2w, 3w or 4w")
        }
        var name = oneLine(aname)
        if name.isEmpty { name = pathBase(dir) }
        let pm = dir + "/project.md", bl = dir + "/backlog.md"
        if exists(input, pm) || exists(input, bl) { throw errf(errConflict, "\(dir) already holds a project") }
        let meta = JV.obj(["lumi": .str("project"), "key": .str(key), "status": .str("active"),
                           "cadence": .str(cadence), "title": .str(name)])
        if !owner.isEmpty { meta.set("owner", .str(owner)) }
        if let workflow, !workflow.isEmpty { meta.set("workflow", .strs(workflow.map { oneLine($0) })) }
        var steps = [createStep(pm, "markdown", "# " + name + "\n", meta, ctx)]
        let bmeta: JV? = ctx.inline ? nil : .obj(["kanban-plugin": .str("board")])
        steps.append(createStep(bl, "board", boardBody(["Ideias", "Pronto", "Refinar"], [], ctx), bmeta, ctx))
        return (steps, .obj(["project": .str(pm), "backlog": .str(bl)]))
    }

    /// The folder holding project.md for a note path ("" when none).
    static func projectRoot(_ input: MultiIn, _ p: GS) -> GS {
        var d = pathDir(p)
        var i = 0
        while i < 3 && d != "." && d != "/" {
            if exists(input, d + "/project.md") { return d }
            d = pathDir(d)
            i += 1
        }
        if exists(input, "project.md") { return "." }
        return ""
    }

    static func planSprintCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project", "start", "end", "name", "goal", "capacity", "lanes"])
        let aproject = try a.str("project")
        var astart = try a.str("start"), aend = try a.str("end")
        let aname = try a.str("name"), goal = try a.str("goal")
        let capacity = try a.optDouble("capacity")
        let alanes = try a.strList("lanes")
        let dir = GoStr.trimSuffix(aproject, "/")
        var pm = dir + "/project.md"
        if dir.isEmpty || dir == "." { pm = "project.md" }
        guard let proj = input.notes[pm] else { throw errf(errNotFound, "\(pm) not found") }
        let pmeta = noteMeta(proj, ctx)
        if astart.isEmpty { astart = ctx.todayDate }
        guard let st = dayNumber(astart) else { throw errf(errInvalidArgs, "start must be YYYY-MM-DD") }
        let cad = metaStr(pmeta, "cadence")
        if aend.isEmpty {
            aend = formatDay(st + cadenceDays(cad) - 1)
        } else if let en = dayNumber(aend), en >= st {
        } else {
            throw errf(errInvalidArgs, "end must be YYYY-MM-DD on or after start")
        }
        var name = oneLine(aname)
        if name.isEmpty { name = isoWeekName(st) }
        let p = try cleanPath(pathJoin(dir, "sprints", name), ".md")
        if exists(input, p) { throw errf(errConflict, "\(p) exists") }
        var lanes = alanes ?? []
        if lanes.isEmpty, let wf = pmeta?["workflow"], wf.isArr {
            for w in wf.arr where w.isStr && !w.s.isEmpty { lanes.append(w.s) }
        }
        if lanes.isEmpty { lanes = ["A fazer", "Fazendo", "Revisão", "Feito"] }
        let meta = JV.obj(["lumi": .str("sprint"), "start": .str(astart), "end": .str(aend), "status": .str("active"),
                           "kanban-plugin": .str("board")])
        if !goal.isEmpty { meta.set("goal", .str(oneLine(goal))) }
        if let capacity { meta.set("capacity", .num(capacity)) }
        let body = boardBody(lanes, [lanes[lanes.count - 1]], ctx)
        if ctx.inline { meta.del("kanban-plugin") } // already in the buildKanban block
        return ([createStep(p, "board", body, meta, ctx)],
                .obj(["path": .str(p), "name": .str(name), "start": .str(astart), "end": .str(aend)]))
    }

    /// A card body whose first line carries a ^id.
    static func withBlockID(_ b: Board, _ c: Card, _ ctx: OpCtx) -> (GS, GS) {
        let body = cardBody(b, c)
        let id = cardID(b, c)
        if !id.isEmpty { return (body, id) }
        let nid = ctx.nextBlockID()
        return (appendIDFirstLine(body, nid), nid)
    }

    static func appendIDFirstLine(_ body: GS, _ id: GS) -> GS {
        var (first, rest, has) = GoStr.cut(body, "\n")
        let cr = GoStr.hasSuffix(first, "\r")
        first = GoStr.trimRight(GoStr.trimSuffix(first, "\r"), " \t") + " ^" + id
        if cr { first += "\r" }
        if has { return first + "\n" + rest }
        return first
    }

    /// Insert bodies at the end of lane (one edit).
    static func insertCards(_ b: Board, _ lane: Lane, _ bodies: [GS]) -> OpEdit {
        let ins = cardInsertion(b, lane, lane.cards.count, nil)
        return OpEdit(ins.at, ins.at, ins.before + GoStr.join(bodies, b.eol) + ins.after)
    }

    static func deleteCards(_ b: Board, _ cs: [Card]) -> [OpEdit] {
        var es: [OpEdit] = []
        for c in cs {
            let (f, t) = cardDeleteRange(b, c)
            es.append(OpEdit(f, t, ""))
        }
        return mergeTouching(b.text, es)
    }

    static func boardOf(_ input: MultiIn, _ p: GS, _ ctx: OpCtx) throws -> (Board, NoteIn, OpCtx) {
        let n = try note(input, p)
        let c = noteCtx(ctx, p, n)
        if c.kind != "board" { throw errf(errWrongKind, "\(p) is not a board") }
        return (parseKanban(n.text), n, c)
    }

    static func planSprintPlan(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["sprint", "backlog", "cards", "lane"])
        let sprint = try a.str("sprint")
        var backlog = try a.str("backlog")
        var cards: [CardAddr] = []
        if let cv = a.raw("cards"), !cv.isNull {
            guard cv.isArr else { throw OpArgs.bad("cards", "[]CardAddr") }
            cards = try cv.arr.map { try CardAddr.decode($0, "cards") }
        }
        let laneRef = try LaneRef.decode(a.raw("lane"), "lane", pointer: true)
        if cards.isEmpty { throw errf(errInvalidArgs, "cards is empty") }
        if backlog.isEmpty {
            let root = projectRoot(input, sprint)
            if root.isEmpty { throw errf(errInvalidArgs, "backlog is required outside a project") }
            backlog = pathJoin(root, "backlog.md")
        }
        let (sb, sn, sctx) = try boardOf(input, sprint, ctx)
        let (bb, bn, bctx) = try boardOf(input, backlog, ctx)
        if sb.lanes.isEmpty { throw errf(errInvalidArgs, "the sprint board has no lanes") }
        var lane = sb.lanes[0]
        if let laneRef { lane = try resolveLane(sb, sctx, laneRef) }
        var src: [Card] = []
        var seen = Set<ObjectIdentifier>()
        var bodies: [GS] = []
        for ad in cards {
            let c = try resolveCard(bb, bctx, ad)
            if seen.contains(ObjectIdentifier(c)) { throw errf(errInvalidArgs, "card listed twice") }
            seen.insert(ObjectIdentifier(c))
            src.append(c)
            bodies.append(withBlockID(bb, c, ctx).0)
        }
        let ins = insertCards(sb, lane, bodies)
        let steps = [
            RawStep(note: sprint, text: sn.text, edits: [ins]),
            RawStep(note: backlog, text: bn.text, edits: deleteCards(bb, src)),
        ]
        let after = parseKanban(OpsEdits.apply(sn.text, [ins]))
        var addrs: [JV] = []
        for l in after.lanes where l.index == lane.index {
            for c in l.cards[(l.cards.count - bodies.count)...] { addrs.append(addrOf(after, c).jv) }
        }
        // A nil Go slice marshals as null.
        return (steps, .obj(["cards": addrs.isEmpty ? .null : .arr(addrs)]))
    }

    static func planSprintClose(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["sprint", "carry", "next", "backlog"])
        let sprint = try a.str("sprint")
        var carry = try a.str("carry")
        let next = try a.str("next"), abacklog = try a.str("backlog")
        if carry.isEmpty { carry = "backlog" }
        var target: GS = ""
        switch carry {
        case "next":
            if next.isEmpty { throw errf(errInvalidArgs, "carry=next needs next") }
            target = next
        case "backlog":
            target = abacklog
            if target.isEmpty {
                let root = projectRoot(input, sprint)
                if root.isEmpty { throw errf(errInvalidArgs, "backlog is required outside a project") }
                target = pathJoin(root, "backlog.md")
            }
        default:
            throw errf(errInvalidArgs, "carry is next or backlog")
        }
        let (sb, sn, sctx) = try boardOf(input, sprint, ctx)
        let smeta = noteMeta(sn, sctx)
        if metaStr(smeta, "status") == "closed" {
            return ([], .obj(["carried": .int(0), "to": .str(target), "already_closed": .bool(true)]))
        }
        var open: [Card] = []
        var bodies: [GS] = []
        for l in sb.lanes where !l.complete {
            for c in l.cards where !sctx.cardDone(c) {
                open.append(c)
                bodies.append(withBlockID(sb, c, ctx).0)
            }
        }
        var steps: [RawStep] = []
        if !open.isEmpty {
            let (tb, tn, _) = try boardOf(input, target, ctx)
            if tb.lanes.isEmpty { throw errf(errInvalidArgs, "\(target) has no lanes") }
            steps.append(RawStep(note: target, text: tn.text, edits: [insertCards(tb, tb.lanes[0], bodies)]))
        }
        var ss = RawStep(note: sprint, text: sn.text, edits: deleteCards(sb, open), cur: smeta)
        let plan = Plan(edits: ss.edits)
        withMeta(sn.text, sctx, plan, MetaPatch(set: .obj(["status": .str("closed")])))
        ss.edits = plan.edits
        ss.meta = plan.meta
        steps.append(ss)
        return (steps, .obj(["carried": .int(open.count), "to": .str(target)]))
    }

    // MARK: reads

    static func cardEst(_ m: CardMeta) -> Double { m.est ?? 1 }

    /// sprintStatus; also returns the overdue addresses for project.status.
    static func sprintStatus(_ b: Board, _ meta: JV?, _ today: GS, _ ctx: OpCtx) -> (JV, [CardAddr]) {
        let res = JV.emptyObj()
        var lanes: [JV] = []
        var total = 0.0, done = 0.0
        var all: [(m: CardMeta, finished: Bool)] = []
        var overdue: [CardAddr] = []
        for l in b.lanes {
            var est = 0.0
            for c in l.cards {
                let m = metaOf(firstLine(b, c))
                let e = cardEst(m)
                est += e
                total += e
                let fin = l.complete || ctx.cardDone(c)
                if fin { done += e }
                all.append((m, fin))
                if !fin && !m.due.isEmpty && m.due < today { overdue.append(addrOf(b, c)) }
            }
            lanes.append(.obj(["title": .str(l.title), "cards": .int(l.cards.count), "est": .num(est), "complete": .bool(l.complete)]))
        }
        res.set("lanes", .arr(lanes))
        res.set("total_est", .num(total))
        res.set("done_est", .num(done))
        res.set("overdue", .arr(overdue.map(\.jv)))
        for k: GS in ["start", "end", "goal", "status"] {
            if let v = meta?[k] { res.set(k, v) }
        }
        let start = metaStr(meta, "start"), end = metaStr(meta, "end")
        if let st = dayNumber(start), let en = dayNumber(end), en >= st, en - st < 120 {
            var pts: [JV] = []
            var d = st
            while d <= en {
                let ds = formatDay(d)
                var rem = 0.0
                for c in all {
                    if !c.m.created.isEmpty && c.m.created > ds { continue }
                    if !c.m.done.isEmpty && c.m.done <= ds { continue }
                    if c.finished && c.m.done.isEmpty { continue } // finished without a stamp: done from the start
                    rem += cardEst(c.m)
                }
                pts.append(.obj(["date": .str(ds), "remaining": .num(rem)]))
                d += 1
            }
            res.set("burndown", .arr(pts))
            if let t = dayNumber(today) {
                res.set("days_left", .int(max(0, en - t + 1)))
            }
        }
        return (res, overdue)
    }

    static func planSprintStatus(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        _ = try OpArgs(raw, [])
        let b = try needBoard(text, ctx)
        return Plan(result: sprintStatus(b, currentMeta(text, ctx), ctx.todayDate, ctx).0)
    }

    static func planProjectList(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        _ = try OpArgs(raw, [])
        var out: [JV] = []
        for k in input.notes.keys.sorted() {
            let m = noteMeta(input.notes[k]!, ctx)
            if metaStr(m, "lumi") == "project" {
                let e = JV.obj(["path": .str(k)])
                for f: GS in ["key", "title", "status", "owner", "cadence"] {
                    if let v = m?[f] { e.set(f, v) }
                }
                out.append(e)
            }
        }
        return ([], .obj(["projects": .arr(out)]))
    }

    static func planProjectStatus(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project"])
        let dir = GoStr.trimSuffix(try a.str("project"), "/")
        let pm = pathJoin(dir, "project.md")
        let proj = try note(input, pm)
        let pmeta = noteMeta(proj, ctx)
        let today = ctx.todayDate
        let res = JV.obj(["project": .str(pm)])
        for f: GS in ["key", "title", "status"] {
            if let v = pmeta?[f] { res.set(f, v) }
        }
        if let bn = input.notes[pathJoin(dir, "backlog.md")] {
            let bb = parseKanban(bn.text)
            res.set("backlog_cards", .int(bb.lanes.reduce(0) { $0 + $1.cards.count }))
        }
        let prefix = pathJoin(dir, "sprints") + "/"
        let keys = input.notes.keys.filter { GoStr.hasPrefix($0, prefix) }.sorted()
        var sprints: [JV] = []
        var overdue: [JV] = []
        for k in keys {
            let n = input.notes[k]!
            let m = noteMeta(n, ctx)
            let b = parseKanban(n.text)
            let (st, od) = sprintStatus(b, m, today, ctx)
            let e = JV.obj(["path": .str(k), "status": m?["status"] ?? .null, "start": m?["start"] ?? .null,
                            "end": m?["end"] ?? .null, "total_est": st["total_est"]!, "done_est": st["done_est"]!])
            let s = metaStr(m, "start"), en = metaStr(m, "end")
            let status = m?["status"]
            let closed = status?.isStr == true && status!.s == "closed"
            if !s.isEmpty && s <= today && today <= en && !closed { res.set("current", .str(k)) }
            sprints.append(e)
            for ad in od { overdue.append(.obj(["note": .str(k), "card": ad.jv])) }
        }
        res.set("sprints", .arr(sprints))
        res.set("overdue", .arr(overdue))
        return ([], res)
    }

    // MARK: card.promote

    static let reFileUnsafe = GoRegexp(#"[\\/:*?"<>|\[\]#^]+"#)

    /// `re.ReplaceAllString(s, repl)` with a literal replacement.
    static func regexReplaceAll(_ re: GoRegexp, _ s: GS, _ repl: GS) -> GS {
        var out = GS()
        var last = 0
        for m in re.findAllIndex(s) {
            out += s.s(last, m[0])
            out += repl
            last = m[1]
        }
        out += s.from(last)
        return out
    }

    static func planCardPromote(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["board", "card", "title", "folder", "key", "template"])
        let aboard = try a.str("board")
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let atitle = try a.str("title"), afolder = try a.str("folder")
        var key = try a.str("key")
        let atemplate = try a.str("template")
        let (b, bn, bctx) = try boardOf(input, aboard, ctx)
        let c = try resolveCard(b, bctx, addr)
        let first = firstLine(b, c)
        let content = first.from(c.textStart - c.start)
        let toks = parseTokens(content)
        // title: the content without tokens
        var plain = GS()
        var last = 0
        var kept: [GS] = []
        for t in toks {
            plain += content.s(last, t.start)
            last = t.end
            if t.field != "id" { kept.append(content.s(t.start, t.end)) }
        }
        plain += content.from(last)
        var title = oneLine(atitle)
        if title.isEmpty { title = GoStr.join(GoStr.fields(plain), " ") }
        title = promoteTitle(title)
        if title.isEmpty { throw errf(errInvalidArgs, "the card has no title; pass title") }
        let root = projectRoot(input, aboard)
        if key.isEmpty && !root.isEmpty, let pn = input.notes[pathJoin(root, "project.md")] {
            key = metaStr(noteMeta(pn, ctx), "key")
        }
        // folder: the argument, else the project's notas, else the rule
        // marked promote_target, else the board's folder
        var folder = GoStr.trim(afolder, "/")
        if folder.isEmpty {
            let k = promoteRule(ctx.rules)
            if !root.isEmpty {
                folder = pathJoin(root, "notas")
            } else if k >= 0 {
                folder = ruleFolder(ctx.rules[k].folder)
            } else {
                folder = pathDir(aboard)
            }
        }
        if folder == "." { folder = "" }
        let rule = ctx.matchRule(folder)
        let (tplPath, tpl) = try promoteTemplate(input, ctx, atemplate, rule)
        var vars = ctx.templateVars(title, folder)
        vars.task = GoStr.join(GoStr.fields(plain), " ")
        var name = title
        if !key.isEmpty {
            if !reProjectKey.matches(key) { throw errf(errInvalidArgs, "invalid project key \"\(key)\"") }
            let re = GoRegexp("(^|/)" + key.str + #"-(\d+)(?: [^/]*)?\.md$"#)
            var n = 0
            let all = input.paths + Array(input.notes.keys)
            for p in all {
                if let m = re.find(p), let v = GoStr.atoi(m[2]), v > n { n = v }
            }
            name = key + "-" + GoStr.itoa(n + 1) + " " + title
        } else if let rule, !rule.name.isEmpty {
            name = ruleFileName(rule.name, vars)
        }
        let np = try cleanPath(pathJoin(folder, name), ".md")
        if exists(input, np) { throw errf(errConflict, "\(np) exists") }
        var id = cardID(b, c)
        if id.isEmpty {
            id = bctx.nextBlockID()
            ctx.idn = bctx.idn
        }
        vars.source = sourceLink(input, ctx, np, aboard, agendaNoteTitle(aboard, noteMeta(bn, bctx)), id)
        // new note
        let m = metaOf(content)
        let meta = JV.obj(["title": .str(title), "status": .str(b.lanes[c.lane].title)])
        if !m.due.isEmpty { meta.set("due", .str(m.due)) }
        if !m.assignees.isEmpty { meta.set("assignee", .str(m.assignees[0])) }
        var cont = GS()
        let parts = GoStr.splitN(c.text, "\n", 2)
        if parts.count == 2 && !GoStr.trimSpace(parts[1]).isEmpty {
            cont = GoStr.trimRight(parts[1], " \t\n") + "\n"
        }
        var cr = TplCreate(path: np, kind: "markdown", tplPath: tplPath, tpl: tpl, vars: vars, own: meta)
        if tpl != nil {
            cr.extra = cont
        } else {
            cr.fallback = "# " + title + "\n"
            if !cont.isEmpty { cr.fallback += "\n" + cont }
        }
        let (st, cur) = try cr.build(ctx)
        var steps = [st]
        // the card becomes a link + its tokens + ^id
        let link = promoteLink(input, ctx, aboard, np, title)
        var repl: GS = link
        if !kept.isEmpty { repl += " " + GoStr.join(kept, " ") }
        repl += " ^" + id
        var es: [OpEdit] = []
        if let e = OpsEdits.diffRange(b.text.s(c.textStart, c.textEnd), repl, c.textStart) { es.append(e) }
        steps.append(RawStep(note: aboard, text: bn.text, edits: es))
        let addr2 = CardAddr(id: id, lane: b.lanes[c.lane].title, h: hash(b.text.s(c.start, c.textStart) + repl), i: c.index)
        let res = JV.obj(["note": .str(np), "link": .str(link), "card": addr2.jv])
        if !tplPath.isEmpty { res.set("template", .str(tplPath)) }
        if cur >= 0 { res.set("cursor", .int(cur)) }
        return (steps, res)
    }

    /// The card's link to the promoted note in ctx.link_style: markdown
    /// (default) or the shortest unambiguous wikilink.
    static func promoteLink(_ input: MultiIn, _ ctx: OpCtx, _ board: GS, _ np: GS, _ title: GS) -> GS {
        if ctx.linkStyle == linkStyleWiki {
            let ix = LinkIndex(linkFiles(input) + [np])
            if let t = ix.shortestWikiTarget(board, np) { return "[[" + t + "]]" }
        }
        return markdownLink(board, np, title, "", false)
    }
}
