import Foundation

// refpaths.go: frontmatter references as book-relative paths (owner
// decision 2026-12-08, "Option A"; SPEC-PROJECTS-V2 §3.4, SPEC-OPS §7.8).
// lumi never writes a wikilink into frontmatter: a reference key holds
// the target's full book-relative path with `.md`, double-quoted. Readers
// keep accepting the legacy wikilink and markdown-link forms, a path and
// a bare name. Vectors: spec/vectors/projects2/refpaths.json.

extension Ops.LinkIndex {
    /// `ResolvePath`: a book-relative path value EXACTLY (a missing `.md`
    /// added, a leading `/` or `./` dropped, NFC compared); then
    /// case-insensitively when that is unique (ambiguous otherwise).
    func resolvePath(_ raw: GS) -> (GS, Bool)? {
        var t = GoStr.trimSpace(raw)
        t = GoStr.trimPrefix(t, "./")
        t = GoStr.trimLeft(t, "/")
        if t.isEmpty { return nil }
        if !GoStr.hasSuffix(GoStr.toLower(t), ".md") { t += ".md" }
        let k = Ops.nfdKey(Ops.joinLinkPath("", t))
        if let p = exact[k] { return (p, false) }
        let lw = GoStr.toLower(k)
        var hit = GS()
        var n = 0
        for e in all where e.lower == lw && e.path != hit {
            hit = e.path
            n += 1
        }
        switch n {
        case 0: return nil
        case 1: return (hit, false)
        default: return (GS(), true)
        }
    }
}

extension Ops {
    /// Each reference key → the `lumi:` kind it points at.
    static let refKeyKind: [GS: GS] = [
        "projects": "project", "parent": "issue", "cycle": "cycle", "release": "release",
        "epic": "epic", "milestone": "milestone",
    ]

    /// The order reference keys are visited in: model-2 keys, then v1's.
    static let refKeys: [GS] = ["projects", "parent", "cycle", "release", "epic", "milestone"]

    /// The canonical written form of a reference: the full book-relative path.
    static func refPath(_ target: GS) -> GS { target }

    /// A plain value that ends in `.md` or holds a `/` is a path.
    static func isPathRef(_ v: GS) -> Bool {
        GoStr.contains(v, "/") || GoStr.hasSuffix(GoStr.toLower(v), ".md")
    }

    /// Stage 1 of the §3.4 chain: a markdown link (exact, relative to
    /// from), a wikilink (shortest path) or a path (exact). nil for a bare
    /// name or a link that misses.
    static func refStage1(_ ix: LinkIndex, _ from: GS, _ raw0: GS) -> (GS, Bool)? {
        let raw = GoStr.trimSpace(raw0)
        if raw.isEmpty { return nil }
        if let m = reRefMD.find(raw) { return ix.resolveMarkdown(from, m[2]).map { ($0, false) } }
        if let m = reRefWiki.find(raw) { return ix.resolve(from, m[1], nil) }
        if isPathRef(raw) { return ix.resolvePath(raw) }
        return nil
    }

    /// The written values of a reference key: a list's items or the scalar.
    static func refValues(_ v: JV?) -> (vals: [GS], list: Bool) {
        guard let v else { return ([], false) }
        switch v.kind {
        case .str:
            let s = GoStr.trimSpace(v.s)
            return s.isEmpty ? ([], false) : ([s], false)
        case .arr:
            return (v.arr.map { $0.isStr ? GoStr.trimSpace($0.s) : GS() }, true)
        default:
            return ([], false)
        }
    }

    /// One value rewrite: item idx of a list (-1 = the scalar) → to.
    struct RefChange {
        var key: GS
        var idx: Int
        var from: GS
        var to: GS
    }

    static func yamlIndent(_ l: GS) -> Int {
        var n = 0
        while n < l.count && (l[n] == ch(" ") || l[n] == ch("\t")) { n += 1 }
        return n
    }

