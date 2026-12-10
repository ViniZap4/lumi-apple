import Foundation

// Branching flow (docs/SPEC-QUADRO-VIVO.md §2–§4): steps and transitions
// over the issue status registry (and over note-board lanes through
// QVBoardFlow.stages), the H/L/J/K resolution with the reopen fallback,
// the flow policy, the move picker and the drawn arrows. Port of lumi-spec
// go/ops/flow.go; held to vectors/quadro/flow.json by QuadroVectorTests.

/// Flow policies (book setting issues.flow_policy, lumi-flow.policy).
public enum QVFlowPolicy {
    public static let free = "free", confirm = "confirm", block = "block"
}

/// What a gesture does (flow.json `expect`). `action` is
/// move | confirm | refuse | pick | none.
public struct QVFlowOutcome: Equatable, Sendable {
    public var action: String
    public var to: String
    public var inFlow: Bool?
    public var isReturn: Bool?
    public var warn: Bool?
    public var fallback: Bool
    public var targets: [String]
    public var reason: String

    public init(action: String, to: String = "", inFlow: Bool? = nil, isReturn: Bool? = nil, warn: Bool? = nil,
                fallback: Bool = false, targets: [String] = [], reason: String = "") {
        self.action = action; self.to = to; self.inFlow = inFlow; self.isReturn = isReturn; self.warn = warn
        self.fallback = fallback; self.targets = targets; self.reason = reason
    }

    static func none(_ reason: String) -> QVFlowOutcome { QVFlowOutcome(action: QVFlow.actionNone, reason: reason) }
}

/// One stage's transitions by direction.
public struct QVFlowTargets: Equatable, Sendable {
    public var forward: [String]
    public var branch: [String]
    public var ret: [String]
    public init(forward: [String] = [], branch: [String] = [], ret: [String] = []) {
        self.forward = forward; self.branch = branch; self.ret = ret
    }
}

/// One drawn arrow: a branch inside a step or a return.
public struct QVFlowArrow: Equatable, Sendable, Hashable {
    public var from: String
    public var to: String
    /// branch | return
    public var kind: String
    public init(from: String, to: String, kind: String) { self.from = from; self.to = to; self.kind = kind }
}

/// One row of the move picker; `off` is "fora do fluxo".
public struct QVFlowPickRow: Equatable, Sendable {
    public var id: String
    public var off: Bool
    public init(id: String, off: Bool) { self.id = id; self.off = off }
}

/// A registry read as a flow (flow.go `flowGraph`).
final class QVGraph {
    let list: [P2Status]
    var byID: [String: Int] = [:]
    /// Only entries on the board (never canceled).
    var step: [String: Int] = [:]
    /// Some entry has `to`.
    var explicit = false
    /// Distinct steps, ascending.
    var steps: [Int] = []

    init(_ list: [P2Status]) {
        self.list = list
        var stepped = false
        for s in list {
            if s.category != P2Category.canceled && s.step != nil { stepped = true }
            if s.to != nil { explicit = true }
        }
        var n = 0
        for (i, s) in list.enumerated() {
            if byID[s.id] == nil { byID[s.id] = i }
            if s.category == P2Category.canceled { continue }
            if stepped, let st = s.step {
                step[s.id] = st
            } else if !stepped {
                step[s.id] = n // implicit layout: one step per entry, registry order
            }
            n += 1
        }
        steps = Array(Set(step.values)).sorted()
    }

    func entry(_ id: String) -> P2Status? { byID[id].map { list[$0] } }

    func canceled(_ id: String) -> Bool { entry(id)?.category == P2Category.canceled }

    func closedDone(_ id: String) -> Bool { entry(id)?.category == P2Category.done }

    /// The step of a board stage (known, not canceled, stepped).
    func stage(_ id: String) -> Int? { step[id] }

    /// The stages of one step, registry order.
    func stack(_ st: Int) -> [String] {
        var out: [String] = []
        for s in list where step[s.id] == st && !out.contains(s.id) { out.append(s.id) }
        return out
    }

    func columns() -> [[String]] { steps.map { stack($0) } }

    /// The transitions from id: its `to`, else the first entry of the next
    /// step (none from the last step).
    func targets(_ id: String) -> [String] {
        guard let s = entry(id) else { return [] }
        if let to = s.to { return to }
        guard let st = stage(id) else { return [] }
        for n in steps where n > st { return Array(stack(n).prefix(1)) }
        return []
    }

