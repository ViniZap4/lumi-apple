import SwiftUI
import LumiKit

// The projects v2 screen (SPEC-PROJECTS-V2 §6, SPEC-NAVEGACAO-PROJETOS
// §1): one bar of six views, the filter line, the body (the view; it
// always shows a cursor), the quick capture line and pickers. The views only draw `P2ViewModel`: keys reach
// the model through the shell's KeyRouter (`handleKey`), never through
// `.onKeyPress` here, so a key is never handled twice (the Kanban
// double-handling fix, 7eb6b4a). Only the two text fields (filter bar,
// capture line) take typing, and only while the model is in that mode.

public struct P2ProjectView: View {
    @Bindable var model: P2ViewModel
    /// Give the keyboard back to the shell once a text field is done.
    var resign: (() -> Void)?
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @Namespace private var tabs
    @State private var narrow = false

    public init(model: P2ViewModel, resign: (() -> Void)? = nil, narrow: Bool = false) {
        self.model = model
        self.resign = resign
        _narrow = State(initialValue: narrow)
    }

    public var body: some View {
        let ramp = theme.ramp
        VStack(spacing: 0) {
            bar
            filterBar
            Rectangle().fill(ramp.hairlineSoft).frame(height: 1)
            ZStack {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .id(model.view)
                    .transition(motion.transition(.opacity.combined(with: .offset(y: 4))))
            }
            .clipped()
            // a key the body refuses: one damped shake (§3.1; none under Reduce Motion)
            .lumiShake(trigger: model.refusal.body)
            .animation(motion.animation(.snappy), value: model.view)
            captureLine
            legend
        }
        .background(theme.background)
        .overlay { pickerOverlay }
        .overlay { viewPickerOverlay }
        .overlay { groupPickerOverlay }
        .overlay { P2PanelOverlay(model: model) }
        .animation(motion.animation(.snappy), value: model.picker != nil)
        .animation(motion.animation(.snappy), value: model.viewPicker != nil)
        .animation(motion.animation(.snappy), value: model.groupPicker != nil)
        .onChange(of: model.mode) { _, m in if m == .normal { resign?() } }
    }

    // MARK: the view bar (§1: never focusable; every control has a key and an `f` label)

