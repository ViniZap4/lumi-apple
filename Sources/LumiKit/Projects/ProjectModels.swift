import Foundation

// Project management on the Mac (docs/SPEC-PROJECTS.md §3–§4): typed
// views of the op results the project sheet reads — `project.list`,
// `project.status`, `roadmap.read`, `issue.list`, `sprint.status`,
// `board.read`. Shapes follow lumi-spec `ops/vectors/projects.json` and
// the web's `lib/projects/api.ts`. Pure value types, decoded from `JV`.

extension JV {
    /// A non-empty string field, else nil.
    public func pmString(_ k: GS) -> String? {
        guard let v = self[k], v.isStr, !v.s.isEmpty else { return nil }
        return v.s.str
    }

    func pmNumber(_ k: GS) -> Double? {
        guard let v = self[k] else { return nil }
        if v.isNum { return v.n }
        if v.isStr, let d = Double(v.s.str.replacingOccurrences(of: ",", with: ".")) { return d }
        return nil
    }

    func pmInt(_ k: GS) -> Int { Int(pmNumber(k) ?? 0) }
    func pmBool(_ k: GS) -> Bool { self[k]?.isBool == true ? self[k]!.b : false }
    func pmArray(_ k: GS) -> [JV] { self[k]?.isArr == true ? self[k]!.arr : [] }

    func pmStrings(_ k: GS) -> [String]? {
        guard let v = self[k] else { return nil }
        if v.isArr { return v.arr.compactMap { $0.isStr ? $0.s.str : nil } }
        if v.isStr, !v.s.isEmpty { return v.s.str.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        return nil
    }
}

/// One `project.list` row.
public struct ProjectSummary: Equatable, Hashable, Sendable, Identifiable {
    /// The project.md path.
    public var path: String
    public var key: String?
    public var title: String?
    public var status: String?
    public var cadence: String?
    public var owner: String?

    public var id: String { path }

    public init(path: String, key: String? = nil, title: String? = nil, status: String? = nil, cadence: String? = nil,
                owner: String? = nil) {
        self.path = path
        self.key = key
        self.title = title
        self.status = status
        self.cadence = cadence
        self.owner = owner
    }

    /// The project's folder ('' at the book root).
    public var dir: String { ProjectPaths.dir(of: path) }

    /// "APP · Lumi App".
    public var label: String {
        let name = title ?? (dir.isEmpty ? path : NoteTree.stem(dir + ".md"))
        return key.map { "\($0) · \(name)" } ?? name
    }

    public static func from(_ v: JV) -> ProjectSummary? {
        guard let p = v.pmString("path") else { return nil }
        return ProjectSummary(path: p, key: v.pmString("key"), title: v.pmString("title"), status: v.pmString("status"),
                              cadence: v.pmString("cadence"), owner: v.pmString("owner"))
    }

    public static func list(from result: JV?) -> [ProjectSummary] {
        (result?.pmArray("projects") ?? []).compactMap(ProjectSummary.from)
    }
}

public enum ProjectPaths {
    /// `a/b/project.md` → `a/b`; a folder stays itself.
    public static func dir(of p: String) -> String {
        var s = p
        if s == "project.md" { return "" }
        if s.hasSuffix("/project.md") { s.removeLast("/project.md".count) }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public static func join(_ dir: String, _ rest: String) -> String { dir.isEmpty ? rest : dir + "/" + rest }

    /// The project (its `project.md`) holding note `notePath` among a
    /// book's note paths: the deepest ancestor folder with a project.md.
    /// `paths` is the note's OWN book (a cross-book pane's, SPEC-PARTE2
    /// §3.1), never the open book's.
    public static func project(holding notePath: String, in paths: Set<String>) -> String? {
        var dir = NoteTree.dirOf(notePath)
        while true {
            let p = dir.isEmpty ? "project.md" : dir + "/project.md"
            if paths.contains(p) { return p }
            if dir.isEmpty { return nil }
            dir = NoteTree.dirOf(dir)
        }
    }

    /// The project of a board when it is one of its boards (`backlog.md`,
    /// `sprints/*.md`) in that book, else nil.
    public static func boardProject(_ boardPath: String, in paths: Set<String>) -> String? {
        let name = (boardPath as NSString).lastPathComponent.lowercased()
        let parent = ((boardPath as NSString).deletingLastPathComponent as NSString).lastPathComponent.lowercased()
        guard name == "backlog.md" || parent == "sprints" else { return nil }
        return project(holding: boardPath, in: paths)
    }

    /// The project.md that holds `notePath` (deepest folder first).
    public static func projectOf(note notePath: String?, in projects: [ProjectSummary]) -> String? {
        guard let notePath else { return nil }
        var best: ProjectSummary?
        for p in projects {
            let d = p.dir
            if d.isEmpty || notePath.hasPrefix(d + "/") || notePath == p.path {
                if best == nil || d.count > best!.dir.count { best = p }
            }
        }
        return best?.path
    }

    /// A book path's display name (`a/b/APP-3 Perfil.md` → `APP-3 Perfil`).
    public static func name(_ p: String?) -> String {
        guard let p, !p.isEmpty else { return "" }
        var n = p.split(separator: "/").last.map(String.init) ?? p
        for ext in [".md", ".canvas"] where n.lowercased().hasSuffix(ext) { n.removeLast(ext.count) }
        return n
    }
}

/// `{issues, done, est, done_est, percent}`.
public struct PMProgress: Equatable, Hashable, Sendable {
    public var issues = 0
    public var done = 0
    public var est = 0.0
    public var doneEst = 0.0
    public var percent = 0

