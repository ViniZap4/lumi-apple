import SwiftUI
import LumiKit

// The flow Quadro (SPEC-QUADRO-VIVO §3, §13): one column per step, the
// stages of a step stacked as sections, only the branch arrow inside a
// step and the dashed return arrows under the board (no lines between
// columns: left to right is the flow). Cards glide to their new place
// (FLIP on the glide spring), one focus ring glides to the focused card's
// resting rect, a return pulses its arrow once. Every frame is measured in
// the scrolled content's space, so scrolling never animates anything and
// nothing runs at rest. Reduce Motion: positions and the ring jump.

struct P2FlowBoard: View {
    @Bindable var model: P2ViewModel
    /// Width the open panel takes (the board's viewport insets by it, LUMI-250).
    var panelInset: CGFloat = 0
    /// Offscreen renders only: a card already in flight once the board is
    /// measured (its origin becomes the card's resting rect).
    var seedDrag: P2CardDrag? = nil
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    /// A card dragged off the board becomes its note's link drag (a pane
    /// edge splits, outside the app a new window; SPEC-NAVEGACAO §5.6).
    @Environment(\.markdownLinkDrag) private var linkDrag
    /// The press was handed to a link drag: the board ignores it until it ends.
    @State private var handedOff = false

    /// Cards in the board's content space (visible: inner scroll included).
    @State private var cardFrames: [String: CGRect] = [:]
    /// Cards in their step's own content space (the resting rect, LUMI-290).
    @State private var cardLocal: [String: CGRect] = [:]
    @State private var cardStep: [String: String] = [:]
    /// Stages in their step's content space (branch arrows, reveal).
    @State private var stageFrames: [String: CGRect] = [:]
    /// Steps' visible column rects in the board's content space.
    @State private var stepFrames: [String: CGRect] = [:]
    @State private var flip: [String: CGSize] = [:]
    @State private var dealt = false
    @State private var drawn = false
    @State private var pulse: P2ReturnPulse?
    @State private var pulseAt: CGFloat = 0
    @State private var scroll = ScrollPosition()
    @State private var viewport = CGRect.zero
    @State private var contentSize = CGSize.zero
    /// Drag and drop (SPEC-QUADRO-VIVO §3 "while dragging"): the card in
    /// flight, every stage's verdict for it and the stages' board rects.
    @State private var drag: P2CardDrag?
    @State private var stageBoard: [String: CGRect] = [:]
    @State private var refused: [String: Int] = [:]
    /// A card dropped in its own stage: it settles from where the ghost
    /// let go into its new slot (the snappy spring) once it lands.
    @State private var settling: (path: String, origin: CGPoint)?

    static let space = "p2flow"
    static let stepWidth: CGFloat = 264
    static let trackGap: CGFloat = 24
    static let trackFirst: CGFloat = 40

