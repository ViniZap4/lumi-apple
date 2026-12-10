import Foundation

// status.go (registry half): task statuses (docs/SPEC-PROJECTS.md §2,
// SPEC-LFM §3.4), the per-book status registry ("marcações"), the
// checkbox parser shared by markdown tasks and board cards, and compound
// markers `[<status><modifier>]`.
//
// A checkbox is `[` + one status character + an optional modifier + `]`,
// followed by a space, a tab or the end of the line. The status is any
// BMP character other than a line break, `[` or `]`; the modifier is one
// of `!` `?` `*` (importante, dúvida, destaque).

/// One entry of a book's status registry (book_settings `task_statuses`,
/// `.lumi/book.yaml` for local books).
public struct TaskStatus: Equatable, Hashable, Sendable {
    public static let todo: GS = "TODO"
    public static let inProgress: GS = "IN_PROGRESS"
    public static let done: GS = "DONE"
    public static let cancelled: GS = "CANCELLED"
    public static let nonTask: GS = "NON_TASK"
    public static let types: [GS] = [todo, inProgress, done, cancelled, nonTask]

    /// One BMP character.
    public var symbol: GS
    /// pt-BR label.
    public var name: GS
    /// TODO | IN_PROGRESS | DONE | CANCELLED | NON_TASK
    public var type: GS
    /// The symbol a click advances to.
    public var next: GS
    /// Theme icon token ("" = none).
    public var icon: GS
    /// Theme colour token ("" = none).
    public var tone: GS

    public init(symbol: GS, name: GS, type: GS, next: GS, icon: GS = "", tone: GS = "") {
        self.symbol = symbol
        self.name = name
        self.type = type
        self.next = next
        self.icon = icon
        self.tone = tone
    }

    /// DONE and CANCELLED count as finished (agenda, burndown, sprint
    /// carry, issue progress).
    public var isDone: Bool { type == Self.done || type == Self.cancelled }
    /// NON_TASK markers are callout-like bullets without checkbox semantics.
    public var isTask: Bool { type != Self.nonTask }

    public static func from(_ v: JV?) -> TaskStatus? {
        guard let v, v.isObj else { return nil }
        return TaskStatus(symbol: v["symbol"]?.strOr("") ?? "", name: v["name"]?.strOr("") ?? "",
                          type: v["type"]?.strOr("") ?? "", next: v["next"]?.strOr("") ?? "",
                          icon: v["icon"]?.strOr("") ?? "", tone: v["tone"]?.strOr("") ?? "")
    }

    public static func list(_ v: JV?) -> [TaskStatus] {
        guard let v, v.isArr else { return [] }
        return v.arr.compactMap { from($0) }
    }

    public var jv: JV {
        let o = JV.obj(["symbol": .str(symbol), "name": .str(name), "type": .str(type), "next": .str(next)])
        if !icon.isEmpty { o.set("icon", .str(icon)) }
        if !tone.isEmpty { o.set("tone", .str(tone)) }
        return o
    }