    /// The value tokens of key in t's frontmatter: the scalar after `key:`
    /// or each item of a block list. nil when the key is absent or holds
    /// another shape (a flow list, a nested block).
    static func fmValueSpans(_ t: GS, _ key: GS) -> (spans: [(Int, Int)], list: Bool)? {
        let b = findFrontmatter(t)
        if !b.ok { return nil }
        for k in fmKeys(t, b) where k.key == key {
            let lines = splitLinesK(t.upTo(k.end)).filter { $0.start >= k.start }
            guard let first = lines.first else { return nil }
            var c = GoStr.index(first.s, ":")
            if let m = reTopKey.find(first.s) { c = m[1].count }
            if c < 0 { return nil }
            let rest = GoStr.trimSpace(first.s.from(c + 1))
            if !rest.isEmpty {
                if GoStr.hasPrefix(rest, "[") || GoStr.hasPrefix(rest, "{") { return nil }
                guard let (s, e) = yamlToken(first.s, c + 1) else { return nil }
                return ([(first.start + s, first.start + e)], false)
            }
            var spans: [(Int, Int)] = []
            var base = -1
            for l in lines.dropFirst() {
                let s = GoStr.trimSpace(l.s)
                if s.isEmpty { continue }
                let ind = yamlIndent(l.s)
                if base < 0 { base = ind }
                if ind != base || !(GoStr.hasPrefix(s, "- ") || s == "-") { return nil }
                let d = GoStr.index(l.s, "-")
                guard let (st, en) = yamlToken(l.s, d + 1) else { return nil }
                spans.append((l.start + st, l.start + en))
            }
            return (spans, true)
        }
        return nil
    }

    /// [start,end) of the scalar token of line from i: a double- or
    /// single-quoted string, else the plain text up to a ` #` comment.
    static func yamlToken(_ line: GS, _ i0: Int) -> (Int, Int)? {
        var i = i0
        while i < line.count && (line[i] == ch(" ") || line[i] == ch("\t")) { i += 1 }
        if i >= line.count { return nil }
        switch line[i] {
        case ch("\""):
            var j = i + 1
            while j < line.count {
                if line[j] == ch("\\") {
                    j += 2
                    continue
                }
                if line[j] == ch("\"") { return (i, j + 1) }
                j += 1
            }
            return nil
        case ch("'"):
            var j = i + 1
            while j < line.count {
                if line[j] == ch("'") {
                    if j + 1 < line.count && line[j + 1] == ch("'") {
                        j += 2
                        continue
                    }
                    return (i, j + 1)
                }
                j += 1
            }
            return nil
        default:
            break
        }
        var e = line.count
        let k = GoStr.index(line.from(i), " #")
        if k >= 0 { e = i + k }
        while e > i && (line[e - 1] == ch(" ") || line[e - 1] == ch("\t")) { e -= 1 }
        return e > i ? (i, e) : nil
    }

    /// Value rewrites of one note: inline, one minimal hunk per value (a
    /// shape the locator does not know is rewritten as its whole key);
    /// external, a meta patch of the changed keys with their full values.
    static func planRefChanges(_ text: GS, _ inline: Bool, _ meta: JV?, _ chs: [RefChange]) -> ([OpEdit], MetaPatch?) {
        if chs.isEmpty { return ([], nil) }
        var byKey: [GS: [RefChange]] = [:]
        var keys: [GS] = []
        for c in chs {
            if byKey[c.key] == nil { keys.append(c.key) }
            byKey[c.key, default: []].append(c)
        }
        func newValue(_ k: GS) -> JV {
            let (vals, list) = refValues(meta?[k])
            if !list { return .str(byKey[k]![0].to) }
            var out: [JV]
            if let src = meta?[k], src.isArr { out = src.arr.map { $0.clone() } } else { out = vals.map { .str($0) } }
            for c in byKey[k]! where c.idx >= 0 && c.idx < out.count { out[c.idx] = .str(c.to) }
            return .arr(out)
        }
        if !inline {
            let p = MetaPatch()
            for k in keys { p.sets.set(k, newValue(k)) }
            return ([], p)
        }
        var edits: [OpEdit] = []
        let whole = MetaPatch()
        for k in keys {
            let (vals, mlist) = refValues(meta?[k])
            guard let (spans, list) = fmValueSpans(text, k), list == mlist, spans.count == vals.count else {
                whole.sets.set(k, newValue(k))
                continue
            }
            for c in byKey[k]! {
                let i = list ? c.idx : 0
                if i < 0 || i >= spans.count { continue }
                let sp = spans[i]
                if let e = OpsEdits.diffRange(text.s(sp.0, sp.1), yamlString(c.to), sp.0) { edits.append(e) }
            }
        }
        if !whole.isEmpty { edits += planMetaInline(text, whole) }
        let indexed = edits.enumerated().sorted { $0.element.from != $1.element.from ? $0.element.from < $1.element.from : $0.offset < $1.offset }
        return (indexed.map(\.element), nil)
    }

    /// The 1-based line of value idx of key in inline text (0 when it
    /// cannot be located).
    static func refValueLine(_ text: GS, _ key: GS, _ idx0: Int) -> Int {
        guard let (spans, list) = fmValueSpans(text, key) else { return 0 }
        let idx = list ? idx0 : 0
        if idx < 0 || idx >= spans.count { return 0 }
        return linkLineCol(text, spans[idx].0).0
    }