    public init(issues: Int = 0, done: Int = 0, est: Double = 0, doneEst: Double = 0, percent: Int = 0) {
        self.issues = issues
        self.done = done
        self.est = est
        self.doneEst = doneEst
        self.percent = percent
    }

    static func from(_ v: JV) -> PMProgress {
        PMProgress(issues: v.pmInt("issues"), done: v.pmInt("done"), est: v.pmNumber("est") ?? 0,
                   doneEst: v.pmNumber("done_est") ?? 0, percent: v.pmInt("percent"))
    }
}

public struct MilestoneView: Equatable, Hashable, Sendable, Identifiable {
    public var path: String
    public var title: String
    public var status: String?
    public var due: String?
    public var goal: String?
    /// aberto | concluído | atrasado (computed).
    public var state: String
    public var progress: PMProgress
    public var tasks = 0
    public var tasksDone = 0

    public var id: String { path }

    public init(path: String, title: String, status: String? = nil, due: String? = nil, goal: String? = nil,
                state: String = "aberto", progress: PMProgress = PMProgress(), tasks: Int = 0, tasksDone: Int = 0) {
        self.path = path
        self.title = title
        self.status = status
        self.due = due
        self.goal = goal
        self.state = state
        self.progress = progress
        self.tasks = tasks
        self.tasksDone = tasksDone
    }

    public static func from(_ v: JV) -> MilestoneView? {
        guard let p = v.pmString("path") else { return nil }
        return MilestoneView(path: p, title: v.pmString("title") ?? ProjectPaths.name(p), status: v.pmString("status"),
                             due: v.pmString("due"), goal: v.pmString("goal"), state: v.pmString("state") ?? "aberto",
                             progress: .from(v), tasks: v.pmInt("tasks"), tasksDone: v.pmInt("tasks_done"))
    }
}

public struct EpicView: Equatable, Hashable, Sendable, Identifiable {
    public var path: String
    public var title: String
    public var status: String?
    public var milestone: String?
    public var owner: String?
    public var color: String?
    public var start: String?
    public var target: String?
    public var state: String
    public var progress: PMProgress

    public var id: String { path }

    public init(path: String, title: String, status: String? = nil, milestone: String? = nil, owner: String? = nil,
                color: String? = nil, start: String? = nil, target: String? = nil, state: String = "aberto",
                progress: PMProgress = PMProgress()) {
        self.path = path
        self.title = title
        self.status = status
        self.milestone = milestone
        self.owner = owner
        self.color = color
        self.start = start
        self.target = target
        self.state = state
        self.progress = progress
    }

