import Foundation

// Projects v2 registries and book settings (SPEC-PROJECTS-V2 §4, §3).
// Port of go/ops `projects2.go` (IssueStatus, IssueType, IssueRegistry,
// ProjectsConfig); held to vectors/projects2/registry.json.

public enum P2Category {
    public static let backlog = "backlog", todo = "todo", active = "active", done = "done", canceled = "canceled"
    public static let all = [backlog, todo, active, done, canceled]
    public static func isOpen(_ c: String) -> Bool { c == backlog || c == todo || c == active }
    public static func isClosed(_ c: String) -> Bool { c == done || c == canceled }
}

public struct P2Status: Equatable, Sendable {
    public var id: String
    public var name: String
    public var category: String
    public var isDefault = false
    public var icon = ""
    public var tone = ""
    /// The flow keys (SPEC-QUADRO-VIVO §2.1): the column (0–11) and the
    /// transitions from this entry. nil = absent; `[]` is `to: []` (none).
    public var step: Int?
    public var to: [String]?
    public init(id: String, name: String, category: String, isDefault: Bool = false, icon: String = "", tone: String = "",
                step: Int? = nil, to: [String]? = nil) {
        self.id = id; self.name = name; self.category = category; self.isDefault = isDefault; self.icon = icon; self.tone = tone
        self.step = step; self.to = to
    }

    /// One registry entry of the JSON form (settings, ctx, vectors).
    public static func from(json v: JV) -> P2Status {
        var s = P2Status(id: v["id"]?.strOr("").str ?? "", name: v["name"]?.strOr("").str ?? "", category: v["category"]?.strOr("").str ?? "",
                         isDefault: v["default"]?.b == true, icon: v["icon"]?.strOr("").str ?? "", tone: v["tone"]?.strOr("").str ?? "")
        if let x = v["step"], x.isNum { s.step = Int(x.n) }
        if let x = v["to"], x.isArr { s.to = x.arr.map { $0.strOr("").str } }
        return s
    }

    /// The same entry without the flow keys.
    public var withoutFlow: P2Status {
        var s = self
        s.step = nil
        s.to = nil
        return s
    }
}

public struct P2Type: Equatable, Sendable {
    public var id: String
    public var name: String
    public var level: Int
    public var isDefault = false
    public var icon = ""
    public var tone = ""
    public init(id: String, name: String, level: Int, isDefault: Bool = false, icon: String = "", tone: String = "") {
        self.id = id; self.name = name; self.level = level; self.isDefault = isDefault; self.icon = icon; self.tone = tone
    }
}

/// A string folded for comparison (case and accents).
@inline(__always) func p2Fold(_ s: String) -> String { Ops.foldStatus(GS(s)).str }

public struct P2Registry: Sendable {
    public var statuses: [P2Status]
    public var types: [P2Type]

    public static let defaultStatuses: [P2Status] = [
        P2Status(id: "backlog", name: "Backlog", category: "backlog", isDefault: true),
        P2Status(id: "todo", name: "A fazer", category: "todo"),
        P2Status(id: "doing", name: "Fazendo", category: "active"),
        P2Status(id: "review", name: "Revisão", category: "active"),
        P2Status(id: "done", name: "Feito", category: "done"),
        P2Status(id: "canceled", name: "Cancelado", category: "canceled"),
    ]
    public static let defaultTypes: [P2Type] = [
        P2Type(id: "epic", name: "Épico", level: 0),
        P2Type(id: "feature", name: "Feature", level: 1),
        P2Type(id: "task", name: "Tarefa", level: 2, isDefault: true),
        P2Type(id: "bug", name: "Bug", level: 2),
        P2Type(id: "chore", name: "Manutenção", level: 2),
    ]

    public init(statuses: [P2Status] = [], types: [P2Type] = []) {
        self.statuses = statuses.isEmpty ? Self.defaultStatuses : statuses
        self.types = types.isEmpty ? Self.defaultTypes : types
    }

    /// The registry or the validation message (nil registry).
    public static func make(statuses: [P2Status], types: [P2Type]) -> (P2Registry?, String) {
        let r = P2Registry(statuses: statuses, types: types)
        let m = validateStatuses(r.statuses)
        if !m.isEmpty { return (nil, m) }
        let t = validateTypes(r.types)
        if !t.isEmpty { return (nil, t) }
        return (r, "")
    }

