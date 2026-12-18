import Foundation

// Wave N3 of SPEC-NAVEGACAO-PROJETOS on the Mac (§6): Ciclo (the ruler
// over two columns, Backlog │ the viewed cycle with its capacity bar and
// burndown strip), the cycle picker, the jumps (`[c` `]c` `[C` `]C`
// `g a` `g42⏎`, a count + `c`), `C` `S` `X` (with the carry prompt) and
// `L` / `H` (`cycle.plan`), and Relatórios over v2 data: velocity from
// `cycle.summary`, the viewed cycle's burndown from `cycle.report`, the
// counts from the loaded rows. Points are the project's (§6.1.1); a
// local book plans the reads itself (P2Local), a bound book asks the
// executor, and either falls back to the planner over the loaded book.

/// One cycle in detail (`cycle.report`).
public struct P2CycleReport: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public var date: String
        public var ideal: Double
        public var remaining: Double?
    }

    public struct Person: Equatable, Sendable {
        public var assignee: String?
        public var planned: Double
        public var done: Double
    }

    public var path = ""
    public var planned = 0.0, done = 0.0, open = 0.0
    public var carriedOut = 0
    public var total = 0, doneIssues = 0, openIssues = 0
    public var capacity: Double?
    public var load: Double?
    public var burndown: [Point] = []
    public var step = 1
    public var byAssignee: [Person] = []

    public init() {}

    public static func from(_ v: JV?) -> P2CycleReport? {
        guard let v, v.isObj, let c = v["cycle"], c.isObj else { return nil }
        func n(_ x: JV?) -> Double { x?.isNum == true ? x!.n : 0 }
        var r = P2CycleReport()
        r.path = c["path"]?.strOr("").str ?? ""
        if c["capacity"]?.isNum == true { r.capacity = n(c["capacity"]) }
        r.planned = n(v["points"]?["planned"])
        r.done = n(v["points"]?["done"])
        r.open = n(v["points"]?["open"])
        r.carriedOut = Int(n(v["points"]?["carried_out"]))
        r.total = Int(n(v["issues"]?["total"]))
        r.doneIssues = Int(n(v["issues"]?["done"]))
        r.openIssues = Int(n(v["issues"]?["open"]))
        if v["load"]?.isNum == true { r.load = n(v["load"]) }
        if v["step"]?.isNum == true { r.step = Int(n(v["step"])) }
        r.burndown = (v["burndown"]?.arr ?? []).map {
            Point(date: $0["date"]?.strOr("").str ?? "", ideal: n($0["ideal"]), remaining: $0["remaining"]?.isNum == true ? n($0["remaining"]) : nil)
        }
        r.byAssignee = (v["by_assignee"]?.arr ?? []).map {
            Person(assignee: $0["assignee"]?.isStr == true ? $0["assignee"]!.s.str : nil, planned: n($0["planned"]), done: n($0["done"]))
        }
        return r
    }
}

/// Relatórios' counts (§6.1.1): the project's issues by status, open,
/// done and total. Computed when the cycles load (a reload, a view switch).
public struct P2IssueCounts: Equatable, Sendable {
    public var open = 0, done = 0, total = 0
    /// Status id → issues, in registry order, only statuses with issues.
    public var perStatus: [Pair] = []
    public struct Pair: Equatable, Sendable { public var status: String; public var count: Int }
    public init() {}
}

/// The cycle picker (`c`, §6.4): the query, the cursor (a cycle path or
/// a quarter key) and the quarters the person folded or opened.
public struct P2CyclePicker: Equatable, Sendable {
    public var query = ""
    /// `/` started a query: j / k / q are text even while it is empty.
    public var typing = false
    /// A cycle path, or `group:<key>` on a quarter header.
    public var cursor = ""
    /// Quarters whose open state the person flipped (`h` / `l` / `Enter`).
    public var flipped: Set<String> = []
}

/// The carry prompt of `X` (§6.2.1): carry the open issues to the next
/// cycle (default) or return them to the backlog.
public struct P2CarryPrompt: Equatable, Sendable {
    public var cycle: String
    public var next: String?
    public var open: Int
    /// 0 = carry to the next cycle, 1 = back to the backlog.
    public var cursor = 0
}

