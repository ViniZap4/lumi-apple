import SwiftUI
import UniformTypeIdentifiers
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

/// JSON Canvas view (SPEC-PARTE2 §6) over a `CanvasBoardModel`.
///
/// Infinite board: pan by drag on empty space / space+drag / hjkl /
/// arrows / trackpad scroll; zoom by pinch, ⌘-scroll, `+ = zi ⌘+` /
/// `_ zo ⌘-`, `0 zf` fit (`-` is the floating explorer, SPEC-PARTE2 §5b).
/// Nodes are cards (text → compact prose, file → note preview, link → URL
/// card without fetching, group → labelled frame); edges are curved with
/// arrows, labels and colors. Node content is laid out at world size and
/// scaled on the GPU (`scaleEffect`), selection chrome is drawn in screen
/// space so it stays crisp.
public struct CanvasBoardView: View {
    @Bindable var model: CanvasBoardModel
    let title: String
    let status: String?
    let motion: Bool
    let onSource: (() -> Void)?
    /// Open Source with the caret at a UTF-16 offset (the JSON error).
    let onSourceAt: ((Int) -> Void)?
    /// The host pane's header already shows the title and the view
    /// switch: no toolbar row; zoom, fit, colours and status float in a
    /// tool pill at the bottom right (web `.cv-tools`).
    let embedded: Bool

    @Environment(\.theme) private var theme
    @Environment(\.lumiOverlayCovering) private var overlayCovering
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @FocusState private var focused: Bool
    @FocusState private var fieldFocused: Bool
    @State private var pinchOrigin: CanvasViewport?
    @State private var dragging = false
    /// Links inside text nodes (the host follows them).
    @Environment(\.structuredLinks) private var links
    /// The press started on a link (a click, not a drag, follows it).
    @State private var linkPress = false
    /// Files dragged over the canvas.
    @State private var dropTargeted = false

    public init(model: CanvasBoardModel, title: String = "", status: String? = nil, motion: Bool = true,
                onSource: (() -> Void)? = nil, onSourceAt: ((Int) -> Void)? = nil, embedded: Bool = false) {
        self.embedded = embedded
        self.model = model
        self.title = title
        self.status = status
        self.motion = motion
        self.onSource = onSource
        self.onSourceAt = onSourceAt
    }