    var body: some View {
        let returns = model.flowArrows.filter { $0.kind == "return" }
        ScrollViewReader { proxy in
            // LUMI-290: the board scrolls sideways; each step sizes to its
            // cards up to the visible height and scrolls inside itself.
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    arrows
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(model.steps.enumerated()), id: \.element.id) { si, st in
                            step(si, st).id("step-" + st.id)
                        }
                    }
                    .padding(.bottom, returns.isEmpty ? 0 : Self.trackFirst + CGFloat(returns.count - 1) * Self.trackGap + 28)
                    ring
                    insertionMark
                    dragGhost
                }
                .coordinateSpace(.named(Self.space))
                .padding(LumiSpace.sp4)
            }
            .scrollIndicators(.automatic)
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: CGRect.self) { g in
                CGRect(origin: g.contentOffset, size: g.containerSize)
            } action: { old, new in
                viewport = new
                // the viewport shrank or grew (panel, window): the focused
                // card and its arrow targets come back into view
                if old.size.width != new.size.width, old.size.width > 0 || model.panelOpen {
                    // first layout with the panel already open: no glide
                    let first = old.size.width == 0
                    Task { @MainActor in reveal(proxy, glide: !first) }
                }
            }
            .onScrollGeometryChange(for: CGSize.self) { $0.contentSize } action: { _, n in contentSize = n }
            // the viewport (not the content) insets, so columns keep their width
            // (LUMI-250, the prototype's `.layout.with-panel`)
            .padding(model.panelDock == .left ? .leading : .trailing, panelInset)
            .task {
                // opened with the panel already up: once the frames are
                // measured, the focused card and its targets come into view
                guard model.panelOpen else { return }
                // (the scroller takes a position only once it is installed)
                for ms in [60, 200] {
                    try? await Task.sleep(for: .milliseconds(ms))
                    reveal(proxy)
                }
            }
            .onChange(of: model.cursorPath) { _, _ in reveal(proxy) }
            .onChange(of: model.boardCol) { _, _ in reveal(proxy) }
            .onChange(of: model.panelOpen) { _, _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(motion.allowed ? 260 : 0))
                    reveal(proxy, glide: true)
                }
            }
        }
        .animation(motion.animation(.glide), value: panelInset)
        .onAppear {
            if motion.allowed {
                withAnimation(motion.animation(.glide)) { dealt = true }
                withAnimation(.easeOut(duration: 0.52)) { drawn = true }
            } else {
                dealt = true
                drawn = true
            }
        }
        .onChange(of: model.returnPulse) { _, p in runPulse(p) }
        .task {
            guard let seed = seedDrag else { return }
            try? await Task.sleep(for: .milliseconds(150))
            var d = P2CardDrag(path: seed.path, row: seed.row, from: seed.from, origin: cardFrames[seed.path] ?? seed.origin,
                               verdicts: seed.verdicts)
            d.translation = seed.translation
            d.over = seed.over
            d.slot = seed.slot
            drag = d
        }
    }

    /// The focused card (or empty stage) scrolls into view, minimally.
    /// Horizontally the focused card's step, plus its arrow targets when
    /// they fit, is made fully visible (nearest edge); vertically the card.
    private func reveal(_ proxy: ScrollViewProxy, glide: Bool = false) {
        let pad = LumiSpace.sp4
        let stepID: String? = model.cursorPath.flatMap { cardStep[$0] }
            ?? (model.columns.indices.contains(model.boardCol) ? stepOf(model.columns[model.boardCol].id) : nil)
        let focusRect: CGRect? = stepID.flatMap { stepFrames[$0] }
        guard let f = focusRect, viewport.width > 0 else {
            let id = model.cursorPath.map { "card-" + $0 } ?? (model.columns.indices.contains(model.boardCol) ? "stage-" + model.columns[model.boardCol].id : nil)
            if let id { withAnimation(motion.animation(.snappy)) { proxy.scrollTo(id) } }
            return
        }
        var want = f
        if let t = model.panelOpen ? model.panelTargets : nil {
            for id in t.forward + t.branch + t.ret {
                guard let r = stepOf(id).flatMap({ stepFrames[$0] }) else { continue }
                let u = want.union(r)
                if u.width + 2 * pad <= viewport.width { want = u }
            }
        }
        want = want.offsetBy(dx: pad, dy: pad)
        var x = viewport.minX
        if want.maxX + pad > x + viewport.width { x = want.maxX + pad - viewport.width }
        if want.minX - pad < x { x = want.minX - pad }
        x = max(0, min(x, max(0, contentSize.width - viewport.width)))
        guard abs(x - viewport.minX) > 0.5 else { return }
        withAnimation(motion.animation(glide ? .glide : .snappy)) { scroll.scrollTo(x: x) }
    }

    /// The step (column) a stage sits in.
    private func stepOf(_ stage: String) -> String? {
        model.steps.first { st in st.stages.contains { model.columns.indices.contains($0) && model.columns[$0].id == stage } }?.id
    }

    /// The tallest a step may be: the visible board minus its padding and
    /// the return-arrow tracks under it (LUMI-290).
    private var stepCap: CGFloat {
        guard viewport.height > 0 else { return .infinity }
        let returns = model.flowArrows.filter { $0.kind == "return" }.count
        let tracks = returns == 0 ? 0 : Self.trackFirst + CGFloat(returns - 1) * Self.trackGap + 28
        return max(160, viewport.height - 2 * LumiSpace.sp4 - tracks)
    }

    // MARK: steps and stages

    private func step(_ si: Int, _ st: P2FlowStep) -> some View {
        // Steps and columns are rebuilt separately; for one render a step can
        // still name a column that is gone (e.g. after a resync), so every
        // index is checked here instead of trapping.
        //
        // The stages carry their column by value: a ForEach child body runs
        // again on its own (ForEachChild.updateValue, inside a layout pass)
        // with the element it was built from, after the model moved on — a
        // live `model.columns[ci]` there trapped when the columns shrank
        // (crash 2026-12-18, a view switch or refresh mid-layout).
        let refs = st.resolved(in: model.columns)
        let stages = refs.map(\.index)
        let only = refs.count == 1 ? refs[0].column : nil
        return Group {
            if stages.isEmpty {
                EmptyView()
            } else if let only, only.collapsed {
                collapsedStrip(only)
            } else if let only {
                // one stage: its header stays, only the cards scroll (LUMI-290)
                stage(stages[0], only, last: true, stacked: false, step: st.id, cap: stepCap)
                    .frame(width: Self.stepWidth)
            } else {
                let space = "p2step." + st.id
                let focus: CGRect? = model.cursorPath.flatMap { p in cardStep[p] == st.id ? cardLocal[p] : nil }
                    ?? (model.columns.indices.contains(model.boardCol) && stages.contains(model.boardCol)
                        ? stageFrames[model.columns[model.boardCol].id] : nil)
                ColumnFitScroll(maxHeight: stepCap, space: space, focus: focus, animation: motion.animation(.snappy)) {
                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(refs.enumerated()), id: \.element.column.id) { k, ref in
                                stage(ref.index, ref.column, last: k == refs.count - 1, stacked: refs.count > 1, step: st.id)
                            }
                        }
                        branchArrows(st)
                    }
                }
                .frame(width: Self.stepWidth)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { stepFrames[st.id] = $0 }
    }

    /// The branch arrow between stacked stages, inside the step's scroller.
    @ViewBuilder
    private func branchArrows(_ st: P2FlowStep) -> some View {
        let ids = Set(st.stages.compactMap { model.columns.indices.contains($0) ? model.columns[$0].id : nil })
        let hot = model.focusedStage
        let list = model.flowArrows.filter { $0.kind == "branch" && ids.contains($0.from) && ids.contains($0.to) }
        ZStack(alignment: .topLeading) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, a in
                if let f = stageFrames[a.from], let t = stageFrames[a.to] {
                    let upper = f.minY < t.minY ? f : t, lower = f.minY < t.minY ? t : f
                    let x = max(f.maxX, t.maxX) - 12
                    let p = P2FlowArrowPath(points: f.minY < t.minY ? [CGPoint(x: x, y: upper.maxY + 1), CGPoint(x: x, y: lower.minY - 1)]
                                                                    : [CGPoint(x: x, y: lower.minY - 1), CGPoint(x: x, y: upper.maxY + 1)])
                    let tone = theme.toneIcon(model.tone(ofStatus: a.to))
                    let dim = hot == nil || hot == a.from ? 1.0 : 0.28
                    p.trim(from: 0, to: drawn ? 1 : 0)
                        .stroke(tone.opacity(0.5 * dim), style: StrokeStyle(lineWidth: hot == a.from ? 2.2 : 1.5, lineCap: .round))
                        .animation(motion.allowed ? .easeOut(duration: 0.52).delay(Double(i) * 0.09) : nil, value: drawn)
                    P2ArrowHead(path: p).fill(tone.opacity(0.5 * dim)).opacity(drawn ? 1 : 0)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func collapsedStrip(_ col: P2Column) -> some View {
        let ramp = theme.ramp
        return Button { model.toggleBacklogColumn() } label: {
            VStack(spacing: 6) {
                Text("\(col.rows.count)").font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink2)
                Text(col.label).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink3)
                    .rotationEffect(.degrees(-90)).fixedSize().frame(width: 14, height: 70)
            }
            .padding(.vertical, LumiSpace.sp3).frame(width: 34)
            .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        }
        .buttonStyle(.plain)
        .help(L("projects2.board.expand_backlog"))
    }

    private func stage(_ ci: Int, _ col: P2Column, last: Bool, stacked: Bool, step: String, cap: CGFloat? = nil) -> some View {
        let ramp = theme.ramp
        let tone = theme.toneIcon(col.tone)
        let focusedStage = model.boardCol == ci
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: P2StatusIcon.symbol(col.icon, category: col.category))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(tone)
                Text(col.label).font(.system(size: LumiType.sm, weight: .semibold)).foregroundStyle(ramp.ink1).lineLimit(1)
                Text("\(col.rows.count)").font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                Spacer(minLength: 0)
                if col.collapsible {
                    Image(systemName: "chevron.left.to.line").font(.system(size: 10, weight: .semibold)).foregroundStyle(ramp.ink3)
                }
            }
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .onTapGesture { if col.collapsible { model.toggleBacklogColumn() } }
            .help(col.collapsible ? L("projects2.board.collapse_backlog") : "")
            if col.rows.isEmpty {
                Text(L("projects2.flow.empty"))
                    .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3.opacity(0.7))
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(ramp.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .id("stage-" + col.id)
                    .contentShape(Rectangle())
                    .onTapGesture { model.focusStage(ci) }
            }
            if let cap {
                let focus = model.cursorPath.flatMap { p in cardStep[p] == step ? cardLocal[p] : nil }
                ColumnFitScroll(maxHeight: cap - 56, space: "p2step." + step, focus: focus, animation: motion.animation(.snappy)) {
                    cards(col, step: step).padding(.bottom, 2)
                }
                .padding(.horizontal, -10)
            } else {
                cards(col, step: step)
            }
        }
        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 10)
        .frame(maxWidth: .infinity, minHeight: stacked ? 110 : 150, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(focusedStage ? theme.accent.opacity(0.32) : ramp.hairlineSoft, lineWidth: 1))
        .overlay { dropTint(col.id) }
        .opacity(drag?.verdicts[col.id] == .blocked ? 0.45 : 1)
        .lumiShake(trigger: refused[col.id] ?? 0)
        .animation(motion.animation(.snappy), value: drag?.over)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("p2step." + step)) } action: { stageFrames[col.id] = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { stageBoard[col.id] = $0 }
    }

    // MARK: drag and drop (SPEC-QUADRO-VIVO §3, §4.1)

    /// A card picked up with the pointer: the same move as `m` / `L` / `H`
    /// on drop (`issue.move`, one undo), the flow policy included.
    private func cardDrag(_ r: P2Row) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.space))
            .onChanged { v in
                guard !handedOff else { return }
                #if canImport(AppKit)
                if let linkDrag, !onBoard(v.location) {
                    // off the board: the note's link drag takes the press
                    handedOff = true
                    drag = nil
                    LinkDragSession.begin(path: r.path, title: r.title, detached: { linkDrag.detached($0) },
                                          ended: { handedOff = false })
                    return
                }
                #endif
                if drag == nil {
                    guard model.canWrite, let origin = cardFrames[r.path] else { return }
                    let from = r.status
                    var verdicts: [String: P2DropVerdict] = [:]
                    for c in model.columns { verdicts[c.id] = model.dropVerdict(r.path, to: c.id) }
                    drag = P2CardDrag(path: r.path, row: r, from: from, origin: origin, verdicts: verdicts)
                }
                drag?.translation = v.translation
                let over = stageBoard.first { $0.value.contains(v.location) }?.key
                if drag?.over != over { drag?.over = over }
                // its own stage: the insertion slot among the cards
                let slot = over == ownStage(r.path) ? reorderSlot(over!, y: v.location.y) : nil
                if drag?.slot != slot {
                    withAnimation(motion.animation(.snappy)) { drag?.slot = slot }
                }
            }
            .onEnded { v in
                guard !handedOff, let d = drag else { return }
                let target = stageBoard.first { $0.value.contains(v.location) }?.key
                let verdict = target.flatMap { d.verdicts[$0] }
                switch verdict {
                case .same?:
                    // reorder inside the stage: the keyboard's rank move
                    // (`issue.move` before / after, one undo)
                    if let slot = reorderSlot(target!, y: v.location.y), model.dropReorder(d.path, slot: slot) {
                        settle(d)
                    } else {
                        springBack()
                    }
                case .inFlow?, .offFlow?:
                    // The card lands in its new stage (the FLIP glide).
                    drag = nil
                    model.dropCard(d.path, to: target!)
                case .blocked?:
                    refused[target!, default: 0] += 1
                    model.dropCard(d.path, to: target!)
                    springBack()
                default:
                    springBack()
                }
            }
    }

    /// A board-space point inside the board's visible viewport.
    private func onBoard(_ p: CGPoint) -> Bool {
        guard viewport.width > 0 else { return true }
        let content = CGPoint(x: p.x + LumiSpace.sp4, y: p.y + LumiSpace.sp4)
        return viewport.insetBy(dx: -4, dy: -4).contains(content)
    }

    /// The column id holding `path` (its stage).
    private func ownStage(_ path: String) -> String? {
        model.columns.first { $0.rows.contains { $0.path == path } }?.id
    }

    /// The insertion slot under board-space `y` in `stage` (0…count).
    private func reorderSlot(_ stage: String, y: CGFloat) -> Int? {
        guard let col = model.columns.first(where: { $0.id == stage }) else { return nil }
        let frames = col.rows.compactMap { cardFrames[$0.path] }
        guard frames.count == col.rows.count else { return nil }
        return P2ReorderSlot.slot(y: Double(y), frames: frames.map { (Double($0.minY), Double($0.maxY)) })
    }

    /// A reorder drop: the card settles from the ghost into its new slot on
    /// the snappy spring once it lands; Reduce Motion: in place.
    private func settle(_ d: P2CardDrag) {
        if motion.allowed {
            let ghost = CGPoint(x: d.origin.minX + d.translation.width, y: d.origin.minY + d.translation.height)
            settling = (d.path, ghost)
            if let rest = cardFrames[d.path] {
                // until it lands, the card stays where the ghost let go
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { flip[d.path] = CGSize(width: ghost.x - rest.minX, height: ghost.y - rest.minY) }
            }
            Task { @MainActor in
                // the write never landed (refused, no change): settle home
                try? await Task.sleep(for: .milliseconds(900))
                guard settling?.path == d.path else { return }
                settling = nil
                withAnimation(motion.animation(.snappy)) { flip[d.path] = .zero }
            }
        }
        drag = nil
    }

    /// The insertion line while a card is dragged inside its own stage: an
    /// accent hairline in the gap it would land in (theme tone, never hex).
    @ViewBuilder
    private var insertionMark: some View {
        if let d = drag, let slot = d.slot, let stage = d.over,
           let col = model.columns.first(where: { $0.id == stage }),
           P2ReorderSlot.anchor(order: col.rows.map(\.path), moving: d.path, slot: slot) != nil {
            let frames = col.rows.compactMap { cardFrames[$0.path] }
            if let first = frames.first {
                let y = slot < frames.count ? frames[slot].minY - 4 : (frames.last?.maxY ?? first.maxY) + 4
                Capsule()
                    .fill(theme.accent)
                    .frame(width: first.width, height: 2)
                    .overlay(alignment: .leading) {
                        Circle().strokeBorder(theme.accent, lineWidth: 1.5).frame(width: 7, height: 7).offset(x: -3.5)
                    }
                    .offset(x: first.minX, y: y - 1)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .zIndex(15)
                    .accessibilityHidden(true)
            }
        }
    }

    /// A refused or empty drop: the ghost returns to the card's slot.
    private func springBack() {
        guard motion.allowed else { drag = nil; return }
        withAnimation(motion.animation(.snappy)) {
            drag?.translation = .zero
            drag?.over = nil
        } completion: {
            drag = nil
        }
    }

    /// A stage's tint while a card is dragged: in-flow highlighted,
    /// out-of-flow a warning edge, the one under the pointer stronger.
    @ViewBuilder
    private func dropTint(_ stage: String) -> some View {
        if let d = drag, let v = d.verdicts[stage], v != .same, v != .blocked {
            let tone = v == .inFlow ? theme.accent : theme.toneIcon("warning")
            let over = d.over == stage
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tone.opacity(over ? 0.10 : 0.04))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tone.opacity(over ? 0.75 : 0.4), style: StrokeStyle(lineWidth: over ? 1.5 : 1, dash: v == .inFlow ? [] : [5, 3])))
                .allowsHitTesting(false)
        }
    }

    /// The card under the pointer, above every step.
    @ViewBuilder
    private var dragGhost: some View {
        if let d = drag {
            P2FlowCard(model: model, row: d.row)
                .frame(width: d.origin.width)
                .scaleEffect(motion.allowed ? 1.03 : 1)
                .rotationEffect(.degrees(motion.allowed ? max(-2, min(2, d.translation.width / 160)) : 0))
                .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
                .offset(x: d.origin.minX + d.translation.width, y: d.origin.minY + d.translation.height)
                .allowsHitTesting(false)
                .zIndex(20)
        }
    }

    // MARK: cards (FLIP)

    private func cards(_ col: P2Column, step: String) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(col.rows.enumerated()), id: \.element.path) { i, r in
                card(r, index: i, step: step)
            }
        }
        .padding(.horizontal, model.steps.first { $0.id == step }?.stages.count == 1 ? 10 : 0)
    }

    private func card(_ r: P2Row, index: Int, step: String) -> some View {
        P2FlowCard(model: model, row: r)
            // in flight: the ghost carries it, its slot stays as a placeholder
            .opacity(drag?.path == r.path ? 0.35 : 1)
            .gesture(cardDrag(r))
            .opacity(dealt ? 1 : 0)
            .offset(y: dealt ? 0 : 10)
            .animation(motion.allowed ? motion.animation(.glide)?.delay(Double(index) * 0.032) : nil, value: dealt)
            .offset(flip[r.path] ?? .zero)
            .id("card-" + r.path)
            // measured outside the FLIP offset: the resting rect
            .onGeometryChange(for: P2CardGeo.self) {
                P2CardGeo(board: $0.frame(in: .named(Self.space)), local: $0.frame(in: .named("p2step." + step)))
            } action: { landed(r.path, $0, step: step) }
    }

    /// A card's rect changed. Only a change of its resting place (its
    /// rect inside its step, or another step) glides (§13); scrolling a
    /// column moves the visible rect alone and never animates.
    private func landed(_ path: String, _ g: P2CardGeo, step: String) {
        if let s = settling, s.path == path, cardLocal[path].map({ $0.origin != g.local.origin }) ?? false {
            // a reorder drop landed: from where the ghost let go, on snappy
            settling = nil
            cardFrames[path] = g.board
            cardLocal[path] = g.local
            cardStep[path] = step
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { flip[path] = CGSize(width: s.origin.x - g.board.minX, height: s.origin.y - g.board.minY) }
            withAnimation(motion.animation(.snappy)) { flip[path] = .zero }
            return
        }
        let old = cardFrames[path]
        let moved = cardStep[path] != step || cardLocal[path].map { $0.origin != g.local.origin } ?? false
        cardFrames[path] = g.board
        cardLocal[path] = g.local
        cardStep[path] = step
        let new = g.board
        guard moved, dealt, motion.allowed, let old, old.origin != new.origin else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { flip[path] = CGSize(width: old.minX - new.minX, height: old.minY - new.minY) }
        withAnimation(motion.animation(.glide)) { flip[path] = .zero }
    }

    // MARK: the focus ring

    @ViewBuilder
    private var ring: some View {
        let target: CGRect? = {
            if let p = model.cursorPath { return cardFrames[p] }
            guard model.columns.indices.contains(model.boardCol) else { return nil }
            return nil
        }()
        if let f = target, model.view == .board, let p = model.cursorPath {
            let clip = cardStep[p].flatMap { stepFrames[$0] }?.insetBy(dx: -8, dy: -2) ?? f.insetBy(dx: -8, dy: -8)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.accent, lineWidth: 1.5)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.accent.opacity(0.14), lineWidth: 5).padding(-2))
                .shadow(color: theme.accent.opacity(0.35), radius: 10, y: 6)
                .frame(width: f.width, height: f.height)
                .offset(x: f.minX, y: f.minY)
                .allowsHitTesting(false)
                // glides between resting places; a column scroll snaps (§13)
                .animation(motion.animation(.glide), value: P2RingKey(path: p, local: cardLocal[p] ?? .zero))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .mask(alignment: .topLeading) {
                    Rectangle().frame(width: clip.width, height: clip.height).offset(x: clip.minX, y: clip.minY)
                }
        }
    }

    // MARK: arrows

    private var arrows: some View {
        let list = model.flowArrows
        let hot = model.focusedStage
        let bottom = stepFrames.values.map(\.maxY).max() ?? 0
        var returnIndex = 0
        var shapes: [(P2FlowArrowPath, QVFlowArrow, Int)] = []
        for a in list where a.kind != "branch" {
            // returns run from the steps' visible bottoms (branches live
            // inside their step's scroller)
            guard let f = stepOf(a.from).flatMap({ stepFrames[$0] }), let t = stepOf(a.to).flatMap({ stepFrames[$0] }) else { continue }
            do {
                let y = bottom + Self.trackFirst + CGFloat(returnIndex) * Self.trackGap
                let sx = f.midX + 14, tx = t.midX - 14
                let p = P2FlowArrowPath(points: [CGPoint(x: sx, y: f.maxY), CGPoint(x: sx, y: y), CGPoint(x: tx, y: y), CGPoint(x: tx, y: t.maxY + 1)])
                shapes.append((p, a, returnIndex))
                returnIndex += 1
            }
        }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(shapes.enumerated()), id: \.offset) { i, item in
                let (path, a, ri) = item
                let isReturn = a.kind == "return"
                let tone = isReturn ? theme.toneIcon("warning") : theme.toneIcon(model.tone(ofStatus: a.to))
                let base = isReturn ? 0.75 : 0.5
                let dim = hot == nil || hot == a.from ? 1.0 : 0.28
                path.trim(from: 0, to: drawn ? 1 : 0)
                    .stroke(tone.opacity(base * dim), style: StrokeStyle(lineWidth: hot == a.from ? 2.2 : 1.5, lineCap: .round, lineJoin: .round,
                                                                        dash: isReturn ? [5, 5] : []))
                    .animation(motion.allowed ? .easeOut(duration: 0.52).delay(Double(i) * 0.09) : nil, value: drawn)
                P2ArrowHead(path: path).fill(tone.opacity(base * dim)).opacity(drawn ? 1 : 0)
                if isReturn, let mid = path.labelPoint {
                    Text(L("projects2.flow.return_label", model.statusLabel(a.from), model.statusLabel(a.to)))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(dim == 1 ? theme.toneText("warning") : theme.ramp.ink2)
                        .padding(.horizontal, 5)
                        .background(theme.background.opacity(0.9))
                        .fixedSize()
                        .position(x: mid.x, y: mid.y)
                        .opacity(drawn ? 1 : 0)
                        .accessibilityHidden(ri < 0)
                }
                if isReturn, let p = pulse, p.from == a.from, p.to == a.to {
                    let frac = min(0.5, 28 / max(1, path.length))
                    path.trim(from: max(0, pulseAt - frac), to: pulseAt)
                        .stroke(tone, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The return pulse: a short bright dash runs once along the arrow (≈ 720 ms).
    private func runPulse(_ p: P2ReturnPulse?) {
        guard let p, motion.ambient || motion.allowed, motion.level == .full else { return }
        pulse = p
        pulseAt = 0
        withAnimation(.easeInOut(duration: 0.72)) { pulseAt = 1 } completion: {
            if pulse == p { pulse = nil }
        }
    }
}

/// A card's rects: visible in the board, resting in its step.
struct P2CardGeo: Equatable {
    var board: CGRect
    var local: CGRect
}

/// What moves the focus ring with a glide: another card or resting place.
struct P2RingKey: Equatable {
    var path: String
    var local: CGRect
}

/// The stage header's status icon token (dashed circle, circle, half,
/// cross, check); an unknown token draws the category default (§3).
enum P2StatusIcon {
    static func symbol(_ token: String, category: String) -> String {
        switch token {
        case "dashed", "circle-dashed", "backlog": return "circle.dashed"
        case "circle", "todo": return "circle"
        case "half", "doing", "progress": return "circle.lefthalf.filled"
        case "cross", "x", "rejected": return "xmark.circle"
        case "check", "done": return "checkmark.circle.fill"
        default: return p2StatusSymbol(category)
        }
    }
}

/// A polyline arrow path (branch or return).
struct P2FlowArrowPath: Shape {
    var points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard let f = points.first else { return p }
        p.move(to: f)
        for q in points.dropFirst() { p.addLine(to: q) }
        return p
    }

    var length: CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// Where a return's label sits: the middle of its track.
    var labelPoint: CGPoint? {
        guard points.count == 4 else { return nil }
        return CGPoint(x: (points[1].x + points[2].x) / 2, y: points[1].y)
    }
}

/// The arrow's head at its last point.
struct P2ArrowHead: Shape {
    var path: P2FlowArrowPath
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let pts = path.points
        guard pts.count >= 2 else { return p }
        let a = pts[pts.count - 2], b = pts[pts.count - 1]
        let ang = atan2(b.y - a.y, b.x - a.x)
        let s: CGFloat = 6
        p.move(to: b)
        p.addLine(to: CGPoint(x: b.x - s * cos(ang - .pi / 7), y: b.y - s * sin(ang - .pi / 7)))
        p.addLine(to: CGPoint(x: b.x - s * cos(ang + .pi / 7), y: b.y - s * sin(ang + .pi / 7)))
        p.closeSubpath()
        return p
    }
}