/// Everything Ciclo and Relatórios hold (one stored value on the model).
public struct P2CycleState: Equatable, Sendable {
    /// Every cycle of the book in ruler order, with the project's points.
    public var cycles: [PNCycle] = []
    public var loaded = false
    /// The viewed cycle (its path, §6.1 identity).
    public var viewed: String?
    public var report: P2CycleReport?
    public var picker: P2CyclePicker?
    public var carry: P2CarryPrompt?
    /// Relatórios: the chart shown (0 velocity, 1 burndown, 2 counts) and
    /// whether it reads as its table (`t`).
    public var chart = 0
    public var table = false
    /// Relatórios' counts chart, read once per load (not per render).
    public var counts = P2IssueCounts()
    public init() {}
}

/// The charts of Relatórios, in `h` / `l` order.
public enum P2Chart: Int, CaseIterable, Sendable {
    case velocity, burndown, counts
}

extension P2ViewModel {
    // MARK: reading

    var cycleProjectArg: JV { .str(GS(scope.isEmpty || isOverview ? "all" : scope)) }

    /// A read op: the backend (local planner or executor), else the planner
    /// over the loaded book (a server that predates 1.13.0).
    func cycleRead(_ op: String, _ args: JV) async -> JV? {
        if let r = try? await backend.runMulti(op, args: args), r.isObj, r["cycles"] != nil || r["points"] != nil { return r }
        return try? book?.plan(op, args: args, ctx: P2Context(today: book?.today ?? backend.today)).result
    }

    /// The viewed cycle, in ruler order.
    public var viewedIndex: Int { cyc.cycles.firstIndex { $0.path == cyc.viewed } ?? -1 }
    public var viewedCycle: PNCycle? { let i = viewedIndex; return i >= 0 ? cyc.cycles[i] : nil }

    /// Read every cycle (`cycle.summary`, paged by `next`), keep or settle
    /// the viewed one, then its report.
    public func loadCycles() async {
        var rows: [JV] = []
        var after: String?
        for _ in 0..<20 {
            var pairs: [(GS, JV)] = [("project", cycleProjectArg)]
            if let after { pairs.append(("after", .str(GS(after)))) }
            guard let r = await cycleRead("cycle.summary", .obj(pairs: pairs)) else { break }
            rows += r["cycles"]?.arr ?? []
            guard r["more"]?.b == true, let n = r["next"], n.isStr else { break }
            after = n.s.str
        }
        cyc.cycles = ProjNavCycles.order(rows.map(PNCycle.from))
        cyc.loaded = true
        cyc.counts = issueCounts()
        if cyc.viewed == nil || viewedIndex < 0 {
            let d = ProjNavCycles.defaultIndex(cyc.cycles)
            cyc.viewed = d >= 0 ? cyc.cycles[d].path : nil
        }
        await loadReport()
    }

    func loadReport() async {
        guard let v = cyc.viewed else {
            cyc.report = nil
            rebuild()
            return
        }
        let pairs: [(GS, JV)] = [("cycle", .str(GS(v))), ("project", cycleProjectArg)]
        let r = await cycleRead("cycle.report", .obj(pairs: pairs))
        if cyc.viewed == v { cyc.report = P2CycleReport.from(r) }
        rebuild()
    }

    /// Relatórios' counts over the loaded book.
    func issueCounts() -> P2IssueCounts {
        var c = P2IssueCounts()
        let rows = book?.list(query: "status:all", project: isOverview ? "" : scope) ?? []
        var by: [String: Int] = [:]
        for r in rows {
            if let id = registry.status(r.status)?.id { by[id, default: 0] += 1 }
            if P2Category.isOpen(r.category) { c.open += 1 }
            if r.category == P2Category.done { c.done += 1 }
        }
        c.total = rows.count
        c.perStatus = registry.statuses.compactMap { s in by[s.id].map { P2IssueCounts.Pair(status: s.id, count: $0) } }
        return c
    }

    /// Read again when Ciclo or Relatórios is on screen.
    func refreshCyclesIfShown() {
        guard view == .cycle || view == .reports else { return }
        Task { @MainActor [weak self] in await self?.loadCycles() }
    }

    // MARK: the body (two columns)