    /// The registry of a book that never chose one (Obsidian Tasks custom
    /// statuses + the Minimal/ITS alternate checkboxes).
    public static let defaults: [TaskStatus] = [
        TaskStatus(symbol: " ", name: "A fazer", type: todo, next: "/", icon: "circle", tone: "muted"), // [ ] → [/] → [x] (SPEC-QUADRO-VIVO §9.1)
        TaskStatus(symbol: "x", name: "Feito", type: done, next: " ", icon: "check", tone: "success"),
        TaskStatus(symbol: "/", name: "Em andamento", type: inProgress, next: "x", icon: "half", tone: "accent"),
        TaskStatus(symbol: "-", name: "Cancelado", type: cancelled, next: " ", icon: "cancel", tone: "muted"),
        TaskStatus(symbol: ">", name: "Adiado", type: todo, next: "x", icon: "forward", tone: "warning"),
        TaskStatus(symbol: "<", name: "Agendado", type: todo, next: "x", icon: "calendar", tone: "info"),
        TaskStatus(symbol: "!", name: "Importante", type: todo, next: "x", icon: "alert", tone: "danger"),
        TaskStatus(symbol: "?", name: "Dúvida", type: todo, next: "x", icon: "question", tone: "warning"),
        TaskStatus(symbol: "*", name: "Destaque", type: nonTask, next: "*", icon: "star", tone: "warning"),
        TaskStatus(symbol: "\"", name: "Citação", type: nonTask, next: "\"", icon: "quote", tone: "muted"),
        TaskStatus(symbol: "i", name: "Info", type: nonTask, next: "i", icon: "info", tone: "info"),
        TaskStatus(symbol: "b", name: "Marcador", type: nonTask, next: "b", icon: "bookmark", tone: "accent"),
        TaskStatus(symbol: "I", name: "Ideia", type: nonTask, next: "I", icon: "idea", tone: "warning"),
        TaskStatus(symbol: "p", name: "Prós", type: nonTask, next: "p", icon: "thumbs-up", tone: "success"),
        TaskStatus(symbol: "c", name: "Contras", type: nonTask, next: "c", icon: "thumbs-down", tone: "danger"),
        TaskStatus(symbol: "l", name: "Local", type: nonTask, next: "l", icon: "pin", tone: "info"),
    ]
}

/// A compound marker's second character.
public struct TaskModifier: Equatable, Sendable {
    public var symbol: GS
    public var name: GS
    public var icon: GS
    public var tone: GS

    /// The three modifiers of compound markers (fixed).
    public static let all: [TaskModifier] = [
        TaskModifier(symbol: "!", name: "Importante", icon: "alert", tone: "danger"),
        TaskModifier(symbol: "?", name: "Dúvida", icon: "question", tone: "warning"),
        TaskModifier(symbol: "*", name: "Destaque", icon: "star", tone: "warning"),
    ]

    public static func of(_ sym: GS) -> TaskModifier? { all.first { $0.symbol == sym } }
}

/// A parsed `[s]` / `[sm]` marker. Offsets are bytes into the string
/// handed to `parseCheckbox`.
public struct Checkbox: Equatable, Sendable {
    /// The status character.
    public var symbol: GS
    /// "" or one of ! ? *
    public var modifier: GS
    /// Offset of the status character.
    public var box: Int
    /// Its byte length.
    public var boxLen: Int
    /// Just past `]`.
    public var end: Int
}

/// A lookup over a registry.
public final class StatusSet: @unchecked Sendable {
    public let list: [TaskStatus]
    private var bySym: [GS: TaskStatus] = [:]

    /// Index a registry (empty = the defaults).
    public init(_ list: [TaskStatus] = []) {
        self.list = list.isEmpty ? TaskStatus.defaults : list
        for st in self.list where bySym[st.symbol] == nil { bySym[st.symbol] = st }
    }

    public static let `default` = StatusSet()

    /// Resolve a symbol. `X` falls back to `x` (GFM); an unknown symbol is
    /// a TODO named after itself that advances to `x` (Obsidian Tasks).
    public func of(_ sym: GS) -> TaskStatus {
        if let st = bySym[sym] { return st }
        if sym == "X", var st = bySym["x"] {
            st.symbol = "X"
            return st
        }
        return TaskStatus(symbol: sym, name: sym, type: TaskStatus.todo, next: "x")
    }

    /// Whether sym is in the registry (or is the GFM `X`).
    public func known(_ sym: GS) -> Bool { bySym[sym] != nil || sym == "X" }

    /// What task.toggle writes: the first DONE status (`x` by default) …
    public var doneSymbol: GS { firstOf(TaskStatus.done, "x") }
    /// … and the first TODO status (space by default).
    public var todoSymbol: GS { firstOf(TaskStatus.todo, " ") }

    func firstOf(_ typ: GS, _ def: GS) -> GS {
        if let st = bySym[def], st.type == typ { return def }
        for st in list where st.type == typ { return st.symbol }
        return def
    }
}

/// The status part of reads (note.outline tasks, board.read cards,
/// agenda items): present only when the marker is not plain GFM.
public struct StatusView: Equatable, Sendable {
    public var symbol: GS
    public var type: GS
    public var modifier: GS