    private var bar: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp3) {
            Image(systemName: model.isOverview ? "square.grid.2x2" : "square.stack.3d.up")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(theme.accent)
            Text(model.title).font(.system(size: LumiType.md, weight: .semibold)).foregroundStyle(ramp.ink1).lineLimit(1)
                .layoutPriority(-1)
            // narrow (< 640 pt): one menu chip "▾ Quadro" opens the view
            // picker; the keys do not change (§2)
            if narrow {
                menuChip
            } else {
                HStack(spacing: LumiSpace.sp3) {
                    ForEach(P2ViewID.allCases, id: \.self) { viewTab($0) }
                }
                .padding(.leading, LumiSpace.sp2)
            }
            Spacer(minLength: 0)
            Text(L("projects2.open_count", model.openCount)).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).lineLimit(1)
            Button { model.beginCapture(child: false) } label: {
                Text(L("projects2.bar.new")).font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(theme.accent)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("a")
            .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).new", action: { [model] in model.beginCapture(child: false) })
        }
        .padding(.horizontal, LumiSpace.sp4)
        .frame(height: 38)
        .onGeometryChange(for: Bool.self) { $0.size.width < P2ProjectView.narrowWidth } action: { narrow = $0 }
    }

    /// The pane width under which the six labels fold into one chip (§2).
    static let narrowWidth: CGFloat = 640

    private var menuChip: some View {
        let ramp = theme.ramp
        return Button { model.openViews() } label: {
            HStack(spacing: 4) {
                Text("▾").font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink3)
                Text(label(model.view)).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(ramp.surface2))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("v")
        .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).views", action: { [model] in model.openViews() })
        .accessibilityLabel(L("projects2.views.title"))
        .accessibilityValue(label(model.view))
    }

    private func viewTab(_ v: P2ViewID) -> some View {
        let ramp = theme.ramp
        let on = model.view == v
        return Button { model.setView(v) } label: {
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    Text("\(v.digit)").font(.system(size: LumiType.xxs, weight: .medium, design: .monospaced)).foregroundStyle(ramp.ink3)
                    Text(label(v)).font(.system(size: LumiType.xs, weight: on ? .semibold : .regular)).foregroundStyle(on ? ramp.ink1 : ramp.ink2)
                }
                ZStack {
                    Capsule().fill(.clear).frame(height: 2)
                    if on { Capsule().fill(theme.accent).frame(height: 2).matchedGeometryEffect(id: "p2tab", in: tabs) }
                }
            }
            .fixedSize()
        }
        .buttonStyle(.plain)
        // the bar is not a stop: outside the key-view loop (§3.1)
        .focusable(false)
        .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).view.\(v.rawValue)", action: { [model] in model.setView(v) })
        .accessibilityLabel(label(v))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func label(_ v: P2ViewID) -> String { L("projects2.view." + v.rawValue) }

    // MARK: filter bar

    private var filterBar: some View {
        let ramp = theme.ramp
        return HStack(spacing: LumiSpace.sp2) {
            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 10, weight: .medium)).foregroundStyle(ramp.ink3)
            if model.mode == .filter {
                P2Field(text: $model.draft, prompt: L("projects2.filter.prompt"), onSubmit: { model.commitFilter() }, onCancel: { model.cancelFilter() })
            } else if model.view == .reports {
                Text(L("projects2.filter.reports")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            } else if model.query.isEmpty {
                Text(L("projects2.filter.hint")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            } else {
                Text(model.query).font(.system(size: LumiType.xs, design: .monospaced)).foregroundStyle(ramp.ink1).lineLimit(1)
                Button { model.clearFilter() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(ramp.ink3)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(L("projects2.filter.clear"))
                .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).filter.clear", action: { [model] in model.clearFilter() })
            }
            Spacer(minLength: 0)
            if model.group != .none, model.view == .list {
                Text(L("projects2.group_by", L("projects2.group." + model.group.rawValue)))
                    .font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
            }
            if model.selecting {
                Text(L("projects2.selected", model.selected.count)).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(theme.accent)
            }
        }
        .padding(.horizontal, LumiSpace.sp4)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { if model.mode != .filter { model.beginFilter() } }
        .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).filter", action: { [model] in
            if model.mode != .filter { model.beginFilter() }
        })
    }

    // MARK: content

    @ViewBuilder
    private var content: some View {
        if model.loading && model.book == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let e = model.loadError, model.book == nil {
            P2Empty(icon: "exclamationmark.triangle", text: e)
        } else {
            switch model.view {
            case .board:
                // LUMI-250: on the Quadro an open panel insets the board's
                // viewport instead of covering it (SPEC-QUADRO-VIVO §11).
                GeometryReader { g in
                    P2FlowBoard(model: model, panelInset: boardInset(g.size.width))
                }
            // §4: the panel makes room in every issue view (Lista, Árvore too)
            case .tree: GeometryReader { g in P2Lines(model: model, tree: true, panelInset: listInset(g.size.width)) }
            case .list: GeometryReader { g in P2Lines(model: model, tree: false, panelInset: listInset(g.size.width)) }
            case .reports: P2Reports(model: model)
            // N4: the timeline; the panel makes room here too (§4)
            case .roadmap: GeometryReader { g in P2RoadmapView(model: model, panelInset: listInset(g.size.width)) }
            // not built yet (N3): a calm body in place, never a toast (§2)
            case .cycle: P2Soon(text: L("projects2.soon", label(model.view)))
            }
        }
    }

    private func boardInset(_ width: CGFloat) -> CGFloat {
        CGFloat(PanelLayout.bodyInset(paneWidth: Double(width), open: model.panelOpen && !model.panelZoomed,
                                      margin: Double(48 - LumiSpace.sp4)))
    }

    private func listInset(_ width: CGFloat) -> CGFloat {
        CGFloat(PanelLayout.bodyInset(paneWidth: Double(width), open: model.panelOpen && !model.panelZoomed))
    }

    // MARK: capture + legend

    @ViewBuilder
    private var captureLine: some View {
        if case let .capture(child) = model.mode {
            let ramp = theme.ramp
            let c = model.capturePreview
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: LumiSpace.sp2) {
                    Image(systemName: child ? "arrow.turn.down.right" : "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.accent)
                    P2Field(text: $model.capture, prompt: L("projects2.capture.prompt"), onSubmit: { model.submitCapture() }, onCancel: { model.cancelCapture() })
                }
                if !model.capture.isEmpty {
                    HStack(spacing: 6) {
                        if !c.type.isEmpty { P2Chip(text: c.type, tint: theme.accent) }
                        ForEach(c.projects, id: \.self) { P2Chip(text: $0, tint: ramp.ink2) }
                        if !c.priority.isEmpty { P2Chip(text: c.priority, tint: theme.warning) }
                        if !c.assignee.isEmpty { P2Chip(text: "@" + c.assignee, tint: ramp.ink2) }
                        ForEach(c.labels, id: \.self) { P2Chip(text: "#" + $0, tint: ramp.ink3) }
                        if let e = c.est { P2Chip(text: "~" + P2Fmt.num(e), tint: ramp.ink3) }
                        if !c.parent.isEmpty { P2Chip(text: ">" + c.parent, tint: ramp.ink3) }
                        ForEach(c.warnings, id: \.self) { P2Chip(text: $0, tint: theme.warning) }
                        Text(c.title).font(.system(size: LumiType.xs, weight: .medium)).foregroundStyle(ramp.ink1).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, LumiSpace.sp4).padding(.vertical, LumiSpace.sp2)
            .background(ramp.surface1)
            .overlay(alignment: .top) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
            .lumiEnter(MotionFrom(y: 6, opacity: 0), spring: .snappy)
        }
    }

    private var legend: some View {
        let ramp = theme.ramp
        return Group {
            if case let .confirmFlow(path, to) = model.mode {
                HStack(spacing: LumiSpace.sp3) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.warning)
                    Text(L("projects2.flow.confirm", model.statusLabel(model.row(path)?.status ?? ""), model.statusLabel(to)))
                        .font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink1)
                    Text(L("projects2.confirm.hint")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, LumiSpace.sp4).frame(height: 24)
                .background(theme.warning.opacity(0.12))
            } else if case let .confirmCancel(path) = model.mode {
                HStack(spacing: LumiSpace.sp3) {
                    Image(systemName: "xmark.circle").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.warning)
                    Text(L("projects2.confirm.cancel", model.row(path)?.key ?? "")).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink1)
                    Text(L("projects2.confirm.hint")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, LumiSpace.sp4).frame(height: 24)
                .background(theme.warning.opacity(0.12))
            } else {
                HStack(spacing: LumiSpace.sp3) {
                    // the margin notice of a refused key or an edge (1.2 s)
                    if let n = model.notice {
                        Text(n).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(theme.toneIcon("warning"))
                    } else if !model.pendingChord.isEmpty {
                        Text(model.pendingChord).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(theme.accent)
                    }
                    ForEach(Array(legendKeys.enumerated()), id: \.offset) { _, k in
                        HStack(spacing: 4) {
                            Text(k.0).font(.system(size: LumiType.xxs, weight: .semibold, design: .monospaced)).foregroundStyle(ramp.ink2)
                            Text(k.1).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .padding(.horizontal, LumiSpace.sp4).frame(height: 24)
                .background(ramp.surface1.opacity(0.6))
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
    }

    private var legendKeys: [(String, String)] {
        if model.conversation.composing {
            return [("⌘⏎", L("projects2.legend.send")), ("Esc", L("projects2.legend.leave_composer"))]
        }
        if model.panelOpen, model.panelFocused, model.conversation.isOpen {
            return [("j/k", L("projects2.legend.move")), ("⏎", L("projects2.legend.expand")), ("r", L("projects2.legend.reply")),
                    ("x", L("projects2.legend.resolve")), ("C", L("projects2.legend.comment")), ("Esc", L("projects2.legend.panel_close"))]
        }
        if model.mode == .bodyEdit {
            return [("⌘⏎", L("projects2.legend.save")), ("Esc", L("projects2.legend.cancel"))]
        }
        if model.panelOpen, model.panelFocused {
            let kind = model.panelRowKind
            if kind == "task" {
                return [("j/k", L("projects2.legend.move")), ("x", L("projects2.legend.task_cycle")), ("X", L("projects2.legend.task_cancel")),
                        ("C", L("projects2.legend.comment")), ("Tab", L("projects2.legend.panel_focus")), ("Esc", L("projects2.legend.panel_close"))]
            }
            if kind == "comment" {
                return [("j/k", L("projects2.legend.move")), ("⏎", L("projects2.legend.expand")), ("C", L("projects2.legend.comment")), ("Esc", L("projects2.legend.panel_close"))]
            }
            return [("j/k", L("projects2.legend.move")), ("␣vp", L("projects2.legend.panel_fields")), ("␣vc", L("note.sheet.title")),
                    ("e", L("projects2.legend.edit_here")), ("^w z", L("projects2.legend.zoom")),
                    ("^d/^u", L("projects2.legend.panel_scroll")), ("f", L("projects2.legend.panel_hints")),
                    ("Tab", L("projects2.legend.panel_focus")), ("Esc", L("projects2.legend.panel_close")), ("?", L("projects2.legend.help"))]
        }
        // the view's five most used keys plus `? teclas` (§1)
        let tail = [("?", L("projects2.legend.keys"))]
        switch model.view {
        case .board:
            return [("h l", L("projects2.legend.column")), ("x", L("projects2.legend.advance")), ("Tab", L("projects2.legend.panel")),
                    ("a", L("projects2.legend.new")), ("/", L("projects2.legend.filter"))] + tail
        case .list:
            return [("j k", L("projects2.legend.move")), ("h l", L("projects2.legend.fold")), ("Tab", L("projects2.legend.panel")),
                    ("a", L("projects2.legend.new")), ("/", L("projects2.legend.filter"))] + tail
        case .tree:
            return [("j k", L("projects2.legend.move")), ("h l", L("projects2.legend.fold")), ("Tab", L("projects2.legend.panel")),
                    ("a", L("projects2.legend.new")), ("/", L("projects2.legend.filter"))] + tail
        case .roadmap:
            return [("h l", L("projects2.legend.time")), ("j k", L("projects2.legend.bar")), ("Tab", L("projects2.legend.panel")),
                    ("+ -", L("projects2.legend.road_zoom")), ("/", L("projects2.legend.filter"))] + tail
        case .cycle, .reports:
            return [("1–6", L("projects2.legend.views")), ("v", L("projects2.legend.views"))] + tail
        }
    }

    // MARK: picker

    @ViewBuilder
    private var pickerOverlay: some View {
        if let p = model.picker {
            ZStack {
                Color.black.opacity(theme.isDark ? 0.3 : 0.1).onTapGesture { model.cancelPicker() }
                P2PickerCard(model: model, picker: p)
                    .lumiEnter(.overlay(from: .top), spring: .bouncy)
            }
            .transition(motion.transition(.opacity))
        }
    }
}

// MARK: - the view picker (`v`, §2)

extension P2ProjectView {
    @ViewBuilder
    var viewPickerOverlay: some View {
        if let p = model.viewPicker {
            ZStack {
                Color.black.opacity(theme.isDark ? 0.3 : 0.1).onTapGesture { model.closeViewPicker() }
                P2ViewPickerCard(model: model, picker: p)
                    .lumiEnter(.overlay(from: .top), spring: .bouncy)
            }
            .transition(motion.transition(.opacity))
        }
    }
}

extension P2ProjectView {
    @ViewBuilder
    var groupPickerOverlay: some View {
        if let p = model.groupPicker {
            ZStack {
                Color.black.opacity(theme.isDark ? 0.3 : 0.1).onTapGesture { model.closeGroupPicker() }
                P2GroupPickerCard(model: model, picker: p)
                    .lumiEnter(.overlay(from: .top), spring: .bouncy)
            }
            .transition(motion.transition(.opacity))
        }
    }
}

/// The grouping picker (`s g`, §7): six rows, the current one checked.
struct P2GroupPickerCard: View {
    let model: P2ViewModel
    let picker: P2GroupPicker
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let rows = picker.rows
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(L("projects2.groupby.title")).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink3)
                Spacer()
                if picker.typing || !picker.query.isEmpty {
                    Text("/" + picker.query).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 4)
            ForEach(Array(rows.enumerated()), id: \.offset) { i, g in
                HStack(spacing: 8) {
                    Text(P2GroupPicker.label(g))
                        .font(.system(size: LumiType.sm, weight: i == picker.cursor ? .semibold : .regular)).foregroundStyle(ramp.ink1)
                    Spacer()
                    if g == model.group {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(theme.accent)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(i == picker.cursor ? ramp.surface3 : .clear))
                .contentShape(Rectangle())
                .onTapGesture { model.pickGroup(g) }
                .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).group.pick.\(i)", action: { [model] in model.pickGroup(g) })
            }
        }
        .padding(10)
        .frame(width: 240)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
        .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 20, y: 6)
    }
}