    /// Ciclo's columns: Backlog (open issues with no cycle, rank order) │
    /// the viewed cycle's issues. The filter applies to both (§2).
    func buildCycleColumns(_ book: P2Book) -> [P2Column] {
        let rows = book.list(query: query.isEmpty ? "status:all" : (P2Query.parse(query).hasField("status") ? query : query + " status:all"),
                             project: scope)
        let viewed = cyc.viewed
        var backlog = P2Column(id: Self.backlogColumn, label: L("projects2.cycle.backlog"), category: P2Category.backlog, rows: [], collapsed: false)
        var cycle = P2Column(id: Self.cycleColumn, label: viewedCycle?.name ?? L("projects2.view.cycle"), category: P2Category.active,
                             rows: [], collapsed: false)
        for r in rows {
            if (r.cycle ?? "").isEmpty {
                if P2Category.isOpen(r.category) { backlog.rows.append(r) }
            } else if let viewed, r.cycle == viewed {
                cycle.rows.append(r)
            }
        }
        backlog.tone = "muted"
        cycle.tone = "primary"
        return [backlog, cycle]
    }

    static let backlogColumn = "~backlog"
    static let cycleColumn = "~cycle"

    /// The cursor in Ciclo: stays on its issue when shown, else the same
    /// row index of its column, clamped (§6.2), else the first issue.
    func settleCycleCursor() {
        if boardCol >= columns.count { boardCol = max(0, columns.count - 1) }
        if let p = cursorPath, let (c, _) = locate(p) {
            boardCol = c
            return
        }
        guard columns.indices.contains(boardCol) else { cursorPath = nil; return }
        let rows = columns[boardCol].rows
        if let i = cycleRowMemory, !rows.isEmpty {
            cursorPath = rows[min(i, rows.count - 1)].path
        } else if let r = rows.first {
            cursorPath = r.path
        } else if let c = columns.firstIndex(where: { !$0.rows.isEmpty }) {
            boardCol = c
            cursorPath = columns[c].rows.first?.path
        } else {
            cursorPath = nil
        }
    }

    func cycleMove(_ n: Int) {
        guard columns.indices.contains(boardCol) else { return }
        let rows = columns[boardCol].rows
        guard !rows.isEmpty else { return }
        let i = cursorPath.flatMap { p in rows.firstIndex { $0.path == p } } ?? 0
        cursorPath = rows[min(max(0, i + n), rows.count - 1)].path
        if selecting, let p = cursorPath { selected.insert(p) }
    }

    func cycleEdge(top: Bool) {
        guard columns.indices.contains(boardCol) else { return }
        cursorPath = (top ? columns[boardCol].rows.first : columns[boardCol].rows.last)?.path ?? cursorPath
    }

    /// `h` / `l` between the two columns; past an end it refuses.
    func cycleColumnMove(_ d: Int) {
        let to = boardCol + d
        guard columns.indices.contains(to) else {
            refuse(L(d < 0 ? "projects2.edge.first_column" : "projects2.edge.last_column"))
            return
        }
        // boardCol can be stale (a view switch, a column vanished)
        let row = columns.indices.contains(boardCol) ? columns[boardCol].rows.firstIndex { $0.path == cursorPath } ?? 0 : 0
        boardCol = to
        let rows = columns[to].rows
        cursorPath = rows.isEmpty ? nil : rows[min(row, rows.count - 1)].path
    }

    // MARK: moving the viewed cycle

    /// View the cycle at index i (ruler order): the cycle column and its
    /// report follow; the cursor keeps its column and row index (§6.2).
    func viewCycle(at i: Int, open: Bool = true) {
        guard cyc.cycles.indices.contains(i) else { return }
        let p = cyc.cycles[i].path
        if open, view != .cycle { setView(.cycle) }
        guard p != cyc.viewed else { return }
        cycleRowMemory = columns.indices.contains(boardCol) ? columns[boardCol].rows.firstIndex { $0.path == cursorPath } : nil
        if boardCol == 1 { cursorPath = nil }
        cyc.viewed = p
        cyc.report = nil
        rebuild()
        onStateChange?()
        Task { @MainActor [weak self] in await self?.loadReport() }
    }

    /// A click on the ruler or the picker.
    public func viewCycle(path: String) {
        if let i = cyc.cycles.firstIndex(where: { $0.path == path }) { viewCycle(at: i) }
    }

    /// The viewed cycle for a step (and the default cycle when none is viewed).
    var stepFrom: Int {
        let v = viewedIndex
        return v >= 0 ? v : ProjNavCycles.defaultIndex(cyc.cycles)
    }

    /// VoiceOver's adjustable ruler: the same step as `[c` / `]c`.
    public func stepCycle(_ by: Int) { cycleStep(by) }