    private var animates: Bool { motion && !systemReduceMotion }
    @Environment(\.lumiMotionPolicy) private var policy
    private var v: CanvasViewport { model.viewport }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                grid
                board
                    .animation(model.viewportCoasting && animates
                               ? .timingCurve(0.16, 0.72, 0.3, 1, duration: 3 * CanvasBoardModel.coastTau)
                               : model.viewportEased ? StructuredStyle.animation(animates) : nil,
                               value: model.viewport)
                chrome
                connectPreview
                if let empty = model.emptyState {
                    emptyView(empty)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                VStack(spacing: 0) {
                    if !embedded { toolbar }
                    if model.invalid != nil { CanvasInvalidBanner(model: model, onSource: openSourceAtError) }
                    Spacer(minLength: 0)
                }
                if model.picker != nil { pickerView }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(pointer)
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { e in
                model.doubleClick(at: e.location, command: Self.commandDown)
            })
            .simultaneousGesture(pinch)
            .onContinuousHover { phase in
                if case let .active(p) = phase { model.hover(p) } else { model.hover(nil) }
            }
            #if canImport(AppKit)
            .background(ScrollWheelCatcher(covered: overlayCovering) { e, p in model.wheel(e, at: p) })
            #endif
            .onAppear { model.setSize(geo.size) }
            .onChange(of: geo.size) { _, s in model.setSize(s) }
            // Files dropped from the Finder: uploaded to attachments/,
            // then file nodes at the drop point (one transaction).
            .dropDestination(for: URL.self) { urls, location in
                drop(urls, at: location)
            } isTargeted: { dropTargeted = $0 && model.isEditable && model.upload != nil }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
        }
        .overlay(alignment: .topLeading) { nodeBar }
        .overlay(alignment: .top) { addBar }
        .overlay(alignment: .bottom) { noticeView }
        .overlay(alignment: .bottomTrailing) { if embedded { toolPill } }
        .onAppear {
            model.topInset = embedded ? 0 : CanvasBoardModel.toolbarHeight
            model.emptyDragSelects = true
        }
        .background(theme.background)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: [.down, .up]) { press in
            if press.key == .space {
                model.spaceDown = press.phase == .down
                return .handled
            }
            guard press.phase == .down, let k = StructuredKey(press: press) else { return .ignored }
            return model.handleViewKey(k) ? .handled : .ignored
        }
        .onAppear { focused = true }
        .onChange(of: model.focusRequest) { _, _ in if model.editing == nil && model.picker == nil { focused = true } }
        .onChange(of: model.editing) { _, e in if e != nil { fieldFocused = true } }
    }

    // MARK: - Layers

    private var grid: some View {
        Canvas { ctx, size in
            let step = 24 * v.zoom
            guard step >= 6 else { return }
            let dot = theme.muted.opacity(theme.isDark ? 0.28 : 0.35)
            let r = max(0.6, min(1.4, v.zoom))
            var x = v.x.truncatingRemainder(dividingBy: step)
            if x < 0 { x += step }
            while x < size.width {
                var y = v.y.truncatingRemainder(dividingBy: step)
                if y < 0 { y += step }
                while y < size.height {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(dot))
                    y += step
                }
                x += step
            }
        }
        .allowsHitTesting(false)
    }

    private var board: some View {
        let nodes = model.nodes
        let byId = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ZStack(alignment: .topLeading) {
            timelineAxis(nodes)
            ForEach(Array(nodes.filter { $0.type == .group }.enumerated()), id: \.element.id) { i, n in nodeView(n, order: i) }
            edgesLayer(nodes: byId)
            ForEach(Array(nodes.filter { $0.type != .group }.enumerated()), id: \.element.id) { i, n in nodeView(n, order: i + 1) }
            edgeLabels(nodes: byId)
        }
    }

    /// A canvas that reads as a timeline (dated columns, SPEC-DATES
    /// §3.5) gets a calm date axis above its nodes: one hairline across
    /// the columns, a tick and a short date per column (today in accent).
    @ViewBuilder
    private func timelineAxis(_ nodes: [CanvasNode]) -> some View {
        if let t = CanvasBoardModel.timelineColumns(nodes) {
            let vp = v
            let line = theme.separator
            let ink = theme.textDim
            let accent = theme.accent
            let today = KanbanCardMeta.today()
            Canvas { ctx, _ in
                let y = t.top - 30
                func s(_ x: Double, _ y: Double) -> CGPoint { CanvasGeometry.toScreen(vp, CGPoint(x: x, y: y)) }
                guard let first = t.columns.first, let last = t.columns.last else { return }
                var axis = Path()
                axis.move(to: s(first.x, y))
                axis.addLine(to: s(last.x + last.width, y))
                ctx.stroke(axis, with: .color(line), lineWidth: 1)
                let size = 11 * max(0.7, min(1.3, vp.zoom))
                for c in t.columns {
                    let p = s(c.x + 1, y)
                    var tick = Path()
                    tick.move(to: CGPoint(x: p.x, y: p.y - 4))
                    tick.addLine(to: CGPoint(x: p.x, y: p.y + 4))
                    let isToday = c.date == today
                    ctx.stroke(tick, with: .color(isToday ? accent : line), lineWidth: isToday ? 1.5 : 1)
                    let label = Text(KanbanCardMeta.dueLabel(c.date, today: today))
                        .font(.system(size: size, weight: isToday ? .semibold : .medium))
                        .foregroundColor(isToday ? accent : ink)
                    ctx.draw(label, at: CGPoint(x: p.x + 4, y: p.y - 6), anchor: .bottomLeading)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func nodeView(_ n: CanvasNode, order: Int) -> some View {
        let s = CanvasGeometry.toScreen(v, n.rect)
        return CanvasNodeCard(node: n, preview: model.previews[CanvasBoardModel.previewKey(n)], editing: editingBinding(n), field: $fieldFocused,
                              scroll: model.nodeScroll[n.id] ?? 0,
                              active: model.selection.contains(n.id),
                              onOverflow: { [model] over in model.nodeOverflow[n.id] = over },
                              onCommit: { model.finishEdit() })
            .frame(width: n.width, height: n.height, alignment: .topLeading)
            .scaleEffect(v.zoom, anchor: .topLeading)
            .frame(width: s.width, height: s.height, alignment: .topLeading)
            // Nodes pop in (0.92 → 1, bouncy) as a ripple when the canvas
            // opens, and on their own when created.
            .lumiEnter(.pop, spring: .bouncy, delay: policy.stagger(order))
            .offset(x: s.minX, y: s.minY)
            // Hint mode (`f` / `F`): select the node and open it (a file
            // or link; a text node starts editing when it may).
            .lumiHintTarget("canvas.\(ObjectIdentifier(model).hashValue).\(n.id)", action: { [model] in
                model.select([n.id])
                if n.type == .file || n.type == .link { model.open(n) } else if model.isEditable { model.activate() }
            }, elsewhere: { [model] in
                model.select([n.id])
                model.open(n, split: true)
            })
    }

    private func editingBinding(_ n: CanvasNode) -> Binding<String>? {
        switch model.editing {
        case let .text(id, _) where id == n.id, let .label(id) where id == n.id:
            return Binding(get: { model.draft }, set: { model.draft = $0; model.draftChanged() })
        default: return nil
        }
    }

    private func edgeColor(_ e: CanvasEdge) -> Color {
        StructuredStyle.color(Canvas.color(e.color)) ?? theme.textDim
    }

    private func edgesLayer(nodes: [String: CanvasNode]) -> some View {
        let edges = model.edges
        let vp = v
        let selected = model.selectedEdge
        let accent = theme.accent
        let colors = Dictionary(edges.map { ($0.id, edgeColor($0)) }, uniquingKeysWith: { a, _ in a })
        return EdgeDraw(ids: edges.map(\.id)) { ctx, progress in
            for e in edges {
                guard let a = nodes[e.fromNode], let b = nodes[e.toNode] else { continue }
                let p = progress(e.id)
                guard p > 0.001 else { continue }
                let g = CanvasGeometry.edgeGeometry(e, a.rect, b.rect)
                func s(_ p: CGPoint) -> CGPoint { CanvasGeometry.toScreen(vp, p) }
                var path = Path()
                path.move(to: s(g.from))
                path.addCurve(to: s(g.to), control1: s(g.c1), control2: s(g.c2))
                // Edges draw from their source; the head fades in as the
                // line arrives (§6.5 canvas).
                if p < 1 { path = path.trimmedPath(from: 0, to: p) }
                let color = selected == e.id ? accent : colors[e.id] ?? .gray
                let width = (selected == e.id ? 2.5 : 1.8) * max(0.6, min(1.4, vp.zoom))
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
                let size = 11 * max(0.6, min(1.4, vp.zoom))
                let headAlpha = max(0, min(1, (p - 0.8) / 0.2))
                if e.arrowAtEnd, headAlpha > 0 {
                    let pts = CanvasGeometry.arrowHead(s(g.to), g.endAngle, size: size)
                    var head = Path(); head.addLines(pts); head.closeSubpath()
                    ctx.fill(head, with: .color(color.opacity(headAlpha)))
                }
                if e.arrowAtStart {
                    let pts = CanvasGeometry.arrowHead(s(g.from), g.startAngle, size: size)
                    var head = Path(); head.addLines(pts); head.closeSubpath()
                    ctx.fill(head, with: .color(color))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func edgeLabels(nodes: [String: CanvasNode]) -> some View {
        ForEach(model.edges) { e in
            if let a = nodes[e.fromNode], let b = nodes[e.toNode] {
                let mid = CanvasGeometry.toScreen(v, CanvasGeometry.edgeGeometry(e, a.rect, b.rect).mid)
                Group {
                    if model.editing == .edge(id: e.id) {
                        TextField(L("canvas.edge.label"), text: $model.draft)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .frame(width: 140)
                            .focused($fieldFocused)
                            .onSubmit { model.finishEdit() }
                            .onKeyPress(.escape) { model.finishEdit(); return .handled }
                    } else if let label = e.label, !label.isEmpty {
                        Text(label)
                            .font(.caption)
                            .foregroundStyle(theme.text)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(theme.background))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(model.selectedEdge == e.id ? theme.accent : theme.border.opacity(0.6), lineWidth: 0.5))
                .fixedSize()
                .position(mid)
                .opacity(model.editing == .edge(id: e.id) || !(e.label ?? "").isEmpty ? 1 : 0)
                // Labels arrive with their edge (after it has drawn).
                .lumiEnter(MotionFrom(scale: 0.9, opacity: 0), spring: .soft, delay: 0.22)
            }
        }
    }

    /// Selection outline, side handles, resize corner — screen space.
    private var chrome: some View {
        ZStack(alignment: .topLeading) {
            if let m = model.marqueeRect {
                let r = CanvasGeometry.toScreen(v, m)
                Rectangle()
                    .fill(theme.accent.opacity(0.08))
                    .overlay(Rectangle().stroke(theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .frame(width: max(1, r.width), height: max(1, r.height))
                    .offset(x: r.minX, y: r.minY)
            }
            ForEach(model.selection, id: \.self) { id in
                if let n = model.node(id) {
                    let r = CanvasGeometry.toScreen(v, n.rect)
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(theme.accent, lineWidth: 2)
                        .frame(width: r.width + 6, height: r.height + 6)
                        .offset(x: r.minX - 3, y: r.minY - 3)
                    if model.selection.count == 1 && model.isEditable {
                        Image(systemName: "arrow.down.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(theme.background)
                            .frame(width: 14, height: 14)
                            .background(RoundedRectangle(cornerRadius: 3).fill(theme.accent))
                            .offset(x: r.maxX - 10, y: r.maxY - 10)
                    }
                }
            }
            if model.isEditable {
                ForEach(Array(Set([model.selectedNode?.id, model.hovered].compactMap { $0 })), id: \.self) { id in
                    if let n = model.node(id) {
                        ForEach(CanvasSide.allCases, id: \.self) { side in
                            let p = CanvasGeometry.toScreen(v, CanvasGeometry.sidePoint(n.rect, side))
                            Circle()
                                .fill(theme.background)
                                .overlay(Circle().stroke(theme.accent, lineWidth: 1.5))
                                .frame(width: 2 * CanvasBoardModel.handleRadius, height: 2 * CanvasBoardModel.handleRadius)
                                .position(p)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var connectPreview: some View {
        if case let .connect(from, side, to)? = model.gesture, let n = model.node(from) {
            let a = CanvasGeometry.sidePoint(n.rect, side)
            let target = CanvasGeometry.hitNode(model.nodes.filter { $0.id != from }, to)
            let g = CanvasGeometry.curve(a, side, target.map { CanvasGeometry.sidePoint($0.rect, CanvasGeometry.nearestSide($0.rect, to)) } ?? to,
                                         target.map { CanvasGeometry.nearestSide($0.rect, to) })
            let vp = v
            let accent = theme.accent
            Canvas { ctx, _ in
                func s(_ p: CGPoint) -> CGPoint { CanvasGeometry.toScreen(vp, p) }
                var path = Path()
                path.move(to: s(g.from))
                path.addCurve(to: s(g.to), control1: s(g.c1), control2: s(g.c2))
                ctx.stroke(path, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Toolbar / banners

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.on.square.dashed")
                .foregroundStyle(theme.accent)
            Text(title.isEmpty ? L("canvas.title") : title)
                .font(.headline)
                .foregroundStyle(theme.text)
                .lineLimit(1)
            if let status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(theme.muted.opacity(0.18)))
            }
            if let p = model.pending {
                Text(p == "C-w" ? "⌃w" : p)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.toneText("accent"))
            }
            Spacer(minLength: 8)
            if model.hasSelection && model.isEditable { palette }
            HStack(spacing: 2) {
                iconButton("minus", help: L("canvas.zoom.out")) { model.zoom(by: 1 / CanvasGeometry.zoomStep) }
                Text("\(Int((v.zoom * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textDim)
                    .frame(width: 42)
                iconButton("plus", help: L("canvas.zoom.in")) { model.zoom(by: CanvasGeometry.zoomStep) }
                iconButton("arrow.up.left.and.arrow.down.right", help: L("canvas.zoom.fit")) { model.fitAll() }
            }
            if let onSource { ViewToggle(selection: L("canvas.title"), onSource: onSource) }
        }
        .padding(.horizontal, 14)
        .frame(height: CanvasBoardModel.toolbarHeight)
        .background(.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.separator).frame(height: 0.5) }
    }

    /// Embedded (split-pane) tools: everything the toolbar row offered
    /// except the title the pane header already shows.
    private var toolPill: some View {
        HStack(spacing: 8) {
            if let status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
            }
            if let p = model.pending {
                Text(p == "C-w" ? "⌃w" : p)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.toneText("accent"))
            }
            if model.hasSelection && model.isEditable { palette }
            HStack(spacing: 2) {
                iconButton("minus", help: L("canvas.zoom.out")) { model.zoom(by: 1 / CanvasGeometry.zoomStep) }
                Text("\(Int((v.zoom * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.textDim)
                    .frame(width: 42)
                iconButton("plus", help: L("canvas.zoom.in")) { model.zoom(by: CanvasGeometry.zoomStep) }
                iconButton("arrow.up.left.and.arrow.down.right", help: L("canvas.zoom.fit")) { model.fitAll() }
            }
            if let onSource { ViewToggle(selection: L("canvas.title"), onSource: onSource) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.background.opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
        .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: 8, y: 3)
        .padding(14)
    }

    private var palette: some View {
        HStack(spacing: 5) {
            ForEach(1...6, id: \.self) { n in
                Button { model.setColor(String(n)) } label: {
                    Circle().fill(StructuredStyle.preset(n)).frame(width: 13, height: 13)
                }
                .buttonStyle(.plain)
                .help("\(StructuredStyle.presetLabels[n - 1]) (c\(n))")
            }
            Button { model.setColor(nil) } label: {
                Image(systemName: "circle.slash").font(.system(size: 12)).foregroundStyle(theme.textDim)
            }
            .buttonStyle(.plain)
            .help(L("canvas.color.none_help"))
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(theme.muted.opacity(0.14)))
    }

    private func iconButton(_ name: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.textDim)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// "Abrir Source": at the error when the host can jump, else plain.
    private var openSourceAtError: (() -> Void)? {
        if let onSourceAt {
            let offset = model.invalidLocation?.offset ?? 0
            return { onSourceAt(offset) }
        }
        return onSource
    }

    /// No node yet: a calm, centred message and the way to start
    /// (SPEC-PARTE2 §6). Only the Editar button takes the pointer: a
    /// double-click anywhere else still reaches the canvas.
    private func emptyView(_ state: CanvasEmptyState) -> some View {
        VStack(spacing: 8) {
            Text(CanvasEmptyState.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.text.opacity(0.78))
                .allowsHitTesting(false)
            if let hint = state.hint {
                hint.reduce(Text("")) { line, run in
                    line + (run.1
                        ? Text(run.0).font(.system(.callout, design: .monospaced).weight(.semibold)).foregroundStyle(theme.text)
                        : Text(run.0).font(.callout).foregroundStyle(theme.textDim))
                }
                .multilineTextAlignment(.center)
                .allowsHitTesting(false)
            }
            if state == .readingWritable, let edit = model.onRequestEdit {
                Button(L("canvas.edit"), action: edit)
                    .controlSize(.small)
                    .padding(.top, 4)
                    .help(L("canvas.edit_help"))
            }
        }
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(CanvasEmptyState.title)
    }

    // MARK: - Files (drop, upload)

    private func drop(_ urls: [URL], at location: CGPoint) -> Bool {
        guard model.isEditable, model.upload != nil else { return false }
        let files = urls.filter { $0.isFileURL && CanvasBoardModel.droppable($0.lastPathComponent) }
        guard !files.isEmpty else {
            model.flash(L("canvas.drop.unsupported"))
            return false
        }
        let at = model.world(location)
        Task { await model.uploadAndAdd(Self.read(files), at: at) }
        return true
    }

    /// Bytes of picked / dropped files (25 MB is the server's cap; the
    /// upload says why when it refuses).
    nonisolated static func read(_ urls: [URL]) -> [(name: String, data: Data)] {
        urls.compactMap { u in
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            return (try? Data(contentsOf: u)).map { (u.lastPathComponent, $0) }
        }
    }

    /// L("canvas.upload.from_mac"): an open panel inside the app.
    private func chooseFiles() {
        #if canImport(AppKit)
        let at = model.picker?.at ?? model.centerWorld
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Enviar"
        panel.message = L("canvas.upload.message")
        guard panel.runModal() == .OK else { return }
        let files = panel.urls.filter { CanvasBoardModel.droppable($0.lastPathComponent) }
        guard !files.isEmpty else { return model.flash(L("canvas.drop.unsupported_short")) }
        Task { await model.uploadAndAdd(Self.read(files), at: at) }
        #endif
    }

    @ViewBuilder
    private var noticeView: some View {
        if model.uploading > 0 {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(model.uploading == 1 ? L("canvas.upload.sending") : L("canvas.upload.sending_n", model.uploading))
            }
            .font(.callout)
            .foregroundStyle(theme.text)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(theme.overlayBackground))
            .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
            .padding(.bottom, 16)
        } else if let n = model.notice {
            Text(n)
                .font(.callout)
                .foregroundStyle(theme.text)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(theme.overlayBackground))
                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                .padding(.bottom, 16)
        }
    }

    private var pickerView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: model.picker?.kind == .link ? "link" : model.picker?.kind == .image ? "photo" : "doc.text.magnifyingglass")
                    .foregroundStyle(theme.textDim)
                TextField(pickerPlaceholder, text: Binding(
                    get: { model.picker?.query ?? "" },
                    set: { q in model.picker?.query = q; model.picker?.cursor = 0 }
                ))
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .onKeyPress(phases: .down) { press in
                    guard let k = StructuredKey(press: press), ["Escape", "ArrowDown", "ArrowUp", "Enter"].contains(k.key) || (k.ctrl && (k.key == "n" || k.key == "p")) else { return .ignored }
                    return model.pickerKey(k) ? .handled : .ignored
                }
                .onAppear { fieldFocused = true }
            }
            .padding(10)
            Divider().overlay(theme.separator)
            if model.picker?.kind == .image, model.upload != nil {
                Button(action: chooseFiles) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.up").foregroundStyle(theme.accent)
                        Text(L("canvas.upload.from_mac")).foregroundStyle(theme.text)
                        Spacer()
                        Text(L("canvas.upload.goes_to")).font(.caption).foregroundStyle(theme.textDim)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("canvas.upload.help"))
                Divider().overlay(theme.separator)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let list = model.pickList
                    ForEach(Array(list.enumerated()), id: \.element.path) { i, n in
                        Button { model.pick(n) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: model.picker?.kind == .image ? "photo" : "doc.text").foregroundStyle(theme.textDim)
                                Text(n.title ?? (n.path as NSString).deletingPathExtension)
                                    .foregroundStyle(theme.text)
                                Spacer()
                                Text(n.path).font(.caption).foregroundStyle(theme.textDim).lineLimit(1)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(i == model.picker?.cursor ? theme.selectionRow : .clear)
                        }
                        .buttonStyle(.plain)
                    }
                    if list.isEmpty {
                        Text(pickerEmpty).font(.callout).foregroundStyle(theme.textDim).padding(10)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .frame(width: 420)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.border, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
    }

    private var pickerPlaceholder: String {
        switch model.picker?.kind {
        case .link?: return L("canvas.picker.link")
        case .image?: return L("canvas.picker.image")
        default: return L("canvas.picker.note")
        }
    }

    private var pickerEmpty: String {
        switch model.picker?.kind {
        case .link?: return L("canvas.picker.link_hint")
        case .image?: return L("canvas.picker.no_images")
        default: return L("canvas.picker.no_notes")
        }
    }

    // MARK: - Add bar + node bar

    /// Floating add bar (Texto, Nota…, Link, Grupo, Imagem): adds at the
    /// viewport centre.
    @ViewBuilder
    private var addBar: some View {
        if model.isEditable && model.picker == nil {
            HStack(spacing: 2) {
                addButton(L("canvas.add.text"), "text.alignleft", L("canvas.add.text_help")) { model.add(.text) }
                addButton(L("canvas.add.note"), "doc.text", L("canvas.add.note_help")) { model.add(.note) }
                addButton(L("canvas.add.link"), "link", L("canvas.add.link_help")) { model.add(.link) }
                addButton(L("canvas.add.group"), "square.dashed", L("canvas.add.group_help")) { model.add(.group) }
                addButton(L("canvas.add.image"), "photo", L("canvas.add.image_help")) { model.add(.image) }
                Divider().frame(height: 14)
                addButton(L("canvas.add.timeline"), "calendar.day.timeline.left", L("canvas.add.timeline_help")) {
                    model.layoutTimeline()
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.background.opacity(0.94)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
            .shadow(color: .black.opacity(theme.isDark ? 0.3 : 0.08), radius: 6, y: 2)
            .padding(.top, (embedded ? 0 : CanvasBoardModel.toolbarHeight) + (model.invalid != nil ? 56 : 10))
        }
    }

    private func addButton(_ title: String, _ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.text.opacity(0.85))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// The selected node's mini bar: cor, editar, abrir, excluir.
    @ViewBuilder
    private var nodeBar: some View {
        if model.isEditable, model.gesture == nil, model.editing == nil, model.picker == nil, let n = model.selectedNode {
            let r = CanvasGeometry.toScreen(v, n.rect)
            HStack(spacing: 2) {
                Menu {
                    ForEach(1...6, id: \.self) { i in
                        Button(StructuredStyle.presetLabels[i - 1]) { model.setColor(String(i)) }
                    }
                    Divider()
                    Button(L("canvas.color.none")) { model.setColor(nil) }
                } label: {
                    Circle()
                        .fill(StructuredStyle.color(Canvas.color(n.color)) ?? theme.muted.opacity(0.5))
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(theme.border, lineWidth: 0.5))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("canvas.color.help"))
                if n.type == .text || n.type == .group {
                    barButton("pencil", L("canvas.bar.edit")) { model.startEdit(n) }
                }
                if n.type == .link || (n.type == .file && !CanvasBoardModel.isImagePath(n.file) && !CanvasBoardModel.isMediaPath(n.file)) {
                    barButton("arrow.up.right.square", L("canvas.bar.open")) { model.open(n, split: Self.commandDown) }
                }
                barButton("trash", L("canvas.bar.delete"), tint: theme.error) { model.deleteSelection() }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(Capsule().fill(theme.background.opacity(0.96)))
            .overlay(Capsule().stroke(theme.border.opacity(0.7), lineWidth: 0.5))
            .shadow(color: .black.opacity(theme.isDark ? 0.3 : 0.1), radius: 5, y: 2)
            .fixedSize()
            .position(x: r.midX, y: max(16, r.minY - 20))
            .transition(.opacity)
        }
    }

    private func barButton(_ icon: String, _ help: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint ?? theme.textDim)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Gestures

    private var pointer: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                // The toolbar strip and the picker own their clicks.
                if !dragging && (g.startLocation.y < model.topInset || model.picker != nil) { return }
                if !dragging {
                    dragging = true
                    let panning = Self.spaceHeld || model.spaceDown
                    linkPress = !panning && model.editing == nil && links?.hovered != nil
                    model.pointerDown(at: g.startLocation, shift: Self.shiftDown, panning: panning)
                }
                // Moves and resizes snap to the grid; Alt frees them.
                model.pointerMove(to: g.location, snap: !Self.optionDown)
            }
            .onEnded { g in
                guard dragging else { return }
                dragging = false
                let click = linkPress && hypot(g.translation.width, g.translation.height) < 4
                linkPress = false
                model.pointerUp(velocity: CGVector(dx: g.velocity.width, dy: g.velocity.height), inertia: animates && policy.allowed)
                // A click on a link in a text node follows it.
                if click { links?.click() }
                focused = model.editing == nil && model.picker == nil
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { g in
                if pinchOrigin == nil { pinchOrigin = model.viewport }
                if let o = pinchOrigin { model.pinch(g.magnification, at: g.startLocation, origin: o) }
            }
            .onEnded { _ in pinchOrigin = nil }
    }

    static var shiftDown: Bool {
        #if canImport(AppKit)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }

    static var optionDown: Bool {
        #if canImport(AppKit)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    static var commandDown: Bool {
        #if canImport(AppKit)
        NSEvent.modifierFlags.contains(.command)
        #else
        false
        #endif
    }

    /// Space held right now (space+drag pans). A read-only key-state query.
    static var spaceHeld: Bool {
        #if canImport(AppKit)
        CGEventSource.keyState(.combinedSessionState, key: 49)
        #else
        false
        #endif
    }
}

/// One canvas node at world size (the parent scales it).
///
/// The node's box is a hard frame (#11, #19): content is laid out at its
/// natural height, offset by `scroll` and clipped to the box, with a soft
/// fade at the bottom while more is hidden (and at the top once
/// scrolled). The view reports the overflow so the wheel can scroll the
/// content of a selected node instead of panning.
struct CanvasNodeCard: View {
    let node: CanvasNode
    let preview: CanvasBoardModel.PreviewState?
    let editing: Binding<String>?
    var field: FocusState<Bool>.Binding
    var scroll: Double = 0
    var active = false
    var onOverflow: ((Double) -> Void)?
    let onCommit: () -> Void
    @Environment(\.theme) private var theme
    @State private var contentHeight: Double = 0

    private var tint: Color? { StructuredStyle.color(Canvas.color(node.color)) }
    /// File nodes keep their title strip pinned; the rest scrolls.
    static let fileHeader = 34.0
    private var header: Double { node.type == .file ? Self.fileHeader : 0 }
    private var viewport: Double { max(0, node.height - header) }
    private var overflow: Double { max(0, contentHeight - viewport) }

    var body: some View {
        switch node.type {
        case .group: group
        case .file where CanvasBoardModel.isImagePath(node.file): imageCard
        default: card
        }
    }

    /// An image file node (#2): the image itself, fitted to the node's
    /// box and clipped to it, loaded through the book's attachment source
    /// (disk for a local book, the files API with the token + ETag cache
    /// for a server book). Missing → a calm chip, never a broken icon.
    private var imageCard: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            shape.fill(surface)
            CanvasAttachmentImage(path: node.file)
                .frame(width: node.width, height: node.height)
            shape.stroke(tint ?? theme.border, lineWidth: tint == nil ? 1 : 2)
        }
        .frame(width: node.width, height: node.height)
        .clipShape(shape)
        .shadow(color: .black.opacity(theme.isDark ? 0.3 : 0.07), radius: 3, y: 1)
    }

    private var group: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill((tint ?? theme.muted).opacity(theme.isDark ? 0.10 : 0.08))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke((tint ?? theme.border).opacity(0.7), lineWidth: 1.5)
            Group {
                if let editing {
                    TextField(L("canvas.group.label"), text: editing)
                        .textFieldStyle(.plain)
                        .focused(field)
                        .onSubmit(onCommit)
                        .onKeyPress(.escape) { onCommit(); return .handled }
                        .frame(width: 220)
                } else if let label = node.label, !label.isEmpty {
                    Text(label)
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill((tint ?? theme.muted).opacity(0.22)))
            .padding(8)
        }
        .frame(width: node.width, height: node.height, alignment: .topLeading)
    }

    private var surface: Color { theme.overlayBackground }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let off = min(scroll, overflow)
        return ZStack(alignment: .topLeading) {
            shape.fill(surface)
            if let tint { shape.fill(tint.opacity(0.09)) }
            VStack(alignment: .leading, spacing: 0) {
                if node.type == .file { fileHeader }
                ZStack(alignment: .topLeading) {
                    content
                        .frame(width: node.width, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: Double.self) { $0.size.height } action: { h in
                            contentHeight = h
                            onOverflow?(max(0, h - viewport))
                        }
                        .offset(y: -off)
                        .frame(width: node.width, height: viewport, alignment: .topLeading)
                        .clipped()
                    if overflow > 0.5 && editing == nil {
                        VStack(spacing: 0) {
                            if off > 0.5 { fade(top: true) }
                            Spacer(minLength: 0)
                            if off < overflow - 0.5 { fade(top: false) }
                        }
                        .frame(height: viewport)
                        .allowsHitTesting(false)
                    }
                }
            }
            shape.stroke(tint ?? theme.border, lineWidth: tint == nil ? 1 : 2)
        }
        .frame(width: node.width, height: node.height, alignment: .topLeading)
        .clipShape(shape)
        .shadow(color: .black.opacity(theme.isDark ? 0.3 : 0.07), radius: 3, y: 1)
        .onChange(of: node.height) { _, _ in onOverflow?(overflow) }
    }

    static func mediaSymbol(_ p: String) -> String {
        switch (p as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "mp3", "m4a", "ogg", "wav": return "waveform"
        default: return "film"
        }
    }

    static func mediaLabel(_ p: String) -> String {
        switch (p as NSString).pathExtension.lowercased() {
        case "pdf": return "PDF"
        case "mp3", "m4a", "ogg", "wav": return L("canvas.media.audio")
        default: return L("canvas.media.video")
        }
    }

    private var fileHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: CanvasBoardModel.isMediaPath(node.file) ? Self.mediaSymbol(node.file) : "doc.text")
            Text((node.file as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "", options: [.anchored, .backwards, .caseInsensitive])
                + (node.subpath.map { " › " + ($0.hasPrefix("#") ? String($0.dropFirst()) : $0).replacingOccurrences(of: "#", with: " › ") } ?? ""))
                .lineLimit(1)
            Spacer()
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(theme.text)
        .padding(.horizontal, 12)
        .frame(width: node.width, height: min(Self.fileHeader, node.height), alignment: .leading)
        .background(theme.muted.opacity(0.12))
    }

    /// Soft edge where content is hidden: the card surface (and its tint)
    /// fading in over 28 units.
    private func fade(top: Bool) -> some View {
        let stops: [Color] = [surface.opacity(0), surface.opacity(0.92)]
        return LinearGradient(colors: top ? stops.reversed() : stops, startPoint: .top, endPoint: .bottom)
            .overlay(LinearGradient(colors: top ? [(tint ?? .clear).opacity(0.09), .clear] : [.clear, (tint ?? .clear).opacity(0.09)],
                                    startPoint: .top, endPoint: .bottom))
            .frame(height: min(28, node.height / 3))
    }

    /// A dated text node shows its date chips (SPEC-DATES §7.3).
    @ViewBuilder
    private var dateChips: some View {
        let d = CanvasBoardModel.nodeDates(node.text)
        if !d.isZero || !d.recurrence.isEmpty {
            HStack(spacing: 4) { DateChip.chips(d, today: KanbanCardMeta.today(), theme: theme) }
                .padding(6)
                .background(LinearGradient(colors: [surface.opacity(0), surface.opacity(0.95)], startPoint: .top, endPoint: .bottom))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch node.type {
        case .text:
            if let editing {
                TextField(L("canvas.text.placeholder"), text: editing, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused(field)
                    .onKeyPress(.escape) { onCommit(); return .handled }
                    .padding(12)
            } else {
                // Dates render inline as chips (no overlaid pill row).
                CompactProse(text: node.text, scale: 0.9)
                    .padding(12)
            }
        case .file:
            VStack(alignment: .leading, spacing: 0) {
                switch preview {
                case let .ok(md)?:
                    // Links here are written in the previewed note, not
                    // in the canvas: not followed from the canvas's path.
                    CompactProse(text: md, scale: 0.8).padding(12)
                        .environment(\.markdownTrackedLinkHover, nil)
                case .loading?:
                    ProgressView().controlSize(.small).padding(12)
                default:
                    if CanvasBoardModel.isMediaPath(node.file) {
                        AttachmentChip(name: (node.file as NSString).lastPathComponent, detail: Self.mediaLabel(node.file),
                                       symbol: Self.mediaSymbol(node.file))
                            .padding(12)
                    } else {
                        Text(node.file.isEmpty ? L("canvas.file.none") : L("canvas.file.not_found", node.file))
                            .font(.callout)
                            .foregroundStyle(theme.textDim)
                            .padding(12)
                    }
                }
            }
        case .link:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    LinkFaviconView(url: URL(string: node.url))
                    Text(URL(string: node.url)?.host ?? node.url)
                        .lineLimit(1)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.text)
                Text(node.url)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.toneText("accent"))
                    .lineLimit(3)
                    .truncationMode(.middle)
            }
            .padding(12)
        case .group:
            EmptyView()
        }
    }
}

#if canImport(AppKit)
/// Catches scroll-wheel / trackpad scroll events over the canvas (SwiftUI
/// has no wheel API on macOS): plain scroll pans, ⌘/⌃-scroll zooms at the
/// pointer. A local event monitor scoped to this view's frame.
struct ScrollWheelCatcher: NSViewRepresentable {
    /// An overlay floats over the canvas: scroll events are not its.
    var covered = false
    let onWheel: @MainActor (CanvasGeometry.Wheel, CGPoint) -> Void

    final class CatcherView: NSView {
        var onWheel: (@MainActor (CanvasGeometry.Wheel, CGPoint) -> Void)?
        var covered = false
        private var gate = CanvasWheelGate()
        nonisolated(unsafe) private var monitor: Any?

        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let p = self.convert(event.locationInWindow, from: nil)
                guard self.gate.accept(phase: .init(event.phase), momentum: .init(event.momentumPhase),
                                       inside: self.bounds.contains(p), covered: self.covered)
                else { return event }
                let mods = event.modifierFlags
                let wheel = CanvasGeometry.Wheel(
                    deltaX: -event.scrollingDeltaX, deltaY: -event.scrollingDeltaY,
                    deltaMode: event.hasPreciseScrollingDeltas ? 0 : 1,
                    ctrl: mods.contains(.control), meta: mods.contains(.command), shift: mods.contains(.shift))
                self.onWheel?(wheel, p)
                return nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onWheel = onWheel
        v.covered = covered
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) {
        v.onWheel = onWheel
        v.covered = covered
    }
}
#endif

/// Draws edges with a per-edge progress: all edges draw in when the canvas
/// opens; an edge added later draws on its own (soft spring).
struct EdgeDraw: View {
    let ids: [String]
    let draw: (inout GraphicsContext, (String) -> Double) -> Void
    @Environment(\.lumiMotionPolicy) private var motion
    @Environment(\.lumiMotionClock) private var clock
    @State private var known: Set<String> = []
    @State private var fresh: Set<String> = []
    @State private var all: Double = 0
    @State private var one: Double = 1

    var body: some View {
        let allP: Double = clock.map { motion.value(.soft, at: $0 - 0.08) } ?? (motion.allowed ? all : 1)
        let oneP: Double = clock == nil && motion.allowed ? one : 1
        EdgeDrawLayer(all: allP, one: oneP, fresh: fresh, draw: draw)
            .onAppear {
                known = Set(ids)
                guard clock == nil else { return }
                if let a = motion.animation(.soft) { withAnimation(a.delay(0.08)) { all = 1 } } else { all = 1 }
            }
            .onChange(of: ids) { _, now in
                let added = Set(now).subtracting(known)
                known = Set(now)
                guard !added.isEmpty, motion.allowed, clock == nil else { return }
                fresh = added
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { one = 0 }
                withAnimation(motion.animation(.soft)) { one = 1 }
            }
    }
}

private struct EdgeDrawLayer: View, Animatable {
    var all: Double
    var one: Double
    let fresh: Set<String>
    let draw: (inout GraphicsContext, (String) -> Double) -> Void

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(all, one) }
        set {
            all = newValue.first
            one = newValue.second
        }
    }

    var body: some View {
        let a = min(1, max(0, all)), o = min(1, max(0, one)), f = fresh
        Canvas { ctx, _ in
            draw(&ctx) { id in f.contains(id) ? min(a, o) : a }
        }
    }
}

/// "JSON inválido" banner (web `CanvasView.svelte` parity): where the
/// parse failed, "Abrir Source" (caret on the error) and "Restaurar
/// última versão válida" (one minimal ranged edit, undoable). The canvas
/// stays read-only on the last good parse meanwhile.
struct CanvasInvalidBanner: View {
    let model: CanvasBoardModel
    let onSource: (() -> Void)?
    @Environment(\.theme) private var theme

    static func headline(_ loc: CanvasErrorLocation?) -> String {
        guard let loc else { return L("canvas.invalid.json") }
        return L("canvas.invalid.json_at", loc.line, loc.column)
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headline(model.invalidLocation))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(theme.text)
                Text(L("canvas.invalid.showing_last"))
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
                if model.twoDocuments != nil {
                    Text(L("canvas.invalid.two_documents"))
                        .font(.caption)
                        .foregroundStyle(theme.textDim)
                } else if let detail = model.invalidLocation?.message ?? model.invalid?.replacingOccurrences(of: "Invalid JSON: ", with: "") {
                    Text(detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textDim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let onSource {
                Button(model.invalidLocation.map { L("canvas.invalid.open_source_line", $0.line) } ?? L("canvas.invalid.open_source"), action: onSource)
                    .buttonStyle(.borderless)
                    .help(L("canvas.invalid.open_source_help"))
            }
            if model.canKeepNewerDocument {
                Button(L("canvas.invalid.keep_newer")) { model.keepNewerDocument() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(L("canvas.invalid.undo_help"))
            }
            if model.canRestoreLastValid {
                Button(L("canvas.invalid.restore")) { model.restoreLastValid() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(theme.warning)
                    .help(L("canvas.invalid.undo_help"))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(theme.warning.opacity(0.12))
        .overlay(alignment: .bottom) { Rectangle().fill(theme.warning.opacity(0.4)).frame(height: 0.5) }
    }
}

/// An image file node's picture: the book's attachment (see
/// `CanvasNodeCard.imageCard`), fitted, or a calm chip.
struct CanvasAttachmentImage: View {
    let path: String

    var body: some View {
        if let url = URL(string: path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path),
           AttachmentCenter.shared.source != nil {
            AttachmentGate(url: url, alt: path, image: true) { _, img in
                if let img {
                    Image(platformImage: img).resizable().scaledToFit()
                } else {
                    AttachmentChip(name: NoteTree.baseName(path), detail: L("canvas.image.unreadable")).padding(12)
                }
            }
            // Canvas file paths are book paths (Obsidian): no note folder.
            .environment(\.markdownEmbedHost, nil)
        } else {
            AttachmentChip(name: NoteTree.baseName(path), detail: L("canvas.image.no_access")).padding(12)
        }
    }
}
