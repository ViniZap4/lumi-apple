import Foundation

// links_ops.go: links.convert and note.move (SPEC-OPS §7.8; the links
// contract of 2026-12-02). Multi-note planners over the book: `notes`
// holds the texts they may rewrite, `paths` every file. One minimal hunk
// per link.

extension Ops {
    /// Every file of the book: `paths`, then the notes handed over that
    /// are not listed (sorted).
    static func linkFiles(_ input: MultiIn) -> [GS] {
        var seen = Set<GS>()
        var out: [GS] = []
        for p in input.paths where !seen.contains(p) {
            seen.insert(p)
            out.append(p)
        }
        var extra: [GS] = []
        for p in input.notes.keys where !seen.contains(p) {
            seen.insert(p)
            extra.append(p)
        }
        extra.sort()
        return out + extra
    }

    static func linkBodyStart(_ text: GS, _ ctx: OpCtx) -> Int {
        if !ctx.inline { return 0 }
        let b = findFrontmatter(text)
        return b.ok ? b.end : 0
    }

    /// A note's title for a link label: frontmatter `title`, else the stem.
    static func linkNoteTitle(_ input: MultiIn, _ p: GS, _ ctx: OpCtx) -> GS {
        if let n = input.notes[p] {
            let meta = ctx.inline ? readFrontmatter(n.text) : n.meta
            if let t = meta?["title"], t.isStr, !GoStr.trimSpace(t.s).isEmpty { return oneLine(t.s) }
        }
        return linkStem(p)
    }

    static func isMarkdownNote(_ p: GS) -> Bool { GoStr.hasSuffix(GoStr.toLower(p), ".md") }

    static func linkDiffEdit(_ text: GS, _ from: Int, _ to: Int, _ repl: GS) -> OpEdit? {
        OpsEdits.diffRange(text.s(from, to), repl, from)
    }

    /// Go `path.Ext`.
    static func pathExt(_ p: GS) -> GS {
        var i = p.count - 1
        while i >= 0 && p[i] != ch("/") {
            if p[i] == ch(".") { return p.from(i) }
            i -= 1
        }
        return ""
    }

    // MARK: links.convert

    struct LinkTargetArg {
        var line: Int?
        var col: Int?
        var text: GS?
    }

