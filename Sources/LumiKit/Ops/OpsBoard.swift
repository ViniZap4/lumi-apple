import Foundation

// board.go: card.*, lane.*, board.read (SPEC-OPS §7.2, §7.3).

extension Ops {
    /// A card address (SPEC-OPS §5.1).
    struct CardAddr {
        /// Persistent `^id`, when the card has one.
        var id: GS = ""
        var lane: GS = ""
        /// FNV-1a 32 hex of the card lines without the final EOL.
        var h: GS = ""
        var i = 0

        var jv: JV {
            let o = JV.emptyObj()
            if !id.isEmpty { o.set("id", .str(id)) }
            if !lane.isEmpty { o.set("lane", .str(lane)) }
            if !h.isEmpty { o.set("h", .str(h)) }
            o.set("i", .int(i))
            return o
        }

        /// Decode (missing/null → zero address).
        static func decode(_ v: JV?, _ k: GS) throws -> CardAddr {
            guard let v, !v.isNull else { return CardAddr() }
            guard v.isObj else { throw OpArgs.bad(k, "CardAddr") }
            let a = try OpArgs(v, ["id", "lane", "h", "i"])
            return CardAddr(id: try a.str("id"), lane: try a.str("lane"), h: try a.str("h"), i: try a.int("i"))
        }
    }

    /// A lane by title, with an index hint for duplicates.
    struct LaneRef {
        var title: GS = ""
        var i: Int?

        /// LaneRef.UnmarshalJSON: a string, or `{title, i}`. nil when the
        /// value is absent or (for pointer fields) null.
        static func decode(_ v: JV?, _ k: GS, pointer: Bool) throws -> LaneRef? {
            guard let v else { return pointer ? nil : LaneRef() }
            if v.isNull { return pointer ? nil : LaneRef() }
            if v.isStr { return LaneRef(title: v.s) }
            guard v.isObj else { throw OpArgs.bad(k, "LaneRef") }
            let a = try OpArgs(v, ["title", "i"])
            return LaneRef(title: try a.str("title"), i: try a.optInt("i"))
        }
    }

    /// The address hash of a card: its lines without the final EOL.
    static func cardHash(_ b: Board, _ c: Card) -> GS { hash(b.text.s(c.start, c.textEnd)) }

    static func cardID(_ b: Board, _ c: Card) -> GS {
        let first = firstLine(b, c)
        if let m = reTokID.find(maskCode(first)) { return m[1] }
        return ""
    }

    static func firstLine(_ b: Board, _ c: Card) -> GS {
        let la = lineAt(b.text, c.start)
        return b.text.s(c.start, la.cEnd)
    }

    static func addrOf(_ b: Board, _ c: Card) -> CardAddr {
        CardAddr(id: cardID(b, c), lane: b.lanes[c.lane].title, h: cardHash(b, c), i: c.index)
    }

    static func staleBoard(_ b: Board, _ ctx: OpCtx, _ msg: String) -> OpError {
        var e = errf(errStaleAddress, msg)
        e.details = .obj(["fresh": readBoard(b, ctx)])
        return e
    }

    static func resolveLane(_ b: Board, _ ctx: OpCtx, _ r: LaneRef) throws -> Lane {
        let hits = b.lanes.filter { $0.title == r.title }
        if hits.count == 1 { return hits[0] }
        if hits.isEmpty { throw staleBoard(b, ctx, "lane \"\(r.title)\" not found") }
        if let ri = r.i {
            for l in hits where l.index == ri { return l }
        }
        var e = errf(errAmbiguous, "\(hits.count) lanes are titled \"\(r.title)\"; pass {title, i}")
        e.details = .obj(["fresh": readBoard(b, ctx)])
        throw e
    }

