import Foundation

// projects.go: project management (docs/SPEC-PROJECTS.md) — milestones,
// epics and issues over plain markdown + frontmatter, and the
// project-wide reads (project.status, roadmap.read, issue.list). Layout of
// a project folder:
//
//	<P>/project.md              lumi: project, key, status, owner, cadence, workflow, start, target
//	<P>/backlog.md              board (Ideias | Pronto | Refinar)
//	<P>/sprints/<name>.md       board, lumi: sprint, start, end, goal, capacity, status
//	<P>/milestones/<name>.md    lumi: milestone, due, status, goal
//	<P>/epicos/<name>.md        lumi: epic, status, milestone (link), owner, color, start, target
//	<P>/notas/<KEY>-<n> <t>.md  lumi: issue, status, assignee, est, due, epic, milestone, priority, labels
//
// Links between them are markdown links (or wikilinks) in frontmatter
// values, resolved with the shared resolver (links.go). An issue's sprint
// and lane are where its card is: the first card of a board whose first
// line links to the issue. Computed values are never written.

extension Ops {
    // Folders inside a project (SPEC-PROJECTS §1).
    static let projectSprints: GS = "sprints"
    static let projectMilestones: GS = "milestones"
    static let projectEpics: GS = "epicos"
    static let projectIssues: GS = "notas"

    /// The frontmatter statuses that close a note: an issue, an epic, a
    /// milestone or any dated note of the agenda (SPEC-PROJECTS §1,
    /// SPEC-DATES §3.2). Compared folded (foldStatus).
    static let closedWords: Set<GS> = [
        "done", "closed", "feito", "feita",
        "concluido", "concluida", "fechado", "fechada",
        "resolvido", "resolvida",
        "cancelado", "cancelada", "canceled", "cancelled",
        "arquivado", "arquivada",
    ]

    /// A status compared case- and accent-insensitively: NFD without its
    /// combining marks (ccc > 0), lowercased, trimmed.
    public static func foldStatus(_ s: GS) -> GS {
        let d = nfdKey(GoStr.trimSpace(s))
        var u = String.UnicodeScalarView()
        for sc in d.str.unicodeScalars where sc.properties.canonicalCombiningClass.rawValue == 0 { u.append(sc) }
        return GoStr.toLower(GS(String(u)))
    }

    /// Whether a note's frontmatter status closes it: a closing word, or
    /// the last (Complete) lane of its project's workflow (folded alike).
    public static func statusCloses(_ status: GS, _ workflow: [GS]) -> Bool {
        let f = foldStatus(status)
        if f.isEmpty { return false }
        if closedWords.contains(f) { return true }
        return !workflow.isEmpty && foldStatus(workflow[workflow.count - 1]) == f
    }

    /// A loaded project folder.
    final class PmProject {
        /// "" for a project at the book root.
        var dir: GS = ""
        /// <dir>/project.md
        var file: GS = ""
        var meta: JV?
        var key: GS = ""
        /// The project's workflow lanes (the last one closes).
        var workflow: [GS] = []
        // notes of the folder, by role (sorted paths)
        var backlog: GS = ""
        var sprints: [GS] = []
        var milestones: [GS] = []
        var epics: [GS] = []
        var issues: [GS] = []
        var ix = LinkIndex([])

        func join(_ elem: GS...) -> GS { Ops.pathJoin([dir] + elem) }

        /// Resolve a frontmatter reference written in the note at from: a
        /// markdown link (exact), a wikilink (shortest path) or a bare name
        /// or path matched against candidates (file stem or title,
        /// case-insensitive).
        func resolveRef(_ input: MultiIn, _ ctx: OpCtx, _ from: GS, _ v0: GS, _ candidates: [GS]) -> GS {
            let v = GoStr.trimSpace(v0)
            if v.isEmpty { return "" }
            if let m = Ops.reRefMD.find(v) { return ix.resolveMarkdown(from, m[2]) ?? "" }
            if let m = Ops.reRefWiki.find(v) {
                if let (r, _) = ix.resolve(from, m[1], nil) { return r }
                return ""
            }
            let lv = GoStr.toLower(GoStr.trimSuffix(v, ".md"))
            for c in candidates where GoStr.toLower(GoStr.trimSuffix(c, ".md")) == lv || GoStr.toLower(Ops.linkStem(c)) == lv {
                return c
            }
            for c in candidates where GoStr.toLower(Ops.pmTitle(c, Ops.noteMeta(input.notes[c]!, ctx))) == lv {
                return c
            }
            return ""
        }

        /// Resolve a sprint by path or name.
        func findSprint(_ input: MultiIn, _ ctx: OpCtx, _ v0: GS) -> GS {
            let v = GoStr.trimSpace(v0)
            for s in sprints where s == v || GoStr.trimSuffix(s, ".md") == v || Ops.sprintName(s) == v { return s }
            return resolveRef(input, ctx, file, v, sprints)
        }
    }

    static func pathJoin(_ parts: [GS]) -> GS {
        let nonEmpty = parts.filter { !$0.isEmpty }
        if nonEmpty.isEmpty { return "" }
        return pathClean(GoStr.join(nonEmpty, "/"))
    }

    static func projectDirArg(_ s0: GS) -> GS {
        var s = GoStr.trimSuffix(GoStr.trimSpace(s0), "/")
        if s == "project.md" { return "" }
        s = GoStr.trimSuffix(s, "/project.md")
        if s == "." { return "" }
        return s
    }

