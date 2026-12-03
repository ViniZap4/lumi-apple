import Foundation

// templates_ops.go: template ops (docs/SPEC-TEMPLATES.md §4): note.create
// with templates, kinds and folder rules; template.insert; template.list;
// task.promote. card.promote and daily.open use the same create path
// (OpsMulti.swift, OpsDatesOps.swift).

extension Ops {
    static func normEOL(_ s: GS) -> GS { GoStr.replacer([("\r\n", "\n"), ("\r", "\n")], s) }

    // MARK: note.create

    static func planNoteCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["path", "text", "meta", "template", "kind", "rules"])
        let apath = try a.str("path"), atext = try a.str("text")
        let ameta = try a.map("meta")
        let atemplate = try a.str("template"), akind = try a.str("kind")
        let arules = try a.optBool("rules")
        var kind = try argKind(akind)
        let rawPath = GoStr.trimSpace(apath)
        var ext = GS(), stem = rawPath
        if GoStr.hasSuffix(GoStr.toLower(rawPath), ".canvas") {
            (ext, stem) = (".canvas", rawPath.upTo(rawPath.count - 7))
        } else if GoStr.hasSuffix(rawPath, ".md") {
            (ext, stem) = (".md", rawPath.upTo(rawPath.count - 3))
        }
        if stem.isEmpty || GoStr.hasSuffix(stem, "/") { throw errf(errInvalidArgs, "invalid path \"\(apath)\"") }
        _ = try cleanPath(stem + ".md", "")
        let dir = dirOfPath(stem), typed = pathBase(stem)

        var rule: FolderRule?
        if arules ?? true { rule = ctx.matchRule(dir) }
        var ruleApplied = false
        // The rule's template and kind apply when the call names neither and
        // the typed extension (if any) agrees with the rule's kind.
        var ruleKind = GS(), ruleTpl = GS()
        if let rule, atemplate.isEmpty, kind.isEmpty {
            var rk = (try? argKind(rule.kind)) ?? ""
            if rk.isEmpty && GoStr.hasSuffix(GoStr.toLower(rule.template), ".canvas") { rk = "canvas" }
            var eff = rk
            if eff.isEmpty { eff = "markdown" }
            if !(ext == ".canvas" && eff != "canvas") && !(ext == ".md" && eff == "canvas") {
                (ruleKind, ruleTpl) = (rk, rule.template)
            }
        }
        var tpl: NoteIn?
        var tplPath = GS(), tplKind = GS()
        if !atemplate.isEmpty || !ruleTpl.isEmpty {
            var arg = atemplate
            if arg.isEmpty {
                arg = ruleTpl
                ruleApplied = true
            }
            let (p, n) = try resolveTemplate(input, arg, ctx)
            (tpl, tplPath) = (n, p)
            tplKind = templateParts(p, n, ctx).kind
        }
        if !kind.isEmpty {
            if tpl != nil && (kind == "canvas") != (tplKind == "canvas") {
                throw errf(errInvalidArgs, "the template \(tplPath) does not make a \(akind)")
            }
        } else if tpl != nil {
            kind = tplKind
        } else if !ruleKind.isEmpty {
            (kind, ruleApplied) = (ruleKind, true)
        } else if ext == ".canvas" {
            throw errf(errInvalidArgs, "note.create makes markdown notes; use canvas.create (or kind canvas) for \"\(apath)\"")
        } else {
            kind = "markdown"
        }
        if (ext == ".canvas") != (kind == "canvas") && !ext.isEmpty {
            throw errf(errInvalidArgs, "the extension of \"\(apath)\" does not match the kind \(kind)")
        }
        let hasMeta = !(ameta?.obj.isEmpty ?? true)
        if kind == "canvas" && (!atext.isEmpty || hasMeta) { throw errf(errInvalidArgs, "a canvas takes no text or meta") }
        if kind == "board" && !atext.isEmpty { throw errf(errInvalidArgs, "a board takes no text; use card.add") }
        if let ameta, hasMeta { try validateMetaPatch(MetaPatch(set: ameta)) }
        let vars = ctx.templateVars(typed, dir)
        var base = typed
        if let rule, !rule.name.isEmpty { (base, ruleApplied) = (ruleFileName(rule.name, vars), true) }
        let p = try cleanPath(pathJoin(dir, base) + extKind(kind), "")
        if exists(input, p) { throw errf(errConflict, "\(p) exists") }
        var text = normEOL(atext)
        if !text.isEmpty && !GoStr.hasSuffix(text, "\n") { text += "\n" }
        var c = TplCreate(path: p, kind: kind, tplPath: tplPath, tpl: tpl, vars: vars, own: ameta, needBoard: kind == "board")
        switch kind {
        case "markdown":
            c.fallback = text
            if tpl != nil { c.extra = text }
        case "board":
            c.fallback = boardBody(["A fazer", "Fazendo", "Feito"], [], ctx)
        case "canvas":
            c.fallback = emptyCanvas
        default:
            break
        }
        let (st, cur) = try c.build(ctx)
        let res = JV.obj(["path": .str(p)])
        if kind != "markdown" { res.set("kind", .str(kind)) }
        if !tplPath.isEmpty { res.set("template", .str(tplPath)) }
        if cur >= 0 { res.set("cursor", .int(cur)) }
        if ruleApplied, let rule { res.set("rule", .str(rule.folder)) }
        return ([st], res)
    }

    // MARK: template.insert

    static func planTemplateInsert(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["template", "at"])
        let atemplate = try a.str("template")
        let at0 = try a.obj("at", ["line", "cursor"])
        let atLine = try at0?.optInt("line"), atCursor = try at0?.optInt("cursor")
        if ctx.kind == "canvas" || ctx.kind == "board" {
            throw errf(errWrongKind, "templates are inserted into markdown notes")
        }
        let cands = try templateCandidates(atemplate, ctx)
        guard let ctpl = ctx.template, cands.contains(ctpl.path) else {
            var e = errf(errNotFound, "template \"\(atemplate)\" not found")
            e.details = .obj(["template": .str(atemplate)])
            throw e
        }
        let tn = NoteIn(text: ctpl.text, kind: ctpl.kind, meta: ctpl.meta)
        let (body, tmeta, tkind) = templateParts(ctpl.path, tn, ctx)
        if tkind != "markdown" {
            throw errf(errInvalidArgs, "only markdown templates can be inserted (\(ctpl.path) is a \(tkind))")
        }
        let cur = currentMeta(text, ctx)
        var title = cur?["title"]?.strOr("") ?? ""
        if GoStr.trimSpace(title).isEmpty && !ctx.path.isEmpty { title = linkStem(pathBase(ctx.path)) }
        let vars = ctx.templateVars(GoStr.trimSpace(title), dirOfPath(ctx.path))
        var (rendered, cb) = renderTemplateB(normEOL(body), vars)
        let eol = eolOf(text)
        if eol != "\n" {
            if cb >= 0 { cb += GoStr.count(rendered.upTo(cb), "\n") }
            rendered = GoStr.replaceAll(rendered, "\n", eol)
        }
        var fmEnd = 0
        if ctx.inline {
            let b = findFrontmatter(text)
            if b.ok { fmEnd = b.end }
        }
        var at: Int
        var pre = GS()
        var ins = rendered
        if at0 != nil && atLine != nil && atCursor != nil {
            throw errf(errInvalidArgs, "at takes line or cursor, not both")
        } else if at0 != nil, let c = atCursor {
            guard let off = OpsEdits.byteOffset(text, c), c >= 0 else {
                throw errf(errInvalidArgs, "cursor \(c) is outside the note")
            }
            at = Swift.max(off, fmEnd)
        } else if at0 != nil, let n = atLine {
            let ls = splitLinesK(text)
            if n < 1 || n > ls.count + 1 {
                throw errf(errInvalidArgs, "line \(n) is outside the note (1..\(ls.count + 1))")
            }
            at = text.count
            if n <= ls.count { at = ls[n - 1].start }
            at = Swift.max(at, fmEnd)
            if at == text.count && at > 0 && text[at - 1] != ch("\n") { pre = eol }
            if !ins.isEmpty && !GoStr.hasSuffix(ins, "\n") { ins += eol }
        } else {
            let lead = ins.count - GoStr.trimLeft(ins, "\r\n").count
            ins = GoStr.trimRight(ins.from(lead), "\r\n")
            if cb >= 0 { cb = Swift.min(Swift.max(cb - lead, 0), ins.count) }
            if !ins.isEmpty {
                ins += eol
                (at, pre) = try sectionInsert(text, scanMarkdown(text), "", false)
            } else {
                at = text.count
            }
        }
        // frontmatter: keys the note lacks are added; tags are merged
        let set = JV.emptyObj()
        for kv in renderMeta(tmeta, vars).obj {
            if kv.k == "tags", let cv = cur?["tags"] {
                let u = unionList(cv, kv.v)
                if u.count != asList(cv).count { set.set("tags", .arr(u)) }
                continue
            }
            if cur?[kv.k] == nil { set.set(kv.k, kv.v) }
        }
        try checkTemplateMeta(set)
        let plan = Plan()
        var metaEdits: [OpEdit] = []
        if !set.obj.isEmpty {
            if ctx.inline {
                metaEdits = planMetaInline(text, MetaPatch(set: set))
            } else {
                plan.meta = MetaPatch(set: set)
            }
        }
        var insStart = 0 // byte offset of the rendered text in the new text
        if !ins.isEmpty {
            var ie = OpEdit(at, at, pre + ins)
            var shiftBy = 0
            var keep: [OpEdit] = []
            for e in metaEdits {
                if e.from == at && e.to == at {
                    ie.insert = e.insert + ie.insert
                    shiftBy += e.insert.count
                    continue
                }
                if e.from < at { shiftBy += e.insert.count - (e.to - e.from) }
                keep.append(e)
            }
            plan.edits = keep + [ie]
            insStart = at + shiftBy + pre.count
        } else {
            plan.edits = metaEdits
        }
        let res = JV.obj(["template": .str(ctpl.path)])
        if !ins.isEmpty {
            let next = OpsEdits.apply(text, sortEdits(plan.edits))
            res.set("from", .int(OpsEdits.utf16Len(next.upTo(insStart))))
            res.set("to", .int(OpsEdits.utf16Len(next.upTo(insStart + ins.count))))
            if cb >= 0 { res.set("cursor", .int(OpsEdits.utf16Len(next.upTo(insStart + cb)))) }
        }
        plan.result = res
        return plan
    }

    static func sortEdits(_ es: [OpEdit]) -> [OpEdit] {
        es.enumerated().sorted { l, r in
            l.element.from != r.element.from ? l.element.from < r.element.from : l.offset < r.offset
        }.map(\.element)
    }

    // MARK: template.list

    static let maxTemplatesListed = 200

    static func templatePreview(_ body0: GS) -> GS {
        let body = GoStr.trimLeft(normEOL(body0), "\n")
        var lines = GoStr.splitN(body, "\n", 9)
        if lines.count > 8 { lines = Array(lines[..<8]) }
        var s = GoStr.trimRight(GoStr.join(lines, "\n"), "\n \t")
        let rs = GoStr.runes(s)
        if rs.count > 400 { s = s.upTo(rs[400].i) }
        return s
    }

    static func planTemplateList(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["folder"])
        let afolder = try a.str("folder")
        var folder = ctx.templatesFolder
        let f = GoStr.trim(GoStr.trimSpace(afolder), "/")
        if !f.isEmpty {
            if !validBookFolder(f) { throw errf(errInvalidArgs, "invalid folder \"\(afolder)\"") }
            folder = f
        }
        let prefix = folder + "/"
        var items: [JV] = []
        var truncated = false
        for p in sortedKeys(input.notes) {
            if !GoStr.hasPrefix(p, prefix) || !validBookFolder(p) { continue }
            let low = GoStr.toLower(p)
            var ext = GS()
            if GoStr.hasSuffix(low, ".md") {
                ext = ".md"
            } else if GoStr.hasSuffix(low, ".canvas") {
                ext = ".canvas"
            } else {
                continue
            }
            if items.count >= maxTemplatesListed {
                truncated = true
                break
            }
            let (body, _, kind) = templateParts(p, input.notes[p]!, ctx)
            let rest = p.from(prefix.count)
            let name = GoStr.trimSuffix(rest, p.from(p.count - ext.count))
            let it = JV.obj(["path": .str(p), "name": .str(name), "kind": .str(kind)])
            if kind != "canvas" { it.set("preview", .str(templatePreview(body))) }
            items.append(it)
        }
        let res = JV.obj(["folder": .str(folder), "templates": .arr(items)])
        if truncated { res.set("truncated", .bool(true)) }
        return ([], res)
    }

    // MARK: task.promote

    /// Every token of a line (dates and SPEC-OPS §5.4 metadata) except the
    /// `^id`, in line order, as written.
    static func keptTokens(_ content: GS) -> [GS] {
        var sp: [(s: Int, e: Int)] = []
        for t in parseDateTokens(content) { sp.append((t.start, t.end)) }
        for t in parseTokens(content) where t.field != "id" { sp.append((t.start, t.end)) }
        sp = sp.enumerated().sorted { l, r in
            l.element.s != r.element.s ? l.element.s < r.element.s : l.offset < r.offset
        }.map(\.element)
        var out: [GS] = []
        var last = -1
        for x in sp {
            if x.s < last { continue }
            out.append(content.s(x.s, x.e))
            last = x.e
        }
        return out
    }

    /// A file-safe title: card.promote's rule (unsafe characters to
    /// spaces, collapsed, at most 80 characters).
    static func promoteTitle(_ s0: GS) -> GS {
        var s = GoStr.trimSpace(regexReplaceAll(reFileUnsafe, oneLine(s0), " "))
        s = GoStr.join(GoStr.fields(s), " ")
        let rs = GoStr.runes(s)
        if rs.count > 80 { s = GoStr.trimSpace(s.upTo(rs[80].i)) }
        return s
    }

    /// {{source}}: a link from the new note to the item it was promoted
    /// from (`#^id`), in ctx.link_style.
    static func sourceLink(_ input: MultiIn, _ ctx: OpCtx, _ from: GS, _ target: GS, _ label: GS, _ id: GS) -> GS {
        if ctx.linkStyle == linkStyleWiki {
            let ix = LinkIndex(linkFiles(input) + [from])
            if let s = ix.wikiLink(from, target, "", "^" + id, true) { return s }
        }
        return markdownLink(from, target, label, "^" + id, true)
    }

    /// A promoted item's frontmatter from its tokens.
    static func datesMeta(_ d: Dates, _ tags: [GS]) -> JV {
        let m = JV.emptyObj()
        if !d.due.isEmpty {
            m.set("due", .str(d.due))
            if !d.time.isEmpty { m.set("due", .str(d.due + "T" + d.time)) }
        }
        if !d.scheduled.isEmpty { m.set("scheduled", .str(d.scheduled)) }
        if !d.start.isEmpty { m.set("start", .str(d.start)) }
        if !d.remind.isEmpty { m.set("remind", .str(GoStr.replace(d.remind, " ", "T", 1))) }
        if !d.recurrence.isEmpty { m.set("recurrence", .str(d.recurrence)) }
        if !tags.isEmpty { m.set("tags", .strs(tags)) }
        return m
    }

    /// The template of a promoted note: the argument, else the rule of the
    /// target folder (markdown templates only).
    static func promoteTemplate(_ input: MultiIn, _ ctx: OpCtx, _ arg0: GS, _ rule: FolderRule?) throws -> (GS, NoteIn?) {
        var arg = arg0
        if arg.isEmpty, let rule, !rule.template.isEmpty, rule.kind != "board", rule.kind != "canvas",
           !GoStr.hasSuffix(GoStr.toLower(rule.template), ".canvas") {
            arg = rule.template
        }
        if arg.isEmpty { return ("", nil) }
        let (p, n) = try resolveTemplate(input, arg, ctx)
        let k = templateParts(p, n, ctx).kind
        if k != "markdown" { throw errf(errInvalidArgs, "a promoted item becomes a markdown note; \(p) is a \(k)") }
        return (p, n)
    }

    static func planTaskPromote(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["note", "task", "title", "folder", "template"])
        let anote = try a.str("note")
        let task = try LineAddr.decode(try a.obj("task", ["id", "h", "n"]))
        let atitle = try a.str("title"), afolder = try a.str("folder"), atemplate = try a.str("template")
        let n = try note(input, anote)
        let nctx = noteCtx(ctx, anote, n)
        if nctx.kind != "markdown" {
            throw errf(errWrongKind, "\(anote) is a \(nctx.kind); task.promote works on markdown notes (card.promote for cards)")
        }
        let text = n.text
        let ls = scanMarkdown(text)
        let i = try resolveLine(text, ls, task, isTask, nctx)
        let l = ls[i]
        let content = text.s(l.contentStart, l.cEnd)
        let (plain, tags, _) = agendaTitle(content)
        var title = promoteTitle(atitle)
        if title.isEmpty { title = promoteTitle(plain) }
        if title.isEmpty { throw errf(errInvalidArgs, "the task has no title; pass title") }
        var folder = GoStr.trim(GoStr.trimSpace(afolder), "/")
        if folder.isEmpty {
            let k = promoteRule(ctx.rules)
            folder = k >= 0 ? ruleFolder(ctx.rules[k].folder) : dirOfPath(anote)
        }
        if !folder.isEmpty && !validBookFolder(folder) { throw errf(errInvalidArgs, "invalid folder \"\(afolder)\"") }
        let rule = ctx.matchRule(folder)
        let (tplPath, tpl) = try promoteTemplate(input, ctx, atemplate, rule)
        var vars = ctx.templateVars(title, folder)
        vars.task = plain
        var base = title
        if let rule, !rule.name.isEmpty { base = ruleFileName(rule.name, vars) }
        let np = try cleanPath(pathJoin(folder, base), ".md")
        if exists(input, np) { throw errf(errConflict, "\(np) exists") }
        var id = lineID(l.s)
        if id.isEmpty { id = ctx.nextBlockID() }
        vars.source = sourceLink(input, ctx, np, anote, agendaNoteTitle(anote, noteMeta(n, nctx)), id)

        // nested lines move into the note, dedented
        var end = subtreeEnd(ls, i)
        while end > i + 1 && GoStr.trimSpace(ls[end - 1].s).isEmpty { end -= 1 }
        var nested = GS()
        if end > i + 1 {
            var w = -1
            for x in ls[(i + 1)..<end] where !GoStr.trimSpace(x.s).isEmpty && (w < 0 || indentWidth(x.s) < w) {
                w = indentWidth(x.s)
            }
            for x in ls[(i + 1)..<end] { nested += dedent(x.s, w) + "\n" }
        }
        let meta = datesMeta(datesOf(content), tags)
        meta.set("title", .str(title))
        var c = TplCreate(path: np, kind: "markdown", tplPath: tplPath, tpl: tpl, vars: vars, own: meta)
        if tpl != nil {
            c.extra = nested
        } else {
            c.fallback = "# " + title + "\n"
            if !nested.isEmpty { c.fallback += "\n" + nested }
        }
        let (st, cur) = try c.build(ctx)
        var steps = [st]

        // the task becomes a link + its tokens + ^id
        let link = promoteLink(input, ctx, anote, np, title)
        var repl = link
        let kept = keptTokens(content)
        if !kept.isEmpty { repl += " " + GoStr.join(kept, " ") }
        repl += " ^" + id
        var regionEnd = l.cEnd
        if end > i + 1 { regionEnd = ls[end - 1].cEnd }
        var es: [OpEdit] = []
        if let e = OpsEdits.diffRange(text.s(l.contentStart, regionEnd), repl, l.contentStart) { es.append(e) }
        steps.append(RawStep(note: anote, text: text, edits: es))
        let after = scanMarkdown(OpsEdits.apply(text, es))
        let res = JV.obj(["note": .str(np), "link": .str(link), "task": lineAddrOf(after, i, isTask).jv])
        if !tplPath.isEmpty { res.set("template", .str(tplPath)) }
        if cur >= 0 { res.set("cursor", .int(cur)) }
        return (steps, res)
    }

    /// Removes w columns of leading whitespace (a tab counts 4).
    static func dedent(_ s: GS, _ w: Int) -> GS {
        var col = 0, k = 0
        while k < s.count && col < w {
            switch s[k] {
            case ch(" "): col += 1
            case ch("\t"): col += 4
            default: return s.from(k)
            }
            k += 1
        }
        return s.from(k)
    }
}
