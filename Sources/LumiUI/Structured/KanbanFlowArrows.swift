import SwiftUI
import LumiKit

/// The arrows of a note board with `lumi-flow` (SPEC-QUADRO-VIVO §3): a
/// short branch arrow on the right edge of a step between stacked lanes,
/// dashed return arrows under the board in `warning`; never a line
/// between columns. Static paths (0 frames at rest); a return pulses once.
struct KanbanFlowArrows: View {
    @Bindable var model: KanbanBoardModel
    let animates: Bool
    @Environment(\.theme) private var theme
    @State private var pulseAt: CGFloat = 0
    @State private var pulse: P2ReturnPulse?

    var body: some View {
        let arrows = model.flowArrows
        let frames: [String: CGRect] = Dictionary(uniqueKeysWithValues: model.lanes.compactMap { l in
            model.laneFrames[l.id].map { (l.lane.title, $0) }
        })
        let bottom = frames.values.map(\.maxY).max() ?? 0
        var ri = 0
        var items: [(P2FlowArrowPath, QVFlowArrow)] = []
        for a in arrows {
            guard let f = frames[a.from], let t = frames[a.to] else { continue }
            if a.kind == "branch" {
                let x = max(f.maxX, t.maxX) - 12
                let down = f.minY < t.minY
                let (u, l) = down ? (f, t) : (t, f)
                items.append((P2FlowArrowPath(points: down ? [CGPoint(x: x, y: u.maxY + 1), CGPoint(x: x, y: l.minY - 1)]
                                                           : [CGPoint(x: x, y: l.minY - 1), CGPoint(x: x, y: u.maxY + 1)]), a))
            } else {
                let y = bottom + 40 + CGFloat(ri) * 24
                ri += 1
                items.append((P2FlowArrowPath(points: [CGPoint(x: f.midX + 14, y: f.maxY), CGPoint(x: f.midX + 14, y: y),
                                                       CGPoint(x: t.midX - 14, y: y), CGPoint(x: t.midX - 14, y: t.maxY + 1)]), a))
            }
        }
        let focusLane = model.lanes.indices.contains(model.cur.lane) ? model.lanes[model.cur.lane].lane.title : nil
        return ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                let (path, a) = it
                let ret = a.kind == "return"
                let tone = ret ? theme.toneIcon("warning") : theme.toneIcon(model.flowTone(a.to))
                let dim = focusLane == nil || focusLane == a.from ? 1.0 : 0.28
                path.stroke(tone.opacity((ret ? 0.75 : 0.5) * dim),
                            style: StrokeStyle(lineWidth: focusLane == a.from ? 2.2 : 1.5, lineCap: .round, dash: ret ? [5, 5] : []))
                P2ArrowHead(path: path).fill(tone.opacity((ret ? 0.75 : 0.5) * dim))
                if ret, let m = path.labelPoint {
                    Text(L("projects2.flow.return_label", a.from, a.to)).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(dim == 1 ? theme.toneText("warning") : theme.ramp.ink2).padding(.horizontal, 5).background(theme.background.opacity(0.9))
                        .fixedSize().position(m)
                }
                if ret, let p = pulse, p.from == a.from, p.to == a.to {
                    let frac = min(0.5, 28 / max(1, path.length))
                    path.trim(from: max(0, pulseAt - frac), to: pulseAt).stroke(tone, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
        }
        .onChange(of: model.flowPulse) { _, p in
            guard let p, animates else { return }
            pulse = p
            pulseAt = 0
            withAnimation(.easeInOut(duration: 0.72)) { pulseAt = 1 } completion: { if pulse == p { pulse = nil } }
        }
    }
}