    static func resolveCard(_ b: Board, _ ctx: OpCtx, _ a: CardAddr) throws -> Card {
        if !a.id.isEmpty {
            var hit: Card?
            for l in b.lanes {
                for c in l.cards where cardID(b, c) == a.id {
                    if hit != nil {
                        throw OpError(code: errAmbiguous.str, message: "two cards carry ^\(a.id)",
                                      details: .obj(["fresh": readBoard(b, ctx)]))
                    }
                    hit = c
                }
            }
            guard let hit else { throw staleBoard(b, ctx, "no card carries ^\(a.id)") }
            return hit
        }
        if a.h.isEmpty { throw errf(errInvalidArgs, "card address needs id or h") }
        // 1. the hinted slot
        for l in b.lanes where l.title == a.lane && a.i >= 0 && a.i < l.cards.count && cardHash(b, l.cards[a.i]) == a.h {
            return l.cards[a.i]
        }
        // 2. any card with the hash: prefer the named lane, nearest to the hint
        var inLane: [Card] = [], all: [Card] = []
        for l in b.lanes {
            for c in l.cards where cardHash(b, c) == a.h {
                all.append(c)
                if l.title == a.lane { inLane.append(c) }
            }
        }
        func pick(_ cs: [Card]) -> Card? {
            var best: Card?
            var bd = 1 << 30
            var tie = false
            for c in cs {
                let d = abs(c.index - a.i)
                if d < bd {
                    best = c
                    bd = d
                    tie = false
                } else if d == bd {
                    tie = true
                }
            }
            return tie ? nil : best
        }
        func amb() -> OpError {
            var e = errf(errAmbiguous, "card address matches \(all.count) cards")
            e.details = .obj(["fresh": readBoard(b, ctx)])
            return e
        }
        if all.isEmpty { throw staleBoard(b, ctx, "no card matches the address") }
        if all.count == 1 { return all[0] }
        if !inLane.isEmpty {
            if let c = pick(inLane) { return c }
            throw amb()
        }
        throw amb()
    }

    // MARK: read

    static func readBoard(_ b: Board, _ ctx: OpCtx) -> JV {
        let wip = wipMap(currentMeta(b.text, ctx))
        let v = JV.emptyObj()
        if !b.format.isEmpty { v.set("format", .str(b.format)) }
        var lanes: [JV] = []
        for l in b.lanes {
            let lv = JV.emptyObj()
            lv.set("title", .str(l.title))
            if l.complete { lv.set("complete", .bool(true)) }
            if let n = wip[l.title], n != 0 { lv.set("wip", .int(n)) }
            var cards: [JV] = []
            for c in l.cards {
                let cv = JV.emptyObj()
                cv.set("addr", addrOf(b, c).jv)
                cv.set("text", .str(c.text))
                cv.set("checked", .bool(ctx.cardDone(c)))
                if c.hasCheckbox, let sv = statusView(ctx.statuses, c.status, c.modifier) { cv.set("status", sv.jv) }
                let m = metaOf(firstLine(b, c))
                if !m.isZero() { cv.set("meta", m.jv) }
                cards.append(cv)
            }
            lv.set("cards", .arr(cards))
            lanes.append(lv)
        }
        v.set("lanes", .arr(lanes))
        return v
    }

    static func wipMap(_ meta: JV?) -> [GS: Int] {
        var out: [GS: Int] = [:]
        guard let m = meta?["lumi-wip"], m.isObj else { return out }
        for kv in m.obj where kv.v.isNum {
            out[kv.k] = Int(kv.v.n)
        }
        return out
    }

    static func needBoard(_ text: GS, _ ctx: OpCtx) throws -> Board {
        if !ctx.kind.isEmpty && ctx.kind != "board" {
            throw errf(errWrongKind, "op applies to boards, note is \(ctx.kind)")
        }
        return parseKanban(text)
    }

    static func planBoardRead(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        _ = try OpArgs(raw, [])
        let b = try needBoard(text, ctx)
        return Plan(result: readBoard(b, ctx))
    }

    // MARK: card ops

    static func newCardAddr(_ lane: GS, _ body: GS, _ index: Int) -> CardAddr {
        var a = CardAddr(lane: lane, h: hash(body), i: index)
        if let m = reTokID.find(maskCode(GoStr.splitN(body, "\n", 2)[0])) { a.id = m[1] }
        return a
    }

    static func laneIndexAfter(_ b: Board, _ lane: Lane, _ index: Int, _ skip: Card?) -> Int {
        let n = lane.cards.filter { $0 !== skip }.count
        return max(0, min(index, n))
    }

