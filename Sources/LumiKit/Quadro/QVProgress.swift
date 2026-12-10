import Foundation

// Task progress and overdue (docs/SPEC-QUADRO-VIVO.md §6–§7) and the
// issue-follows-its-tasks rule (§8). Computed, never written: one shared
// count of done / doing / to-do tasks (cancelled outside the total,
// NON_TASK ignored, every depth, outside frontmatter, fenced code and
// [!comment] callouts). Port of lumi-spec go/ops/progress.go; vectors
// vectors/quadro/progress.json and follow.json.

/// Counts by category; total = done + doing + todo.
public struct QVTaskCounts: Equatable, Sendable {
    public var done = 0, doing = 0, todo = 0, canceled = 0, total = 0
    public init(done: Int = 0, doing: Int = 0, todo: Int = 0, canceled: Int = 0, total: Int? = nil) {
        self.done = done; self.doing = doing; self.todo = todo; self.canceled = canceled
        self.total = total ?? (done + doing + todo)
    }
    /// total ≥ 1 and done = total.
    public var allDone: Bool { total >= 1 && done == total }
}

/// The first open task and the symbol its click leads to.
public struct QVProgressNext: Equatable, Sendable {
    /// 1-based line of the text.
    public var line: Int
    public var from: String
    public var to: String
}

public struct QVProgress: Equatable, Sendable {
    public var counts: QVTaskCounts
    public var late: Int
    /// 1-based lines of the overdue open tasks.
    public var lateLines: [Int]
    /// The open tasks' due dates, sorted, at most 32.
    public var dueOpen: [String]
    public var next: QVProgressNext?
    /// The bar's text ("2/4 · 1 fazendo"); "" when total is 0.
    public var labelPT: String
}

/// The resolved follow rule of an issue (book default merged with the
/// project override) or of a note board (lane titles). A nil target
/// disables that trigger; `off` is `follow: false`.
public struct QVFollowRule: Equatable, Sendable {
    public var started: String?
    public var allDone: String?
    public var reopened: String?
    public var off: Bool

    public init(started: String? = nil, allDone: String? = nil, reopened: String? = nil, off: Bool = false) {
        self.started = started; self.allDone = allDone; self.reopened = reopened; self.off = off
    }

    /// The book default {started: doing, all_done: done}.
    public static let `default` = QVFollowRule(started: "doing", allDone: "done")
    public static let disabled = QVFollowRule(off: true)

    /// The rule object (`started`/`all_done`/`reopened`, null disables) or
    /// `false` (off); nil for anything else.
    public static func from(_ v: JV?) -> QVFollowRule? {
        guard let v else { return nil }
        if v.isBool { return v.b ? .default : .disabled }
        guard v.isObj else { return nil }
        func s(_ k: GS) -> String? { v[k].flatMap { $0.isStr && !$0.s.isEmpty ? $0.s.str : nil } }
        return QVFollowRule(started: s("started"), allDone: s("all_done"), reopened: s("reopened"))
    }

    /// The rule from a YAML flow value (`{started: doing, …}` or `false`).
    static func from(yaml v: QVYAMLValue) -> QVFollowRule? {
        if let s = v as? String { return s == "false" ? .disabled : (s == "true" ? .default : nil) }
        guard let m = v as? [String: QVYAMLValue] else { return nil }
        func s(_ k: String) -> String? { (m[k] ?? nil) as? String }
        return QVFollowRule(started: s("started"), allDone: s("all_done"), reopened: s("reopened"))
    }

    /// A project's `rules.follow` merged over this (book) rule key by key;
    /// `false` turns it off, absent keeps the book rule (§8.1).
    public func merged(with override: JV?) -> QVFollowRule {
        guard let o = override, !o.isNull else { return self }
        if o.isBool { return o.b ? self : .disabled }
        guard o.isObj else { return self }
        var r = self
        r.off = false
        func pick(_ k: GS, _ cur: String?) -> String? {
            guard let x = o[k] else { return cur }
            return x.isStr && !x.s.isEmpty ? x.s.str : nil
        }
        r.started = pick("started", started)
        r.allDone = pick("all_done", allDone)
        r.reopened = pick("reopened", reopened)
        return r
    }

    /// The wire form (`false` when off).
    public var jv: JV {
        if off { return .bool(false) }
        func v(_ s: String?) -> JV { s.map { .str(GS($0)) } ?? .null }
        return .obj(pairs: [(GS("started"), v(started)), (GS("all_done"), v(allDone)), (GS("reopened"), v(reopened))])
    }
}

public enum QVTasks {
    static let dueOpenCap = 32

    /// Count the task lines of `text` (a note body or a whole file) under
    /// the registry `statuses` (nil or empty = the defaults). `today`
    /// (YYYY-MM-DD) decides `late`: an open task whose due date is before
    /// today ("" = no overdue).
    public static func progress(_ text: String, statuses: [TaskStatus]? = nil, today: String) -> QVProgress {
        progress(GS(text), statuses ?? [], today: today).0
    }