// MARK: - the card

struct P2FlowCard: View {
    @Bindable var model: P2ViewModel
    let row: P2Row
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let r = row
        let picked = model.selected.contains(r.path)
        let x = r.extras
        VStack(alignment: .leading, spacing: 6) {
            Text(r.title).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink1).lineLimit(3).multilineTextAlignment(.leading)
            HStack(spacing: 6) {
                P2TypeIcon(type: r.type, registry: model.registry, size: 10)
                Text(r.key).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3)
                if r.type != "task" { Text(r.type).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
                Spacer(minLength: 0)
                if !r.priority.isEmpty { Text(r.priority).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(p2PriorityColor(r.priority, theme)) }
                if let e = r.est { Text(P2Fmt.num(e)).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3) }
            }
            if !r.projects.isEmpty || !r.assignee.isEmpty {
                HStack(spacing: 4) {
                    ForEach(r.projects.prefix(2), id: \.self) { P2Chip(text: model.projectTitle($0), tint: ramp.ink2) }
                    if !r.assignee.isEmpty { Text("@" + r.assignee).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
                }
            }
            if x.late > 0 || x.returns > 0 || x.comments > 0 {
                HStack(spacing: 6) {
                    if x.late > 0 { P2FlowChip(text: "⚠ " + P2FlowText.late(x.late), tone: "warning") }
                    if x.returns > 0 { P2FlowChip(text: "↺ " + P2FlowText.returns(x.returns), tone: "warning") }
                    if x.comments > 0 {
                        P2FlowChip(symbol: "bubble.left", text: "\(x.comments)", tone: x.openComments > 0 ? "ink" : "muted")
                    }
                }
            }
            if let t = x.tasks, t.total > 0 {
                P2ProgressBar(counts: t)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(picked ? theme.accent.opacity(0.14) : ramp.surface3))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ramp.hairlineSoft, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { model.click(r.path) }
        .onTapGesture(count: 2) { model.click(r.path); model.handleKey("<CR>") }
        .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).card.\(r.path)", action: { [model] in
            model.click(r.path)
            model.handleKey("<CR>")
        })
        .accessibilityElement(children: .combine)
    }
}

