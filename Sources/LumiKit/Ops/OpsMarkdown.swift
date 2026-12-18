import Foundation

// markdown.go: task.*, outline.*, note.* (SPEC-OPS §7.1, §7.6, §7.7).

extension Ops {
    struct MdLine {
        var start = 0
        var cEnd = 0
        var end = 0
        var s: GS = ""
        var idx = 0
        /// Inside (or delimiting) a fenced code block, or frontmatter.
        var inFence = false
        var indent: GS = ""
        var item = false
        var marker: GS = ""
        /// Absolute offset of the item content (after marker / checkbox).
        var contentStart = 0
        var task = false
        /// Absolute offset of the checkbox (status) char.
        var box = -1
        var boxLen = 0
        var status: GS = ""
        var mod: GS = ""
        /// Done under the default registry (DONE / CANCELLED).
        var checked = false
        /// Heading level (0 when not a heading).
        var heading = 0
        var headingText: GS = ""
        var headingTextOffset = 0
    }

    static let reListItem = GoRegexp(#"^([ \t]*)([-*+]|\d{1,9}[.)])([ \t]+|$)"#)
    static let reHeading = GoRegexp(#"^(#{1,6})[ \t]+(.*?)[ \t]*#*[ \t]*$"#)

    static func scanMarkdown(_ t: GS) -> [MdLine] {
        let ls = splitLinesK(t)
        var out: [MdLine] = []
        out.reserveCapacity(ls.count)
        let fm = findFrontmatter(t)
        var fence = GS()
        for (i, l) in ls.enumerated() {
            var ml = MdLine(start: l.start, cEnd: l.cEnd, end: l.end, s: l.s, idx: i)
            if fm.ok && l.start < fm.end {
                ml.inFence = true
                out.append(ml)
                continue
            }
            let trim = GoStr.trimLeft(l.s, " \t")
            if !fence.isEmpty {
                ml.inFence = true
                if GoStr.hasPrefix(trim, fence) { fence = GS() }
                out.append(ml)
                continue
            }
            if GoStr.hasPrefix(trim, "```") || GoStr.hasPrefix(trim, "~~~") {
                fence = trim.upTo(3)
                ml.inFence = true
                out.append(ml)
                continue
            }
            var k = 0
            while k < l.s.count && (l.s[k] == ch(" ") || l.s[k] == ch("\t")) { k += 1 }
            ml.indent = l.s.upTo(k)
            if k == 0, let m = reHeading.findIndex(l.s) {
                ml.heading = m[3] - m[2]
                ml.headingText = l.s.s(m[4], m[5])
                ml.headingTextOffset = l.start + m[4]
            } else if let m = reListItem.findIndex(l.s) {
                ml.item = true
                ml.marker = l.s.s(m[4], m[5])
                var cs = m[1]
                let rest = l.s.from(cs)
                if let cb = parseCheckbox(rest, 0) {
                    ml.task = true
                    ml.box = l.start + cs + cb.box
                    ml.boxLen = cb.boxLen
                    ml.status = cb.symbol
                    ml.mod = cb.modifier
                    ml.checked = StatusSet.default.of(cb.symbol).isDone
                    cs += cb.end
                    if cs < l.s.count && (l.s[cs] == ch(" ") || l.s[cs] == ch("\t")) { cs += 1 }
                }
                ml.contentStart = l.start + cs
            }
            out.append(ml)
        }
        return out
    }

    /// A task or list item address (SPEC-OPS §5.2).
    struct LineAddr {
        var id: GS = ""
        var h: GS = ""
        var n = 0

        var jv: JV {
            let o = JV.emptyObj()
            if !id.isEmpty { o.set("id", .str(id)) }
            if !h.isEmpty { o.set("h", .str(h)) }
            o.set("n", .int(n))
            return o
        }

        static func decode(_ a: OpArgs?) throws -> LineAddr {
            guard let a else { return LineAddr() }
            return LineAddr(id: try a.str("id"), h: try a.str("h"), n: try a.int("n"))
        }
    }

    fileprivate static let lineAddrKeys: [GS] = ["id", "h", "n"]

    static func lineID(_ s: GS) -> GS {
        if let m = reTokID.find(maskCode(s)) { return m[1] }
        return GS()
    }

    static func lineAddrOf(_ ls: [MdLine], _ i: Int, _ want: (MdLine) -> Bool) -> LineAddr {
        let h = hash(ls[i].s)
        var n = 0
        for j in 0..<i where want(ls[j]) && hash(ls[j].s) == h { n += 1 }
        return LineAddr(id: lineID(ls[i].s), h: h, n: n)
    }

    static func isTask(_ l: MdLine) -> Bool { l.task && !l.inFence }
    fileprivate static func isItem(_ l: MdLine) -> Bool { l.item && !l.inFence }

    static func resolveLine(_ t: GS, _ ls: [MdLine], _ a: LineAddr, _ want: (MdLine) -> Bool, _ ctx: OpCtx) throws -> Int {
        func stale(_ msg: String) -> OpError {
            var e = errf(errStaleAddress, msg)
            e.details = .obj(["fresh": readOutline(t, ctx)])
            return e
        }
        if !a.id.isEmpty {
            var hit = -1
            for (i, l) in ls.enumerated() where want(l) && lineID(l.s) == a.id {
                if hit >= 0 {
                    var e = errf(errAmbiguous, "two lines carry ^\(a.id)")
                    e.details = .obj(["fresh": readOutline(t, ctx)])
                    throw e
                }
                hit = i
            }
            if hit < 0 { throw stale("no line carries ^\(a.id)") }
            return hit
        }
        if a.h.isEmpty { throw errf(errInvalidArgs, "address needs id or h") }
        var n = 0
        for (i, l) in ls.enumerated() where want(l) && hash(l.s) == a.h {
            if n == a.n { return i }
            n += 1
        }
        throw stale("no line matches the address")
    }

    /// The line index just past item i's nested lines.
    static func subtreeEnd(_ ls: [MdLine], _ i: Int) -> Int {
        let base = expandTabs(ls[i].indent).count
        var j = i + 1
        while j < ls.count {
            let l = ls[j]
            if GoStr.trimSpace(l.s).isEmpty {
                var k = j
                while k < ls.count && GoStr.trimSpace(ls[k].s).isEmpty { k += 1 }
                if k < ls.count && indentWidth(ls[k].s) > base {
                    j = k
                    continue
                }
                break
            }
            if indentWidth(l.s) <= base { break }
            j += 1
        }
        return j
    }

    fileprivate static func expandTabs(_ s: GS) -> GS { GoStr.replaceAll(s, "\t", "    ") }

    static func indentWidth(_ s: GS) -> Int {
        var w = 0
        for c in s.b {
            if c == ch(" ") { w += 1 } else if c == ch("\t") { w += 4 } else { return w }
        }
        return w
    }

    static func needMarkdown(_ ctx: OpCtx) throws {
        if ctx.kind == "canvas" { throw errf(errWrongKind, "op applies to markdown notes") }
    }

    // MARK: tasks

    static func taskResult(_ t: GS, _ ctx: OpCtx, _ lineIdx: Int) -> JV {
        let ls = scanMarkdown(t)
        if lineIdx < ls.count && isTask(ls[lineIdx]) {
            let l = ls[lineIdx]
            let set = ctx.statuses
            let res = JV.obj(["task": lineAddrOf(ls, lineIdx, isTask).jv, "checked": .bool(set.of(l.status).isDone)])
            if let v = statusView(set, l.status, l.mod) { res.set("status", v.jv) }
            return res
        }
        return .emptyObj()
    }

    static func planTaskToggle(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["task", "checked", "follow"])
        let task = try LineAddr.decode(try a.obj("task", lineAddrKeys))
        let checked = try a.optBool("checked")
        let follow = try followArg(a)
        try needMarkdown(ctx)
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, task, isTask, ctx)
        let set = ctx.statuses
        let cur = set.of(ls[i].status)
        if !cur.isTask { throw errf(errInvalidArgs, "[\(cur.symbol)] is not a task status; use task.setStatus") }
        let want = checked ?? !cur.isDone
        var sym = cur.symbol
        if want != cur.isDone { sym = want ? set.doneSymbol : set.todoSymbol }
        return try withTaskFollow(text, ls, i, ctx, follow, try planTaskStatusChange(text, ls, i, sym, nil, ctx))
    }