struct P2ViewPickerCard: View {
    let model: P2ViewModel
    let picker: P2ViewPicker
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let rows = picker.rows
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(L("projects2.views.title")).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink3)
                Spacer()
                if picker.typing || !picker.query.isEmpty {
                    Text("/" + picker.query).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 4)
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                HStack(spacing: 8) {
                    if case let .view(v) = row { P2Kbd("\(v.digit)") } else { P2Kbd(" ").opacity(0) }
                    Text(P2ViewPicker.label(row))
                        .font(.system(size: LumiType.sm, weight: i == picker.cursor ? .semibold : .regular)).foregroundStyle(ramp.ink1)
                    Spacer()
                    if case let .view(v) = row, v == model.view {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(theme.accent)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(i == picker.cursor ? ramp.surface3 : .clear))
                .contentShape(Rectangle())
                .onTapGesture { model.pickView(row) }
                .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).pick.\(i)", action: { [model] in model.pickView(row) })
            }
        }
        .padding(10)
        .frame(width: 280)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
        .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 20, y: 6)
    }
}

// MARK: - pieces

/// A view not built yet (§2): one calm line, centred, `ink3`.
struct P2Soon: View {
    let text: String
    @Environment(\.theme) private var theme
    var body: some View {
        Text(text).font(.system(size: LumiType.sm)).foregroundStyle(theme.ramp.ink3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum P2Fmt {
    static func num(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(d) }
}

/// A one-line text field that owns the keys while it is on screen.
struct P2Field: View {
    @Binding var text: String
    let prompt: String
    var onSubmit: () -> Void
    var onCancel: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(theme.ramp.ink3))
            .textFieldStyle(.plain)
            .font(.system(size: LumiType.xs, design: .monospaced))
            .foregroundStyle(theme.ramp.ink1)
            .focused($focused)
            .onSubmit(onSubmit)
            .onExitCommand(perform: onCancel)
            .onAppear { focused = true }
    }
}

struct P2Chip: View {
    let text: String
    var tint: Color
    var body: some View {
        Text(text)
            .font(.system(size: LumiType.xxs, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.13)))
            .lineLimit(1)
    }
}

