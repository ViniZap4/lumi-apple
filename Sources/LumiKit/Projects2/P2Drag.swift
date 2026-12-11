import Foundation

/// What dropping a card on a stage of the flow board would do
/// (SPEC-QUADRO-VIVO §3 "while dragging" and §4.1): in-flow targets are
/// highlighted, out-of-flow ones get a warning tint under `free` /
/// `confirm` and a not-allowed state under `block`. Cancel / reopen are
/// never policed (the shared `QVFlow.check` already says so).
public enum P2DropVerdict: String, Equatable, Sendable {
    /// The card's own stage: nothing moves.
    case same
    /// A transition of the card's stage.
    case inFlow
    /// Outside the flow, allowed (free: moves with a warning; confirm:
    /// asks first — the keyboard's `m` path, unchanged).
    case offFlow
    /// Refused: `flow_policy: block`, the "Outros" column or read-only.
    case blocked

    /// The verdict of a `from → to` drop on `list` under `policy`.
    public static func of(_ list: [P2Status], policy: String, from: String, to: String) -> P2DropVerdict {
        if from == to { return .same }
        if to.hasPrefix("~") { return .blocked }
        let out = QVFlow.check(list, policy: policy, from: from, to: to)
        switch out.action {
        case QVFlow.actionRefuse: return .blocked
        case QVFlow.actionConfirm: return .offFlow
        case QVFlow.actionMove: return out.warn == true ? .offFlow : .inFlow
        default: return .blocked
        }
    }
}

extension P2ViewModel {
    /// The drop verdict of card `path` over stage `stage` (a column id).
    public func dropVerdict(_ path: String, to stage: String) -> P2DropVerdict {
        guard canWrite, let r = row(path) else { return .blocked }
        let from = registry.status(r.status)?.id ?? r.status
        return P2DropVerdict.of(statusList, policy: flowPolicy, from: from, to: stage)
    }

    /// A card dropped on a stage: the same status change the keyboard
    /// makes (`issue.move`, one changeset = one undo, flow policy and
    /// confirmation included). False = refused (the drop springs back).
    @discardableResult
    public func dropCard(_ path: String, to stage: String) -> Bool {
        guard let r = row(path) else { return false }
        switch dropVerdict(path, to: stage) {
        case .same: return true
        case .blocked:
            if !canWrite { onFlash?(L("projects2.toast.read_only"), true, nil) } else { flowRefused(r, stage) }
            return false
        case .inFlow, .offFlow:
            click(path)
            flowStatusChange(r, to: stage)
            return true
        }
    }
}

/// Where a card dropped inside its own stage lands (SPEC-QUADRO-VIVO §3
/// "while dragging"): the insertion slot among the stage's cards becomes
/// the keyboard reorder's `issue.move` anchor (`before` / `after`, the
/// rank op of `K` / `J`). Pure, so the slot math is tested apart from the
/// view.
public enum P2ReorderSlot {
    /// The anchor for moving `path` to insertion slot `slot` (0…count,
    /// counted over `order` as shown, the moving card included). Nil when
    /// the slot is the card's own place (nothing moves).
    public static func anchor(order: [String], moving path: String, slot: Int) -> (anchor: String, before: Bool)? {
        guard let from = order.firstIndex(of: path) else { return nil }
        let slot = max(0, min(slot, order.count))
        // the card's own slots (just above or just below it) keep it put
        if slot == from || slot == from + 1 { return nil }
        let rest = order.filter { $0 != path }
        let at = slot > from ? slot - 1 : slot
        if at < rest.count { return (rest[at], true) }
        guard let last = rest.last else { return nil }
        return (last, false)
    }

    /// The insertion slot for a pointer at `y` over cards whose resting
    /// rects span `frames` (minY, maxY), top to bottom: past a card's
    /// middle the slot is below it.
    public static func slot(y: Double, frames: [(minY: Double, maxY: Double)]) -> Int {
        for (i, f) in frames.enumerated() where y < (f.minY + f.maxY) / 2 { return i }
        return frames.count
    }
}

extension P2ViewModel {
    /// A card dropped in its own stage at insertion slot `slot`: the same
    /// `issue.move` (rank) the keyboard reorder sends, one changeset = one
    /// undo. False when nothing moves or the board is read-only.
    @discardableResult
    public func dropReorder(_ path: String, slot: Int) -> Bool {
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return false }
        guard let r = row(path) else { return false }
        let order = siblings(of: r).map(\.path)
        guard let a = P2ReorderSlot.anchor(order: order, moving: path, slot: slot) else { return false }
        click(path)
        let c = call("issue.move", [("issue", .str(GS(path))), (a.before ? "before" : "after", .str(GS(a.anchor)))])
        Task { await write([c], L("projects2.toast.reordered"), select: path) }
        return true
    }
}
