import Foundation

// What a Quadro card shows beyond its frontmatter (SPEC-QUADRO-VIVO §3,
// §6.2, §7): task progress and overdue (computed, never written), the
// trail's returns and the comment count. Local books compute it from the
// issue note's text; bound books read the `issue.list` row's `tasks`
// (and `comments` when the server sends it).

public struct P2CardExtras: Equatable, Sendable {
    /// Task counts (cancelled outside the total); nil when the issue has no task.
    public var tasks: QVTaskCounts?
    /// Open tasks past their due date.
    public var late = 0
    /// Recorded returns (`trail.returns`).
    public var returns = 0
    /// Comments in the note; `openComments` in threads still open.
    public var comments = 0
    public var openComments = 0
    /// The issue's `trail` frontmatter value (the panel's "caminho").
    public var trail: JV?

    public init() {}

    public static func == (l: P2CardExtras, r: P2CardExtras) -> Bool {
        l.tasks == r.tasks && l.late == r.late && l.returns == r.returns && l.comments == r.comments && l.openComments == r.openComments
    }

    /// From a whole issue file (local books).
    public static func compute(text: String, meta: JV?, statuses: [TaskStatus]? = nil, today: String) -> P2CardExtras {
        var x = P2CardExtras()
        let p = QVTasks.progress(text, statuses: statuses, today: today)
        if p.counts.total > 0 || p.counts.canceled > 0 { x.tasks = p.counts }
        x.late = p.late
        x.trail = meta?["trail"]
        x.returns = QVTrail.returns(x.trail)
        if text.range(of: "[!comment", options: .caseInsensitive) != nil {
            let (cs, threads) = QVComments.parse(text)
            let real = cs.filter { !$0.malformed }
            x.comments = real.count
            let open = Set(threads.filter { !$0.resolved }.flatMap { [$0.root] + $0.replies })
            x.openComments = real.filter { open.contains($0.id) }.count
        }
        return x
    }

    /// From an `issue.list` row (bound books, QV1 server).
    public static func from(row v: JV) -> P2CardExtras? {
        var x = P2CardExtras()
        var any = false
        if let t = v["tasks"], t.isObj {
            func n(_ k: GS) -> Int { t[k]?.isNum == true ? Int(t[k]!.n) : 0 }
            var c = QVTaskCounts()
            c.done = n("done"); c.doing = n("doing"); c.todo = n("todo"); c.canceled = n("canceled")
            c.total = c.done + c.doing + c.todo
            if c.total > 0 || c.canceled > 0 { x.tasks = c }
            x.late = n("late")
            any = true
        }
        if let tr = v["trail"], tr.isObj { x.trail = tr; x.returns = QVTrail.returns(tr); any = true }
        if let c = v["comments"], c.isNum { x.comments = Int(c.n); x.openComments = Int(v["open_comments"]?.n ?? c.n); any = true }
        return any ? x : nil
    }
}