    /// Rewrite task i's status character (and modifier when mod != nil),
    /// stamp ✅/❌ when ctx.stamp, and insert the next occurrence of a
    /// recurring task that enters DONE (SPEC-DATES §3.4).
    static func planTaskStatusChange(_ text: GS, _ ls: [MdLine], _ i: Int, _ sym: GS, _ mod: GS?, _ ctx: OpCtx) throws -> Plan {
        let l = ls[i]
        let set = ctx.statuses
        let from = set.of(l.status), to = set.of(sym)
        let nx0 = to.type == TaskStatus.done && !from.isDone ? nextOccurrenceLines([l.s], ctx.todayDate) : nil
        // the completed occurrence of a recurring task keeps its ✅
        var es = statusEdits(l.s, l.start, l.box - l.start, l.boxLen, l.status, l.mod, sym, mod, from, to, nx0 != nil ? ctx.stamped() : ctx)
        var at = i
        var recurred = false
        if let nx = nx0 {
            let rel = l.box - l.start
            let c = nx[0].upTo(rel) + set.todoSymbol + nx[0].from(rel + l.boxLen)
            es.append(OpEdit(l.start, l.start, c + eolOf(text)))
            recurred = true
            at = i + 1
        }
        let plan = Plan(edits: es)
        let after = OpsEdits.apply(text, mustNorm(text, es))
        let res = taskResult(after, ctx, at)
        if recurred, let r = taskResult(after, ctx, i)["task"] { res.set("next", r) }
        plan.result = res
        return plan
    }