    static let reIssueFile = GoRegexp(#"^([A-Z][A-Z0-9]{1,9})-(\d+)(?: [^/]*)?\.md$"#)

    /// Index the project folder from the notes handed over.
    static func loadProject(_ input: MultiIn, _ arg: GS, _ ctx: OpCtx) throws -> PmProject {
        let dir = projectDirArg(arg)
        let p = PmProject()
        p.dir = dir
        p.file = pathJoin(dir, "project.md")
        if dir.isEmpty { p.file = "project.md" }
        guard let pn = input.notes[p.file] else { throw errf(errNotFound, "\(p.file) not found") }
        p.meta = noteMeta(pn, ctx)
        let lumi = metaStr(p.meta, "lumi")
        if !lumi.isEmpty && lumi != "project" { throw errf(errInvalidArgs, "\(p.file) is not a project (lumi: \(lumi))") }
        p.key = metaStr(p.meta, "key")
        p.workflow = stringList(p.meta?["workflow"])
        let prefix: GS = dir.isEmpty ? "" : dir + "/"
        for k in input.notes.keys.sorted() {
            if !GoStr.hasPrefix(k, prefix) || !GoStr.hasSuffix(k, ".md") { continue }
            let rel = k.from(prefix.count)
            let (top, rest, nested) = GoStr.cut(rel, "/")
            if !nested && rel == "backlog.md" {
                p.backlog = k
            } else if nested && top == projectSprints && !GoStr.contains(rest, "/") {
                p.sprints.append(k)
            } else if nested && top == projectMilestones && !GoStr.contains(rest, "/") {
                p.milestones.append(k)
            } else if nested && top == projectEpics && !GoStr.contains(rest, "/") {
                p.epics.append(k)
            } else if rel == "project.md" {
            } else {
                let m = noteMeta(input.notes[k]!, ctx)
                let lumi = metaStr(m, "lumi")
                if lumi == "issue" || (top == projectIssues && nested && !p.key.isEmpty && !issueKeyOf(k).isEmpty &&
                    GoStr.hasPrefix(issueKeyOf(k), p.key + "-")) {
                    p.issues.append(k)
                }
            }
        }
        p.ix = LinkIndex(linkFiles(input))
        return p
    }

    /// `KEY-n` from an issue file name, or "".
    static func issueKeyOf(_ p: GS) -> GS {
        if let m = reIssueFile.find(pathBase(p)) { return m[1] + "-" + m[2] }
        return ""
    }

    static func issueNumber(_ p: GS) -> Int {
        if let m = reIssueFile.find(pathBase(p)) { return GoStr.atoi(m[2]) ?? 0 }
        return 0
    }

    /// The highest `<KEY>-<n>` of the book + 1.
    static func nextIssueNumber(_ input: MultiIn, _ key: GS) -> Int {
        let re = GoRegexp("(^|/)" + NSRegularExpression.escapedPattern(for: key.str) + #"-(\d+)(?: [^/]*)?\.md$"#)
        var n = 0
        for p in input.paths + Array(input.notes.keys) {
            if let m = re.find(p), let v = GoStr.atoi(m[2]), v > n { n = v }
        }
        return n + 1
    }

    static func stringList(_ v: JV?) -> [GS] {
        guard let v else { return [] }
        if v.isArr {
            var out: [GS] = []
            for e in v.arr where e.isStr && !GoStr.trimSpace(e.s).isEmpty { out.append(GoStr.trimSpace(e.s)) }
            return out
        }
        if v.isStr && !GoStr.trimSpace(v.s).isEmpty { return [GoStr.trimSpace(v.s)] }
        return []
    }

    static func metaString(_ m: JV?, _ k: GS) -> GS {
        guard let v = m?[k] else { return "" }
        if v.isStr { return GoStr.trimSpace(v.s) }
        if v.isNum { return jsNumber(v.n) }
        return ""
    }

    static func metaNumber(_ m: JV?, _ k: GS) -> Double? {
        guard let v = m?[k] else { return nil }
        if v.isNum { return v.n }
        if v.isStr { return GoStr.parseFloat(GoStr.trimSpace(v.s)) }
        return nil
    }

    static func pmTitle(_ p: GS, _ meta: JV?) -> GS {
        let t = metaString(meta, "title")
        return t.isEmpty ? linkStem(p) : t
    }

    static let reRefMD = GoRegexp(#"^!?\[([^\]]*)\]\((.*)\)$"#)
    static let reRefWiki = GoRegexp(#"^!?\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|[^\]]*)?\]\]$"#)

    // MARK: the project model

    /// Where an issue's card sits.
    final class PmCard {
        var board: GS = ""
        var lane: GS = ""
        var addr = CardAddr()
        var done = false
        var card: Card
        var b: Board
        init(board: GS, lane: GS, addr: CardAddr, done: Bool, card: Card, b: Board) {
            self.board = board
            self.lane = lane
            self.addr = addr
            self.done = done
            self.card = card
            self.b = b
        }
    }

    final class PmIssue {
        var path: GS = "", key: GS = "", title: GS = "", status: GS = ""
        var meta: JV?
        var est = 1.0
        var done = false
        var epic: GS = "", milestone: GS = ""
        var card: PmCard?
    }

    final class PmModel {
        let p: PmProject
        let ctx: OpCtx
        let today: GS
        var issues: [PmIssue] = []
        var byPath: [GS: PmIssue] = [:]
        var boards: [GS: Board] = [:]
        var bmeta: [GS: JV?] = [:]
        /// card → estimate, linked issue first
        var cardEst: [ObjectIdentifier: Double] = [:]

        init(_ p: PmProject, _ ctx: OpCtx) {
            self.p = p
            self.ctx = ctx
            today = ctx.todayDate
        }

        /// The issue the card's first line links to (first link).
        func issueOfCard(_ board: GS, _ b: Board, _ c: Card) -> PmIssue? {
            if byPath.isEmpty { return nil }
            let first = Ops.firstLine(b, c)
            for l in Ops.scanLinks(first, 0) {
                var target: GS = ""
                if l.wiki {
                    if let (r, _) = p.ix.resolve(board, l.target, nil) { target = r }
                } else if let r = p.ix.resolveMarkdown(board, l.dest) {
                    target = r
                }
                if let i = byPath[target] { return i }
            }
            return nil
        }

        /// aberto | concluído | atrasado (computed, never written).
        func stateOf(_ status: GS, _ due: GS) -> GS {
            if statusCloses(status, p.workflow) { return "concluído" }
            if !due.isEmpty && due < today { return "atrasado" }
            return "aberto"
        }

        func epicIssues(_ ep: GS) -> [PmIssue] { issues.filter { $0.epic == ep } }

        func milestoneIssues(_ input: MultiIn, _ ms: GS) -> [PmIssue] {
            var epicMs: [GS: GS] = [:]
            for ep in p.epics {
                epicMs[ep] = p.resolveRef(input, ctx, ep, Ops.metaString(Ops.noteMeta(input.notes[ep]!, ctx), "milestone"), p.milestones)
            }
            return issues.filter { $0.milestone == ms || ($0.milestone.isEmpty && !$0.epic.isEmpty && epicMs[$0.epic] == ms) }
        }

        func milestoneView(_ input: MultiIn, _ ms: GS) -> JV {
            let n = input.notes[ms]!
            let meta = Ops.noteMeta(n, ctx)
            var status = Ops.metaString(meta, "status")
            if status.isEmpty { status = "aberto" }
            let due = Ops.metaString(meta, "due")
            let v = JV.obj(["path": .str(ms), "title": .str(Ops.pmTitle(ms, meta)), "status": .str(status),
                            "state": .str(stateOf(status, due))])
            if !due.isEmpty { v.set("due", .str(due)) }
            let g = Ops.metaString(meta, "goal")
            if !g.isEmpty { v.set("goal", .str(g)) }
            let pr = Ops.progress(milestoneIssues(input, ms))
            // the milestone's own checklist (body tasks)
            var tasks = 0, tdone = 0
            for l in Ops.scanMarkdown(n.text) where Ops.isTask(l) {
                let st = ctx.statuses.of(l.status)
                if !st.isTask { continue }
                tasks += 1
                if st.isDone { tdone += 1 }
            }
            pr.set("tasks", .int(tasks))
            pr.set("tasks_done", .int(tdone))
            if pr["issues"]!.n == 0 && tasks > 0 { pr.set("percent", .int(Ops.percent(Double(tdone), Double(tasks)))) }
            for kv in pr.obj { v.set(kv.k, kv.v) }
            return v
        }

        func epicView(_ input: MultiIn, _ ep: GS) -> JV {
            let meta = Ops.noteMeta(input.notes[ep]!, ctx)
            var status = Ops.metaString(meta, "status")
            if status.isEmpty { status = "aberto" }
            let target = Ops.metaString(meta, "target")
            let v = JV.obj(["path": .str(ep), "title": .str(Ops.pmTitle(ep, meta)), "status": .str(status),
                            "state": .str(stateOf(status, target))])
            for k: GS in ["owner", "color", "start", "target"] {
                let s = Ops.metaString(meta, k)
                if !s.isEmpty { v.set(k, .str(s)) }
            }
            let ms = p.resolveRef(input, ctx, ep, Ops.metaString(meta, "milestone"), p.milestones)
            if !ms.isEmpty { v.set("milestone", .str(ms)) }
            for kv in Ops.progress(epicIssues(ep)).obj { v.set(kv.k, kv.v) }
            return v
        }

        func issueView(_ i: PmIssue) -> JV {
            let v = JV.obj(["path": .str(i.path), "title": .str(i.title), "done": .bool(i.done), "est": .num(i.est)])
            if !i.key.isEmpty { v.set("key", .str(i.key)) }
            if !i.status.isEmpty { v.set("status", .str(i.status)) }
            for k: GS in ["assignee", "due", "priority"] {
                let s = Ops.metaString(i.meta, k)
                if !s.isEmpty { v.set(k, .str(s)) }
            }
            let ls = Ops.stringList(i.meta?["labels"])
            if !ls.isEmpty { v.set("labels", .strs(ls)) }
            if !i.epic.isEmpty { v.set("epic", .str(i.epic)) }
            if !i.milestone.isEmpty { v.set("milestone", .str(i.milestone)) }
            if let c = i.card {
                v.set("board", .str(c.board))
                v.set("lane", .str(c.lane))
                if GoStr.contains(c.board, "/" + Ops.projectSprints + "/") || GoStr.hasPrefix(c.board, Ops.projectSprints + "/") {
                    v.set("sprint", .str(c.board))
                }
            }
            return v
        }

        /// Σ est of a sprint's cards, of its finished cards and of the
        /// cards created after its start (linked issues' est first).
        func sprintSums(_ sp: GS) -> (total: Double, done: Double, added: Double) {
            let b = boards[sp]!
            let start = Ops.metaString(bmeta[sp] ?? nil, "start")
            var total = 0.0, done = 0.0, added = 0.0
            for l in b.lanes {
                for c in l.cards {
                    let e = cardEst[ObjectIdentifier(c)] ?? 0
                    total += e
                    if l.complete || ctx.cardDone(c) { done += e }
                    let cr = Ops.metaOf(Ops.firstLine(b, c)).created
                    if !cr.isEmpty && !start.isEmpty && cr > start { added += e }
                }
            }
            return (total, done, added)
        }
    }

    /// Read every board, link cards to issues and resolve the issues'
    /// epics and milestones.
    static func buildModel(_ input: MultiIn, _ p: PmProject, _ ctx: OpCtx) -> PmModel {
        let m = PmModel(p, ctx)
        for ip in p.issues {
            let n = input.notes[ip]!
            let meta = noteMeta(n, ctx)
            let i = PmIssue()
            i.path = ip
            i.key = issueKeyOf(ip)
            i.title = pmTitle(ip, meta)
            i.status = metaString(meta, "status")
            i.meta = meta
            if let e = metaNumber(meta, "est") { i.est = e }
            i.epic = p.resolveRef(input, ctx, ip, metaString(meta, "epic"), p.epics)
            i.milestone = p.resolveRef(input, ctx, ip, metaString(meta, "milestone"), p.milestones)
            m.issues.append(i)
            m.byPath[ip] = i
        }
        var boards: [GS] = []
        if !p.backlog.isEmpty { boards.append(p.backlog) }
        boards += p.sprints
        for bp in boards {
            let n = input.notes[bp]!
            let b = parseKanban(n.text)
            m.boards[bp] = b
            m.bmeta[bp] = noteMeta(n, ctx)
            for l in b.lanes {
                for c in l.cards {
                    var est = cardEst(metaOf(firstLine(b, c)))
                    if let i = m.issueOfCard(bp, b, c) {
                        est = i.est
                        i.card = PmCard(board: bp, lane: l.title, addr: addrOf(b, c), done: l.complete || ctx.cardDone(c), card: c, b: b)
                    }
                    m.cardEst[ObjectIdentifier(c)] = est
                }
            }
        }
        for i in m.issues {
            i.done = statusCloses(i.status, p.workflow) || (i.card?.done ?? false)
        }
        return m
    }

    static func percent(_ done: Double, _ total: Double) -> Int {
        if total <= 0 { return 0 }
        return Int((done * 100 / total).rounded(.down))
    }

    static func round2(_ f: Double) -> Double { (f * 100).rounded() / 100 }

    /// Sum issues: {issues, done, est, done_est, percent}.
    static func progress(_ list: [PmIssue]) -> JV {
        var n = 0, d = 0
        var est = 0.0, dest = 0.0
        for x in list {
            n += 1
            est += x.est
            if x.done {
                d += 1
                dest += x.est
            }
        }
        return .obj(["issues": .int(n), "done": .int(d), "est": .num(est), "done_est": .num(dest), "percent": .int(percent(dest, est))])
    }

    static func sprintName(_ p: GS) -> GS { linkStem(p) }

    // MARK: project.status

    static func planProjectStatus(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project", "velocity"])
        let project = try a.str("project")
        var nv = 3
        if let v = try a.optInt("velocity") {
            if v < 1 || v > 26 { throw errf(errInvalidArgs, "velocity counts 1 to 26 sprints") }
            nv = v
        }
        let p = try loadProject(input, project, ctx)
        let m = buildModel(input, p, ctx)
        let today = m.today
        let res = JV.obj(["project": .str(p.file)])
        for f: GS in ["key", "title", "status"] {
            if let v = p.meta?[f] { res.set(f, v) }
        }
        if !p.backlog.isEmpty {
            res.set("backlog_cards", .int(m.boards[p.backlog]!.lanes.reduce(0) { $0 + $1.cards.count }))
        }
        var sprints: [JV] = []
        var overdue: [JV] = []
        var closed: [(path: GS, end: GS, done: Double)] = []
        for k in p.sprints {
            let meta = m.bmeta[k] ?? nil
            let (_, od) = sprintStatus(m.boards[k]!, meta, today, ctx)
            let (total, done, added) = m.sprintSums(k)
            let e = JV.obj(["path": .str(k), "status": meta?["status"] ?? .null, "start": meta?["start"] ?? .null,
                            "end": meta?["end"] ?? .null, "total_est": .num(total), "done_est": .num(done)])
            let s = metaString(meta, "start"), en = metaString(meta, "end")
            let st = meta?["status"]
            let isClosed = st?.isStr == true && st!.s == "closed"
            if !s.isEmpty && s <= today && today <= en && !isClosed {
                res.set("current", .str(k))
                res.set("health", sprintHealth(k, s, en, today, total, done, added))
            }
            if isClosed { closed.append((k, en, done)) }
            sprints.append(e)
            for ad in od { overdue.append(.obj(["note": .str(k), "card": ad.jv])) }
        }
        res.set("sprints", .arr(sprints))
        res.set("overdue", .arr(overdue))
        // velocity: the last N closed sprints by end date
        closed = stableSorted(closed) { x, y in x.end != y.end ? x.end < y.end : x.path < y.path }
        if closed.count > nv { closed = Array(closed[(closed.count - nv)...]) }
        var vs: [JV] = []
        var sum = 0.0
        for c in closed {
            vs.append(.obj(["path": .str(c.path), "name": .str(sprintName(c.path)), "done_est": .num(c.done)]))
            sum += c.done
        }
        let vel = JV.obj(["sprints": .arr(vs), "average": .num(0)])
        if !closed.isEmpty { vel.set("average", .num(round2(sum / Double(closed.count)))) }
        res.set("velocity", vel)
        // milestones, epics, issues
        res.set("milestones", .arr(sortByDate(p.milestones.map { m.milestoneView(input, $0) }, "due")))
        res.set("epics", .arr(p.epics.map { m.epicView(input, $0) }))
        let done = m.issues.filter(\.done).count
        res.set("issues", .obj(["total": .int(m.issues.count), "open": .int(m.issues.count - done), "closed": .int(done)]))
        var recent = stableSorted(m.issues) { x, y in
            let ni = issueNumber(x.path), nj = issueNumber(y.path)
            return ni != nj ? ni > nj : x.path < y.path
        }
        if recent.count > 10 { recent = Array(recent[..<10]) }
        res.set("recent_issues", .arr(recent.map { m.issueView($0) }))
        return ([], res)
    }

    /// `sort.SliceStable`.
    static func stableSorted<T>(_ xs: [T], _ less: (T, T) -> Bool) -> [T] {
        xs.enumerated().sorted { a, b in
            if less(a.element, b.element) { return true }
            if less(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Compare the done estimate with the ideal line.
    static func sprintHealth(_ sp: GS, _ start: GS, _ end: GS, _ today: GS, _ total: Double, _ done: Double, _ added: Double) -> JV {
        let h = JV.obj(["sprint": .str(sp), "total_est": .num(total), "done_est": .num(done), "scope_added": .num(added)])
        guard let st = dayNumber(start), let en = dayNumber(end), let td = dayNumber(today), en >= st else { return h }
        let days = en - st + 1
        let elapsed = Swift.max(0, Swift.min(days, td - st + 1))
        let expected = round2(total * Double(elapsed) / Double(days))
        h.set("days", .int(days))
        h.set("elapsed", .int(elapsed))
        h.set("days_left", .int(days - elapsed))
        h.set("expected_est", .num(expected))
        if done >= expected - 0.1 * total {
            h.set("state", .str("on_track"))
        } else if done >= expected - 0.25 * total {
            h.set("state", .str("at_risk"))
        } else {
            h.set("state", .str("behind"))
        }
        return h
    }

    /// Sort views by a date field (undated last), then path.
    static func sortByDate(_ vs: [JV], _ k: GS) -> [JV] {
        stableSorted(vs) { x, y in
            let a = x[k]?.strOr("") ?? "", b = y[k]?.strOr("") ?? ""
            if a.isEmpty != b.isEmpty { return !a.isEmpty }
            if a != b { return a < b }
            return x["path"]!.s < y["path"]!.s
        }
    }

    // MARK: roadmap.read

    static func planRoadmapRead(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project"])
        let p = try loadProject(input, try a.str("project"), ctx)
        let m = buildModel(input, p, ctx)
        let res = JV.obj(["project": .str(p.file), "today": .str(m.today)])
        for f: GS in ["key", "title", "start", "target"] {
            let s = metaString(p.meta, f)
            if !s.isEmpty { res.set(f, .str(s)) }
        }
        var dates: [GS] = []
        func note(_ s: GS) { if isoDate(s) { dates.append(s) } }
        note(metaString(p.meta, "start"))
        note(metaString(p.meta, "target"))
        var sps: [JV] = []
        for k in p.sprints {
            let meta = m.bmeta[k] ?? nil
            let s = metaString(meta, "start"), en = metaString(meta, "end")
            let v = JV.obj(["path": .str(k), "name": .str(sprintName(k))])
            for (kk, x) in [("start", s), ("end", en), ("status", metaString(meta, "status")), ("goal", metaString(meta, "goal"))]
                where !x.isEmpty {
                v.set(GS(kk), .str(x))
            }
            let (total, done, _) = m.sprintSums(k)
            v.set("total_est", .num(total))
            v.set("done_est", .num(done))
            if !s.isEmpty && s <= m.today && m.today <= en && metaString(meta, "status") != "closed" { v.set("current", .bool(true)) }
            note(s)
            note(en)
            sps.append(v)
        }
        res.set("sprints", .arr(sortByDate(sps, "start")))
        var ms: [JV] = []
        for x in p.milestones {
            let v = m.milestoneView(input, x)
            note(metaString(v, "due"))
            ms.append(v)
        }
        res.set("milestones", .arr(sortByDate(ms, "due")))
        var eps: [JV] = []
        for x in p.epics {
            let v = m.epicView(input, x)
            note(metaString(v, "start"))
            note(metaString(v, "target"))
            eps.append(v)
        }
        res.set("epics", .arr(sortByDate(eps, "start")))
        if !dates.isEmpty {
            dates.sort()
            res.set("from", .str(dates[0]))
            res.set("to", .str(dates[dates.count - 1]))
        }
        return ([], res)
    }

    // MARK: creates

    static let reColor = GoRegexp(#"^(#[0-9a-fA-F]{6}|[1-6]|[a-z][a-z0-9-]{0,31})$"#)

    /// A title fit for a file name (card.promote's rule).
    static func safeName(_ s: GS) -> GS {
        var t = GoStr.trimSpace(regexReplaceAll(reFileUnsafe, oneLine(s), " "))
        t = GoStr.join(GoStr.fields(t), " ")
        let rs = GoStr.runes(t)
        if rs.count > 80 { t = GoStr.trimSpace(t.upTo(rs[80].i)) }
        return t
    }

    static func optDate(_ name: GS, _ v: GS) throws {
        if !v.isEmpty && !isoDate(v) { throw errf(errInvalidArgs, "\(name) must be YYYY-MM-DD") }
    }

    /// A link from note `from` to `target` in ctx.link_style.
    static func refLink(_ input: MultiIn, _ ctx: OpCtx, _ from: GS, _ target: GS) -> GS {
        let title = pmTitle(target, noteMeta(input.notes[target]!, ctx))
        if ctx.linkStyle == linkStyleWiki, let t = LinkIndex(linkFiles(input)).shortestWikiTarget(from, target) {
            return "[[" + t + "]]"
        }
        return markdownLink(from, target, title, "", false)
    }

    static func bodyWith(_ title: GS, _ desc: GS) -> GS {
        var body = "# " + title + "\n"
        let d = GoStr.trimSpace(GoStr.replacer([("\r\n", "\n"), ("\r", "\n")], desc))
        if !d.isEmpty { body += "\n" + d + "\n" }
        return body
    }

    static func planMilestoneCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project", "name", "due", "goal", "description"])
        let project = try a.str("project"), aname = try a.str("name"), due = try a.str("due")
        let goal = try a.str("goal"), description = try a.str("description")
        let p = try loadProject(input, project, ctx)
        let name = safeName(aname)
        if name.isEmpty { throw errf(errInvalidArgs, "name is empty") }
        try optDate("due", due)
        let np = try cleanPath(p.join(projectMilestones, name), ".md")
        if exists(input, np) { throw errf(errConflict, "\(np) exists") }
        let meta = JV.obj(["lumi": .str("milestone"), "title": .str(oneLine(aname)), "status": .str("aberto")])
        if !due.isEmpty { meta.set("due", .str(due)) }
        let g = oneLine(goal)
        if !g.isEmpty { meta.set("goal", .str(g)) }
        return ([createStep(np, "markdown", bodyWith(oneLine(aname), description), meta, ctx)], .obj(["path": .str(np)]))
    }

    static func planEpicCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project", "name", "milestone", "owner", "color", "start", "target", "description"])
        let project = try a.str("project"), aname = try a.str("name"), milestone = try a.str("milestone")
        let owner = try a.str("owner"), color = try a.str("color"), start = try a.str("start")
        let target = try a.str("target"), description = try a.str("description")
        let p = try loadProject(input, project, ctx)
        let name = safeName(aname)
        if name.isEmpty { throw errf(errInvalidArgs, "name is empty") }
        try optDate("start", start)
        try optDate("target", target)
        if !start.isEmpty && !target.isEmpty && target < start { throw errf(errInvalidArgs, "target is before start") }
        if !color.isEmpty && !reColor.matches(color) { throw errf(errInvalidArgs, "color is #rrggbb, 1-6 or a theme token") }
        let np = try cleanPath(p.join(projectEpics, name), ".md")
        if exists(input, np) { throw errf(errConflict, "\(np) exists") }
        let meta = JV.obj(["lumi": .str("epic"), "title": .str(oneLine(aname)), "status": .str("aberto")])
        if !milestone.isEmpty {
            let ms = p.resolveRef(input, ctx, np, milestone, p.milestones)
            if ms.isEmpty { throw errf(errNotFound, "milestone \"\(milestone)\" not found in \(p.file)") }
            meta.set("milestone", .str(refLink(input, ctx, np, ms)))
        }
        for (k, v) in [("owner", GoStr.trimPrefix(oneLine(owner), "@")), ("color", color), ("start", start), ("target", target)]
            where !v.isEmpty {
            meta.set(GS(k), .str(v))
        }
        return ([createStep(np, "markdown", bodyWith(oneLine(aname), description), meta, ctx)], .obj(["path": .str(np)]))
    }

    /// Validate a shared issue field of issue.create / issue.set and
    /// return the frontmatter value (nil = unset).
    static func issueField(_ input: MultiIn, _ ctx: OpCtx, _ p: PmProject, _ from: GS, _ field: GS, _ v0: JV?) throws -> JV? {
        guard let v = v0, !v.isNull else { return nil }
        switch field {
        case "est":
            var f: Double
            if v.isNum {
                f = v.n
            } else if v.isStr {
                guard let x = GoStr.parseFloat(GoStr.trimSpace(v.s)) else { throw errf(errInvalidArgs, "est must be a number") }
                f = x
            } else {
                throw errf(errInvalidArgs, "est must be a number")
            }
            if f < 0 || f > 1000 || f.isNaN { throw errf(errInvalidArgs, "est must be between 0 and 1000") }
            return .num(f)
        case "labels", "tags":
            var out: [GS] = []
            func clean(_ s: GS) -> GS { GoStr.trimSpace(GoStr.trimPrefix(GoStr.trimSpace(s), "#")) }
            if v.isStr {
                for s in GoStr.split(v.s, ",") where !clean(s).isEmpty { out.append(clean(s)) }
            } else if v.isArr {
                for e in v.arr {
                    guard e.isStr else { throw errf(errInvalidArgs, "\(field) are strings") }
                    if !clean(e.s).isEmpty { out.append(clean(e.s)) }
                }
            } else {
                throw errf(errInvalidArgs, "\(field) is a list of strings")
            }
            return out.isEmpty ? nil : .strs(out)
        default:
            break
        }
        var s: GS
        if v.isStr {
            s = GoStr.trimSpace(oneLine(v.s))
        } else if v.isNum {
            s = jsNumber(v.n)
        } else {
            throw errf(errInvalidArgs, "\(field) must be a string")
        }
        if s.isEmpty { return nil }
        switch field {
        case "due", "start", "target":
            if !isoDate(s) { throw errf(errInvalidArgs, "\(field) must be YYYY-MM-DD") }
        case "priority":
            if !rePriority.matches(s) { throw errf(errInvalidArgs, "priority must be p1, p2 or p3") }
        case "assignee":
            s = GoStr.trimPrefix(s, "@")
            if !reUserValue.matches(s) { throw errf(errInvalidArgs, "invalid assignee \"\(s)\"") }
        case "epic", "milestone":
            let cands = field == "milestone" ? p.milestones : p.epics
            let t = p.resolveRef(input, ctx, from, s, cands)
            if t.isEmpty { throw errf(errNotFound, "\(field) \"\(s)\" not found in \(p.file)") }
            return .str(refLink(input, ctx, from, t))
        default:
            break
        }
        return .str(s)
    }

    /// The fields issue.create takes and issue.set changes (frontmatter
    /// keys; sprint is derived from the card, never written).
    static let issueSetFields: Set<GS> = [
        "title", "status", "assignee", "est", "due", "start", "target",
        "priority", "labels", "tags", "epic", "milestone", "sprint",
    ]

    static func planIssueCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project", "title", "status", "assignee", "est", "due", "start", "target", "priority",
                                 "labels", "epic", "milestone", "sprint", "board", "lane", "index", "body", "card", "template", "folder"])
        let project = try a.str("project"), atitle = try a.str("title"), astatus = try a.str("status")
        var fields: [(GS, JV)] = []
        for k: GS in ["assignee", "due", "start", "target", "priority", "epic", "milestone"] { fields.append((k, .str(try a.str(k)))) }
        if let x = a.raw("est"), !x.isNull { fields.append(("est", x)) }
        if let x = a.raw("labels"), !x.isNull { fields.append(("labels", x)) }
        let asprint = try a.str("sprint"), alane = try a.str("lane"), abody = try a.str("body")
        let aboard = try a.str("board"), aindex = try a.optInt("index")
        let acard = try a.optBool("card"), atemplate = try a.str("template"), afolder = try a.optStr("folder")
        let p = try loadProject(input, project, ctx)
        if !reProjectKey.matches(p.key) { throw errf(errInvalidArgs, "\(p.file) has no valid key") }
        let title = safeName(atitle)
        if title.isEmpty { throw errf(errInvalidArgs, "title is empty") }
        let key = p.key + "-" + GoStr.itoa(nextIssueNumber(input, p.key))
        var folder = p.join(projectIssues)
        if let afolder { folder = GoStr.trim(afolder, "/") }
        let np = try cleanPath(pathJoin(folder, key + " " + title), ".md")
        if exists(input, np) { throw errf(errConflict, "\(np) exists") }
        // the card's board and lane
        let withCard = acard ?? true
        var board = p.backlog
        if !asprint.isEmpty && !aboard.isEmpty { throw errf(errInvalidArgs, "pass sprint or board, not both") }
        if let aindex, aindex < 0 { throw errf(errInvalidArgs, "index must be ≥ 0") }
        if !asprint.isEmpty {
            board = p.findSprint(input, ctx, asprint)
            if board.isEmpty { throw errf(errNotFound, "sprint \"\(asprint)\" not found in \(p.file)") }
        }
        if !aboard.isEmpty {
            board = p.findBoard(input, ctx, aboard)
            if board.isEmpty { throw errf(errNotFound, "board \"\(aboard)\" is not the backlog or a sprint of \(p.file)") }
        }
        var b: Board?
        var lane: Lane?
        if withCard {
            if board.isEmpty { throw errf(errNotFound, "\(p.file) has no backlog.md; pass card: false or sprint") }
            let bn = input.notes[board]!
            let bb = parseKanban(bn.text)
            if bb.lanes.isEmpty { throw errf(errInvalidArgs, "\(board) has no lanes") }
            lane = bb.lanes[0]
            if !alane.isEmpty { lane = try resolveLane(bb, noteCtx(ctx, board, bn), LaneRef(title: alane)) }
            b = bb
        }
        var status = oneLine(astatus)
        if status.isEmpty { status = lane?.title ?? "A fazer" }
        let meta = JV.obj(["lumi": .str("issue"), "title": .str(oneLine(atitle)), "status": .str(status)])
        for (k, v) in fields {
            if v.isStr && v.s.isEmpty { continue }
            if let x = try issueField(input, ctx, p, np, k, v) { meta.set(k, x) }
        }
        var body = bodyWith(oneLine(atitle), abody)
        // The template (SPEC-TEMPLATES): the `template` arg, else the folder
        // rule of the issues folder. {{title}} is the issue title, {{key}}
        // the KEY-n; the template's frontmatter fills what the issue fields
        // leave.
        let tpl = try issueTemplate(input, ctx, p, atemplate, folder, oneLine(atitle), key, abody, meta)
        if let tpl { body = tpl.body }
        var steps = [createStep(np, "markdown", body, meta, ctx)]
        let res = JV.obj(["path": .str(np), "key": .str(key)])
        if let tpl {
            res.set("template", .str(tpl.path))
            if tpl.rule { res.set("rule", .str(folder)) }
        }
        if withCard, let b, let lane {
            let bn = input.notes[board]!
            let bctx = noteCtx(ctx, board, bn)
            bctx.idn = ctx.idn
            let id = bctx.nextBlockID()
            ctx.idn = bctx.idn
            let line = promoteLink(input, ctx, board, np, key + " " + title) + " ^" + id
            var at = lane.cards.count
            if let aindex { at = min(aindex, at) }
            let ins = insertCardAt(b, lane, at, cardLines(line, false, b.marker, b.indent, b.eol))
            steps.append(RawStep(note: board, text: bn.text, edits: [ins]))
            let after = parseKanban(OpsEdits.apply(bn.text, [ins]))
            for l in after.lanes where l.index == lane.index && at < l.cards.count {
                res.set("card", addrOf(after, l.cards[at]).jv)
            }
            res.set("board", .str(board))
        }
        return (steps, res)
    }

    /// issue.create's template part: the rendered body, the template path
    /// and whether a folder rule chose it (nil = no template). Fills meta
    /// with the template's frontmatter where the issue fields left gaps.
    static func issueTemplate(_ input: MultiIn, _ ctx: OpCtx, _ p: PmProject, _ arg: GS, _ folder: GS, _ title: GS,
                              _ key: GS, _ desc: GS, _ meta: JV) throws -> (body: GS, path: GS, rule: Bool)? {
        var tplArg = arg, ruleTpl = false
        if tplArg.isEmpty, let r = ctx.matchRule(folder), !r.template.isEmpty, r.kind.isEmpty || r.kind == "note" {
            tplArg = r.template
            ruleTpl = true
        }
        if tplArg.isEmpty { return nil }
        let (tp, tn) = try resolveTemplate(input, tplArg, ctx)
        var (tb, tmeta, tkind) = templateParts(tp, tn, ctx)
        if tkind != "markdown" { throw errf(errInvalidArgs, "the template \(tp) is not a markdown note") }
        let vars = issueVars(ctx.templateVars(title, folder), key, pmTitle(p.file, p.meta))
        tb = normEOL(tb)
        let (rendered, cur) = renderTemplateB(tb, vars)
        let body = issueBody(rendered, cur, desc)
        for kv in renderMeta(tmeta, vars).obj where !meta.has(kv.k) && metaKeys.contains(kv.k) {
            meta.set(kv.k, kv.v)
        }
        return (body, tp, ruleTpl)
    }

    /// The template variables of a new issue: {{key}} is the KEY-n,
    /// {{project}} the project's title (SPEC-PROJECTS §3).
    static func issueVars(_ v0: TemplateVars, _ key: GS, _ project: GS) -> TemplateVars {
        var v = v0
        v.key = key
        v.project = project
        return v
    }

    /// Place issue.create's body in the rendered template: at the first
    /// {{cursor}}; else at the end of the first "Descrição" section (any
    /// level, case and accents ignored); else after the template.
    static func issueBody(_ tpl: GS, _ cursor: Int, _ body: GS) -> GS {
        let d = GoStr.trim(normEOL(body), "\n")
        if GoStr.trimSpace(d).isEmpty { return tpl }
        if cursor >= 0 { return tpl.upTo(cursor) + d + tpl.from(cursor) }
        let ls = scanMarkdown(tpl)
        for l in ls where l.heading > 0 && !l.inFence && foldStatus(l.headingText) == "descricao" {
            guard let (at, pre) = try? sectionInsert(tpl, ls, l.headingText, false) else { break }
            let eol = eolOf(tpl)
            var ins = pre + d + eol
            let rest = tpl.from(at)
            let lead = GoStr.trimLeft(rest, " \t")
            if !GoStr.trimSpace(rest).isEmpty && !GoStr.hasPrefix(lead, "\n") && !GoStr.hasPrefix(lead, "\r\n") { ins += eol }
            return tpl.upTo(at) + ins + rest
        }
        if GoStr.trimSpace(tpl).isEmpty { return d + "\n" }
        return GoStr.trimRight(tpl, "\n") + "\n\n" + d + "\n"
    }

    // MARK: issue.set

    static func planIssueSet(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["issue", "field", "value"])
        let aissue = try a.str("issue"), field = try a.str("field")
        let value: JV? = a.raw("value").flatMap { $0.isNull ? nil : $0 }
        if !issueSetFields.contains(field) { throw errf(errInvalidArgs, "field \"\(field)\" cannot be set on an issue") }
        var ip = GoStr.trimSpace(aissue)
        if !GoStr.hasSuffix(ip, ".md") { ip += ".md" }
        let n = try note(input, ip)
        let root = projectRoot(input, ip)
        if root.isEmpty { throw errf(errInvalidArgs, "\(ip) is not inside a project") }
        let p = try loadProject(input, root, ctx)
        if !p.issues.contains(ip) { p.issues.append(ip) }
        let m = buildModel(input, p, ctx)
        let issue = m.byPath[ip]!
        let ictx = noteCtx(ctx, ip, n)
        let cur = noteMeta(n, ictx)
        let patch = MetaPatch()
        let res = JV.obj(["issue": .str(ip), "field": .str(field)])
        var before: [RawStep] = [], after: [RawStep] = [] // board inserts run before the issue step, deletes after

        func setMeta(_ k: GS, _ v: JV?) {
            guard let v else {
                if cur?.has(k) == true { patch.unset.append(k) }
                return
            }
            if !(cur?[k] ?? .null).jsonEqual(v) { patch.sets.set(k, v) }
        }

        switch field {
        case "title":
            let s = value?.isStr == true ? value!.s : GS()
            if oneLine(s).isEmpty { throw errf(errInvalidArgs, "title is empty") }
            setMeta("title", .str(oneLine(s)))
        case "status":
            guard let v = value, v.isStr, !oneLine(v.s).isEmpty else { throw errf(errInvalidArgs, "status is a non-empty string") }
            var s = oneLine(v.s)
            // the card follows to the lane of that name on its board (and
            // the status takes the lane's spelling)
            if let c = issue.card {
                for l in c.b.lanes {
                    if GoStr.equalFold(l.title, s) { s = l.title }
                    if GoStr.equalFold(l.title, s) && l.title != c.lane {
                        let bn = input.notes[c.board]!
                        let args = JV.obj(["card": c.addr.jv, "to_lane": .obj(["title": .str(l.title), "i": .int(l.index)])])
                        let plan = try planCardMove(bn.text, args, noteCtx(ctx, c.board, bn))
                        after.append(RawStep(note: c.board, text: bn.text, edits: plan.edits))
                        if let r = plan.result, r.isObj { res.set("card", r["card"] ?? .null) }
                        res.set("board", .str(c.board))
                        break
                    }
                }
            }
            setMeta("status", .str(s))
        case "sprint":
            var target = p.backlog
            if let v = value {
                let s = v.isStr ? v.s : GS()
                target = p.findSprint(input, ctx, s)
                if target.isEmpty { throw errf(errNotFound, "sprint \(v) not found in \(p.file)") }
            }
            if target.isEmpty { throw errf(errNotFound, "\(p.file) has no backlog.md") }
            res.set("board", .str(target))
            if let c = issue.card, c.board == target { break } // already there
            let tn = input.notes[target]!
            let tb = m.boards[target]!
            if tb.lanes.isEmpty { throw errf(errInvalidArgs, "\(target) has no lanes") }
            var body: GS
            if let c = issue.card {
                body = withBlockID(c.b, c.card, ctx).0
                body = relinkBody(p.ix, body, c.board, target)
                let fixed = stripStatusForLane(body)
                if !fixed.isEmpty { body = fixed }
            } else {
                let id = ctx.nextBlockID()
                body = cardLines(promoteLink(input, ctx, target, ip, linkLabel(issue)) + " ^" + id, false, tb.marker, tb.indent, tb.eol)
            }
            let ins = insertCards(tb, tb.lanes[0], [body])
            before.append(RawStep(note: target, text: tn.text, edits: [ins]))
            setMeta("status", .str(tb.lanes[0].title))
            if let c = issue.card {
                let sn = input.notes[c.board]!
                after.append(RawStep(note: c.board, text: sn.text, edits: deleteCards(c.b, [c.card])))
            }
            let na = parseKanban(OpsEdits.apply(tn.text, [ins]))
            let l = na.lanes[0]
            if !l.cards.isEmpty { res.set("card", addrOf(na, l.cards[l.cards.count - 1]).jv) }
        default:
            setMeta(field, try issueField(input, ctx, p, ip, field, value))
        }
        var steps = before
        if !patch.isEmpty {
            let plan = Plan()
            withMeta(n.text, ictx, plan, patch)
            steps.append(RawStep(note: ip, text: n.text, edits: plan.edits, meta: plan.meta, cur: cur))
        }
        steps += after
        return (steps, res)
    }

    static func linkLabel(_ i: PmIssue) -> GS {
        if !i.key.isEmpty { return GoStr.trimSuffix(pathBase(i.path), ".md") }
        return i.title
    }

    /// Uncheck a carried card body (a done card that moves to another
    /// sprint starts open). "" = unchanged.
    static func stripStatusForLane(_ body: GS) -> GS {
        let im = itemMatch(body)
        if !im.ok || im.box < 0 { return "" }
        if StatusSet.default.of(body.s(im.box, im.box + im.boxLen)).isDone {
            return body.upTo(im.box) + " " + body.from(im.box + im.boxLen)
        }
        return ""
    }

    /// Rewrite the relative markdown links of a card body that moves from
    /// one board to another in a different folder, so they keep pointing
    /// at the same files (wikilinks and external links are left as they
    /// are). Used by sprint.plan, sprint.close and issue.set sprint.
    static func relinkBody(_ ix: LinkIndex, _ body0: GS, _ from: GS, _ to: GS) -> GS {
        if pathDir(from) == pathDir(to) { return body0 }
        var body = body0
        for l in scanLinks(body0, 0).reversed() {
            if l.wiki || !isInternalDest(l.dest) { continue }
            guard let target = ix.resolveMarkdown(from, l.dest) else { continue }
            let (_, frag, hasFrag) = mdDestParts(l.dest)
            body = body.upTo(l.destStart) + markdownDest(to, target, frag, hasFrag) + body.from(l.destEnd)
        }
        return body
    }

    // MARK: issue.list

    static func planIssueList(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["project", "open", "sprint", "assignee", "epic", "milestone", "label"])
        let project = try a.str("project"), aopen = try a.optBool("open"), asprint = try a.str("sprint")
        let aassignee = try a.str("assignee"), aepic = try a.str("epic"), amilestone = try a.str("milestone")
        let alabel = try a.str("label")
        let p = try loadProject(input, project, ctx)
        let m = buildModel(input, p, ctx)
        var sprint: GS = ""
        if !asprint.isEmpty {
            sprint = p.findSprint(input, ctx, asprint)
            if sprint.isEmpty { throw errf(errNotFound, "sprint \"\(asprint)\" not found in \(p.file)") }
        }
        var epic: GS = "", ms: GS = ""
        if !aepic.isEmpty {
            epic = p.resolveRef(input, ctx, p.file, aepic, p.epics)
            if epic.isEmpty { throw errf(errNotFound, "epic \"\(aepic)\" not found in \(p.file)") }
        }
        if !amilestone.isEmpty {
            ms = p.resolveRef(input, ctx, p.file, amilestone, p.milestones)
            if ms.isEmpty { throw errf(errNotFound, "milestone \"\(amilestone)\" not found in \(p.file)") }
        }
        let who = GoStr.trimPrefix(GoStr.trimSpace(aassignee), "@")
        let list = stableSorted(m.issues) { x, y in
            let ni = issueNumber(x.path), nj = issueNumber(y.path)
            return ni != nj ? ni < nj : x.path < y.path
        }
        var out: [JV] = []
        for i in list {
            if let aopen, aopen == i.done { continue }
            if !sprint.isEmpty && (i.card == nil || i.card!.board != sprint) { continue }
            if !who.isEmpty && !GoStr.equalFold(metaString(i.meta, "assignee"), who) { continue }
            if !epic.isEmpty && i.epic != epic { continue }
            if !ms.isEmpty && i.milestone != ms { continue }
            if !alabel.isEmpty && !stringList(i.meta?["labels"]).contains(where: { GoStr.equalFold($0, GoStr.trimPrefix(alabel, "#")) }) {
                continue
            }
            out.append(m.issueView(i))
        }
        return ([], .obj(["project": .str(p.file), "issues": .arr(out)]))
    }
}