struct P2Empty: View {
    let icon: String
    let text: String
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: LumiSpace.sp2) {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(theme.ramp.ink3)
            Text(text).font(.system(size: LumiType.sm)).foregroundStyle(theme.ramp.ink3).multilineTextAlignment(.center)
        }
        .padding(LumiSpace.sp5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The glyph of a status category.
func p2StatusSymbol(_ category: String) -> String {
    switch category {
    case P2Category.backlog: return "circle.dashed"
    case P2Category.todo: return "circle"
    case P2Category.active: return "circle.lefthalf.filled"
    case P2Category.done: return "checkmark.circle.fill"
    default: return "xmark.circle"
    }
}

func p2StatusColor(_ category: String, _ theme: ThemeTokens) -> Color {
    switch category {
    case P2Category.active: return theme.accent
    case P2Category.done: return theme.primary
    case P2Category.canceled: return theme.ramp.ink3
    case P2Category.backlog: return theme.ramp.ink3
    default: return theme.ramp.ink2
    }
}

func p2PriorityColor(_ p: String, _ theme: ThemeTokens) -> Color {
    switch p {
    case "p0": return theme.error
    case "p1": return theme.warning
    case "p2": return theme.info
    default: return theme.ramp.ink3
    }
}

// MARK: - Lista and Árvore

struct P2Lines: View {
    @Bindable var model: P2ViewModel
    let tree: Bool
    /// Width the open panel takes on its docked side (§4): the rows inset
    /// by it instead of hiding under the panel.
    var panelInset: CGFloat = 0
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        if model.lines.isEmpty {
            P2Empty(icon: "tray", text: model.query.isEmpty ? L("projects2.empty") : L("projects2.empty_filtered"))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.lines) { line in
                            switch line.kind {
                            case let .header(title, count): header(line, title, count)
                            default: P2LineRow(model: model, line: line, tree: tree)
                            }
                        }
                    }
                    .padding(.vertical, LumiSpace.sp2)
                }
                .padding(model.panelDock == .left ? .leading : .trailing, panelInset)
                // the rows make room on the glide spring (in place under Reduce Motion)
                .animation(motion.animation(.glide), value: panelInset)
                .onChange(of: model.cursorPath) { _, p in
                    guard let p, let id = model.lines.first(where: { $0.id == p || ($0.row?.path == p && $0.selectable) })?.id else { return }
                    withAnimation(motion.animation(.snappy)) { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func header(_ line: P2Line, _ title: String, _ count: Int) -> some View {
        let ramp = theme.ramp
        let id = String(line.id.dropFirst(2))
        // a folded group's header is a cursor stop (`h` folds, `l` opens, §7)
        let on = model.cursorPath == line.id
        return Button { model.toggleGroup(id) } label: {
            HStack(spacing: 6) {
                Image(systemName: line.folded ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(ramp.ink3)
                Text(title.uppercased()).font(.system(size: LumiType.xxs, weight: .semibold)).tracking(LumiType.trackingCaps * LumiType.xxs).foregroundStyle(ramp.ink3)
                Text("\(count)").font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3.opacity(0.7))
                Spacer()
            }
            .padding(.horizontal, LumiSpace.sp4).padding(.top, LumiSpace.sp3).padding(.bottom, 3)
            .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(on ? ramp.surface3 : .clear).padding(.horizontal, LumiSpace.sp2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .id(line.id)
        .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).group.\(id)", action: { [model] in model.toggleGroup(id) })
    }
}

struct P2LineRow: View {
    @Bindable var model: P2ViewModel
    let line: P2Line
    let tree: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        if let r = line.row {
            let ramp = theme.ramp
            let on = model.cursorPath == r.path && line.selectable
            let picked = model.selected.contains(r.path)
            let dim = line.kind == .ghost || r.broken
            HStack(spacing: LumiSpace.sp2) {
                if tree {
                    Color.clear.frame(width: CGFloat(line.depth) * 18, height: 1)
                    Image(systemName: r.hasChildren ? (line.folded ? "chevron.right" : "chevron.down") : "circle.fill")
                        .font(.system(size: r.hasChildren ? 8 : 3, weight: .bold)).foregroundStyle(ramp.ink3).frame(width: 10)
                }
                Image(systemName: p2StatusSymbol(r.category)).font(.system(size: 12))
                    .foregroundStyle(p2StatusColor(r.category, theme)).frame(width: 16)
                P2TypeIcon(type: r.type, registry: model.registry, size: 11).frame(width: 14)
                Text(r.key.isEmpty ? "—" : r.key).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3)
                    .frame(minWidth: 52, alignment: .leading)
                Text(r.title).font(.system(size: LumiType.sm, weight: r.type == "epic" ? .semibold : .regular))
                    .foregroundStyle(dim ? ramp.ink3 : ramp.ink1).lineLimit(1)
                    .strikethrough(r.category == P2Category.canceled, color: ramp.ink3)
                if r.incomplete { Circle().fill(theme.warning).frame(width: 5, height: 5).help(L("projects2.incomplete")) }
                if r.brokenParent { P2Chip(text: L("projects2.broken_parent"), tint: theme.warning) }
                if r.duplicateKey { P2Chip(text: L("projects2.duplicate_key"), tint: theme.error) }
                if line.shared { Text("⧉").font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
                Spacer(minLength: LumiSpace.sp2)
                if tree, let ru = r.rollup {
                    HStack(spacing: 6) {
                        Text("\(ru.done)/\(ru.leaves)").font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3)
                        P2Meter(value: Double(ru.percent) / 100).frame(width: 44)
                    }
                }
                if !tree || r.projects.count > 0 { chips(r) }
                if !r.priority.isEmpty { Text(r.priority).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(p2PriorityColor(r.priority, theme)) }
                if let e = r.est { Text(P2Fmt.num(e)).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3) }
            }
            .padding(.horizontal, LumiSpace.sp4)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: LumiRadius.sm, style: .continuous)
                .fill(picked ? theme.accent.opacity(0.14) : on ? ramp.surface3 : model.flashPath == r.path ? theme.accent.opacity(0.1) : .clear)
                .padding(.horizontal, LumiSpace.sp2))
            .overlay(alignment: .leading) { if on { Capsule().fill(theme.accent).frame(width: 2, height: 14).padding(.leading, LumiSpace.sp2) } }
            .contentShape(Rectangle())
            .onTapGesture { model.click(r.path) }
            .onTapGesture(count: 2) { model.click(r.path); model.handleKey("<CR>") }
            .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).\(line.id)", action: { [model] in
                model.click(r.path)
                model.handleKey("<CR>")
            })
            .opacity(line.kind == .ghost ? 0.6 : 1)
            .id(line.id)
        }
    }

    @ViewBuilder
    private func chips(_ r: P2Row) -> some View {
        let ramp = theme.ramp
        HStack(spacing: 4) {
            if r.type != "task" && !r.type.isEmpty { Text(r.type).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
            ForEach(r.projects.prefix(3), id: \.self) { p in
                P2Chip(text: model.projectTitle(p), tint: ramp.ink2)
            }
            if r.projects.count > 3 { Text("+\(r.projects.count - 3)").font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3) }
        }
    }
}