/// A small chip in a tone (overdue, returns, comments).
struct P2FlowChip: View {
    var symbol: String?
    let text: String
    let tone: String
    @Environment(\.theme) private var theme

    init(symbol: String? = nil, text: String, tone: String) {
        self.symbol = symbol
        self.text = text
        self.tone = tone
    }

    var body: some View {
        let c = tone == "ink" ? theme.ramp.ink2 : tone == "muted" ? theme.ramp.ink3 : theme.toneIcon(tone)
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9)) }
            Text(text).font(.system(size: 10.5, design: .monospaced))
        }
        .foregroundStyle(c)
        .padding(.horizontal, 5).frame(height: 16)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(tone == "ink" || tone == "muted" ? .clear : c.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(tone == "ink" || tone == "muted" ? theme.ramp.hairline : c.opacity(0.45), lineWidth: 1))
        .lineLimit(1)
    }
}

/// The segmented progress bar and its text (§6.2): done `success`, doing
/// `accent`, to-do `muted`, widths proportional; the text always says it.
struct P2ProgressBar: View {
    let counts: QVTaskCounts
    var canceled = false
    @Environment(\.theme) private var theme

    var body: some View {
        let c = counts
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { g in
                let total = max(1, CGFloat(c.total))
                let gaps = CGFloat([c.done, c.doing, c.todo].filter { $0 > 0 }.count - 1) * 2
                let w = max(0, g.size.width - max(0, gaps))
                HStack(spacing: 2) {
                    if c.done > 0 { Capsule().fill(theme.toneSlot("success")).frame(width: w * CGFloat(c.done) / total) }
                    if c.doing > 0 { Capsule().fill(theme.toneSlot("accent")).frame(width: w * CGFloat(c.doing) / total) }
                    if c.todo > 0 { Capsule().fill(theme.ramp.ink3.opacity(0.45)).frame(width: w * CGFloat(c.todo) / total) }
                }
            }
            .frame(height: 4)
            HStack(spacing: 8) {
                Text("\(c.done)/\(c.total)").foregroundStyle(theme.toneText("success"))
                if c.doing > 0 { Text(L("projects2.flow.doing", c.doing)).foregroundStyle(theme.toneText("accent")) }
                if canceled, c.canceled > 0 { Text(L("projects2.flow.canceled_n", c.canceled)).foregroundStyle(theme.ramp.ink3) }
            }
            .font(.system(size: 10.5, design: .monospaced))
        }
        .padding(.top, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("projects2.flow.progress_a11y", c.done, c.total))
    }
}

/// Plural copy of the chips (pt-BR via the catalogs).
enum P2FlowText {
    static func late(_ n: Int) -> String { L(n == 1 ? "projects2.flow.late.one" : "projects2.flow.late.other", n) }
    static func returns(_ n: Int) -> String { L(n == 1 ? "projects2.flow.returns.one" : "projects2.flow.returns.other", n) }
}

/// The flow board's card in flight.
struct P2CardDrag: Equatable {
    let path: String
    let row: P2Row
    let from: String
    /// Its resting rect in the board's space when picked up.
    let origin: CGRect
    /// Every stage's drop verdict, computed once at pick-up.
    let verdicts: [String: P2DropVerdict]
    var translation: CGSize = .zero
    /// The stage under the pointer.
    var over: String?
    /// Over its own stage: the insertion slot among its cards (0…count).
    var slot: Int?
}