    /// The progress and the 0-based line of `next` (-1).
    static func progress(_ text: GS, _ statuses: [TaskStatus], today: String) -> (QVProgress, Int) {
        let set = statuses.isEmpty ? StatusSet.default : StatusSet(statuses)
        var c = QVTaskCounts()
        var late = 0
        var lateLines: [Int] = []
        var due: [String] = []
        var next: QVProgressNext?
        var nextIdx = -1
        let ls = Ops.scanMarkdown(text)
        let skip = commentLines(ls)
        for (i, l) in ls.enumerated() {
            if !Ops.isTask(l) || skip.contains(i) { continue }
            let st = set.of(l.status)
            var open = false
            switch st.type {
            case TaskStatus.done: c.done += 1
            case TaskStatus.inProgress:
                c.doing += 1
                open = true
            case TaskStatus.cancelled: c.canceled += 1
            case TaskStatus.nonTask: continue
            default:
                c.todo += 1
                open = true
            }
            if !open { continue }
            if next == nil {
                next = QVProgressNext(line: i + 1, from: l.status.str, to: st.next.str)
                nextIdx = i
            }
            let d = Ops.datesOf(l.s).due.str
            if !d.isEmpty {
                due.append(d)
                if !today.isEmpty && GS(d) < GS(today) {
                    late += 1
                    lateLines.append(i + 1)
                }
            }
        }
        c.total = c.done + c.doing + c.todo
        due.sort { GS($0) < GS($1) }
        if due.count > dueOpenCap { due = Array(due.prefix(dueOpenCap)) }
        var label = ""
        if c.total > 0 {
            label = "\(c.done)/\(c.total)"
            if c.doing > 0 { label += " · \(c.doing) fazendo" }
        }
        return (QVProgress(counts: c, late: late, lateLines: lateLines, dueOpen: due, next: next, labelPT: label), nextIdx)
    }

    static let reCommentHead = GoRegexp(#"^>[ \t]?\[!([A-Za-z]+)\]([+-]?)(.*)$"#)

    /// The 0-based lines inside top-level `[!comment]` callouts (comments.go
    /// `commentLines`; only the block extent, which is all counting needs).
    static func commentLines(_ ls: [Ops.MdLine]) -> Set<Int> {
        var out = Set<Int>()
        var i = 0
        while i < ls.count {
            let l = ls[i]
            if !l.inFence, let m = reCommentHead.find(l.s), GoStr.equalFold(m[1], "comment") {
                var j = i
                while j + 1 < ls.count && !ls[j + 1].inFence && GoStr.hasPrefix(ls[j + 1].s, ">") { j += 1 }
                for k in i...j { out.insert(k) }
                i = j + 1
                continue
            }
            i += 1
        }
        return out
    }

    /// Whether an issue in `status` follows its tasks after a gesture
    /// (counts before and after it): the first trigger that fires
    /// (all_done, reopened, started) decides, forward only (reopened is the
    /// one backward rule), skipped under block when out of flow. `to` is ""
    /// with the reason (off, not_on_flow, no_trigger, not_forward, blocked).
    public static func follow(_ list: [P2Status], rule: QVFollowRule?, policy: String, status: String,
                              before: QVTaskCounts, after: QVTaskCounts) -> (to: String, trigger: String, reason: String) {
        guard let rule, !rule.off else { return ("", "", "off") }
        let g = QVGraph(list)
        guard let cur = g.stage(status) else { return ("", "", "not_on_flow") }
        let trigger: String
        let target: String?
        if after.allDone {
            trigger = "all_done"
            target = rule.allDone
        } else if g.closedDone(status) && after.done < before.done {
            trigger = "reopened"
            target = rule.reopened
            if target == nil { return ("", "", "not_forward") } // the backward rule is opt-in; no fall-through
        } else if after.doing + after.done >= 1 {
            trigger = "started"
            target = rule.started
        } else {
            return ("", "", "no_trigger")
        }
        guard let to = target else { return ("", "", "no_trigger") }
        guard let ts = g.stage(to) else { return ("", "", "no_trigger") }
        if trigger != "reopened" && ts <= cur { return ("", "", "not_forward") }
        if to == status { return ("", "", "not_forward") }
        if policy == QVFlowPolicy.block && !g.inFlow(status, to) { return ("", "", "blocked") }
        return (to, trigger, "")
    }
}

extension Ops {
    /// task.progress {} → {done, doing, todo, canceled, total, late, next?, due_open}.
    static func planTaskProgress(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        _ = try OpArgs(raw, [GS]())
        try needMarkdown(ctx)
        let (p, idx) = QVTasks.progress(text, ctx.taskStatuses, today: ctx.todayDate.str)
        let c = p.counts
        let res = JV.obj(pairs: [("done", .int(c.done)), ("doing", .int(c.doing)), ("todo", .int(c.todo)), ("canceled", .int(c.canceled)),
                                 ("total", .int(c.total)), ("late", .int(p.late)), ("due_open", .arr(p.dueOpen.map { .str($0) }))])
        if let n = p.next {
            let ls = scanMarkdown(text)
            let nx: [(GS, JV)] = [("line", .int(n.line)), ("from", .str(n.from)), ("to", .str(n.to)), ("task", lineAddrOf(ls, idx, isTask).jv)]
            res.set("next", .obj(pairs: nx))
        }
        return Plan(result: res)
    }
}
