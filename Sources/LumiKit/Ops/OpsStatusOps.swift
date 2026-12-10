import Foundation

// status.go (planner half): the status-aware semantics of the task and
// card ops — statusEdits, task.setStatus, card.setStatus (SPEC-PROJECTS §2).

extension Ops {
    /// Plan a status change on one line: the status character at
    /// line[box..<box+boxLen], the modifier right after it (only when mod
    /// is not nil), and the ✅/❌ stamps when ctx.stamp (entering DONE
    /// stamps ✅, entering CANCELLED stamps ❌, leaving either removes its
    /// stamp). Offsets in the result are absolute (lineStart added).
    static func statusEdits(_ line: GS, _ lineStart: Int, _ box: Int, _ boxLen: Int, _ curSym: GS, _ curMod: GS,
                            _ sym: GS, _ mod: GS?, _ from: TaskStatus, _ to: TaskStatus, _ ctx: OpCtx) -> [OpEdit] {
        var es: [OpEdit] = []
        if sym != curSym { es.append(OpEdit(lineStart + box, lineStart + box + boxLen, sym)) }
        if let mod, mod != curMod {
            let p = lineStart + box + boxLen
            es.append(OpEdit(p, p + curMod.count, mod))
        }
        if ctx.stampOn && from.type != to.type {
            let m = metaOf(line)
            var chg = MetaChange()
            if to.type == TaskStatus.done && m.done.isEmpty {
                chg.done = Nullable(set: true, s: ctx.todayDate)
            } else if to.type != TaskStatus.done && !m.done.isEmpty {
                chg.done = Nullable(set: true, null: true)
            }
            if to.type == TaskStatus.cancelled && m.cancelled.isEmpty {
                chg.cancelled = Nullable(set: true, s: ctx.todayDate)
            } else if to.type != TaskStatus.cancelled && !m.cancelled.isEmpty {
                chg.cancelled = Nullable(set: true, null: true)
            }
            if let le = try? planLineMeta(line, chg), !le.isEmpty { es += shift(le, lineStart) }
        }
        return es
    }

    /// The shared shape of task.setStatus / card.setStatus.
    struct StatusArgs {
        var symbol: GS?
        var cycle = false
        var modifier: GS?

        static let keys: [GS] = ["symbol", "cycle", "modifier"]

        init(_ a: OpArgs) throws {
            symbol = try a.optStr("symbol")
            cycle = try a.bool("cycle")
            modifier = try a.optStr("modifier")
        }

        /// Resolve the new symbol and modifier against the registry.
        func target(_ set: StatusSet, _ cur: GS) throws -> (GS, GS?) {
            if symbol != nil && cycle { throw errf(errInvalidArgs, "pass symbol or cycle, not both") }
            if symbol == nil && !cycle && modifier == nil { throw errf(errInvalidArgs, "pass symbol, cycle or modifier") }
            var sym = cur
            if let s = symbol {
                sym = s
                if GoStr.runeCount(sym) != 1 { throw errf(errInvalidArgs, "symbol is one character") }
                if parseCheckbox("[" + sym + "]", 0) == nil { throw errf(errInvalidArgs, "invalid symbol \"\(sym.str)\"") }
                if !set.known(sym) { throw errf(errInvalidArgs, "symbol \"\(sym.str)\" is not in the book's task statuses") }
            } else if cycle {
                sym = set.of(cur).next
            }
            if let m = modifier, !m.isEmpty, m.count != 1 || !isModifier(m[0]) {
                throw errf(errInvalidArgs, "modifier is one of ! ? * (or empty to clear)")
            }
            return (sym, modifier)
        }
    }