    /// Where a new block goes at the end of heading's section (or the
    /// document), and the separator needed.
    static func sectionInsert(_ t: GS, _ ls: [MdLine], _ heading: GS, _ wantList: Bool) throws -> (Int, GS) {
        var from = 0, to = ls.count
        var headLine = -1
        if !heading.isEmpty {
            for (i, l) in ls.enumerated() where l.heading > 0 && !l.inFence && l.headingText == heading {
                headLine = i
                from = i + 1
                var j = i + 1
                while j < ls.count {
                    if ls[j].heading > 0 && !ls[j].inFence && ls[j].heading <= l.heading {
                        to = j
                        break
                    }
                    j += 1
                }
                break
            }
            if headLine < 0 { throw errf(errStaleAddress, "heading \"\(heading)\" not found") }
        }
        var last = -1
        if from < to {
            for j in from..<to where !GoStr.trimSpace(ls[j].s).isEmpty { last = j }
        }
        let eol = eolOf(t)
        let at: Int
        if last >= 0 {
            at = ls[last].end
        } else if headLine >= 0 {
            at = ls[headLine].end
        } else {
            at = t.count
        }
        var pre = GS()
        if at > 0 && t[at - 1] != ch("\n") { pre = eol }
        let prevIsList = last >= 0 && (isItem(ls[last]) || (indentWidth(ls[last].s) > 0 && !ls[last].inFence))
        if last >= 0 && !(wantList && prevIsList) {
            pre += eol
        } else if last < 0 && headLine >= 0 {
            pre += eol
        }
        if at == 0 { pre = GS() }
        return (at, pre)
    }