    static func badToken(_ s: String, _ max: Int) -> Bool {
        s.unicodeScalars.count > max || s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    /// The SPEC-CORES-TIPOS §2 stored-tone grammar (hex and free tokens are refused on write).
    static let reColor = QVBoardFlow.reTone

    /// "" when valid (id, name, icon and tone of one entry).
    static func validEntry(_ id: String, _ name: String, _ icon: String, _ tone: String) -> String {
        if !validID(id) { return "invalid id \"\(id)\" (a-z, 0-9, -; 1 to 24 characters)" }
        let n = name.unicodeScalars.count
        if n == 0 || n > 40 || badToken(name, 40) { return "the name of \(id) has 1 to 40 characters and no control characters" }
        if !icon.isEmpty, badToken(icon, 16) { return "invalid icon on \(id)" }
        if !tone.isEmpty, !reColor.matches(GS(tone)) { return "invalid tone on \(id)" }
        return ""
    }

    static func validID(_ id: String) -> Bool {
        let b = Array(id.utf8)
        guard (1...24).contains(b.count) else { return false }
        return b.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
    }

    /// "" when valid, else the reason.
    public static func validateStatuses(_ list: [P2Status]) -> String {
        if !(2...12).contains(list.count) { return "2 to 12 statuses" }
        var seen = Set<String>()
        var defaults = 0, todo = 0, done = 0
        for s in list {
            let m = validEntry(s.id, s.name, s.icon, s.tone)
            if !m.isEmpty { return m }
            if !seen.insert(s.id).inserted { return "duplicate id \(s.id)" }
            if !P2Category.all.contains(s.category) { return "category of \(s.id) is not valid" }
            if s.isDefault { defaults += 1 }
            if s.category == P2Category.todo { todo += 1 }
            if s.category == P2Category.done { done += 1 }
        }
        if defaults != 1 { return "exactly one status must be the default" }
        if todo == 0 { return "at least one todo status" }
        if done == 0 { return "at least one done status" }
        let flow = QVFlow.validate(list)
        if !flow.isEmpty { return "invalid flow: " + flow }
        return ""
    }

    public static func validateTypes(_ list: [P2Type]) -> String {
        if !(1...12).contains(list.count) { return "1 to 12 types" }
        var seen = Set<String>()
        var defaults = 0
        for t in list {
            let m = validEntry(t.id, t.name, t.icon, t.tone)
            if !m.isEmpty { return m }
            if !seen.insert(t.id).inserted { return "duplicate id \(t.id)" }
            if !(0...3).contains(t.level) { return "level of \(t.id) is 0 to 3" }
            if t.isDefault { defaults += 1 }
        }
        if defaults != 1 { return "exactly one type must be the default" }
        return ""
    }

    /// An entry by id, else by folded id or display name.
    public func status(_ v: String) -> P2Status? {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = statuses.first(where: { $0.id == t }) { return s }
        let f = p2Fold(t)
        if f.isEmpty { return nil }
        return statuses.first { $0.id == f || p2Fold($0.name) == f }
    }

    public var defaultStatus: P2Status { statuses.first { $0.isDefault } ?? statuses[0] }
    public func first(of category: String) -> P2Status? { statuses.first { $0.category == category } }

    /// An unknown id reads as todo (known = false).
    public func category(_ v: String) -> (category: String, known: Bool) {
        if let s = status(v) { return (s.category, true) }
        return (P2Category.todo, false)
    }

    public func type(_ v: String) -> P2Type? {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        if let x = types.first(where: { $0.id == t }) { return x }
        let f = p2Fold(t)
        if f.isEmpty { return nil }
        return types.first { $0.id == f || p2Fold($0.name) == f }
    }

    public var defaultType: P2Type { types.first { $0.isDefault } ?? types[0] }

    /// An unknown id reads with the default type's level.
    public func level(_ v: String) -> (level: Int, known: Bool) {
        if let t = type(v) { return (t.level, true) }
        return (defaultType.level, false)
    }

    /// How many rows use each removed id.
    public static func inUse(values: [String], removed: [String]) -> [String: Int] {
        var out: [String: Int] = [:]
        let gone = Set(removed)
        for v in values where gone.contains(v) { out[v, default: 0] += 1 }
        return out
    }
}

/// The `projects` / `issues` / registry parts of the book settings.
public struct P2Config: Equatable, Sendable {
    public var model = 1
    public var overview = false
    public var prefix = ""
    public var seq = 0
    public var folders: [String: String] = [:]
    public var statuses: [P2Status] = []
    public var types: [P2Type] = []
    // Quadro vivo (SPEC-QUADRO-VIVO §4.1, §5.2, §8.1, §10): issues.flow_policy,
    // issues.follow (nil = the default rule), issues.trail, comments.heading.
    public var flowPolicy = QVFlowPolicy.free
    public var follow: QVFollowRule?
    public var trail = true
    public var commentsHeading = "Comentários"

    public init() {}

    /// The book's follow rule: `issues.follow`, else the default.
    public var followRule: QVFollowRule { follow ?? .default }

    /// The follow rule of an issue whose first project declaring
    /// `rules.follow` has that value (nil = none): merged over the book
    /// rule key by key, `false` turns it off (§8.1).
    public func followRule(projectRules: JV?) -> QVFollowRule {
        followRule.merged(with: projectRules?["follow"])
    }

    /// A registry read with a flow that fails validation keeps its entries
    /// without step/to (§2.1: never the default registry).
    static func dropInvalidFlow(_ list: [P2Status]) -> [P2Status] {
        QVFlow.validate(list).isEmpty ? list : list.map(\.withoutFlow)
    }

    public var isModel2: Bool { model == 2 }

    public static let defaultFolders = ["issues": "Issues", "projects": "Projetos", "cycles": "Ciclos", "releases": "Releases"]

