import Foundation

// Kanban board operations → lumi-ops/1 planner calls (SPEC-OPS §7.3,
// §7.4, §11). The ad-hoc port of `kanban-edits.ts` that lived here is
// replaced by the shared planners (`Ops.planCard*`, `Ops.planLane*`): the
// board addresses cards by live position, `KanbanEdits.request` turns the
// position into the planner's content address (the hinted slot resolves
// to exactly that card), and the planner returns the minimal disjoint
// edits in the coordinates of `board.text`. The caller applies them in
// ONE `lumi:op` transaction (`LiveText.apply…`), so a move is a delete
// plus an insert in one Yjs transaction (SPEC-PARTE2 §5). Nothing outside
// the touched card/lane changes.

public enum KanbanOp: Sendable, Equatable {
    case addCard(lane: Int, index: Int, text: String, checked: Bool = false)
    case editCard(lane: Int, card: Int, text: String)
    case toggleCard(lane: Int, card: Int)
    case deleteCard(lane: Int, card: Int)
    /// `toIndex` counts positions in the target lane with the card removed.
    case moveCard(lane: Int, card: Int, toLane: Int, toIndex: Int)
    case addLane(index: Int, title: String)
    case renameLane(lane: Int, title: String)
    case deleteLane(lane: Int)
    /// `toIndex` counts positions with the lane removed.
    case moveLane(lane: Int, toIndex: Int)

    public var name: String {
        switch self {
        case .addCard: return "addCard"
        case .editCard: return "editCard"
        case .toggleCard: return "toggleCard"
        case .deleteCard: return "deleteCard"
        case .moveCard: return "moveCard"
        case .addLane: return "addLane"
        case .renameLane: return "renameLane"
        case .deleteLane: return "deleteLane"
        case .moveLane: return "moveLane"
        }
    }
}

public enum KanbanEdits {
    /// The registry op for `op` on `text`, with addresses resolved from
    /// live positions. Nil when a position does not exist.
    public static func request(_ text: String, _ op: KanbanOp) -> OpRequest? {
        func card(_ l: Int, _ c: Int) -> JV? { OpsLive.cardAddress(text, lane: l, index: c) }
        func lane(_ l: Int) -> JV? { OpsLive.laneRef(text, lane: l) }
        switch op {
        case let .addCard(l, index, text, checked):
            guard let ref = lane(l) else { return nil }
            let args = JV.obj(["lane": ref, "text": .str(text), "index": .int(max(0, index))])
            if checked { args.set("checked", .bool(true)) }
            return OpRequest("card.add", args)
        case let .editCard(l, c, text):
            guard let a = card(l, c) else { return nil }
            return OpRequest("card.edit", .obj(["card": a, "text": .str(text)]))
        case let .toggleCard(l, c):
            guard let a = card(l, c) else { return nil }
            return OpRequest("card.toggle", .obj(["card": a]))
        case let .deleteCard(l, c):
            guard let a = card(l, c) else { return nil }
            return OpRequest("card.delete", .obj(["card": a]))
        case let .moveCard(l, c, toLane, toIndex):
            guard let a = card(l, c), let to = lane(toLane) else { return nil }
            return OpRequest("card.move", .obj(["card": a, "to_lane": to, "to_index": .int(max(0, toIndex))]))
        case let .addLane(index, title):
            return OpRequest("lane.add", .obj(["title": .str(title), "index": .int(max(0, index))]))
        case let .renameLane(l, title):
            guard let ref = lane(l) else { return nil }
            return OpRequest("lane.rename", .obj(["lane": ref, "title": .str(title)]))
        case let .deleteLane(l):
            guard let ref = lane(l) else { return nil }
            return OpRequest("lane.delete", .obj(["lane": ref]))
        case let .moveLane(l, toIndex):
            guard let ref = lane(l) else { return nil }
            return OpRequest("lane.move", .obj(["lane": ref, "to_index": .int(max(0, toIndex))]))
        }
    }

    /// Disjoint edits in the coordinates of `b.text` ([] when the op is a
    /// no-op, invalid or the position is gone). `frontmatter` is the
    /// text's mode (SPEC-OPS §4.3): a WIP limit that follows a lane
    /// rename is an edit of the YAML block inline, a dropped meta patch
    /// externally (the board view has no PATCH meta path).
    public static func plan(_ b: KanbanBoard, _ op: KanbanOp, frontmatter: String = "external") -> [TextEdit] {
        guard let req = request(b.text, op) else { return [] }
        let ctx = OpsLive.context(kind: "board", frontmatter: frontmatter)
        guard let r = try? OpsLive.plan([req], text: b.text, ctx: ctx), let out = r.outputs.first else { return [] }
        return out.edits.map(\.textEdit)
    }
}