    static func planLinksConvert(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["to", "scope", "note", "targets", "include_embeds", "part", "dry_run"])
        var to = try a.str("to")
        let scope = try a.str("scope"), anote = try a.str("note")
        let includeEmbeds = try a.bool("include_embeds")
        let targetList = try a.objList("targets", ["line", "col", "text"])
        let targets: [LinkTargetArg] = try (targetList ?? []).map {
            LinkTargetArg(line: try $0.optInt("line"), col: try $0.optInt("col"), text: try $0.optStr("text"))
        }
        let dryRun = try a.bool("dry_run")
        switch try a.str("part") {
        case "", "body":
            break
        case "frontmatter":
            // SPEC-OPS §7.8: the frontmatter reference migration (OpsRefPaths.swift)
            if !to.isEmpty && to != linkStyleMarkdown {
                throw errf(errInvalidArgs, "part frontmatter converts to markdown only: lumi never writes a wikilink into frontmatter")
            }
            if targetList != nil || includeEmbeds {
                throw errf(errInvalidArgs, "part frontmatter takes no targets or include_embeds")
            }
            return try planRefConvert(input, scope, anote, dryRun, ctx)
        default:
            throw errf(errInvalidArgs, "part must be body or frontmatter")
        }
        if to.isEmpty { to = linkStyleMarkdown }
        if to != linkStyleMarkdown && to != linkStyleWiki { throw errf(errInvalidArgs, "to must be markdown or wiki") }
        var notes: [GS] = []
        switch scope {
        case "note":
            if anote.isEmpty { throw errf(errInvalidArgs, "scope note needs note") }
            if input.notes[anote] == nil { throw errf(errNotFound, "note \"\(anote)\" not found") }
            notes = [anote]
        case "book":
            if !anote.isEmpty { throw errf(errInvalidArgs, "scope book takes no note") }
            notes = input.notes.keys.filter(isMarkdownNote).sorted()
        default:
            throw errf(errInvalidArgs, "scope must be note or book")
        }
        for tg in targets where tg.text == nil && (tg.line == nil || tg.col == nil) {
            throw errf(errInvalidArgs, "a target is {line, col} or {text}")
        }
        let ix = LinkIndex(linkFiles(input))
        var steps: [RawStep] = []
        var converted = 0, changed = 0
        var skipped: [JV] = []
        for np in notes {
            guard let n = input.notes[np] else { continue }
            if !isMarkdownNote(np) { throw errf(errWrongKind, "\(np) is not a markdown note") }
            let text = n.text
            var es: [OpEdit] = []
            for l in scanLinks(text, linkBodyStart(text, ctx)) {
                if !targets.isEmpty && !linkTargetMatches(text, l, targets) { continue }
                let src = text.s(l.start, l.end)
                func skip(_ reason: GS) {
                    let (line, _) = linkLineCol(text, l.start)
                    skipped.append(.obj(pairs: [("note", .str(np)), ("line", .num(Double(line))), ("text", .str(src)),
                                                ("reason", .str(reason))]))
                }
                if to == linkStyleMarkdown {
                    if !l.wiki || l.target.isEmpty { continue }
                    if l.embed && !includeEmbeds { continue }
                    guard let (tp, amb) = ix.resolve(np, l.target, nil) else {
                        skip("missing")
                        continue
                    }
                    if amb {
                        skip("ambiguous")
                        continue
                    }
                    if l.embed {
                        guard let full = ix.fullWikiTarget(np, tp) else {
                            skip("unsupported")
                            continue
                        }
                        if let e = linkDiffEdit(text, l.targetStart, l.targetEnd, full) {
                            es.append(e)
                            converted += 1
                        }
                        continue
                    }
                    var label = GoStr.trimSpace(l.alias)
                    if label.isEmpty && l.hasFrag {
                        label = l.frag
                        if GoStr.hasPrefix(label, "^") {
                            label = ""
                        } else {
                            let h = GoStr.lastIndexByte(label, ch("#"))
                            if h >= 0 { label = GoStr.trimSpace(label.from(h + 1)) }
                        }
                    }
                    if label.isEmpty { label = linkNoteTitle(input, tp, ctx) }
                    let repl = markdownLink(np, tp, label, l.frag, l.hasFrag)
                    if let e = linkDiffEdit(text, l.start, l.end, repl) {
                        es.append(e)
                        converted += 1
                    }
                    continue
                }
                // to wiki: internal markdown links (not images)
                if l.wiki || l.embed || !isInternalDest(l.dest) { continue }
                guard let tp = ix.resolveMarkdown(np, l.dest) else {
                    skip("missing")
                    continue
                }
                let (_, rawFrag, hasFrag) = mdDestParts(l.dest)
                var frag = unescapeMD(rawFrag)
                let (d, ch2) = decodePercent(frag)
                if ch2 { frag = d }
                let label = unescapeMD(l.label)
                guard let repl = ix.wikiLink(np, tp, label, frag, hasFrag), !(hasFrag && !wikiSafeFrag(frag)) else {
                    skip("unsupported")
                    continue
                }
                if let e = linkDiffEdit(text, l.start, l.end, repl) {
                    es.append(e)
                    converted += 1
                }
            }
            if !es.isEmpty {
                changed += 1
                steps.append(RawStep(note: np, text: text, edits: es))
            }
        }
        let res = JV.obj(pairs: [("converted", .num(Double(converted))), ("notes_changed", .num(Double(changed))),
                                 ("skipped", .arr(skipped))])
        return (steps, res)
    }

    static func wikiSafeFrag(_ f: GS) -> Bool { !GoStr.containsAny(f, "|[]\r\n") }

    static func linkTargetMatches(_ text: GS, _ l: LinkRef, _ ts: [LinkTargetArg]) -> Bool {
        let src = text.s(l.start, l.end)
        let (line, col) = linkLineCol(text, l.start)
        let endCol = col + OpsEdits.utf16Len(src)
        for t in ts {
            if let tt = t.text, tt == src { return true }
            if let tl = t.line, let tc = t.col, tl == line, tc >= col, tc < endCol { return true }
        }
        return false
    }

    // MARK: note.move

    static func planNoteMove(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["path", "to", "relink"])
        let apath = try a.str("path"), ato = try a.str("to")
        var own = false
        if let v = raw?["relink"] { // null, "" and unknown values are refused, not defaulted
            guard v.isStr, v.s == "all" || v.s == "own" else { throw errf(errInvalidArgs, "relink must be all or own") }
            own = v.s == "own"
        }
        var from = try cleanPath(apath, "")
        var ok = input.notes[from] != nil
        if !ok && pathExt(from).isEmpty {
            from += ".md"
            ok = input.notes[from] != nil
        }
        if !ok { throw errf(errNotFound, "note \"\(apath)\" not found") }
        let ext = pathExt(from)
        var to = GoStr.trimSpace(ato)
        if GoStr.hasSuffix(to, "/") { to += pathBase(from) }
        to = try cleanPath(to, "")
        let te = GoStr.toLower(pathExt(to))
        if te == GoStr.toLower(ext) {
        } else if te == ".md" || te == ".canvas" {
            throw errf(errInvalidArgs, "a move cannot change the note kind (keep \(ext))")
        } else {
            to += ext
        }
        if to == from { throw errf(errInvalidArgs, "the note is already at \(to)") }
        if exists(input, to) { throw errf(errConflict, "\(to) exists") }
        let files = linkFiles(input)
        let oldIx = LinkIndex(files)
        let newIx = LinkIndex(files.map { $0 == from ? to : $0 })
        let mapPath: (GS) -> GS = { $0 == from ? to : $0 }
        // Notes that moved earlier in the request with relink "own": the links
        // between them and this one still name the paths before the request.
        var before: [GS: GS] = [:] // path now → path before the request
        for p in ctx.moved.isEmpty ? [] : files {
            var o = p
            for m in ctx.moved.reversed() where o == m.to { o = m.from }
            if o != p { before[p] = o }
        }
        let notes = input.notes.keys.sorted { x, y in
            if (x == from) != (y == from) { return x == from }
            return x < y
        }
        // frontmatter reference keys, kind-scoped (SPEC-PROJECTS-V2 §3.4)
        var oldKind: [GS: LinkIndex] = [:], newKind: [GS: LinkIndex] = [:]
        func kindIx(_ kind: GS, _ after: Bool) -> LinkIndex {
            if let ix = after ? newKind[kind] : oldKind[kind] { return ix }
            var ps = kindPaths(input, ctx, kind)
            if after { ps = ps.map(mapPath) }
            let ix = LinkIndex(ps)
            if after { newKind[kind] = ix } else { oldKind[kind] = ix }
            return ix
        }
        let views = [MoveView(ix: oldIx, kind: { kindIx($0, false) }, mapPath: mapPath)]
        var ownViews = views
        var canvasFrom = [from: to] // canvas file nodes of the moved note
        if !before.isEmpty, before[from] == nil {
            // The moved note's text was written before the request: read its
            // links against the paths of that time first.
            var now: [GS: GS] = [:]
            for (p, o) in before {
                now[o] = p
                if o != from { canvasFrom[o] = p }
            }
            var origKind: [GS: LinkIndex] = [:]
            ownViews.insert(MoveView(ix: LinkIndex(files.map { before[$0] ?? $0 }), kind: { kind in
                if let ix = origKind[kind] { return ix }
                let ix = LinkIndex(kindPaths(input, ctx, kind).map { before[$0] ?? $0 })
                origKind[kind] = ix
                return ix
            }, mapPath: { mapPath(now[$0] ?? $0) }), at: 0)
        }
        var steps: [RawStep] = []
        var rewritten: [JV] = [], left: [JV] = []
        for np in notes {
            guard let n = input.notes[np] else { continue }
            var es: [OpEdit] = []
            var mp: MetaPatch?
            var cur: JV?
            var refs = 0
            if GoStr.hasSuffix(GoStr.toLower(np), ".canvas") {
                es = canvasFileRewrites(n.text, np == from ? canvasFrom : [from: to])
            } else if isMarkdownNote(np) {
                let vs = np == from ? ownViews : views
                es = moveRewrites(n.text, linkBodyStart(n.text, ctx), np, mapPath(np), vs, newIx) { b, _, _ in np == from || b == from }
                cur = noteMeta(n, ctx)
                let chs = moveRefRewrites(cur, np, mapPath(np), vs, { kindIx($0, true) }) { np == from || $0 == from }
                if !chs.isEmpty {
                    let (fe, p) = planRefChanges(n.text, ctx.inline, cur, chs)
                    es = fe + es
                    mp = p
                    refs = chs.count
                }
            }
            if mp == nil { cur = nil }
            var c = es.count // inline: frontmatter values are hunks too
            if mp != nil { c += refs } // external: one meta value each
            if own, np != from, before[np] == nil {
                if c > 0 { left.append(.obj(pairs: [("note", .str(np)), ("count", .num(Double(c)))])) }
                continue
            }
            if np == from {
                steps.append(RawStep(note: from, kind: kindOfPath(from, n.text), text: n.text, edits: es, meta: mp, cur: cur, moveTo: to))
            } else if !es.isEmpty || mp != nil {
                steps.append(RawStep(note: np, text: n.text, edits: es, meta: mp, cur: cur))
            }
            if c > 0 {
                rewritten.append(.obj(pairs: [("note", .str(mapPath(np))), ("count", .num(Double(c)))]))
            }
        }
        var res: [(GS, JV)] = [("from", .str(from)), ("rewritten", .arr(rewritten)), ("to", .str(to))]
        if own { res.insert(("left", .arr(left)), at: 1) }
        return (steps, .obj(pairs: res))
    }

    // MARK: a local folder's rename (not an op)

    /// A folder of a local book goes from `from` to `to` with everything in
    /// it, attachments too. Every link keeps pointing where it pointed: what
    /// one `note.move` per note would write (§7.8 "Folders"), in one pass
    /// over the book, plus the links to the attachments that move along.
    static func planFolderMove(_ input: MultiIn, _ from: GS, _ to: GS, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        if to == from || GoStr.hasPrefix(to, from + "/") { throw errf(errInvalidArgs, "a folder cannot move into itself") }
        let files = linkFiles(input)
        let map: (GS) -> GS = { GoStr.hasPrefix($0, from + "/") ? to + $0.from(from.count) : $0 }
        if files.contains(where: { $0 == to || GoStr.hasPrefix($0, to + "/") }) { throw errf(errConflict, "\(to) exists") }
        let newIx = LinkIndex(files.map(map))
        var kinds: [GS: (old: LinkIndex, new: LinkIndex)] = [:]
        func kindIx(_ kind: GS) -> (old: LinkIndex, new: LinkIndex) {
            if let ix = kinds[kind] { return ix }
            let ps = kindPaths(input, ctx, kind)
            let ix = (LinkIndex(ps), LinkIndex(ps.map(map)))
            kinds[kind] = ix
            return ix
        }
        let views = [MoveView(ix: LinkIndex(files), kind: { kindIx($0).old }, mapPath: map)]
        let nodes = Dictionary(uniqueKeysWithValues: files.filter { map($0) != $0 }.map { ($0, map($0)) })
        var steps: [RawStep] = [], rewritten: [JV] = []
        for p in input.notes.keys.sorted() {
            guard let n = input.notes[p] else { continue }
            let np = map(p)
            var es: [OpEdit] = [], mp: MetaPatch?, cur: JV?, refs = 0
            if GoStr.hasSuffix(GoStr.toLower(p), ".canvas") {
                es = canvasFileRewrites(n.text, nodes)
            } else if isMarkdownNote(p) {
                // A link between two that move together reads the same.
                es = moveRewrites(n.text, linkBodyStart(n.text, ctx), p, np, views, newIx) { before, want, dest in
                    (before != want) != (p != np) || newIx.resolveMarkdown(np, dest) != want
                }
                cur = noteMeta(n, ctx)
                let chs = moveRefRewrites(cur, p, np, views, { kindIx($0).new }) { _ in true }
                if !chs.isEmpty {
                    let (fe, patch) = planRefChanges(n.text, ctx.inline, cur, chs)
                    es = fe + es
                    (mp, refs) = (patch, chs.count)
                }
            }
            let c = es.count + (mp == nil ? 0 : refs)
            if c == 0 && p == np { continue }
            steps.append(RawStep(note: p, kind: kindOfPath(p, n.text), text: n.text, edits: es, meta: mp, cur: mp == nil ? nil : cur, moveTo: p == np ? "" : np))
            if c > 0 { rewritten.append(.obj(pairs: [("note", .str(np)), ("count", .num(Double(c)))])) }
        }
        return (steps, .obj(pairs: [("from", .str(from)), ("rewritten", .arr(rewritten)), ("to", .str(to))]))
    }

    /// One state of the book a note's links are read against: its paths, and
    /// where each of them ends up. The first view that resolves a link wins.
    struct MoveView {
        let ix: LinkIndex
        let kind: (GS) -> LinkIndex
        let mapPath: (GS) -> GS
    }

    /// Every link of one note keeps pointing where it pointed before the
    /// move. `follows(before, want, dest)`: is this markdown link rewritten?
    static func moveRewrites(_ text: GS, _ start: Int, _ oldPath: GS, _ newPath: GS, _ views: [MoveView],
                             _ newIx: LinkIndex, _ follows: (GS, GS, GS) -> Bool) -> [OpEdit] {
        var es: [OpEdit] = []
        for l in scanLinks(text, start) {
            if l.wiki {
                if l.target.isEmpty { continue }
                guard let want = views.lazy.compactMap({ v in v.ix.resolve(oldPath, l.target, nil).map { v.mapPath($0.0) } }).first
                else { continue }
                if let (after, _) = newIx.resolve(newPath, l.target, nil), after == want { continue }
                let t = l.embed ? newIx.fullWikiTarget(newPath, want) : newIx.shortestWikiTarget(newPath, want)
                guard let t else { continue }
                if let e = linkDiffEdit(text, l.targetStart, l.targetEnd, t) { es.append(e) }
                continue
            }
            if !isInternalDest(l.dest) { continue }
            guard let (before, want) = views.lazy.compactMap({ v in v.ix.resolveMarkdown(oldPath, l.dest).map { ($0, v.mapPath($0)) } }).first,
                  follows(before, want, l.dest) else { continue }
            let (p, rawFrag, hasFrag) = mdDestParts(l.dest)
            let np: GS = GoStr.hasPrefix(GoStr.trimSpace(unescapeMD(p)), "/") ? "/" + want : relLinkPath(newPath, want)
            let (_, encoded) = decodePercent(unescapeMD(p))
            var d: GS
            if l.angle {
                d = escapeDestPath(np, encoded)
                if hasFrag { d += "#" + rawFrag }
                d = "<" + GoStr.replacer([("\\", "\\\\"), ("<", "\\<"), (">", "\\>")], d) + ">"
            } else if encoded {
                d = notScheme(encodeDestPath(np))
                if hasFrag { d += "#" + rawFrag }
            } else {
                d = escapeDestPath(np, false)
                if hasFrag { d += "#" + rawFrag }
                d = wrapDest(d)
            }
            if let e = linkDiffEdit(text, l.destStart, l.destEnd, d) { es.append(e) }
        }
        return es
    }

    /// `encodeURI` plus what a bare destination cannot hold.
    static func encodeDestPath(_ p: GS) -> GS {
        let hex = Array("0123456789ABCDEF".utf8)
        var out = GS()
        for c in p.b {
            if c <= 0x20 || c >= 0x7f || "()%<>#?\\`".utf8.contains(c) {
                out.append(byte: ch("%"))
                out.append(byte: hex[Int(c >> 4)])
                out.append(byte: hex[Int(c & 15)])
                continue
            }
            out.append(byte: c)
        }
        return out
    }

    /// A canvas's `"file": "<path>"` strings become `"<nodes[path]>"`.
    static func canvasFileRewrites(_ text: GS, _ nodes: [GS: GS]) -> [OpEdit] {
        var es: [OpEdit] = []
        func isWS(_ c: UInt8) -> Bool { c == ch(" ") || c == ch("\t") || c == ch("\r") || c == ch("\n") }
        var i = 0
        while true {
            let k = GoStr.index(text.from(i), "\"file\"")
            if k < 0 { break }
            var j = i + k + 6
            while j < text.count && isWS(text[j]) { j += 1 }
            if j >= text.count || text[j] != ch(":") {
                i = i + k + 1
                continue
            }
            j += 1
            while j < text.count && isWS(text[j]) { j += 1 }
            if j >= text.count || text[j] != ch("\"") {
                i = j
                continue
            }
            var e = j + 1
            while e < text.count && text[e] != ch("\"") {
                if text[e] == ch("\\") { e += 1 }
                e += 1
            }
            if e >= text.count { break }
            if let v = try? JSONText.parse(text.s(j, e + 1)), v.isStr, let to = nodes[v.s],
               let ed = linkDiffEdit(text, j, e + 1, JSONText.jsQuote(to)) {
                es.append(ed)
            }
            i = e + 1
        }
        return es
    }
}