    func split(_ id: String) -> QVFlowTargets {
        var out = QVFlowTargets()
        guard let st = stage(id) else { return out }
        for t in targets(id) {
            guard let ts = stage(t) else { continue }
            if ts > st { out.forward.append(t) } else if ts == st { out.branch.append(t) } else { out.ret.append(t) }
        }
        return out
    }

    /// Whether from → to is a transition. The implicit flow (no `to`
    /// anywhere) and moves into or out of a canceled status are always in
    /// flow (§2.1, §4.1).
    func inFlow(_ from: String, _ to: String) -> Bool {
        if !explicit || canceled(from) || canceled(to) { return true }
        return targets(from).contains(to)
    }

    /// A hop into an earlier step (stepless ids never return).
    func isReturn(_ from: String, _ to: String) -> Bool {
        guard let fs = stage(from), let ts = stage(to) else { return false }
        return ts < fs
    }

    func outcome(_ policy: String, _ from: String, _ to: String, fallback: Bool) -> QVFlowOutcome {
        let inf = inFlow(from, to)
        var o = QVFlowOutcome(action: "", to: to, inFlow: inf, isReturn: isReturn(from, to), fallback: fallback)
        if inf {
            o.action = QVFlow.actionMove
            o.warn = false
        } else if policy == QVFlowPolicy.confirm {
            o.action = QVFlow.actionConfirm
        } else if policy == QVFlowPolicy.block {
            o.action = QVFlow.actionRefuse
        } else {
            o.action = QVFlow.actionMove
            o.warn = true
        }
        return o
    }

    /// The reopen fallback: the stop before the current one when the trail
    /// is current and that stop is in an earlier step, else the first stage
    /// of the previous step.
    func reopenTarget(_ status: String, _ st: Int, _ trail: JV?) -> String {
        if let t = QVTrailData.parse(trail), t.path.count >= 2, t.path[t.path.count - 1] == status {
            let prev = t.path[t.path.count - 2]
            if let ps = stage(prev), ps < st { return prev }
        }
        var prevStep = steps[0]
        for n in steps where n < st { prevStep = n }
        return stack(prevStep)[0]
    }
}

public enum QVFlow {
    // Outcome actions.
    public static let actionMove = "move", actionConfirm = "confirm", actionRefuse = "refuse", actionPick = "pick", actionNone = "none"

    static let maxStep = 11
    static let maxPerStep = 4

    /// The flow keys of a registry (§2.1, `ValidateIssueFlow`): "" when
    /// valid, else step_partial | step_range | step_full | step_canceled |
    /// to_unknown | to_self (a duplicate target also reads as to_self).
    public static func validate(_ list: [P2Status]) -> String {
        let ids = Set(list.map(\.id))
        var withStep = 0, board = 0
        for s in list {
            if s.category == P2Category.canceled {
                if s.step != nil { return "step_canceled" }
                continue
            }
            board += 1
            if s.step != nil { withStep += 1 }
        }
        if withStep > 0 && withStep < board { return "step_partial" }
        var perStep: [Int: Int] = [:]
        for s in list {
            guard let st = s.step else { continue }
            if st < 0 || st > maxStep { return "step_range" }
            perStep[st, default: 0] += 1
            if perStep[st]! > maxPerStep { return "step_full" }
        }
        for s in list {
            guard let to = s.to else { continue }
            var seen = Set<String>()
            for t in to {
                if !ids.contains(t) { return "to_unknown" }
                if t == s.id || !seen.insert(t).inserted { return "to_self" }
            }
        }
        return ""
    }

    /// The stages of each step, left to right, top to bottom (canceled is
    /// never a column).
    public static func columns(_ list: [P2Status]) -> [[String]] { QVGraph(list).columns() }

    /// The transitions of every board stage; `explicit` is false for the
    /// implicit (legacy) flow.
    public static func transitions(_ list: [P2Status]) -> (targets: [String: QVFlowTargets], explicit: Bool) {
        let g = QVGraph(list)
        var out: [String: QVFlowTargets] = [:]
        for id in g.step.keys { out[id] = g.split(id) }
        return (out, g.explicit)
    }