    static func planCardAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["lane", "text", "index", "checked"])
        let laneRef = try LaneRef.decode(a.raw("lane"), "lane", pointer: false)!
        let atext = try a.str("text")
        let aIndex = try a.optInt("index")
        let checked = try a.bool("checked")
        if GoStr.trimSpace(atext).isEmpty { throw errf(errInvalidArgs, "text is empty") }
        let b = try needBoard(text, ctx)
        let lane = try resolveLane(b, ctx, laneRef)
        var idx = lane.cards.count
        if let aIndex { idx = aIndex }
        idx = laneIndexAfter(b, lane, idx, nil)
        var body = GoStr.trimRight(atext, " \t\r\n")
        if ctx.stampOn { body = appendTokenFirstLine(body, tokenText("created", ctx.todayDate)) }
        let lines = cardLines(body, checked, b.marker, b.indent, b.eol)
        let ins = cardInsertion(b, lane, idx, nil)
        return Plan(edits: [OpEdit(ins.at, ins.at, ins.before + lines + ins.after)],
                    result: .obj(["card": newCardAddr(lane.title, lines, idx).jv]))
    }

    /// Add a token at the append point of a body's first line.
    static func appendTokenFirstLine(_ body: GS, _ tok: GS) -> GS {
        var (first, rest, has) = GoStr.cut(body, "\n")
        let p = appendPoint(first)
        let sep: GS = p == 0 ? "" : " "
        first = first.upTo(p) + sep + tok + first.from(p)
        if has { return first + "\n" + rest }
        return first
    }

    static func planCardEdit(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card", "text"])
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let atext = try a.str("text")
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        var norm = GoStr.replacer([("\r\n", "\n"), ("\r", "\n")], atext)
        norm = GoStr.trimRight(norm, " \t\n\r\u{0C}\u{0B}")
        if norm.isEmpty { throw errf(errInvalidArgs, "text is empty; use card.delete") }
        var parts = GoStr.split(norm, "\n")
        // The persistent ^id stays on the first line unless the new text has one.
        let id = cardID(b, c)
        if !id.isEmpty && lineID(" " + parts[0]).isEmpty {
            parts[0] = GoStr.trimRight(parts[0], " \t") + " ^" + id
        }
        let ind = c.indent.isEmpty ? b.indent : c.indent
        var i = 1
        while i < parts.count {
            parts[i] = parts[i].isEmpty ? ind : ind + parts[i]
            i += 1
        }
        let next = GoStr.join(parts, b.eol)
        let plan = Plan()
        if let e = OpsEdits.diffRange(b.text.s(c.textStart, c.textEnd), next, c.textStart) { plan.edits = [e] }
        let body = b.text.s(c.start, c.textStart) + next
        plan.result = .obj(["card": newCardAddr(b.lanes[c.lane].title, body, c.index).jv])
        return plan
    }

    /// Set a card's checkbox (toggle and moves).
    static func checkEdits(_ b: Board, _ c: Card, _ checked: Bool, _ ctx: OpCtx) -> [OpEdit] {
        var out: [OpEdit] = []
        let set = ctx.statuses
        if c.hasCheckbox {
            let st = set.of(c.status)
            if st.isTask && st.isDone != checked {
                out.append(OpEdit(c.checkOffset, c.checkOffset + c.checkLen, checked ? set.doneSymbol : set.todoSymbol))
            }
        } else if checked {
            out.append(OpEdit(c.textStart, c.textStart, "[x] "))
        }
        if ctx.stampOn {
            let ls = lineAt(b.text, c.start).start
            let first = firstLine(b, c)
            var chg = MetaChange()
            if checked {
                if metaOf(first).done.isEmpty { chg.done = Nullable(set: true, s: ctx.todayDate) }
            } else if !metaOf(first).done.isEmpty {
                chg.done = Nullable(set: true, null: true)
            }
            if let es = try? planLineMeta(first, chg), !es.isEmpty {
                out += shift(es, ls)
            }
        }
        return out
    }

    static func planCardToggle(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card", "checked", "follow"])
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let aChecked = try a.optBool("checked")
        let follow = try followArg(a)
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        let set = ctx.statuses
        var cur = set.of(" ")
        if c.hasCheckbox { cur = set.of(c.status) }
        if !cur.isTask { throw errf(errInvalidArgs, "[\(cur.symbol)] is not a task status; use card.setStatus") }
        let want = aChecked ?? !cur.isDone
        var sym = cur.symbol
        if want != cur.isDone { sym = want ? set.doneSymbol : set.todoSymbol }
        if (c.hasCheckbox && sym == cur.symbol) || (!c.hasCheckbox && !want) {
            // no status change: the toggle still (re)stamps
            let es = checkEdits(b, c, want, ctx)
            let after = OpsEdits.apply(b.text, mustNorm(b.text, es))
            let res = JV.obj(["checked": .bool(want), "card": cardAddrIn(after, b.lanes[c.lane].title, c.lane, c.index).jv])
            if let v = statusView(set, c.status, c.modifier) { res.set("status", v.jv) }
            return Plan(edits: es, result: res)
        }
        return withCardFollow(text, b, c, ctx, follow, planCardStatusChange(b, c, sym, nil, ctx))
    }

    /// The text of a recurring card's next occurrence (unchecked, dates
    /// shifted, no ^id), or nil.
    static func nextCardOccurrence(_ b: Board, _ c: Card, _ today: GS) -> GS? {
        var lines = GoStr.split(cardBody(b, c), "\n")
        var crs = [Bool](repeating: false, count: lines.count)
        for i in lines.indices where GoStr.hasSuffix(lines[i], "\r") {
            lines[i] = lines[i].upTo(lines[i].count - 1)
            crs[i] = true
        }
        guard var nx = nextOccurrenceLines(lines, today) else { return nil }
        if c.hasCheckbox {
            let rel = c.checkOffset - c.start
            nx[0] = nx[0].upTo(rel) + " " + nx[0].from(rel + c.checkLen)
        }
        for i in nx.indices where crs[i] { nx[i] += "\r" }
        return GoStr.join(nx, "\n")
    }

    /// Normalize edits a planner built (a failure is a planner bug; Go
    /// panics, the port keeps the edits so `run` reports it).
    static func mustNorm(_ t: GS, _ es: [OpEdit]) -> [OpEdit] {
        (try? OpsEdits.normalize(t, es)) ?? es
    }

    /// Re-parse text and return the address of (lane, index).
    static func cardAddrIn(_ text: GS, _ laneTitle: GS, _ laneIdx: Int, _ index: Int) -> CardAddr {
        let b = parseKanban(text)
        if laneIdx < b.lanes.count && index < b.lanes[laneIdx].cards.count {
            return addrOf(b, b.lanes[laneIdx].cards[index])
        }
        return CardAddr(lane: laneTitle, i: index)
    }

    static func planCardDelete(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card"])
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        let (f, t) = cardDeleteRange(b, c)
        return Plan(edits: [OpEdit(f, t, "")], result: .obj(["deleted": addrOf(b, c).jv]))
    }

    /// The card's lines adjusted for a lane change (Complete lanes check
    /// the box; leaving one unchecks it; stamps follow).
    static func movedBody(_ b: Board, _ c: Card, _ from: Lane, _ to: Lane, _ ctx: OpCtx) -> GS {
        let body = cardBody(b, c)
        if from === to || from.complete == to.complete { return body }
        let es = checkEdits(b, c, to.complete, ctx)
        if es.isEmpty { return body }
        let n = mustNorm(b.text, es)
        return OpsEdits.apply(b.text, n).s(c.start, c.textEnd + deltaOf(n))
    }

    static func deltaOf(_ es: [OpEdit]) -> Int {
        es.reduce(0) { $0 + $1.insert.count - ($1.to - $1.from) }
    }

    static func planCardMove(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card", "to_lane", "to_index"])
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let toLane = try LaneRef.decode(a.raw("to_lane"), "to_lane", pointer: true)
        let toIndex = try a.optInt("to_index")
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        let from = b.lanes[c.lane]
        var to = from
        if let toLane { to = try resolveLane(b, ctx, toLane) }
        var idx = 1 << 30
        if let toIndex { idx = toIndex }
        if idx < 0 { throw errf(errInvalidArgs, "to_index must be ≥ 0") }
        idx = laneIndexAfter(b, to, idx, c)
        let plan = Plan()
        if !(to === from && idx == c.index) {
            let ins = cardInsertion(b, to, idx, c)
            let (df, dt) = cardDeleteRange(b, c)
            if !(to === from && ins.at >= df && ins.at <= dt) {
                let body = movedBody(b, c, from, to, ctx)
                plan.edits = [OpEdit(df, dt, ""), OpEdit(ins.at, ins.at, ins.before + body + ins.after)]
            }
        }
        let after = OpsEdits.apply(b.text, mustNorm(b.text, plan.edits))
        plan.result = .obj(["card": cardAddrIn(after, to.title, to.index, idx).jv])
        return plan
    }

    static func planCardSetMeta(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card", "set", "tags", "assignees"])
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let chg = try decodeMetaChange(a)
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        let first = firstLine(b, c)
        // Tokens live after the marker/checkbox: plan on the content part.
        let off = c.textStart - c.start
        let es = try planLineMeta(first.from(off), chg)
        let plan = Plan(edits: shift(es, c.textStart))
        let after = OpsEdits.apply(b.text, mustNorm(b.text, plan.edits))
        let ab = parseKanban(after)
        let nc = ab.lanes[c.lane].cards[c.index]
        plan.result = .obj(["card": addrOf(ab, nc).jv, "meta": metaOf(firstLine(ab, nc)).jv])
        return plan
    }

    // MARK: archive

    static func planCardArchive(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card"])
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        let (df, dt) = cardDeleteRange(b, c)
        let eol = b.eol
        let body = cardBody(b, c)
        let t = b.text
        let ins: OpEdit
        // Find `## Archive` after the `***` divider in the footer.
        var archEnd = -1, hasArchive = false
        var end = t.count
        if b.settings.0 >= 0 { end = b.settings.0 }
        for l in splitLinesK(t.upTo(end)) {
            if l.start < b.footerStart { continue }
            if !hasArchive && reLane.matches(l.s) && GoStr.trimSpace(GoStr.trimPrefix(l.s, "##")) == "Archive" {
                hasArchive = true
                archEnd = l.end
                continue
            }
            if hasArchive && !GoStr.trimSpace(l.s).isEmpty { archEnd = l.end }
        }
        if hasArchive {
            let pre: GS = (archEnd > 0 && t[archEnd - 1] != 0x0A) ? eol : ""
            ins = OpEdit(archEnd, archEnd, pre + body + eol)
        } else {
            let at = end
            var pre: GS = ""
            let before = t.upTo(at)
            if before.isEmpty || GoStr.hasSuffix(before, eol + eol) {
            } else if GoStr.hasSuffix(before, "\n") {
                pre = eol
            } else {
                pre = eol + eol
            }
            let tail: GS = at < t.count ? eol + eol : eol
            ins = OpEdit(at, at, pre + "***" + eol + eol + "## Archive" + eol + eol + body + eol + tail)
        }
        return Plan(edits: [OpEdit(df, dt, ""), ins], result: .obj(["archived": addrOf(b, c).jv]))
    }

    // MARK: lane ops

    static func planLaneAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["title", "index"])
        let title = oneLine(try a.str("title"))
        let aIndex = try a.optInt("index")
        if title.isEmpty { throw errf(errInvalidArgs, "title is empty") }
        let b = try needBoard(text, ctx)
        var idx = b.lanes.count
        if let aIndex { idx = aIndex }
        let (at, prefix) = laneInsertion(b, idx, nil)
        let eol = b.eol
        let tail: GS = at < b.text.count ? eol + eol + eol : eol + eol
        return Plan(edits: [OpEdit(at, at, prefix + "## " + title + tail)],
                    result: .obj(["lane": .str(title), "index": .int(max(0, min(idx, b.lanes.count)))]))
    }

    static func planLaneRename(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["lane", "title"])
        let laneRef = try LaneRef.decode(a.raw("lane"), "lane", pointer: false)!
        let atitle = try a.str("title")
        let b = try needBoard(text, ctx)
        let l = try resolveLane(b, ctx, laneRef)
        let title = oneLine(atitle)
        if title.isEmpty { throw errf(errInvalidArgs, "title is empty") }
        let plan = Plan(result: .obj(["lane": .str(title)]))
        if l.title.isEmpty && l.titleStart == l.titleEnd {
            plan.edits = [OpEdit(l.titleStart, l.titleEnd, " " + title)]
        } else if let e = OpsEdits.diffRange(l.title, title, l.titleStart) {
            plan.edits = [e]
        }
        // WIP limits follow the rename.
        let w = wipMap(currentMeta(text, ctx))
        if !w.isEmpty, let n = w[l.title], l.title != title {
            var m = w
            m[l.title] = nil
            m[title] = n
            let mo = JV.obj(pairs: m.keys.sorted().map { ($0, JV.int(m[$0]!)) })
            withMeta(text, ctx, plan, MetaPatch(set: .obj(["lumi-wip": mo])))
        }
        // lumi-flow follows the rename (SPEC-QUADRO-VIVO §2.2)
        if let n = boardFlowOf(text, b, ctx)?.renamed(l.title.str, title.str) { planBoardFlowMeta(text, ctx, plan, n) }
        return plan
    }

    static func planLaneDelete(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["lane"])
        let laneRef = try LaneRef.decode(a.raw("lane"), "lane", pointer: false)!
        let b = try needBoard(text, ctx)
        let l = try resolveLane(b, ctx, laneRef)
        let plan = Plan(edits: [OpEdit(l.start, l.end, "")], result: .obj(["lane": .str(l.title), "cards": .int(l.cards.count)]))
        // lumi-flow drops the lane (SPEC-QUADRO-VIVO §2.2); a flow left with no step goes
        if let w = boardFlowOf(text, b, ctx)?.without(l.title.str) {
            if w.removeAll {
                planBoardFlowMeta(text, ctx, plan, nil)
            } else if let n = w.flow {
                planBoardFlowMeta(text, ctx, plan, n)
            }
        }
        return plan
    }

    static func planLaneMove(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["lane", "to_index"])
        let laneRef = try LaneRef.decode(a.raw("lane"), "lane", pointer: false)!
        let toIndex = try a.int("to_index")
        let b = try needBoard(text, ctx)
        let l = try resolveLane(b, ctx, laneRef)
        let to = max(0, min(toIndex, b.lanes.count - 1))
        let plan = Plan(result: .obj(["lane": .str(l.title), "index": .int(to)]))
        if to == l.index { return plan }
        let (at, prefix) = laneInsertion(b, to, l)
        if at == l.start { return plan }
        plan.edits = [OpEdit(l.start, l.end, ""), OpEdit(at, at, prefix + laneBlock(b, l))]
        return plan
    }

    static func planLaneSetWip(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["lane", "limit"])
        let laneRef = try LaneRef.decode(a.raw("lane"), "lane", pointer: false)!
        let limit = try a.optInt("limit")
        if let limit, limit < 1 { throw errf(errInvalidArgs, "limit must be ≥ 1, or null to clear") }
        let b = try needBoard(text, ctx)
        let l = try resolveLane(b, ctx, laneRef)
        let cur = currentMeta(text, ctx)
        let w = wipMap(cur)
        var m: [GS: Int] = w
        let plan = Plan(result: .obj(["lane": .str(l.title), "limit": limit.map { JV.int($0) } ?? .null]))
        if let limit {
            if let old = w[l.title], old == limit { return plan }
            m[l.title] = limit
        } else {
            if m[l.title] == nil { return plan }
            m[l.title] = nil
        }
        var p = MetaPatch(set: .obj(["lumi-wip": JV.obj(pairs: m.keys.sorted().map { ($0, JV.int(m[$0]!)) })]))
        if m.isEmpty { p = MetaPatch(unset: ["lumi-wip"]) }
        withMeta(text, ctx, plan, p)
        return plan
    }
}