    public static func from(_ v: JV) -> EpicView? {
        guard let p = v.pmString("path") else { return nil }
        return EpicView(path: p, title: v.pmString("title") ?? ProjectPaths.name(p), status: v.pmString("status"),
                        milestone: v.pmString("milestone"), owner: v.pmString("owner"), color: v.pmString("color"),
                        start: v.pmString("start"), target: v.pmString("target"), state: v.pmString("state") ?? "aberto",
                        progress: .from(v))
    }
}

/// One `issue.list` row (also `recent_issues`).
public struct PMIssue: Equatable, Hashable, Sendable, Identifiable {
    public var path: String
    public var key: String?
    public var title: String
    public var status: String?
    public var done: Bool
    public var est: Double
    public var assignee: String?
    public var due: String?
    public var start: String?
    public var target: String?
    public var priority: String?
    public var labels: [String]
    public var epic: String?
    public var milestone: String?
    public var board: String?
    public var lane: String?
    public var sprint: String?

    public var id: String { path }

    public init(path: String, key: String? = nil, title: String, status: String? = nil, done: Bool = false, est: Double = 1,
                assignee: String? = nil, due: String? = nil, start: String? = nil, target: String? = nil,
                priority: String? = nil, labels: [String] = [], epic: String? = nil, milestone: String? = nil,
                board: String? = nil, lane: String? = nil, sprint: String? = nil) {
        self.path = path
        self.key = key
        self.title = title
        self.status = status
        self.done = done
        self.est = est
        self.assignee = assignee
        self.due = due
        self.start = start
        self.target = target
        self.priority = priority
        self.labels = labels
        self.epic = epic
        self.milestone = milestone
        self.board = board
        self.lane = lane
        self.sprint = sprint
    }

    /// "APP-3 Perfil".
    public var label: String { key.map { "\($0) \(title)" } ?? title }

    public static func from(_ v: JV) -> PMIssue? {
        guard let p = v.pmString("path") else { return nil }
        return PMIssue(path: p, key: v.pmString("key"), title: v.pmString("title") ?? ProjectPaths.name(p),
                       status: v.pmString("status"), done: v.pmBool("done"), est: v.pmNumber("est") ?? 1,
                       assignee: v.pmString("assignee"), due: v.pmString("due"), start: v.pmString("start"),
                       target: v.pmString("target"), priority: v.pmString("priority"), labels: v.pmStrings("labels") ?? [],
                       epic: v.pmString("epic"), milestone: v.pmString("milestone"), board: v.pmString("board"),
                       lane: v.pmString("lane"), sprint: v.pmString("sprint"))
    }

    public static func list(from result: JV?) -> [PMIssue] {
        (result?.pmArray("issues") ?? []).compactMap(PMIssue.from)
    }
}

public struct SprintRow: Equatable, Hashable, Sendable, Identifiable {
    public var path: String
    public var name: String
    public var status: String?
    public var start: String?
    public var end: String?
    public var goal: String?
    public var current: Bool
    public var totalEst: Double
    public var doneEst: Double

    public var id: String { path }
    public var isClosed: Bool { status == "closed" }

    public init(path: String, name: String? = nil, status: String? = nil, start: String? = nil, end: String? = nil,
                goal: String? = nil, current: Bool = false, totalEst: Double = 0, doneEst: Double = 0) {
        self.path = path
        self.name = name ?? ProjectPaths.name(path)
        self.status = status
        self.start = start
        self.end = end
        self.goal = goal
        self.current = current
        self.totalEst = totalEst
        self.doneEst = doneEst
    }

    public static func from(_ v: JV) -> SprintRow? {
        guard let p = v.pmString("path") else { return nil }
        return SprintRow(path: p, name: v.pmString("name"), status: v.pmString("status"), start: v.pmString("start"),
                         end: v.pmString("end"), goal: v.pmString("goal"), current: v.pmBool("current"),
                         totalEst: v.pmNumber("total_est") ?? 0, doneEst: v.pmNumber("done_est") ?? 0)
    }
}

public struct SprintHealth: Equatable, Hashable, Sendable {
    public var sprint: String
    public var days = 0
    public var elapsed = 0
    public var daysLeft = 0
    public var totalEst = 0.0
    public var doneEst = 0.0
    public var expectedEst = 0.0
    public var scopeAdded = 0.0
    /// on_track | at_risk | behind
    public var state: String

    public init(sprint: String, days: Int = 0, elapsed: Int = 0, daysLeft: Int = 0, totalEst: Double = 0, doneEst: Double = 0,
                expectedEst: Double = 0, scopeAdded: Double = 0, state: String = "on_track") {
        self.sprint = sprint
        self.days = days
        self.elapsed = elapsed
        self.daysLeft = daysLeft
        self.totalEst = totalEst
        self.doneEst = doneEst
        self.expectedEst = expectedEst
        self.scopeAdded = scopeAdded
        self.state = state
    }

