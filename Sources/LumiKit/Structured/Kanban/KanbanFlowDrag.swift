import Foundation

// Dragging a card on a note board with `lumi-flow` (SPEC-QUADRO-VIVO §3
// "while dragging", §4.1): lanes that are transitions of the card's lane
// are highlighted, out-of-flow lanes warn (free: moves with the toast;
// confirm: asks, as `m` does) and refuse under block. A board without
// `lumi-flow` moves freely, as before.

extension KanbanBoardModel {
    /// The verdict of dropping a card from lane `from` into lane `to`.
    public func laneDropVerdict(from: Int, to: Int) -> P2DropVerdict {
        if from == to { return .same }
        guard lanes.indices.contains(from), lanes.indices.contains(to) else { return .blocked }
        guard canMoveCards else { return .blocked }
        guard flow != nil else { return .inFlow }
        return P2DropVerdict.of(flowStages, policy: flowDragPolicy, from: lanes[from].lane.title, to: lanes[to].lane.title)
    }

    var flowDragPolicy: String { flow?.policy.isEmpty == false ? flow!.policy : QVFlowPolicy.free }

    /// Ends a board drag under the flow policy. Returns the lane index
    /// that refused the card (the view shakes it), else nil.
    @discardableResult
    public func endFlowDrag() -> Int? {
        guard let d = drag, d.kind == .card, flow != nil, d.toLane != d.fromLane,
              lanes.indices.contains(d.fromLane), lanes.indices.contains(d.toLane) else {
            endDrag()
            return nil
        }
        let from = lanes[d.fromLane].lane.title, to = lanes[d.toLane].lane.title
        switch laneDropVerdict(from: d.fromLane, to: d.toLane) {
        case .blocked:
            endDrag(cancelled: true)
            flash(canMoveCards ? L("projects2.flow.blocked", from, to) : readOnlyNotice)
            return d.toLane
        case .offFlow where flowDragPolicy == QVFlowPolicy.confirm:
            endDrag(cancelled: true)
            flowConfirm = (d.key, d.toLane)
            flash(L("projects2.flow.confirm", from, to) + " y/n")
            return nil
        case .offFlow:
            endDrag()
            flash(L("projects2.flow.off_moved", from, to))
            return nil
        default:
            endDrag()
            return nil
        }
    }
}