    func cycleStep(_ by: Int) {
        let (to, edge) = ProjNavCycles.step(n: cyc.cycles.count, viewed: stepFrom, by: by)
        switch edge {
        case "none": refuse(L("projects2.cycle.none_in_book"))
        case "first": refuse(L("projects2.edge.first_cycle"))
        case "last": refuse(L("projects2.edge.last_cycle"))
        default: viewCycle(at: to)
        }
    }

    func cycleActive() {
        let a = ProjNavCycles.activeIndex(cyc.cycles)
        let i = a >= 0 ? a : ProjNavCycles.defaultIndex(cyc.cycles)
        guard i >= 0 else { refuse(L("projects2.cycle.none_in_book")); return }
        if view != .cycle { setView(.cycle) }
        viewCycle(at: i)
    }

    /// `g42⏎`, `:ciclo 42`, a count + `c`: the cycle carrying the number.
    /// From another view a refused number stays put with the notice.
    public func cycleGoto(_ n: Int) {
        let (i, nf) = ProjNavCycles.resolveNumber(cyc.cycles, n)
        if let nf {
            refuse(ProjNavCycles.notice(n, nf))
            return
        }
        viewCycle(at: i)
    }

    /// `:ciclo <name>`: the cycle by name, else the picker on that query.
    public func cycleGoto(name: String) {
        if let i = ProjNavCycles.resolveName(cyc.cycles, name) {
            viewCycle(at: i)
            return
        }
        if view != .cycle { setView(.cycle) }
        openCyclePicker(query: name)
    }

    /// The cycle keys outside Ciclo open it first (§6.2); the summary may
    /// still be loading, so they wait for it.
    func withCycles(_ body: @escaping @MainActor (P2ViewModel) -> Void) {
        if cyc.loaded {
            body(self)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadCycles()
            body(self)
        }
    }

    // MARK: the picker (§6.4)

    public var cyclePickerRows: [PNPickerRow] {
        guard let p = cyc.picker else { return [] }
        return ProjNavCycles.pickerRows(cyc.cycles, query: p.query, viewed: cyc.viewed ?? "", flipped: p.flipped)
    }

    public func openCyclePicker(query: String = "") {
        var p = P2CyclePicker()
        p.query = query
        p.typing = !query.isEmpty
        cyc.picker = p
        let cursor = ProjNavCycles.pickerCursor(cyclePickerRows, query: query, viewed: cyc.viewed ?? "")
        cyc.picker?.cursor = cursor
    }

    public func closeCyclePicker() { cyc.picker = nil }

    /// The rows the cursor stops on: cycles and quarter headers.
    var cyclePickerStops: [String] {
        cyclePickerRows.compactMap { r in r.kind == "cycle" ? r.path : r.kind == "group" ? "group:" + r.key : nil }
    }

    func cyclePickerKey(_ tok: String, text: String?) -> Bool {
        guard var p = cyc.picker else { return false }
        let onGroup = p.cursor.hasPrefix("group:")
        let queryOn = p.typing || !p.query.isEmpty
        if let cmd = ProjNavPickerKeys.command(tok, query: queryOn, group: onGroup) {
            let stops = cyclePickerStops
            let i = stops.firstIndex(of: p.cursor) ?? 0
            switch cmd {
            case "palette.next": if !stops.isEmpty { p.cursor = stops[min(i + 1, stops.count - 1)] }
            case "palette.prev": if !stops.isEmpty { p.cursor = stops[max(i - 1, 0)] }
            case "cursor.bottom": p.cursor = stops.last ?? p.cursor
            case "project.fold":
                guard onGroup else {
                    cyc.picker = p
                    return true
                }
                let key = String(p.cursor.dropFirst("group:".count))
                let isOpen = cyclePickerRows.first { $0.kind == "group" && $0.key == key }?.open ?? false
                let op = ProjNavPickerKeys.foldOp(tok)
                if op == "toggle" || (op == "open") != isOpen { p.flipped.formSymmetricDifference([key]) }
            case "palette.run":
                cyc.picker = nil
                if let i = cyc.cycles.firstIndex(where: { $0.path == p.cursor }) { viewCycle(at: i) }
                return true
            case "picker.clear":
                p.query = ""
                p.typing = false
                p.flipped = []
                cyc.picker = p
                let cursor = ProjNavCycles.pickerCursor(cyclePickerRows, query: "", viewed: cyc.viewed ?? "")
                cyc.picker?.cursor = cursor
                return true
            case "palette.close":
                cyc.picker = nil
                return true
            default: break
            }
            cyc.picker = p
            return true
        }
        if tok == "<BS>" {
            if !p.query.isEmpty { p.query.removeLast() }
        } else if tok == "/", !queryOn {
            p.typing = true
        } else if let t = text ?? (tok.count == 1 ? tok : nil), !t.isEmpty, !t.hasPrefix("<") {
            p.query += t
            p.typing = true
        } else {
            return true   // the picker owns the keyboard while open
        }
        cyc.picker = p
        let cursor = ProjNavCycles.pickerCursor(cyclePickerRows, query: p.query, viewed: cyc.viewed ?? "")
        cyc.picker?.cursor = cursor
        return true
    }