    /// The `lumi: <kind>` notes of the book (templates excluded), sorted.
    static func kindPaths(_ input: MultiIn, _ ctx: OpCtx, _ kind: GS) -> [GS] {
        let tf = ctx.templatesFolder
        var out: [GS] = []
        for (p, n) in input.notes {
            if !GoStr.hasSuffix(p, ".md") || p == tf || GoStr.hasPrefix(p, tf + "/") { continue }
            if metaString(noteMeta(n, ctx), "lumi") == kind { out.append(p) }
        }
        return out.sorted()
    }

    /// Frontmatter references of one note keep pointing where they pointed
    /// across a move (SPEC-OPS §7.8).
    static func moveRefRewrites(_ meta: JV?, _ oldPath: GS, _ newPath: GS, _ views: [MoveView],
                                _ newIx: (GS) -> LinkIndex, _ follows: (GS) -> Bool) -> [RefChange] {
        var out: [RefChange] = []
        for k in refKeys {
            let (vals, list) = refValues(meta?[k])
            if vals.isEmpty { continue }
            let kind = refKeyKind[k]!
            for (i, raw) in vals.enumerated() where !raw.isEmpty {
                var hit: (before: GS, want: GS)?
                for v in views {
                    guard let (p, amb) = refStage1(v.kind(kind), oldPath, raw), !amb else { continue }
                    hit = (p, v.mapPath(p))
                    break
                }
                guard let (before, want) = hit, follows(before) else { continue }
                if let (after, amb2) = refStage1(newIx(kind), newPath, raw), !amb2, after == want { continue }
                out.append(RefChange(key: k, idx: list ? i : -1, from: raw, to: refPath(want)))
            }
        }
        return out
    }

    /// note.move (projects2_move.go): on a model-2 book, moving a project,
    /// cycle or release note also appends the old file stem to its
    /// `aliases`, so the name stage keeps resolving every issue that
    /// points at it (SPEC-PROJECTS-V2 §3.4).
    static func planNoteMoveAliased(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        var (steps, res) = try planNoteMove(input, raw, ctx)
        guard ctx.p2?.model == 2 else { return (steps, res) }
        for i in steps.indices where !steps[i].moveTo.isEmpty {
            guard let n = input.notes[steps[i].note] else { continue }
            let meta = noteMeta(n, ctx)
            guard ["project", "cycle", "release"].contains(metaString(meta, "lumi")) else { continue }
            let oldStem = linkStem(steps[i].note), newStem = linkStem(steps[i].moveTo)
            let aliases = stringList(meta?["aliases"])
            if oldStem == newStem || aliases.contains(where: { GoStr.equalFold($0, oldStem) }) { continue }
            let plan = Plan()
            withMeta(n.text, noteCtx(ctx, steps[i].note, n), plan, MetaPatch(set: .obj(pairs: [("aliases", .strs(aliases + [oldStem]))])))
            steps[i].edits += plan.edits
            if let pm = plan.meta {
                if let sm = steps[i].meta { for kv in sm.sets.obj { pm.sets.set(kv.k, kv.v) } }
                steps[i].meta = pm
                steps[i].cur = meta
            }
        }
        return (steps, res)
    }

    /// loadBook's kind-scoped resolution over a multi-note input.
    static func refBook(_ input: MultiIn, _ ctx: OpCtx) -> P2Book {
        let tf = ctx.templatesFolder
        var notes: [P2NoteIn] = []
        for (p, n) in input.notes where GoStr.hasSuffix(p, ".md") && !(p == tf || GoStr.hasPrefix(p, tf + "/")) {
            notes.append(P2NoteIn(path: p.str, meta: noteMeta(n, ctx)))
        }
        return P2Book(notes: notes, paths: linkFiles(input).map(\.str), config: ctx.p2 ?? P2Config(), today: ctx.todayDate.str)
    }