    public static func from(_ v: JV?) -> SprintHealth? {
        guard let v, v.isObj, let s = v.pmString("sprint") else { return nil }
        return SprintHealth(sprint: s, days: v.pmInt("days"), elapsed: v.pmInt("elapsed"), daysLeft: v.pmInt("days_left"),
                            totalEst: v.pmNumber("total_est") ?? 0, doneEst: v.pmNumber("done_est") ?? 0,
                            expectedEst: v.pmNumber("expected_est") ?? 0, scopeAdded: v.pmNumber("scope_added") ?? 0,
                            state: v.pmString("state") ?? "on_track")
    }
}

/// `project.status`.
public struct ProjectStatus: Equatable, Sendable {
    public var project: String
    public var key: String?
    public var title: String?
    public var status: String?
    public var owner: String?
    public var cadence: String?
    public var start: String?
    public var target: String?
    public var backlogCards = 0
    /// The current sprint's path.
    public var current: String?
    public var sprints: [SprintRow] = []
    public var overdue = 0
    public var milestones: [MilestoneView] = []
    public var epics: [EpicView] = []
    public var issuesTotal = 0
    public var issuesOpen = 0
    public var issuesClosed = 0
    public var recentIssues: [PMIssue] = []
    public var velocity: [(path: String, name: String, doneEst: Double)] = []
    public var velocityAverage = 0.0
    public var health: SprintHealth?

    public init(project: String) { self.project = project }

    public static func == (a: ProjectStatus, b: ProjectStatus) -> Bool {
        a.project == b.project && a.key == b.key && a.title == b.title && a.status == b.status && a.current == b.current
            && a.sprints == b.sprints && a.milestones == b.milestones && a.epics == b.epics && a.recentIssues == b.recentIssues
            && a.issuesTotal == b.issuesTotal && a.issuesOpen == b.issuesOpen && a.health == b.health
            && a.velocityAverage == b.velocityAverage && a.velocity.map(\.path) == b.velocity.map(\.path)
            && a.velocity.map(\.doneEst) == b.velocity.map(\.doneEst) && a.backlogCards == b.backlogCards
    }

    public static func from(_ v: JV?) -> ProjectStatus? {
        guard let v, v.isObj else { return nil }
        var s = ProjectStatus(project: v.pmString("project") ?? "")
        s.key = v.pmString("key")
        s.title = v.pmString("title")
        s.status = v.pmString("status")
        s.owner = v.pmString("owner")
        s.cadence = v.pmString("cadence")
        s.start = v.pmString("start")
        s.target = v.pmString("target")
        s.backlogCards = v.pmInt("backlog_cards")
        s.current = v.pmString("current")
        s.sprints = v.pmArray("sprints").compactMap(SprintRow.from)
        s.overdue = v.pmArray("overdue").count
        s.milestones = v.pmArray("milestones").compactMap(MilestoneView.from)
        s.epics = v.pmArray("epics").compactMap(EpicView.from)
        if let i = v["issues"], i.isObj {
            s.issuesTotal = i.pmInt("total")
            s.issuesOpen = i.pmInt("open")
            s.issuesClosed = i.pmInt("closed")
        }
        s.recentIssues = v.pmArray("recent_issues").compactMap(PMIssue.from)
        if let vel = v["velocity"], vel.isObj {
            s.velocity = vel.pmArray("sprints").map { ($0.pmString("path") ?? "", $0.pmString("name") ?? ProjectPaths.name($0.pmString("path")),
                                                      $0.pmNumber("done_est") ?? 0) }
            s.velocityAverage = vel.pmNumber("average") ?? 0
        }
        s.health = SprintHealth.from(v["health"])
        return s
    }

    /// The current sprint's row.
    public var currentSprint: SprintRow? { current.flatMap { c in sprints.first { $0.path == c } } }
}

/// `roadmap.read`.
public struct Roadmap: Equatable, Sendable {
    public var project: String
    public var today: String
    public var from: String?
    public var to: String?
    public var sprints: [SprintRow] = []
    public var milestones: [MilestoneView] = []
    public var epics: [EpicView] = []

    public init(project: String, today: String) {
        self.project = project
        self.today = today
    }