struct P2Meter: View {
    let value: Double
    @Environment(\.theme) private var theme
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.ramp.hairline)
                Capsule().fill(theme.primary).frame(width: max(value > 0 ? 3 : 0, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 3)
    }
}

// MARK: - Quadro

struct P2Board: View {
    @Bindable var model: P2ViewModel
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: LumiSpace.sp3) {
                    ForEach(Array(model.columns.enumerated()), id: \.element.id) { i, col in
                        column(i, col).id("col-" + col.id)
                    }
                }
                .padding(LumiSpace.sp4)
            }
            .onChange(of: model.cursorPath) { _, _ in scrollToFocus(proxy) }
            .onChange(of: model.boardCol) { _, _ in scrollToFocus(proxy) }
        }
    }

    /// Horizontal: the focused column; vertical: the focused card in that
    /// column's own scroller. Minimal scroll (no anchor); Reduce Motion
    /// jumps without animation.
    private func scrollToFocus(_ proxy: ScrollViewProxy) {
        guard let t = model.boardScrollTarget else { return }
        withAnimation(motion.animation(.snappy)) { proxy.scrollTo("col-" + t.column) }
    }

    @ViewBuilder
    private func column(_ i: Int, _ col: P2Column) -> some View {
        let ramp = theme.ramp
        let focused = model.boardCol == i
        if col.collapsed {
            Button { model.toggleBacklogColumn() } label: {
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
        } else {
            VStack(alignment: .leading, spacing: LumiSpace.sp2) {
                HStack(spacing: 6) {
                    Image(systemName: p2StatusSymbol(col.category)).font(.system(size: 11)).foregroundStyle(p2StatusColor(col.category, theme))
                    Text(col.label).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                    Text("\(col.rows.count)").font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                    Spacer()
                    if col.collapsible {
                        Image(systemName: "chevron.left.to.line").font(.system(size: 10, weight: .semibold)).foregroundStyle(ramp.ink3)
                    }
                }
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
                // The open backlog folds back from its header (web parity).
                .onTapGesture { if col.collapsible { model.toggleBacklogColumn() } }
                .help(col.collapsible ? L("projects2.board.collapse_backlog") : "")
                .accessibilityAddTraits(col.collapsible ? .isButton : [])
                P2ColumnScroller(model: model, rows: col.rows, focusedHere: focused, motion: motion) { card($0) }
            }
            .padding(LumiSpace.sp2)
            .frame(width: 264)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1.opacity(focused ? 1 : 0.6)))
            .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).strokeBorder(focused ? theme.accent.opacity(0.35) : ramp.hairlineSoft, lineWidth: 1))
        }
    }

    private func card(_ r: P2Row) -> some View {
        let ramp = theme.ramp
        let on = model.cursorPath == r.path
        let picked = model.selected.contains(r.path)
        return VStack(alignment: .leading, spacing: 5) {
            Text(r.title).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink1).lineLimit(3).multilineTextAlignment(.leading)
            HStack(spacing: 5) {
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
        }
        .padding(LumiSpace.sp2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).fill(picked ? theme.accent.opacity(0.14) : ramp.surface3.opacity(on ? 1 : 0.5)))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous).strokeBorder(on ? theme.accent : ramp.hairlineSoft, lineWidth: on ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { model.click(r.path) }
        .onTapGesture(count: 2) { model.click(r.path); model.handleKey("<CR>") }
        .lumiHintTarget("p2.\(ObjectIdentifier(model).hashValue).card.\(r.path)", action: { [model] in
            model.click(r.path)
            model.handleKey("<CR>")
        })
    }
}