    static func planTaskSetStatus(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["task", "follow"] + StatusArgs.keys)
        let task = try LineAddr.decode(try a.obj("task", ["id", "h", "n"]))
        let sa = try StatusArgs(a)
        let follow = try followArg(a)
        try needMarkdown(ctx)
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, task, isTask, ctx)
        let (sym, mod) = try sa.target(ctx.statuses, ls[i].status)
        return try withTaskFollow(text, ls, i, ctx, follow, try planTaskStatusChange(text, ls, i, sym, mod, ctx))
    }

    static func planCardSetStatus(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["card", "follow"] + StatusArgs.keys)
        let addr = try CardAddr.decode(a.raw("card"), "card")
        let sa = try StatusArgs(a)
        let follow = try followArg(a)
        let b = try needBoard(text, ctx)
        let c = try resolveCard(b, ctx, addr)
        let set = ctx.statuses
        var cur: GS = " "
        if c.hasCheckbox { cur = c.status }
        let (sym, mod) = try sa.target(set, cur)
        return withCardFollow(text, b, c, ctx, follow, planCardStatusChange(b, c, sym, mod, ctx))
    }

    /// Set a card's status (a card without a checkbox gets
    /// `[<sym><mod>] `) with the same stamps and recurrence as tasks.
    static func planCardStatusChange(_ b: Board, _ c: Card, _ sym: GS, _ mod: GS?, _ ctx: OpCtx) -> Plan {
        let set = ctx.statuses
        let first = firstLine(b, c)
        var es: [OpEdit] = []
        let from = c.hasCheckbox ? set.of(c.status) : set.of(" ")
        let copy0 = set.of(sym).type == TaskStatus.done && !from.isDone ? nextCardOccurrence(b, c, ctx.todayDate) : nil
        let sctx = copy0 != nil ? ctx.stamped() : ctx // the completed occurrence keeps its ✅
        if c.hasCheckbox {
            let to = set.of(sym)
            es = statusEdits(first, c.start, c.checkOffset - c.start, c.checkLen, c.status, c.modifier, sym, mod, from, to, sctx)
        } else {
            let m = mod ?? ""
            es.append(OpEdit(c.textStart, c.textStart, "[" + sym + m + "] "))
            // stamps on the line as it will read after the insert
            let to = set.of(sym)
            let st = statusEdits(first, c.start, 0, 0, sym, m, sym, nil, from, to, sctx)
            if !st.isEmpty { es += st }
        }
        var idx = c.index, recurred = false
        if let copyText = copy0 {
            es.append(OpEdit(c.start, c.start, copyText + b.eol))
            idx = c.index + 1
            recurred = true
        }
        let after = OpsEdits.apply(b.text, mustNorm(b.text, es))
        let res = JV.obj(["checked": .bool(set.of(sym).isDone), "card": cardAddrIn(after, b.lanes[c.lane].title, c.lane, idx).jv])
        if let v = statusView(set, sym, modAfter(c.modifier, mod)) { res.set("status", v.jv) }
        if recurred { res.set("next", cardAddrIn(after, b.lanes[c.lane].title, c.lane, c.index).jv) }
        return Plan(edits: es, result: res)
    }

    static func modAfter(_ cur: GS, _ mod: GS?) -> GS { mod ?? cur }
}

extension OpCtx {
    /// Whether a card's status counts as finished.
    func cardDone(_ cd: Ops.Card) -> Bool { cd.hasCheckbox && statuses.of(cd.status).isDone }
}

// MARK: - Public marker reading for the app UI

/// A task marker read from one markdown line (`- [/!] text`): the status
/// symbol, its modifier and UTF-16 offsets into the line, resolved against
/// a registry.
public struct TaskMarker: Equatable, Sendable {
    /// The status character (` `, `x`, `/`, …).
    public var symbol: String
    /// "" or one of ! ? *
    public var modifier: String
    /// The resolved registry entry (unknown symbols are TODOs).
    public var status: TaskStatus
    /// UTF-16 range of the whole `[…]` checkbox in the line.
    public var boxRange: Range<Int>
    /// UTF-16 range of the status character.
    public var symbolRange: Range<Int>
    /// UTF-16 offset where the item text starts (after the checkbox and
    /// one space).
    public var contentStart: Int

    /// DONE or CANCELLED.
    public var isDone: Bool { status.isDone }
    /// False for NON_TASK markers (callout-like bullets).
    public var isTask: Bool { status.isTask }
    /// The modifier's description, when present.
    public var modifierInfo: TaskModifier? { modifier.isEmpty ? nil : TaskModifier.of(GS(modifier)) }
}

extension Ops {
    /// Read a markdown line's task marker (list item + checkbox, the same
    /// rule as the planners' scanner; fences and frontmatter are not
    /// considered). nil when the line is not a task.
    public static func taskMarker(_ line: String, statuses: [TaskStatus] = []) -> TaskMarker? {
        let s = GS(line)
        guard let m = reListItem.findIndex(s), let cb = parseCheckbox(s.from(m[1]), 0) else { return nil }
        let base = m[1]
        var cs = base + cb.end
        if cs < s.count && (s[cs] == ch(" ") || s[cs] == ch("\t")) { cs += 1 }
        return marker(s, cb, base, cs, StatusSet(statuses))
    }

    /// Read a board card's marker from its first line (`- [x!] text`).
    /// nil when the card has no checkbox.
    public static func cardMarker(_ line: String, statuses: [TaskStatus] = []) -> TaskMarker? {
        let s = GS(line)
        let im = itemMatch(s)
        guard im.ok, im.box >= 0, let cb = parseCheckbox(s, im.box - 1) else { return nil }
        return marker(s, cb, im.box - 1, im.n, StatusSet(statuses))
    }

    fileprivate static func marker(_ s: GS, _ cb: Checkbox, _ base: Int, _ contentStart: Int, _ set: StatusSet) -> TaskMarker {
        func u16(_ i: Int) -> Int { OpsEdits.utf16Len(s.upTo(i)) }
        let open = u16(base)
        return TaskMarker(symbol: cb.symbol.str, modifier: cb.modifier.str, status: set.of(cb.symbol),
                          boxRange: open..<u16(base + cb.end), symbolRange: u16(base + cb.box)..<u16(base + cb.box + cb.boxLen),
                          contentStart: u16(contentStart))
    }

    /// The status the toggle writes from `symbol` (nil for NON_TASK).
    public static func toggledSymbol(_ symbol: String, statuses: [TaskStatus] = []) -> String? {
        let set = StatusSet(statuses)
        let st = set.of(GS(symbol))
        if !st.isTask { return nil }
        return (st.isDone ? set.todoSymbol : set.doneSymbol).str
    }
}