    /// The folder lumi creates notes of `kind` (issue | project | cycle |
    /// release) in; the settings key is the plural (`projects.folders.issues`).
    public func folder(_ kind: String) -> String {
        let k = kind.hasSuffix("s") ? kind : kind + "s"
        let v = (folders[k] ?? "").trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return v.isEmpty ? Self.defaultFolders[k] ?? "" : v
    }
    /// Folders the explorer hides by default on a model-2 book: the issue
    /// notes, the cycles and the releases (the projects live in the
    /// project views; `books.explorer.show-project-folders` shows them).
    public var explorerHiddenFolders: Set<String> {
        isModel2 ? Set(["issues", "cycles", "releases"].map(folder)) : []
    }

    public var issuePrefix: String { prefix.isEmpty ? "ISS" : prefix }

    public var registry: P2Registry {
        let (r, _) = P2Registry.make(statuses: statuses, types: types)
        return r ?? P2Registry()
    }

    /// `.lumi/book.yaml` (`projects:`, `issues:`, `issue_statuses:`, `issue_types:`).
    public static func parseYAML(_ text: String) -> P2Config {
        let doc = BookYAML.parse(text)
        var c = P2Config()
        let p = doc.map("projects")
        c.model = Int(p["model"] ?? "") ?? 1
        c.overview = p["overview"] == "true"
        let i = doc.map("issues")
        c.prefix = i["prefix"] ?? ""
        c.seq = Int(i["seq"] ?? "") ?? 0
        if let fp = i["flow_policy"], !fp.isEmpty { c.flowPolicy = fp }
        if let t = i["trail"] { c.trail = t != "false" }
        if let fv = i["follow"] {
            if fv.isEmpty {
                // block form: the nested `started:` / `all_done:` / `reopened:` lines
                func t(_ k: String) -> String? { i[k].flatMap { $0.isEmpty || $0 == "null" || $0 == "~" ? nil : $0 } }
                c.follow = QVFollowRule(started: t("started"), allDone: t("all_done"), reopened: t("reopened"))
            } else if let parsed = QVBoardFlow.parseValue(fv) {
                c.follow = QVFollowRule.from(yaml: parsed)
            }
        }
        if let h = doc.map("comments")["heading"], !h.trimmingCharacters(in: .whitespaces).isEmpty { c.commentsHeading = h }
        c.statuses = doc.list("issue_statuses").map {
            var s = P2Status(id: $0["id"] ?? "", name: $0["name"] ?? "", category: $0["category"] ?? "", isDefault: $0["default"] == "true",
                             icon: $0["icon"] ?? "", tone: $0["tone"] ?? "")
            if let st = $0["step"], !st.isEmpty { s.step = Int(st) ?? -1 }
            if let to = $0["to"], let v = QVBoardFlow.parseValue(to), let l = v as? [Any?] {
                s.to = l.map { ($0 as? String) ?? "" }
            }
            return s
        }
        c.statuses = dropInvalidFlow(c.statuses)
        c.types = doc.list("issue_types").map {
            P2Type(id: $0["id"] ?? "", name: $0["name"] ?? "", level: Int($0["level"] ?? "") ?? 2, isDefault: $0["default"] == "true",
                   icon: $0["icon"] ?? "", tone: $0["tone"] ?? "")
        }
        return c
    }

    /// The server's `GET /settings` (or a vector's ctx `projects` block).
    public static func from(json v: JV?) -> P2Config {
        var c = P2Config()
        guard let v else { return c }
        let p = v["projects"] ?? v
        if let m = p["model"], m.isNum { c.model = Int(m.n) }
        if let o = p["overview"], o.isBool { c.overview = o.b }
        if let f = p["folders"], f.isObj { for kv in f.obj where kv.v.isStr { c.folders[kv.k.str] = kv.v.s.str } }
        let i = v["issues"] ?? p
        if let x = i["prefix"], x.isStr { c.prefix = x.s.str }
        if let x = i["seq"], x.isNum { c.seq = Int(x.n) }
        if let a = v["issue_statuses"], a.isArr { c.statuses = dropInvalidFlow(a.arr.map(P2Status.from(json:))) }
        if let x = i["flow_policy"] ?? v["flow_policy"], x.isStr, !x.s.isEmpty { c.flowPolicy = x.s.str }
        if let x = i["trail"] ?? v["trail"], x.isBool { c.trail = x.b }
        if let x = i["follow"] ?? v["follow"], !x.isNull { c.follow = QVFollowRule.from(x) }
        if let h = v["comments"]?["heading"] ?? v["comments_heading"], h.isStr, !h.s.isEmpty { c.commentsHeading = h.s.str }
        if let a = v["issue_types"], a.isArr {
            c.types = a.arr.map {
                P2Type(id: $0["id"]?.strOr("").str ?? "", name: $0["name"]?.strOr("").str ?? "", level: Int($0["level"]?.n ?? 2),
                       isDefault: $0["default"]?.b == true, icon: $0["icon"]?.strOr("").str ?? "", tone: $0["tone"]?.strOr("").str ?? "")
            }
        }
        return c
    }
}