/// One Quadro column: its own vertical scroller. Card frames are measured
/// in the scroller's space and the offset moves by the minimum (plus a
/// small margin) when the focused card is outside the visible rect.
struct P2ColumnScroller<Card: View>: View {
    @Bindable var model: P2ViewModel
    let rows: [P2Row]
    let focusedHere: Bool
    let motion: LumiMotion
    @ViewBuilder let card: (P2Row) -> Card
    @State private var position = ScrollPosition()
    @State private var frames: [String: CGRect] = [:]   // in content space
    @State private var offset: CGFloat = 0
    @State private var viewport: CGFloat = 0
    private static var margin: CGFloat { 12 }

    var body: some View {
        ScrollView {
            VStack(spacing: LumiSpace.sp2) {
                ForEach(rows) { r in
                    card(r)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("p2col")) } action: { frames[r.path] = $0; if r.path == model.cursorPath { reveal() } }
                }
            }
            .coordinateSpace(name: "p2col")
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, o in offset = o.y }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0; reveal() }
        .onChange(of: model.cursorPath) { _, _ in reveal() }
        .onChange(of: model.boardCol) { _, _ in reveal() }
    }

    private func reveal() {
        guard let p = model.cursorPath, let f = frames[p], viewport > 0 else { return }
        let top = f.minY - Self.margin, bottom = f.maxY + Self.margin
        let target: CGFloat
        if top < offset { target = max(0, top) }
        else if bottom > offset + viewport { target = bottom - viewport }
        else { return }
        if abs(target - offset) < 0.5 { return }
        offset = target
        withAnimation(motion.animation(.snappy)) { position.scrollTo(y: target) }
    }
}