    /// What the board draws (never forward transitions), in registry order
    /// of the source.
    public static func arrows(_ list: [P2Status]) -> [QVFlowArrow] {
        let g = QVGraph(list)
        var out: [QVFlowArrow] = []
        for s in list where g.stage(s.id) != nil {
            let sp = g.split(s.id)
            for t in g.targets(s.id) {
                if sp.branch.contains(t) {
                    out.append(QVFlowArrow(from: s.id, to: t, kind: "branch"))
                } else if sp.ret.contains(t) {
                    out.append(QVFlowArrow(from: s.id, to: t, kind: "return"))
                }
            }
        }
        return out
    }

    /// A board key on a card in `status` (§4.1): L and H follow the
    /// transitions (H falls back to where the card came from), J and K cross
    /// into the next / previous stacked stage at a stage's edge. `trail` is
    /// the issue's `trail` frontmatter value (nil when none).
    public static func resolve(_ list: [P2Status], policy: String, status: String, key: String, trail: JV?) -> QVFlowOutcome {
        let g = QVGraph(list)
        guard let st = g.stage(status) else { return .none("unknown_status") }
        switch key {
        case "L", "H":
            let sp = g.split(status)
            let ts = key == "H" ? sp.ret : sp.forward
            if ts.count == 1 { return g.outcome(policy, status, ts[0], fallback: false) }
            if ts.count > 1 { return QVFlowOutcome(action: actionPick, targets: ts) }
            if key == "L" { return .none("no_forward") }
            if st == g.steps[0] { return .none("start") }
            return g.outcome(policy, status, g.reopenTarget(status, st, trail), fallback: true)
        case "J", "K":
            let stack = g.stack(st)
            var i = stack.firstIndex(of: status) ?? -1
            i += key == "J" ? 1 : -1
            if i < 0 || i >= stack.count { return .none("stack_edge") }
            return g.outcome(policy, status, stack[i], fallback: false)
        default:
            return .none("unknown_key")
        }
    }

    /// The outcome of a drag or picker move from → to.
    public static func check(_ list: [P2Status], policy: String, from: String, to: String) -> QVFlowOutcome {
        QVGraph(list).outcome(policy, from, to, fallback: false)
    }

    /// The move picker order (§4.3): every stage but the current one,
    /// in-flow first, then out-of-flow, each by step then registry order;
    /// canceled last and never "fora do fluxo".
    public static func picker(_ list: [P2Status], status: String) -> [QVFlowPickRow] {
        let g = QVGraph(list)
        struct Row { var row: QVFlowPickRow; var group: Int; var step: Int; var order: Int }
        var rows: [Row] = []
        for (i, s) in list.enumerated() where s.id != status {
            var r = Row(row: QVFlowPickRow(id: s.id, off: false), group: 0, step: 0, order: i)
            if let st = g.stage(s.id) {
                r.step = st
                if !g.inFlow(status, s.id) {
                    r.row.off = true
                    r.group = 1
                }
            } else {
                r.group = 2 // canceled (and unstepped ids) last
            }
            rows.append(r)
        }
        rows.sort { x, y in
            if x.group != y.group { return x.group < y.group }
            if x.step != y.step { return x.step < y.step }
            return x.order < y.order
        }
        return rows.map(\.row)
    }

    /// The column (step) of a board stage; nil for canceled or unknown ids.
    public static func step(of id: String, in list: [P2Status]) -> Int? { QVGraph(list).stage(id) }

    /// Whether from → to is a transition (implicit flow and canceled moves
    /// always are).
    public static func inFlow(_ list: [P2Status], from: String, to: String) -> Bool { QVGraph(list).inFlow(from, to) }

    /// A hop into an earlier step.
    public static func isReturn(_ list: [P2Status], from: String, to: String) -> Bool { QVGraph(list).isReturn(from, to) }

    /// The planners' `block` enforcement (§4.1, `flowMoveCheck`): a status
    /// change that is not a transition is refused with invalid_args
    /// out_of_flow under flow_policy block. free and confirm are client UX.
    public static func moveCheck(_ list: [P2Status], policy: String, from: String, to: String) -> OpError? {
        if policy != QVFlowPolicy.block || from == to { return nil }
        let g = QVGraph(list)
        if g.entry(from) == nil { return nil } // "Outros" and absent statuses are outside the flow
        if g.inFlow(from, to) { return nil }
        return OpError(code: "invalid_args", message: "\(from) → \(to) is not in the flow (flow_policy block)",
                       details: .obj(["reason": .str("out_of_flow"), "from": .str(GS(from)), "to": .str(GS(to))]))
    }
}