    // MARK: C S X (§6.2.1)

    /// `C`: the next cycle after the last dated one: its number + 1 when
    /// names carry numbers, the same length, starting the day after; the
    /// properties field edits the rest. Then Ciclo views it.
    func cycleNew() {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        let today = book?.today ?? backend.today
        let dated = cyc.cycles.filter { !$0.start.isEmpty && !$0.end.isEmpty }
        var start = today, length = 13
        if let last = dated.last, let s = Ops.dayNumber(GS(last.start)), let e = Ops.dayNumber(GS(last.end)), e >= s {
            length = e - s
            start = max(Ops.formatDay(e + 1).str, today)
        }
        let end = P2Book.addDays(start, length)
        var title = L("projects2.cycle.new_title", start)
        // the latest numbered cycle in ruler order names the next one
        if let c = cyc.cycles.last(where: { ProjNavCycles.number($0.name) != nil }), let n = ProjNavCycles.number(c.name) {
            let digits = String(n)
            title = c.name.hasSuffix(digits) ? String(c.name.dropLast(digits.count)) + String(n + 1) : String(n + 1)
        }
        let c = call("cycle.create", [("title", .str(GS(title))), ("start", .str(GS(start))), ("end", .str(GS(end)))])
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let res = try await self.backend.batch([c])
                let path = (res.last ?? nil)?["path"]?.s.str
                if let path { self.cyc.viewed = path }
                self.onFlash?(L("projects2.cycle.created", title), false, self.backend.undoToken())
                await self.reload()
                self.onWrote?()
            } catch {
                self.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
            }
        }
    }

    /// `S`: start the viewed cycle (`cycle.set status active`). It closes
    /// no other; one already active stays active, with a notice.
    func cycleStart() {
        guard let c = viewedCycle else { refuse(L("projects2.cycle.none_in_book")); return }
        switch c.state {
        case "active": refuse(L("projects2.cycle.already_active")); return
        case "closed": refuse(L("projects2.cycle.closed")); return
        default: break
        }
        let other = cyc.cycles.last { $0.state == "active" && $0.path != c.path }
        let call = call("cycle.set", [("cycle", .str(GS(c.path))), ("field", .str("status")), ("value", .str("active"))])
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.write([call], L("projects2.cycle.started", c.name), select: self.cursorPath)
            if let other { self.say(L("projects2.cycle.still_active", other.name)) }
        }
    }

    /// `X`: the carry prompt for the viewed cycle (§6.2.1).
    func cycleCloseAsk() {
        guard let c = viewedCycle else { refuse(L("projects2.cycle.none_in_book")); return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        if c.state == "closed" { refuse(L("projects2.cycle.closed")); return }
        let next = Self.carryTarget(c, in: cyc.cycles)
        // N is what `cycle.close` carries: every open issue linking the
        // cycle, book-wide (§6.2.1), not this project's share
        Task { @MainActor [weak self] in
            guard let self else { return }
            let r = await self.cycleRead("cycle.report", .obj(pairs: [("cycle", .str(GS(c.path))), ("project", .str("all"))]))
            guard self.cyc.viewed == c.path, self.view == .cycle else { return }
            let open = r.flatMap(P2CycleReport.from)?.openIssues ?? self.cyc.report?.openIssues ?? 0
            self.cyc.carry = P2CarryPrompt(cycle: c.path, next: next, open: open, cursor: next == nil ? 1 : 0)
        }
    }

    /// Where `carry: next` lands, as the planner picks it: the earliest
    /// not-closed cycle with a `start` after the closing cycle's `end`.
    static func carryTarget(_ c: PNCycle, in cycles: [PNCycle]) -> String? {
        cycles.filter { $0.path != c.path && $0.state != "closed" && !$0.start.isEmpty && $0.start > c.end }
            .min { $0.start != $1.start ? $0.start < $1.start : $0.path < $1.path }?.path
    }

    func carryKey(_ tok: String) -> Bool {
        guard var p = cyc.carry else { return false }
        switch tok {
        case "j", "<Down>", "<C-n>", "<C-j>": p.cursor = 1
        case "k", "<Up>", "<C-p>", "<C-k>": p.cursor = p.next == nil ? 1 : 0
        case "<CR>":
            cyc.carry = nil
            cycleClose(p.cycle, carry: p.cursor == 0 ? "next" : "backlog")
            return true
        case "<Esc>", "q":
            cyc.carry = nil
            return true
        default: return true
        }
        cyc.carry = p
        return true
    }

    /// `cycle.close {cycle, carry}`: above 500 open issues the client loops
    /// `next`; "Desfazer" reverts the whole gesture newest first.
    func cycleClose(_ path: String, carry: String) {
        let name = cyc.cycles.first { $0.path == path }?.name ?? NoteStem.of(path)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var calls: [ProjectVerbCall] = []
            var after = ""
            var carried = 0
            do {
                for _ in 0..<200 {
                    var pairs: [(String, JV)] = [("cycle", .str(GS(path))), ("carry", .str(GS(carry)))]
                    if !after.isEmpty { pairs.append(("after", .str(GS(after)))) }
                    let c = self.call("cycle.close", pairs)
                    calls.append(c)
                    let r = try await self.backend.batch([c]).last ?? nil
                    carried += Int(r?["carried"]?.n ?? 0)
                    guard let n = r?["next"], n.isStr, !n.s.isEmpty else { break }
                    after = n.s.str
                }
                self.onFlash?(L("projects2.cycle.closed_toast", name, carried), false, self.backend.undoToken())
                await self.reload()
                self.onWrote?()
            } catch {
                self.onFlash?(ProjectError.message(error, fallback: L("projects2.error.write")), true, nil)
                await self.reload()
            }
        }
    }

    // MARK: L / H (§6.2.1)

    /// `cycle.plan {cycle, issues, mode}`: one request for the cursor or
    /// the selection. The edges refuse before any request.
    func cyclePlan(_ dir: String) {
        guard let c = viewedCycle else { refuse(L("projects2.cycle.none_in_book")); return }
        let rows = targets
        guard !rows.isEmpty else { refuse(L("projects2.notice.no_issue")); return }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        let add = dir == "in"
        if add, c.state == "closed" { refuse(L("projects2.cycle.closed")); return }
        let moving = add ? rows.filter { $0.cycle != c.path } : rows.filter { $0.cycle == c.path }
        guard !moving.isEmpty else {
            refuse(L(add ? "projects2.cycle.already_in" : "projects2.cycle.already_backlog"))
            return
        }
        let issues = JV.arr(moving.map { .str(GS($0.path)) })
        let call = call("cycle.plan", [("cycle", .str(GS(c.path))), ("issues", issues), ("mode", .str(add ? "add" : "remove"))])
        let text = add ? L("projects2.cycle.planned_in", moving.count, c.name) : L("projects2.cycle.planned_out", moving.count)
        finishSelection()
        Task { await write([call], text, select: cursorPath) }
    }

    // MARK: Relatórios

    public var chart: P2Chart { P2Chart(rawValue: cyc.chart) ?? .velocity }

    func chartStep(_ d: Int) {
        let n = P2Chart.allCases.count
        let to = cyc.chart + d
        guard (0..<n).contains(to) else {
            refuse(L(d < 0 ? "projects2.edge.first_chart" : "projects2.edge.last_chart"))
            return
        }
        cyc.chart = to
    }

    /// Velocity (§6.1.1): the closed cycles' delivered points, oldest
    /// first, with the plan as a ghost bar; the average of the last three.
    public var velocity: (bars: [PNCycle], average: Double) {
        let closed = cyc.cycles.filter { $0.state == "closed" }
        let last = closed.suffix(3)
        let avg = last.isEmpty ? 0 : last.reduce(0) { $0 + $1.done } / Double(last.count)
        return (closed, (avg * 10).rounded() / 10)
    }
}