    static func planTaskAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["text", "after", "heading", "checked"])
        let aText = try a.str("text")
        let afterArgs = try a.obj("after", lineAddrKeys)
        let after: LineAddr? = afterArgs == nil ? nil : try LineAddr.decode(afterArgs)
        let heading = try a.str("heading")
        let checked = try a.bool("checked")
        try needMarkdown(ctx)
        var body = oneLine(aText)
        if body.isEmpty { throw errf(errInvalidArgs, "text is empty") }
        if after != nil && !heading.isEmpty { throw errf(errInvalidArgs, "pass after or heading, not both") }
        if ctx.stampOn { body = appendTokenFirstLine(body, tokenText("created", ctx.todayDate)) }
        let box: GS = checked ? "x" : " "
        let ls = scanMarkdown(text)
        let eol = eolOf(text)
        var at = 0
        var pre = GS(), line = GS()
        if let after {
            let i = try resolveLine(text, ls, after, isTask, ctx)
            var end = subtreeEnd(ls, i)
            while end > i + 1 && GoStr.trimSpace(ls[end - 1].s).isEmpty { end -= 1 }
            at = ls[end - 1].end
            if at > 0 && text[at - 1] != ch("\n") { pre = eol }
            line = ls[i].indent + ls[i].marker + " [" + box + "] " + body
        } else {
            do {
                (at, pre) = try sectionInsert(text, ls, heading, true)
            } catch var e as OpError {
                e.details = .obj(["fresh": readOutline(text, ctx)])
                throw e
            }
            line = "- [" + box + "] " + body
        }
        let ins = pre + line + eol
        let afterText = OpsEdits.apply(text, [OpEdit(at, at, ins)])
        let idx = GoStr.count(afterText.upTo(at + pre.count), "\n")
        return Plan(edits: [OpEdit(at, at, ins)], result: taskResult(afterText, ctx, idx))
    }

    static func planTaskEdit(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["task", "text"])
        let task = try LineAddr.decode(try a.obj("task", lineAddrKeys))
        let aText = try a.str("text")
        try needMarkdown(ctx)
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, task, isTask, ctx)
        let l = ls[i]
        var next = oneLine(aText)
        if next.isEmpty { throw errf(errInvalidArgs, "text is empty; use task.delete") }
        let id = lineID(l.s)
        if !id.isEmpty && lineID(" " + next).isEmpty { next += " ^" + id }
        let plan = Plan()
        if let e = OpsEdits.diffRange(text.s(l.contentStart, l.cEnd), next, l.contentStart) { plan.edits = [e] }
        plan.result = taskResult(OpsEdits.apply(text, plan.edits), ctx, i)
        return plan
    }

    static func planTaskDelete(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["task"])
        let task = try LineAddr.decode(try a.obj("task", lineAddrKeys))
        try needMarkdown(ctx)
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, task, isTask, ctx)
        var end = subtreeEnd(ls, i)
        while end > i + 1 && GoStr.trimSpace(ls[end - 1].s).isEmpty { end -= 1 }
        var from = ls[i].start
        let to = ls[end - 1].end
        if to == text.count && !GoStr.hasSuffix(text, "\n") && from > 0 {
            from -= 1
            if from > 0 && text[from - 1] == ch("\r") { from -= 1 }
        }
        return Plan(edits: [OpEdit(from, to, "")],
                    result: .obj(["deleted": lineAddrOf(ls, i, isTask).jv, "lines": .int(end - i)]))
    }

    // MARK: outline (mind map)

    fileprivate static func indentUnit(_ ls: [MdLine]) -> GS {
        var best = GS()
        for l in ls {
            if !isItem(l) || l.indent.isEmpty { continue }
            if GoStr.hasPrefix(l.indent, "\t") { return "\t" }
            if best.isEmpty || l.indent.count < best.count { best = l.indent }
        }
        return best.isEmpty ? "  " : best
    }

    fileprivate static func prevSibling(_ ls: [MdLine], _ i: Int) -> Int {
        let w = indentWidth(ls[i].s)
        var j = i - 1
        while j >= 0 {
            let l = ls[j]
            defer { j -= 1 }
            if GoStr.trimSpace(l.s).isEmpty { continue }
            if !isItem(l) && indentWidth(l.s) <= w { return -1 }
            let lw = indentWidth(l.s)
            if isItem(l) && lw == w { return j }
            if lw < w { return -1 }
        }
        return -1
    }

    fileprivate static func nextSibling(_ ls: [MdLine], _ i: Int) -> Int {
        var j = subtreeEnd(ls, i)
        while j < ls.count && GoStr.trimSpace(ls[j].s).isEmpty { j += 1 }
        if j < ls.count && isItem(ls[j]) && indentWidth(ls[j].s) == indentWidth(ls[i].s) { return j }
        return -1
    }

    fileprivate static func itemResult(_ t: GS, _ i: Int) -> JV {
        let ls = scanMarkdown(t)
        if i >= 0 && i < ls.count && isItem(ls[i]) { return .obj(["item": lineAddrOf(ls, i, isItem).jv]) }
        return .emptyObj()
    }

    static func planOutlineAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["text", "after", "parent"])
        let aText = try a.str("text")
        let afterA = try a.obj("after", lineAddrKeys)
        let parentA = try a.obj("parent", lineAddrKeys)
        try needMarkdown(ctx)
        let body = oneLine(aText)
        if body.isEmpty { throw errf(errInvalidArgs, "text is empty") }
        if afterA != nil && parentA != nil { throw errf(errInvalidArgs, "pass after or parent, not both") }
        let ls = scanMarkdown(text)
        let eol = eolOf(text)
        var at = 0
        var pre = GS(), line = GS()
        func place(_ i: Int, _ indent: GS, _ marker: GS) {
            var end = subtreeEnd(ls, i)
            while end > i + 1 && GoStr.trimSpace(ls[end - 1].s).isEmpty { end -= 1 }
            at = ls[end - 1].end
            if at > 0 && text[at - 1] != ch("\n") { pre = eol }
            line = indent + marker + " " + body
        }
        if let afterA {
            let i = try resolveLine(text, ls, try LineAddr.decode(afterA), isItem, ctx)
            place(i, ls[i].indent, listMarker(ls[i].marker))
        } else if let parentA {
            let i = try resolveLine(text, ls, try LineAddr.decode(parentA), isItem, ctx)
            place(i, ls[i].indent + indentUnit(ls), listMarker(ls[i].marker))
        } else {
            (at, pre) = try sectionInsert(text, ls, "", true)
            line = "- " + body
        }
        let ins = pre + line + eol
        let afterText = OpsEdits.apply(text, [OpEdit(at, at, ins)])
        let idx = GoStr.count(afterText.upTo(at + pre.count), "\n")
        return Plan(edits: [OpEdit(at, at, ins)], result: itemResult(afterText, idx))
    }

    /// Bullets stay; ordered items continue as "1." (renderers renumber).
    fileprivate static func listMarker(_ m: GS) -> GS {
        if m == "-" || m == "*" || m == "+" { return m }
        return "1" + m.from(m.count - 1)
    }

    static func planOutlineIndent(_ text: GS, _ raw: JV?, _ ctx: OpCtx, _ outdent: Bool) throws -> Plan {
        let a = try OpArgs(raw, ["item"])
        let item = try LineAddr.decode(try a.obj("item", lineAddrKeys))
        try needMarkdown(ctx)
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, item, isItem, ctx)
        let unit = indentUnit(ls)
        let end = subtreeEnd(ls, i)
        var es: [OpEdit] = []
        if !outdent {
            if prevSibling(ls, i) < 0 { throw errf(errInvalidArgs, "the first item of a list cannot be indented") }
            for j in i..<end where !GoStr.trimSpace(ls[j].s).isEmpty {
                es.append(OpEdit(ls[j].start, ls[j].start, unit))
            }
        } else {
            if ls[i].indent.isEmpty { throw errf(errInvalidArgs, "a top-level item cannot be outdented") }
            for j in i..<end {
                let s = ls[j].s
                if GoStr.trimSpace(s).isEmpty { continue }
                var n = 0
                if GoStr.hasPrefix(s, unit) {
                    n = unit.count
                } else if GoStr.hasPrefix(s, "\t") {
                    n = 1
                } else {
                    let ul = expandTabs(unit).count
                    while n < s.count && n < ul && s[n] == ch(" ") { n += 1 }
                }
                if n > 0 { es.append(OpEdit(ls[j].start, ls[j].start + n, "")) }
            }
        }
        let afterText = OpsEdits.apply(text, es)
        return Plan(edits: es, result: itemResult(afterText, i))
    }

    static func planOutlineMove(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["item", "dir"])
        let item = try LineAddr.decode(try a.obj("item", lineAddrKeys))
        let dir = try a.str("dir")
        if dir != "up" && dir != "down" { throw errf(errInvalidArgs, "dir must be up or down") }
        try needMarkdown(ctx)
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, item, isItem, ctx)
        let eol = eolOf(text)
        func block(_ k: Int) -> (Int, Int) {
            var e = subtreeEnd(ls, k)
            while e > k + 1 && GoStr.trimSpace(ls[e - 1].s).isEmpty { e -= 1 }
            return (ls[k].start, ls[e - 1].end)
        }
        func withEOL(_ s: GS) -> GS { GoStr.hasSuffix(s, "\n") ? s : s + eol }
        var es: [OpEdit] = []
        var newLine = 0
        if dir == "up" {
            let p = prevSibling(ls, i)
            if p < 0 { return Plan(result: itemResult(text, i)) }
            let (f, t) = block(i)
            let src = text.s(f, t)
            if !GoStr.hasSuffix(src, "\n") {
                var f2 = f
                if f2 > 0 && text[f2 - 1] == ch("\n") {
                    f2 -= 1
                    if f2 > 0 && text[f2 - 1] == ch("\r") { f2 -= 1 }
                }
                es = [OpEdit(ls[p].start, ls[p].start, withEOL(src)), OpEdit(f2, t, "")]
            } else {
                es = [OpEdit(ls[p].start, ls[p].start, src), OpEdit(f, t, "")]
            }
            newLine = p
        } else {
            let n = nextSibling(ls, i)
            if n < 0 { return Plan(result: itemResult(text, i)) }
            let (f, t) = block(i)
            let (_, nt) = block(n)
            let src = text.s(f, t)
            var ins = src
            if !GoStr.hasSuffix(text.upTo(nt), "\n") {
                ins = eol + GoStr.trimSuffix(GoStr.trimSuffix(src, "\n"), "\r")
            }
            es = [OpEdit(f, t, ""), OpEdit(nt, nt, ins)]
            newLine = i + (subtreeEndTrim(ls, n) - subtreeEndTrim(ls, i))
        }
        let afterText = OpsEdits.apply(text, mustNorm(text, es))
        return Plan(edits: es, result: itemResult(afterText, newLine))
    }

    fileprivate static func subtreeEndTrim(_ ls: [MdLine], _ k: Int) -> Int {
        var e = subtreeEnd(ls, k)
        while e > k + 1 && GoStr.trimSpace(ls[e - 1].s).isEmpty { e -= 1 }
        return e
    }

    // MARK: note ops

    static func planNoteRead(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["lines"])
        let lines = try a.obj("lines", ["from", "to"])
        let ls = splitLinesK(text)
        let res = JV.obj(["kind": .str(kindOr(ctx)), "lines": .int(ls.count), "length": .int(OpsEdits.utf16Len(text)),
                          "hash": .str(hash(text))])
        if let lines {
            let from = Swift.max(1, try lines.int("from")), to = Swift.min(ls.count, try lines.int("to"))
            if from > to {
                res.set("text", .str(""))
            } else {
                res.set("text", .str(text.s(ls[from - 1].start, ls[to - 1].end)))
            }
            res.set("range", .arr([.int(from), .int(to)]))
        } else {
            res.set("text", .str(text))
        }
        if let m = currentMeta(text, ctx), !m.obj.isEmpty, !ctx.inline { res.set("meta", m) }
        return Plan(result: res)
    }

    fileprivate static func kindOr(_ ctx: OpCtx) -> GS { ctx.kind.isEmpty ? "markdown" : ctx.kind }

    static let reWikiLink = GoRegexp(#"!?\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|[^\]]*)?\]\]"#)
    static let reMdLink = GoRegexp(#"\[[^\]]*\]\(([^)\s]+)\)"#)
    static let reCallout = GoRegexp(#"^>[ \t]*\[!([A-Za-z-]+)\]([+-]?)[ \t]*(.*)$"#)

    /// note.outline's view: {headings, tasks, links, callouts}.
    static func readOutline(_ t: GS, _ ctx: OpCtx) -> JV {
        let ls = scanMarkdown(t)
        var occ: [GS: Int] = [:]
        var headings: [JV] = [], tasks: [JV] = [], links: [JV] = [], callouts: [JV] = []
        for (i, l) in ls.enumerated() {
            if l.inFence { continue }
            if l.heading > 0 {
                headings.append(.obj(["level": .int(l.heading), "text": .str(l.headingText), "line": .int(i + 1)]))
            } else if l.task {
                let h = hash(l.s)
                let addr = LineAddr(id: lineID(l.s), h: h, n: occ[h] ?? 0)
                occ[h, default: 0] += 1
                let tk = JV.obj(["addr": addr.jv, "text": .str(t.s(l.contentStart, l.cEnd)), "checked": .bool(ctx.statuses.of(l.status).isDone),
                                 "line": .int(i + 1), "depth": .int(indentWidth(l.s) / 2)])
                if let sv = statusView(ctx.statuses, l.status, l.mod) { tk.set("status", sv.jv) }
                let m = metaOf(l.s)
                if !m.isZero() { tk.set("meta", m.jv) }
                tasks.append(tk)
            }
            if let m = reCallout.find(l.s) {
                callouts.append(.obj(["kind": .str(GoStr.toLower(m[1])), "title": .str(m[3]), "fold": .str(m[2]), "line": .int(i + 1)]))
            }
            let masked = maskCode(l.s)
            for m in reWikiLink.findAllIndex(masked) {
                links.append(.obj(["target": .str(GoStr.trimSpace(l.s.s(m[2], m[3]))), "kind": .str("wiki"), "line": .int(i + 1)]))
            }
            for m in reMdLink.findAllIndex(masked) {
                links.append(.obj(["target": .str(l.s.s(m[2], m[3])), "kind": .str("md"), "line": .int(i + 1)]))
            }
        }
        return .obj(["headings": .arr(headings), "tasks": .arr(tasks), "links": .arr(links), "callouts": .arr(callouts)])
    }

    static func planNoteOutline(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        _ = try OpArgs(raw, [])
        try needMarkdown(ctx)
        return Plan(result: readOutline(text, ctx))
    }

    static func planNoteAppend(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["text", "heading"])
        let aText = try a.str("text")
        let heading = try a.str("heading")
        try needMarkdown(ctx)
        var body = GoStr.trim(GoStr.replacer([("\r\n", "\n"), ("\r", "\n")], aText), "\n")
        if GoStr.trimSpace(body).isEmpty { throw errf(errInvalidArgs, "text is empty") }
        let eol = eolOf(text)
        body = GoStr.replaceAll(body, "\n", eol)
        let ls = scanMarkdown(text)
        let at: Int, pre: GS
        do {
            (at, pre) = try sectionInsert(text, ls, heading, false)
        } catch var e as OpError {
            e.details = .obj(["fresh": readOutline(text, ctx)])
            throw e
        }
        let ins = pre + body + eol
        return Plan(edits: [OpEdit(at, at, ins)], result: .obj(["line": .int(GoStr.count(text.upTo(at) + pre, "\n") + 1)]))
    }

    static func planNoteEdit(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["edits"])
        let edits = try a.objList("edits", ["old_text", "new_text", "occurrence"]) ?? []
        if edits.isEmpty || edits.count > 50 { throw errf(errInvalidArgs, "1 to 50 edits") }
        var es: [OpEdit] = []
        for (k, e) in edits.enumerated() {
            let old = try e.str("old_text"), new = try e.str("new_text"), occurrence = try e.int("occurrence")
            if old.isEmpty { throw errf(errInvalidArgs, "edit \(k): old_text is empty") }
            var hits: [Int] = []
            var i = 0
            while true {
                let j = GoStr.index(text.from(i), old)
                if j < 0 { break }
                hits.append(i + j)
                i += j + 1
            }
            let fresh = JV.obj(["hash": .str(hash(text)), "length": .int(OpsEdits.utf16Len(text))])
            if hits.isEmpty {
                var x = errf(errStaleAddress, "edit \(k): old_text not found")
                x.details = .obj(["fresh": fresh])
                throw x
            }
            var pos = hits[0]
            if occurrence > 0 {
                if occurrence > hits.count {
                    var x = errf(errStaleAddress, "edit \(k): occurrence \(occurrence) not found")
                    x.details = .obj(["fresh": fresh])
                    throw x
                }
                pos = hits[occurrence - 1]
            } else if hits.count > 1 {
                throw OpError(code: errAmbiguous.str, message: "old_text occurs more than once; pass occurrence",
                              details: .obj(["edit": .int(k), "occurrences": .int(hits.count), "fresh": fresh]))
            }
            if let d = OpsEdits.diffRange(old, new, pos) { es.append(d) }
        }
        guard let n = try? OpsEdits.normalize(text, es) else { throw errf(errInvalidArgs, "edits overlap") }
        return Plan(edits: n, result: .obj(["edits": .int(n.count)]))
    }

    static func planNoteMetaSet(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["set", "unset"])
        let p = MetaPatch(set: try a.map("set") ?? .emptyObj(), unset: try a.strList("unset") ?? [])
        if ctx.kind == "canvas" { throw errf(errWrongKind, "canvases have no frontmatter") }
        try validateMetaPatch(p)
        try checkIssueType(text, ctx, p)
        try IssueLinks.checkMetaSet(text, ctx, p)
        let plan = Plan(result: .obj(["keys": .int(p.sets.obj.count + p.unset.count)]))
        withMeta(text, ctx, plan, p)
        return plan
    }

    /// markdown.go checkIssueType (registry 1.10.0, LUMI-289,
    /// SPEC-PROJECTS-V2 §4.2): `type` on an issue (`lumi: issue`, already
    /// or in the same patch) must name a type of the book's issue_types
    /// (the defaults when unset) and is written as its id; on any other
    /// note it is a free string.
    static func checkIssueType(_ text: GS, _ ctx: OpCtx, _ p: MetaPatch) throws {
        guard let v = p.sets["type"] else { return }
        guard v.isStr, !v.s.str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw errf(errInvalidArgs, "type is a non-empty string")
        }
        var lumi = currentMeta(text, ctx)?["lumi"].flatMap { $0.isStr ? $0.s.str : nil } ?? ""
        if let l = p.sets["lumi"], l.isStr { lumi = l.s.str }
        guard lumi == "issue" else { return }
        let (reg, msg) = P2Registry.make(statuses: ctx.p2?.statuses ?? [], types: ctx.p2?.types ?? [])
        guard let reg else { throw errf(errInvalidArgs, "ctx.issue_types: \(msg)") }
        guard let t = reg.type(v.s.str) else {
            throw errf(errInvalidArgs, "type \"\(v.s.str)\" is not one of the book's issue types")
        }
        p.sets.set("type", .str(GS(t.id)))
    }
}