    public static func from(_ v: JV?) -> Roadmap? {
        guard let v, v.isObj else { return nil }
        var r = Roadmap(project: v.pmString("project") ?? "", today: v.pmString("today") ?? "")
        r.from = v.pmString("from")
        r.to = v.pmString("to")
        r.sprints = v.pmArray("sprints").compactMap(SprintRow.from)
        r.milestones = v.pmArray("milestones").compactMap(MilestoneView.from)
        r.epics = v.pmArray("epics").compactMap(EpicView.from)
        return r
    }
}

/// `sprint.status` (single note; SPEC-OPS §7.5).
public struct SprintStatusRead: Equatable, Sendable {
    public struct Lane: Equatable, Sendable, Identifiable {
        public var title: String
        public var cards: Int
        public var est: Double
        public var complete: Bool
        public var id: String { title }
    }

    public struct BurnPoint: Equatable, Sendable {
        public var date: String
        public var remaining: Double
        public init(date: String, remaining: Double) {
            self.date = date
            self.remaining = remaining
        }
    }

    public var lanes: [Lane] = []
    public var totalEst = 0.0
    public var doneEst = 0.0
    public var daysLeft: Int?
    public var start: String?
    public var end: String?
    public var goal: String?
    public var status: String?
    public var burndown: [BurnPoint] = []

    public init() {}

    public static func from(_ v: JV?) -> SprintStatusRead? {
        guard let v, v.isObj else { return nil }
        var s = SprintStatusRead()
        s.lanes = v.pmArray("lanes").map { Lane(title: $0.pmString("title") ?? "", cards: $0.pmInt("cards"),
                                                est: $0.pmNumber("est") ?? 0, complete: $0.pmBool("complete")) }
        s.totalEst = v.pmNumber("total_est") ?? 0
        s.doneEst = v.pmNumber("done_est") ?? 0
        s.daysLeft = v["days_left"].flatMap { $0.isNum ? Int($0.n) : nil }
        s.start = v.pmString("start")
        s.end = v.pmString("end")
        s.goal = v.pmString("goal")
        s.status = v.pmString("status")
        s.burndown = v.pmArray("burndown").compactMap { p in
            p.pmString("date").map { BurnPoint(date: $0, remaining: p.pmNumber("remaining") ?? 0) }
        }
        return s
    }
}

/// One card of a `board.read`.
public struct PMBoardCard: Equatable, Sendable {
    /// The card address as the board ops take it (`{h, i, lane, id}`).
    public var addr: JV
    public var text: String
    public var checked: Bool
    public var statusSymbol: String?
    public var statusType: String?
    public var modifier: String?
    public var est: Double?
    public var created: String?
    public var doneAt: String?
    public var assignees: [String]

    public static func == (a: PMBoardCard, b: PMBoardCard) -> Bool {
        a.addr.jsonEqual(b.addr) && a.text == b.text && a.checked == b.checked && a.statusSymbol == b.statusSymbol
            && a.modifier == b.modifier && a.est == b.est
    }

    static func from(_ v: JV) -> PMBoardCard {
        let st = v["status"]
        let meta = v["meta"]
        return PMBoardCard(addr: v["addr"]?.clone() ?? .emptyObj(), text: v.pmString("text") ?? "", checked: v.pmBool("checked"),
                           statusSymbol: st?.pmString("symbol"), statusType: st?.pmString("type"), modifier: st?.pmString("modifier"),
                           est: meta?.pmNumber("est"), created: meta?.pmString("created"), doneAt: meta?.pmString("done"),
                           assignees: meta?.pmStrings("assignees") ?? [])
    }
}

/// `board.read`.
public struct PMBoard: Equatable, Sendable {
    public struct Lane: Equatable, Sendable {
        public var title: String
        public var cards: [PMBoardCard]
        public var complete: Bool
    }

    public var lanes: [Lane] = []

    public init(lanes: [Lane] = []) { self.lanes = lanes }

    public static func from(_ v: JV?) -> PMBoard? {
        guard let v, v.isObj else { return nil }
        return PMBoard(lanes: v.pmArray("lanes").map { l in
            Lane(title: l.pmString("title") ?? "", cards: l.pmArray("cards").map(PMBoardCard.from), complete: l.pmBool("complete"))
        })
    }
}