// MARK: - reports drawer (counts; burndown stays with the TUI/web P3 follow-up)

struct P2Reports: View {
    @Bindable var model: P2ViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        let rows = model.book?.list(query: "status:all", project: model.isOverview ? "" : model.scope) ?? []
        let open = rows.filter { P2Category.isOpen($0.category) }.count
        let done = rows.filter { $0.category == P2Category.done }.count
        VStack(alignment: .leading, spacing: LumiSpace.sp4) {
            Text(L("projects2.reports.title").uppercased()).font(.system(size: LumiType.xxs, weight: .semibold)).tracking(LumiType.trackingCaps * LumiType.xxs).foregroundStyle(ramp.ink3)
            HStack(spacing: LumiSpace.sp5) {
                stat(L("projects2.reports.open"), open)
                stat(L("projects2.reports.done"), done)
                stat(L("projects2.reports.total"), rows.count)
            }
            ForEach(model.registry.statuses, id: \.id) { s in
                let n = rows.filter { model.registry.status($0.status)?.id == s.id }.count
                HStack(spacing: LumiSpace.sp2) {
                    Image(systemName: p2StatusSymbol(s.category)).font(.system(size: 11)).foregroundStyle(p2StatusColor(s.category, theme))
                    Text(s.name).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2).frame(width: 90, alignment: .leading)
                    P2Meter(value: rows.isEmpty ? 0 : Double(n) / Double(rows.count)).frame(width: 160)
                    Text("\(n)").font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3)
                }
            }
            Spacer()
        }
        .padding(LumiSpace.sp5)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func stat(_ label: String, _ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.system(size: LumiType.xl, weight: .semibold)).foregroundStyle(theme.ramp.ink1)
            Text(label).font(.system(size: LumiType.xxs)).foregroundStyle(theme.ramp.ink3)
        }
    }
}