    public init(symbol: GS, type: GS, modifier: GS = "") {
        self.symbol = symbol
        self.type = type
        self.modifier = modifier
    }

    public static func from(_ v: JV?) -> StatusView? {
        guard let v, v.isObj else { return nil }
        return StatusView(symbol: v["symbol"]?.strOr("") ?? "", type: v["type"]?.strOr("") ?? "",
                          modifier: v["modifier"]?.strOr("") ?? "")
    }

    public var jv: JV {
        let o = JV.obj(["symbol": .str(symbol), "type": .str(type)])
        if !modifier.isEmpty { o.set("modifier", .str(modifier)) }
        return o
    }
}

extension Ops {
    static func isModifier(_ b: UInt8) -> Bool { b == ch("!") || b == ch("?") || b == ch("*") }

    /// Read a checkbox starting at s[i] == '['. It must be followed by a
    /// space, a tab or the end of s.
    public static func parseCheckbox(_ s: GS, _ i: Int) -> Checkbox? {
        if i < 0 || i >= s.count || s[i] != ch("[") { return nil }
        let (r, sz) = GoStr.decodeRune(s, i + 1)
        if sz == 0 || r == GoStr.runeError || r == 0x0A || r == 0x0D || r == 0x5B || r == 0x5D || r >= 0x10000 { return nil }
        var cb = Checkbox(symbol: s.s(i + 1, i + 1 + sz), modifier: "", box: i + 1, boxLen: sz, end: 0)
        var j = i + 1 + sz
        if j < s.count && isModifier(s[j]) && j + 1 < s.count && s[j + 1] == ch("]") {
            cb.modifier = s.s(j, j + 1)
            j += 1
        }
        if j >= s.count || s[j] != ch("]") { return nil }
        j += 1
        if j < s.count && s[j] != ch(" ") && s[j] != ch("\t") { return nil }
        cb.end = j
        return cb
    }

    static let reStatusToken = GoRegexp(#"^[a-z0-9-]{1,32}$"#)

    /// Check a registry before it is stored; "" when valid (status.go
    /// `ValidateTaskStatuses`).
    public static func validateTaskStatuses(_ list: [TaskStatus]) -> GS {
        if list.isEmpty || list.count > 64 { return "task_statuses needs 1 to 64 entries" }
        var seen = Set<GS>()
        for st in list {
            if GoStr.runeCount(st.symbol) != 1 { return "each symbol is one character" }
            if parseCheckbox("[" + st.symbol + "]", 0) == nil { return "invalid symbol " + st.symbol }
            if seen.contains(st.symbol) { return "duplicate symbol " + st.symbol }
            seen.insert(st.symbol)
            if !TaskStatus.types.contains(st.type) { return "unknown type " + st.type }
            let n = GoStr.runeCount(st.name)
            if n == 0 || n > 40 { return "a name has 1 to 40 characters" }
            if !st.icon.isEmpty && !reStatusToken.matches(st.icon) { return "invalid icon " + st.icon }
            if !st.tone.isEmpty && !reStatusToken.matches(st.tone) { return "invalid tone " + st.tone }
        }
        for st in list where !seen.contains(st.next) { return "next " + st.next + " is not a symbol of the registry" }
        let set = StatusSet(list)
        if set.of(" ").type != TaskStatus.todo || !set.known(" ") { return "the space status must exist and be TODO" }
        if set.of("x").type != TaskStatus.done || !set.known("x") { return "the x status must exist and be DONE" }
        return ""
    }

    static func statusView(_ set: StatusSet, _ sym: GS, _ mod: GS) -> StatusView? {
        if mod.isEmpty && (sym == " " || sym == "x" || sym == "X") { return nil }
        return StatusView(symbol: sym, type: set.of(sym).type, modifier: mod)
    }
}

extension OpCtx {
    /// The registry of the planning context.
    var statuses: StatusSet {
        if taskStatuses.isEmpty { return StatusSet.default }
        if let s = statusSetCache { return s }
        let s = StatusSet(taskStatuses)
        statusSetCache = s
        return s
    }
}
