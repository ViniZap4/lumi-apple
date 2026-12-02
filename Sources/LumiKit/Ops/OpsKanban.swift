import Foundation

// kanban.go: the Obsidian Kanban parser (byte-offset port of web-client
// src/lib/kanban/kanban.ts; lossless segments, SPEC-PARTE2 §5).

extension Ops {
    static func splitLinesK(_ text: GS) -> [KLine] {
        var out: [KLine] = []
        var i = 0
        while i < text.count {
            let nl = GoStr.indexByte(text, 0x0A, from: i)
            var end = text.count, cEnd = text.count
            if nl >= 0 {
                end = nl + 1
                cEnd = nl
            }
            if cEnd > i && text[cEnd - 1] == 0x0D { cEnd -= 1 }
            out.append(KLine(start: i, cEnd: cEnd, end: end, s: text.s(i, cEnd)))
            i = end
        }
        return out
    }

    static let reFMOpen = GoRegexp(#"^---[ \t]*$"#)
    static let reFMClose = GoRegexp(#"^(?:---|\.\.\.)[ \t]*$"#)
    static let reLane = GoRegexp(#"^##(?:[ \t]+(.*?))?[ \t]*$"#)
    static let reSettings = GoRegexp(#"^%%[ \t]*kanban:settings"#)
    /// An indented non-blank line (an orphan continuation).
    static let reIndentedText = GoRegexp(#"^[ \t]+\S"#)
    static let reArchive = GoRegexp(#"^\*\*\*[ \t]*$"#)
    static let reComplete = GoRegexp(#"^\*\*Complete\*\*[ \t]*$"#)
    static let reBlank = GoRegexp(#"^[ \t]*$"#)
    static let reIndented = GoRegexp(#"^[ \t]+\S"#)
    static let reFormat = GoRegexp(#"(?m)^kanban-plugin:[ \t]*['"]?(board|basic)['"]?[ \t]*\r?$"#)
    static let reSettingsE = GoRegexp(#"%%[ \t]*$"#)

    /// ITEM = /^([-*+])[ \t]+(?:\[(.)\](?=[ \t]|$)[ \t]?)?/: match length,
    /// marker, checkbox char offset (-1) and its byte length.
    static func itemMatch(_ s: GS) -> (n: Int, marker: GS, box: Int, boxLen: Int, ok: Bool) {
        if s.isEmpty || (s[0] != ch("-") && s[0] != ch("*") && s[0] != ch("+")) {
            return (0, "", -1, 0, false)
        }
        var i = 1
        while i < s.count && (s[i] == ch(" ") || s[i] == ch("\t")) { i += 1 }
        if i == 1 { return (0, "", -1, 0, false) }
        var n = i
        let marker = s.upTo(1)
        var box = -1, boxLen = 0
        if i < s.count && s[i] == ch("[") {
            let (r, sz) = GoStr.decodeRune(s, i + 1)
            if sz > 0 && r != 0x0A && r != 0x0D && r < 0x10000 && r != GoStr.runeError {
                let j = i + 1 + sz
                if j < s.count && s[j] == ch("]") && (j + 1 == s.count || s[j + 1] == ch(" ") || s[j + 1] == ch("\t")) {
                    box = i + 1
                    boxLen = sz
                    n = j + 1
                    if n < s.count && (s[n] == ch(" ") || s[n] == ch("\t")) { n += 1 }
                }
            }
        }
        return (n, marker, box, boxLen, true)
    }

    static func kanbanFormatOf(_ fm: GS) -> GS {
        if let m = reFormat.find(fm) { return m[1] }
        return ""
    }

    /// Whether a whole file is a kanban board.
    static func isKanbanText(_ text: GS) -> Bool {
        let ls = splitLinesK(text)
        if ls.isEmpty || !reFMOpen.matches(ls[0].s) { return false }
        var i = 1
        while i < ls.count {
            if reFMClose.matches(ls[i].s) {
                return !kanbanFormatOf(text.s(ls[0].end, ls[i].start)).isEmpty
            }
            i += 1
        }
        return false
    }

    static func commonIndent(_ lines: [GS]) -> GS {
        var ind: GS?
        for l in lines {
            if reBlank.matches(l) { continue }
            var k = 0
            while k < l.count && (l[k] == ch(" ") || l[k] == ch("\t")) { k += 1 }
            let m = l.upTo(k)
            guard let cur = ind else {
                ind = m
                continue
            }
            var j = 0
            while j < cur.count && j < m.count && cur[j] == m[j] { j += 1 }
            ind = cur.upTo(j)
        }
        return ind ?? ""
    }

    /// Parse a board (whole file or frontmatter-less body).
    static func parseKanban(_ text: GS) -> Board {
        let lines = splitLinesK(text)
        let b = Board()
        b.text = text
        b.eol = eolOf(text)
        b.settings = (-1, -1)
        var li = 0
        if !lines.isEmpty && reFMOpen.matches(lines[0].s) {
            var j = 1
            while j < lines.count {
                if reFMClose.matches(lines[j].s) {
                    b.frontEnd = lines[j].end
                    b.format = kanbanFormatOf(text.s(lines[0].end, lines[j].start))
                    li = j + 1
                    break
                }
                j += 1
            }
        }
        var footerLine = lines.count
        var j0 = li
        while j0 < lines.count {
            if reSettings.matches(lines[j0].s) || reArchive.matches(lines[j0].s) {
                footerLine = j0
                break
            }
            j0 += 1
        }
        b.footerStart = text.count
        if footerLine < lines.count { b.footerStart = lines[footerLine].start }
        var js = footerLine
        while js < lines.count {
            if !reSettings.matches(lines[js].s) {
                js += 1
                continue
            }
            var k = js
            var m = js + 1
            while m < lines.count {
                k = m
                if reSettingsE.matches(lines[m].s) { break }
                m += 1
            }
            b.settings = (lines[js].start, lines[k].end)
            // A settings opener on the last line has no inner lines (k == j).
            if b.format.isEmpty && k > js {
                let inner = text.s(lines[js].end, lines[k].start)
                let o = GoStr.indexByte(inner, ch("{")), c = GoStr.lastIndexByte(inner, ch("}"))
                if o >= 0 && c > o, let v = try? JSONText.parse(inner.s(o, c + 1)), v.isObj {
                    if let f = v["kanban-plugin"], f.isStr, f.s == "board" || f.s == "basic" {
                        b.format = f.s
                    }
                }
            }
            break
        }

        var markers: [GS: Int] = [:]
        var markerOrder: [GS] = []
        var firstLane = li
        while firstLane < footerLine && !reLane.matches(lines[firstLane].s) { firstLane += 1 }
        b.preambleEnd = b.footerStart
        if firstLane < footerLine { b.preambleEnd = lines[firstLane].start }
        var j = firstLane
        while j < footerLine {
            let h = lines[j]
            let m = reLane.find(h.s)!
            let title = m[1]
            var ts = h.cEnd
            if !title.isEmpty { ts = h.start + 2 + GoStr.index(h.s.from(2), title) }
            let lane = Lane()
            lane.index = b.lanes.count
            lane.title = title
            lane.start = h.start
            lane.end = h.end
            lane.headingEnd = h.end
            lane.titleStart = ts
            lane.titleEnd = ts + title.count
            j += 1
            while j < footerLine && !reLane.matches(lines[j].s) {
                let l = lines[j]
                let im = itemMatch(l.s)
                if !im.ok {
                    if reComplete.matches(l.s) { lane.complete = true }
                    j += 1
                    continue
                }
                var last = j, k = j + 1
                while k < footerLine {
                    if reIndented.matches(lines[k].s) {
                        last = k
                        k += 1
                        continue
                    }
                    if reBlank.matches(lines[k].s) {
                        var nn = k
                        while nn < footerLine && reBlank.matches(lines[nn].s) { nn += 1 }
                        if nn < footerLine && reIndented.matches(lines[nn].s) && !reLane.matches(lines[nn].s) {
                            k = nn
                            continue
                        }
                    }
                    break
                }
                var cont: [GS] = []
                if j + 1 <= last {
                    for x in (j + 1)...last { cont.append(lines[x].s) }
                }
                let ind = commonIndent(cont)
                if !ind.isEmpty && b.indent.isEmpty { b.indent = ind }
                var tl: [GS] = [l.s.from(im.n)]
                for c in cont {
                    if GoStr.hasPrefix(c, ind) {
                        tl.append(c.from(ind.count))
                    } else {
                        tl.append(GoStr.trimLeft(c, " \t"))
                    }
                }
                let cd = Card()
                cd.index = lane.cards.count
                cd.lane = lane.index
                cd.start = l.start
                cd.end = lines[last].end
                cd.raw = text.s(l.start, lines[last].end)
                cd.marker = im.marker
                cd.hasCheckbox = im.box >= 0
                cd.checkOffset = -1
                cd.textStart = l.start + im.n
                cd.textEnd = lines[last].cEnd
                cd.text = GoStr.join(tl, "\n")
                cd.indent = ind
                if im.box >= 0 {
                    cd.checkOffset = l.start + im.box
                    cd.checkLen = im.boxLen
                    cd.checked = l.s.s(im.box, im.box + im.boxLen) != " "
                }
                if markers[im.marker] == nil { markerOrder.append(im.marker) }
                markers[im.marker, default: 0] += 1
                lane.cards.append(cd)
                j = last + 1
            }
            lane.end = text.count
            if j < lines.count { lane.end = lines[j].start }
            b.lanes.append(lane)
        }
        b.marker = "-"
        var best = 0
        for mk in markerOrder where markers[mk]! > best {
            b.marker = mk
            best = markers[mk]!
        }
        if b.indent.isEmpty { b.indent = "\t" }
        return b
    }

    /// A card in plugin style (kanban.ts cardLines).
    static func cardLines(_ text0: GS, _ checked: Bool, _ marker: GS, _ indent: GS, _ eol: GS) -> GS {
        let text = GoStr.replacer([("\r\n", "\n"), ("\r", "\n")], text0)
        let parts = GoStr.split(text, "\n")
        let box: GS = checked ? "x" : " "
        var out: [GS] = [marker + " [" + box + "] " + parts[0]]
        for r in parts.dropFirst() { out.append(indent + r) }
        return GoStr.join(out, eol)
    }

    /// A fresh board file (kanban.ts buildKanban); `complete` names the
    /// lanes carrying the `**Complete**` flag.
    static func buildKanban(_ lanes: [GS], _ complete: Set<GS>) -> GS {
        var sb: GS = "---\n\nkanban-plugin: board\n\n---\n\n"
        for l in lanes {
            sb += "## " + l + "\n\n"
            if complete.contains(l) { sb += "**Complete**\n" }
            sb += "\n\n"
        }
        sb += "\n\n%% kanban:settings\n```\n{\"kanban-plugin\":\"board\"}\n```\n%%"
        return sb
    }

    // MARK: the low-level planner (kanban-edits.ts)

    static func cardBody(_ b: Board, _ c: Card) -> GS { b.text.s(c.start, c.textEnd) }

    static func cardDeleteRange(_ b: Board, _ c: Card) -> (Int, Int) {
        if c.end > c.textEnd { return (c.start, c.end) }
        var from = c.start
        let t = b.text
        if from > 0 && t[from - 1] == 0x0A {
            if from > 1 && t[from - 2] == 0x0D {
                from -= 2
            } else {
                from -= 1
            }
        }
        return (from, c.end)
    }

    struct Insertion {
        var at: Int
        var before: GS
        var after: GS
    }

    static func cardInsertion(_ b: Board, _ lane: Lane, _ index: Int, _ skip: Card?) -> Insertion {
        let eol = b.eol, t = b.text
        let list = lane.cards.filter { $0 !== skip }
        let i = max(0, min(index, list.count))
        if i < list.count { return Insertion(at: list[i].start, before: "", after: eol) }
        if let last = list.last {
            if last.end > last.textEnd { return Insertion(at: last.end, before: "", after: eol) }
            return Insertion(at: last.end, before: eol, after: "")
        }
        var at = lane.headingEnd
        if at == lane.start || (at == t.count && !GoStr.hasSuffix(t, "\n")) {
            return Insertion(at: t.count, before: eol + eol, after: "")
        }
        var blank = false
        if at < lane.end {
            let la = lineAt(t, at)
            if reBlank.matches(t.s(la.start, la.cEnd)) {
                blank = true
                at = la.next
            }
        }
        if at < lane.end {
            let la = lineAt(t, at)
            if reComplete.matches(t.s(la.start, la.cEnd)) { at = la.next }
        }
        // Indented lines with no card above them (and blank lines before
        // more of them) would become the new card's continuation lines.
        var p = at
        while p < lane.end {
            let la = lineAt(t, p)
            let l = t.s(la.start, la.cEnd)
            if reIndentedText.matches(l) {
                at = la.next
                blank = true
            } else if !reBlank.matches(l) {
                break
            }
            p = la.next
        }
        let eofNoBreak = at == t.count && t.count > 0 && !GoStr.hasSuffix(t, "\n")
        var before: GS = eofNoBreak ? eol : ""
        if !blank { before += eol }
        let after: GS = eofNoBreak ? "" : eol
        return Insertion(at: at, before: before, after: after)
    }

    static func laneInsertion(_ b: Board, _ index: Int, _ skip: Lane?) -> (Int, GS) {
        let list = b.lanes.filter { $0 !== skip }
        let i = max(0, min(index, list.count))
        if i < list.count { return (list[i].start, "") }
        var at = b.preambleEnd
        if let last = list.last { at = last.end }
        let before = b.text.upTo(at)
        let eol = b.eol
        if before.isEmpty || GoStr.hasSuffix(before, eol + eol) { return (at, "") }
        if GoStr.hasSuffix(before, "\n") { return (at, eol) }
        return (at, eol + eol)
    }

    static func laneBlock(_ b: Board, _ l: Lane) -> GS {
        let eol = b.eol
        var raw = b.text.s(l.start, l.end)
        if !GoStr.hasSuffix(raw, "\n") { raw += eol }
        if !GoStr.hasSuffix(raw, eol + eol) { raw += eol }
        return raw
    }
}
