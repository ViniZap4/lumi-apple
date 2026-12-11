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