// MARK: - picker

struct P2PickerCard: View {
    @Bindable var model: P2ViewModel
    let picker: P2Picker
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(picker.title).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink3)
                Spacer()
                if picker.filtering || !picker.filter.isEmpty {
                    Text("/" + picker.filter).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(Array(picker.visible.enumerated()), id: \.element.id) { i, item in
                        HStack(spacing: 8) {
                            if picker.flow {
                                P2Kbd(i < 9 ? "\(i + 1)" : " ")
                                Circle().fill(theme.toneIcon(model.tone(ofStatus: item.id))).frame(width: 8, height: 8)
                            }
                            if picker.multi {
                                Image(systemName: item.on ? "checkmark.square.fill" : "square").font(.system(size: 11))
                                    .foregroundStyle(item.on ? theme.accent : ramp.ink3)
                            } else if item.on {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(theme.accent)
                            }
                            Text(item.label).font(.system(size: LumiType.sm, weight: i == picker.cursor ? .semibold : .regular)).foregroundStyle(ramp.ink1).lineLimit(1)
                            Spacer()
                            if !item.detail.isEmpty {
                                Text(item.detail).font(.system(size: LumiType.xxs))
                                    .foregroundStyle(picker.flow && model.pickOff(item) ? theme.toneIcon("warning") : ramp.ink3)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: LumiRadius.sm).fill(i == picker.cursor ? ramp.surface3 : .clear))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.picker?.cursor = i
                            if picker.multi, let k = model.picker?.items.firstIndex(where: { $0.id == item.id }) { model.picker?.items[k].on.toggle() } else { model.commitPicker() }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
            Text(picker.multi ? L("projects2.pick.hint_multi") : L("projects2.pick.hint")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                .padding(.horizontal, 10).padding(.top, 4)
        }
        .padding(10)
        .frame(width: picker.flow ? 280 : 360)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.overlayBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
        .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 20, y: 6)
    }
}

/// The issue type icon in the type's tone (SPEC-CORES-TIPOS §5.3): the
/// registry entry's icon / tone, else the §5.1 defaults; an unregistered
/// type draws the dashed `issue.unknown` in muted.
public struct P2TypeIcon: View {
    let style: (icon: String, tone: String, unregistered: Bool)
    let size: CGFloat
    let type: String

    public init(type raw: String, registry: P2Registry, size: CGFloat = 11) {
        var t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { t = (registry.types.first(where: \.isDefault) ?? registry.types.first)?.id ?? "task" }
        self.type = t
        style = KindStyle.issueStyle(type: t, registry: registry.types)
        self.size = size
    }

    public var body: some View {
        KindIconView(LumiIcon(rawValue: style.icon) ?? .issueUnknown, tone: style.tone, size: size)
            .help(style.unregistered ? L("projects2.type.unregistered", type) : type)
    }
}