    /// links.convert {part: frontmatter} (SPEC-OPS §7.8): every reference
    /// value that resolves to exactly one note by the kind-scoped chain
    /// and is not already the canonical path becomes that path; broken
    /// and ambiguous values are reported. Bodies are never touched.
    static func planRefConvert(_ input: MultiIn, _ scope: GS, _ note: GS, _ dryRun: Bool, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        var notes: [GS] = []
        switch scope {
        case "note":
            if note.isEmpty { throw errf(errInvalidArgs, "scope note needs note") }
            if input.notes[note] == nil { throw errf(errNotFound, "note \"\(note)\" not found") }
            if !isMarkdownNote(note) { throw errf(errWrongKind, "\(note) is not a markdown note") }
            notes = [note]
        case "book":
            if !note.isEmpty { throw errf(errInvalidArgs, "scope book takes no note") }
            notes = input.notes.keys.filter(isMarkdownNote).sorted()
        default:
            throw errf(errInvalidArgs, "scope must be note or book")
        }
        let b = refBook(input, ctx)
        let keys = (ctx.p2?.model == 2) ? Array(refKeys.prefix(4)) : refKeys
        var steps: [RawStep] = []
        var converted = 0, changed = 0
        var skipped: [JV] = []
        var changes: [JV] = []
        for np in notes {
            guard let n = input.notes[np] else { continue }
            let meta = noteMeta(n, ctx)
            var chs: [RefChange] = []
            for k in keys {
                let (vals, list) = refValues(meta?[k])
                for (i, raw) in vals.enumerated() where !raw.isEmpty {
                    let idx = list ? i : -1
                    let res = b.resolve(refKeyKind[k]!.str, from: np.str, raw.str)
                    if res.path.isEmpty {
                        let sk = JV.obj(pairs: [("note", .str(np)), ("key", .str(k)), ("text", .str(raw)),
                                                ("reason", .str(res.state == P2Ref.ambiguous ? "ambiguous" : "missing"))])
                        if ctx.inline {
                            let line = refValueLine(n.text, k, idx)
                            if line != 0 { sk.set("line", .int(line)) }
                        }
                        skipped.append(sk)
                        continue
                    }
                    let to = refPath(GS(res.path))
                    if raw != to {
                        chs.append(RefChange(key: k, idx: idx, from: raw, to: to))
                        changes.append(.obj(pairs: [("note", .str(np)), ("key", .str(k)), ("from", .str(raw)), ("to", .str(to))]))
                    }
                }
            }
            if chs.isEmpty { continue }
            let (es, mp) = planRefChanges(n.text, ctx.inline, meta, chs)
            steps.append(RawStep(note: np, text: n.text, edits: es, meta: mp, cur: mp != nil ? meta : nil))
            converted += chs.count
            changed += 1
        }
        let res = JV.obj(pairs: [("converted", .int(converted)), ("skipped", .arr(skipped)), ("notes_changed", .int(changed))])
        if dryRun { res.set("changes", .arr(changes)) }
        return (steps, res)
    }
}

/// The book-settings entry for the frontmatter reference migration.
public enum QVRefPaths {
    public struct Preview: Sendable {
        /// Planned rewrites (a dry run lists them all).
        public var changes: [(note: String, key: String, from: String, to: String)] = []
        /// Values left as written: reason `missing` or `ambiguous`.
        public var skipped: [(note: String, key: String, value: String, reason: String)] = []
        public var converted = 0
        public var notesChanged = 0
    }

    /// Plans links.convert {part: "frontmatter", scope: "book", dry_run}
    /// over the local book's notes (path → full text, inline frontmatter);
    /// returns the preview and, when not a dry run, the new texts by path
    /// (only the notes that change).
    public static func convert(notes: [String: String], dryRun: Bool, ctx: OpCtx) throws -> (preview: Preview, texts: [String: String]) {
        let input = MultiIn(notes: Dictionary(uniqueKeysWithValues: notes.map { (GS($0.key), NoteIn(text: GS($0.value))) }))
        let c = ctx.copy()
        c.frontmatter = Ops.frontmatterInline
        let args = JV.obj(pairs: [("to", .str("markdown")), ("scope", .str("book")), ("part", .str("frontmatter")),
                                  ("dry_run", .bool(true))])
        let out = try Ops.runMulti("links.convert", input, args, c)
        var p = Preview()
        let r = out.result
        p.converted = Int(r?["converted"]?.n ?? 0)
        p.notesChanged = Int(r?["notes_changed"]?.n ?? 0)
        for x in r?["changes"]?.arr ?? [] {
            func s(_ k: GS) -> String { x[k]?.strOr("").str ?? "" }
            p.changes.append((s("note"), s("key"), s("from"), s("to")))
        }
        for x in r?["skipped"]?.arr ?? [] {
            func s(_ k: GS) -> String { x[k]?.strOr("").str ?? "" }
            p.skipped.append((s("note"), s("key"), s("text"), s("reason")))
        }
        var texts: [String: String] = [:]
        if !dryRun {
            for st in out.steps {
                let path = st.note.str
                guard let old = notes[path] else { continue }
                texts[path] = try OpsEdits.applyWire(old, st.edits)
            }
        }
        return (p, texts)
    }
}
