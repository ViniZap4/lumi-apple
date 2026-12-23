import SwiftUI
import LumiKit

// The floating panel of a note issue (SPEC-QUADRO-VIVO §11, the quiet
// note §10.5 / §11.1): the panel IS the note. Top to bottom: the kind icon
// and key, the title, the properties line (or the open grid in its
// place), the flow line, the body; the conversation line pinned to the
// bottom with the sheet rising over it. `j`/`k` walk one list of rows
// (line → flow → body → conversation), highlighted here; the keys live in
// the view model.

struct P2PanelSections: View {
    @Bindable var model: P2ViewModel
    let row: P2Row
    @Environment(\.theme) private var theme
    @Environment(\.panelNoteEditor) private var noteEditor
    @Environment(\.panelEditorConfig) private var editorConfig
    @Environment(\.lumiMotionPolicy) private var motion
    @Environment(\.issuePropsPlacement) private var placement
    @State private var width: CGFloat = 0

    /// The body is the note (a host provides its editor): Reading first,
    /// the live editor on an entry for people who can write (PANELREAD);
    /// else the rendered body with tasks as rows.
    private var live: Bool { noteEditor != nil && model.panelPath != nil }

    /// Lateral: the open grid in a right rail (full screen only, §11.1).
    private var railOn: Bool {
        model.panelPropsOpen && placement.rail(inPanel: true, zoomed: model.panelZoomed, width: Double(width))
    }

    private var prefix: String { P2PanelHints.prefix(model) }

    var body: some View {
        let cur = model.panelCurrentRow
        ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: 0) {
                IPPanelLayout(zoomed: model.panelZoomed, liveBody: live) {
                    header
                    props(cur).padding(.top, 6)
                    links(cur)
                    flowLine(cur)
                } content: {
                    if live { liveBody(cur) } else { noteBody(cur) }
                } footer: {
                    EmptyView()
                }
                if railOn {
                    PropRail { grid(cur) }
                        .transition(motion.transition(.move(edge: .trailing).combined(with: .opacity)))
                }
            }
            .onChange(of: model.panelField) { _, _ in
                switch model.panelCurrentRow {
                case let .task(i)?: proxy.scrollTo("row-task-\(i)")
                case let .field(i)?: if let r = model.panelGridRows[safe: i] { proxy.scrollTo("prop-" + r.key) }
                case .props?, .flow?: proxy.scrollTo("row-props")
                case .link?, .links?: proxy.scrollTo("row-links")
                default: break
                }
            }
        }
        .modifier(ConversationColumn(conversation: model.conversation, lineFocused: cur == .conversation,
                                     keyboard: model.panelFocused, hintPrefix: prefix, measure: model.panelZoomed ? 760 : nil,
                                     tapLine: { [model] in
                                         model.panelRowClicked(.conversation)
                                         if model.conversation.conv.show { model.conversation.open() } else { model.conversation.open(compose: true) }
                                     }))
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(motion.animation(.snappy) ?? .linear(duration: 0.1), value: model.panelPropsOpen)
        .foregroundStyle(theme.ramp.ink2)
        // links in the panel open like the reader's, from the issue note (§11)
        .environment(\.markdownLinkAction, MarkdownLinkAction { [model] url in
            model.onLink?(url, model.panelPath ?? "") ?? false
        })
        // hover, click and drag too, from the issue note (§11, LUMI Mac A)
        .markdownLinks(from: model.panelPath, text: model.panelText)
        .onAppear { model.panelLiveBody = live }
        .onChange(of: live) { _, l in model.panelLiveBody = l }
    }

    // MARK: header: kind icon + key, the title

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                P2TypeIcon(type: row.type, registry: model.registry, size: 12)
                Text(row.key).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.ramp.ink3)
            }
            Text(row.title).font(.system(size: model.panelZoomed ? LumiType.xl : LumiType.lg, weight: .semibold))
                .foregroundStyle(theme.ramp.ink1)
                .lineLimit(model.panelZoomed ? 4 : 3).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: the properties line, or the grid in its place (§11.1)

    @ViewBuilder
    private func props(_ cur: P2PanelRow?) -> some View {
        if model.panelPropsOpen, !railOn {
            grid(cur).transition(.opacity)
        } else if model.panelHasPropLine {
            PropLineView(line: model.panelLine, today: model.panelToday,
                         status: { [model] in (model.statusLabel($0), model.tone(ofStatus: $0)) },
                         labels: model.panelGridRows.map { ($0.key, $0.label) },
                         focused: cur == .props, hintID: prefix + ".props") { [model] key in
                model.panelRowClicked(.props)
                model.setPanelGrid(true, focus: key)
                if key != nil { model.beginPropEdit() }
            }
            .id("row-props")
            .transition(.opacity.animation(motion.exit ?? .linear(duration: 0.1)))
        }
    }

    private func grid(_ cur: P2PanelRow?) -> some View {
        let rows = model.panelGridRows
        let editing: String? = { if case let .edit(k)? = model.propEdit { return k }; return nil }()
        return VStack(alignment: .leading, spacing: 0) {
            PropRowsView(rows: rows, sources: model.panelPropSources, readOnly: !model.canWrite,
                         cursor: Self.fieldIndex(cur), editing: editing, adding: model.propEdit == .add, issue: true, hintPrefix: prefix,
                         tap: { [model] i in model.panelRowClicked(.field(i)); model.beginPropEdit() },
                         commit: { [model] r, v in model.writePanelProp(r, v) },
                         addKey: { [model] in model.propAddKey($0) },
                         cancel: { [model] in model.endPropEdit() },
                         add: { [model] in model.beginPropAdd() })
            if let t = model.panelTrail, t.shown.count >= 2 {
                PropTrailRow(stops: t.shown.enumerated().map { i, id in
                    (model.statusLabel(id), model.tone(ofStatus: id), i > 0 && t.returnHops.indices.contains(i - 1) && t.returnHops[i - 1])
                })
            }
        }
        .padding(.horizontal, -6)
        .id("row-props")
    }

    // MARK: the "Vínculos" section (SPEC-PROJECTS §3.4)

    @ViewBuilder
    private func links(_ cur: P2PanelRow?) -> some View {
        let items = model.panelLinkItems
        if IssueLinksSection.shows(items: items.count, boxOpen: model.linkBox != nil) {
            IssueLinksSection(items: items, cursor: Self.linkIndex(cur), canWrite: model.canWrite,
                              box: $model.linkBox, hintPrefix: prefix,
                              open: { [model] i in model.openPanelLink(i) },
                              focus: { [model] i in model.panelRowClicked(.link(i)) },
                              add: { [model] in model.beginLinkAdd() },
                              submit: { [model] in model.submitLinkBox() },
                              cancel: { [model] in model.cancelLinkBox() })
                .padding(.horizontal, -6).padding(.top, 4)
                .id("row-links")
                .transition(.opacity)
        }
    }

    static func linkIndex(_ cur: P2PanelRow?) -> Int? {
        if case let .link(i)? = cur { return i }
        return nil
    }

    static func fieldIndex(_ cur: P2PanelRow?) -> Int? {
        if case let .field(i)? = cur { return i }
        return nil
    }

    static func taskIndex(_ cur: P2PanelRow?) -> Int? {
        if case let .task(i)? = cur { return i }
        return nil
    }

    // MARK: the flow line (§11.1): `→ Testando L   ↺ Fazendo H`

    @ViewBuilder
    private func flowLine(_ cur: P2PanelRow?) -> some View {
        if let t = model.panelTargets, !(t.forward + t.branch + t.ret).isEmpty {
            let ramp = theme.ramp
            let on = cur == .flow
            HStack(spacing: 16) {
                ForEach(t.forward, id: \.self) { target("→", $0, key: "L") }
                ForEach(t.branch, id: \.self) { target("→", $0, key: "J") }
                ForEach(t.ret, id: \.self) { target("↺", $0, key: "H") }
                Spacer(minLength: 0)
            }
            .font(.system(size: LumiType.xs))
            .foregroundStyle(on ? ramp.ink2 : ramp.ink3)
            .lineLimit(1)
            .padding(.horizontal, 6).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? ramp.accentWash : .clear))
            .padding(.horizontal, -6).padding(.top, 2)
            .contentShape(Rectangle())
            .onTapGesture { [model] in model.panelRowClicked(.flow) }
        }
    }

    @ViewBuilder
    private func target(_ glyph: String, _ id: String, key: String) -> some View {
        let b = Button { [model] in model.panelFlowClicked(id) } label: {
            HStack(spacing: 4) {
                Text(glyph).foregroundStyle(glyph == "↺" ? theme.toneText("warning") : theme.ramp.ink3)
                Text(model.statusLabel(id))
                P2Kbd(key)
            }
        }
        .buttonStyle(.plain)
        b.lumiHintTarget("\(prefix).flow.\(id)", action: { [model] in model.panelFlowClicked(id) })
    }

    // MARK: the note body: the live editor (§11), else rendered

    @ViewBuilder
    private func liveBody(_ cur: P2PanelRow?) -> some View {
        if let make = noteEditor, let path = model.panelPath {
            let on = cur == .body && !model.panelEditing
            // Reading over the note's editor (PANELREAD): `i` / `e` /
            // `Enter` on this row / a double-click edit, `Esc` reads again
            let editing = model.panelBodyMode == .editing
            // the editor has the text while it is open: Reading's is not built
            PanelReadingBody(editing: editing, text: editing ? "" : model.panelReading.text,
                             scale: model.panelZoomed ? 1.0 : 0.94, emptyText: L("nav.panel.empty"),
                             onLink: { [model] url in model.panelReadingLink(url) },
                             onToggleTask: model.canWrite ? { [model] t in model.panelReadingTask(t) } : nil,
                             onDoubleClick: { [model] spot in model.panelReadingDoubleClicked(spot) },
                             onEnter: { [model] in model.beginBodyEdit(caret: model.panelReading.cut) },
                             onClick: { [model] in model.panelRowClicked(.body) },
                             // `f` labels the body's links and checkboxes (§3.2)
                             onScrollView: { [model] sv in model.panelScrollView = sv }) {
                // read-only: Reading alone (the panel's text is the note's)
                if model.canWrite {
                    make.make(PanelNoteEditorRequest(path: path, hooks: hooks(path), config: editorConfig,
                                                     editing: model.panelBodyMode == .editing))
                        .id(path)
                }
            }
            // the same reader shows one issue after another
            .environment(\.markdownRemoteNote, path)
            .padding(.vertical, 4)
            .modifier(IPBodyFocus(on: on))
            .lumiHintTarget("\(prefix).body", action: { [model] in model.beginBodyEdit() })
        }
    }

    private func hooks(_ path: String) -> PanelEditorHooks {
        let model = model
        var h = PanelEditorHooks(
            focused: { model.bodyEditorFocused() },
            blurred: { model.bodyEditorBlurred() },
            leave: { model.leaveBodyEditor() },
            paneCommand: { cmd in
                switch cmd {
                case .zoom: model.setPanelZoom(!model.panelZoomed); return true
                case .panelToggle: model.closePanel(); return true
                case .move: model.leaveBodyEditor(); return true
                default: return false
                }
            },
            text: { model.panelNoteChanged($0, path: path) },
            focusToken: model.panelEditorFocus,
            caretRequest: model.panelCaretRequest,
            caret: { model.bodyEditorCaret($0) })
        h.windowMove = { model.editorWindowMove($0, resign: $1) }
        h.active = model.panelBodyMode == .editing && model.panelEditing
        return h
    }

    @ViewBuilder
    private func noteBody(_ cur: P2PanelRow?) -> some View {
        if model.bodyDraft != nil {
            P2BodyEditor(model: model)
        } else {
            IPBody(segments: Self.dedupTitle(model.panelInfo.segments, title: model.panelTitle), tasks: model.panelInfo.tasks, today: model.panelToday,
                   focusedTask: Self.taskIndex(cur), editable: model.canWrite, hintPrefix: prefix,
                   emptyText: model.panelBody.isEmpty && model.panelText.isEmpty ? " " : L("nav.panel.empty"),
                   cycle: { [model] i in model.panelRowClicked(.task(i)); model.runPanelTask(i, .cycle) },
                   pick: { [model] i, ch in model.panelRowClicked(.task(i)); model.runPanelTask(i, ch) },
                   focus: { [model] i in model.panelRowClicked(.task(i)) })
                .environment(\.markdownScale, model.panelZoomed ? 1.0 : 0.94)
                .padding(.top, 12)
        }
    }
}

extension P2PanelSections {
    /// The rendered body leaves out a leading `# H1` equal to the title:
    /// the panel's own title says it (PANELREAD; the file never changes).
    static func dedupTitle(_ segments: [PanelBodySegment], title: String) -> [PanelBodySegment] {
        guard case let .prose(first)? = segments.first else { return segments }
        let r = PanelReading.text(first, title: title)
        guard r.cut > 0 else { return segments }
        var out = segments
        if r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.removeFirst() } else { out[0] = .prose(r.text) }
        return out
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// One row of the card panel's activity (`KanbanCardDetail`): its marker
/// sits on a vertical rule that connects the events; the content beside it.
struct P2TimelineRow<Content: View>: View {
    enum Marker {
        case dot(Color)
        case symbol(String, Color)
        case avatar(String, agent: Bool, size: CGFloat)
    }

    let marker: Marker
    var last = false
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme

    static var gutter: CGFloat { 30 }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            markerView
                .frame(width: Self.gutter - 8, height: 24, alignment: .center)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(alignment: .topLeading) {
            // the rule runs through every row (the last stops at its marker)
            Rectangle().fill(theme.ramp.hairline)
                .frame(width: 1)
                .frame(maxHeight: last ? 12 : .infinity, alignment: .top)
                .padding(.leading, (Self.gutter - 8) / 2)
        }
    }

    @ViewBuilder
    private var markerView: some View {
        switch marker {
        case let .dot(c):
            Circle().fill(c).frame(width: 7, height: 7)
                .padding(3).background(Circle().fill(theme.background))
        case let .symbol(name, c):
            Image(systemName: name).font(.system(size: 12)).foregroundStyle(c)
                .background(Circle().fill(theme.background).padding(-2))
        case let .avatar(author, agent, size):
            Text(String(author.prefix(1)).uppercased())
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(theme.background)
                .frame(width: size, height: size)
                .background(Circle().fill(agent ? theme.toneIcon("secondary") : theme.accent))
                .background(Circle().fill(theme.background).padding(-2))
        }
    }
}

/// The body edited in place (LUMI-245): the note's prose without its
/// comments; ⌘⏎ saves one minimal edit, Esc cancels.
struct P2BodyEditor: View {
    @Bindable var model: P2ViewModel
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: Binding(get: { model.bodyDraft ?? "" }, set: { model.bodyDraft = $0 }))
                .font(.system(size: LumiType.sm, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 180, maxHeight: model.panelZoomed ? 640 : 420)
                .focused($focused)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    model.saveBodyEdit()
                    return .handled
                }
                .lumiOnExit { model.cancelBodyEdit() }
                .padding(.vertical, 6).padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ramp.surfaceSunk.opacity(0.6)))
            HStack(spacing: 10) {
                Text(L("projects2.panel.edit_hint")).font(.system(size: 11)).foregroundStyle(ramp.ink3)
                Spacer()
                Button(L("projects2.panel.edit_cancel")) { model.cancelBodyEdit() }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(ramp.ink3)
                Button(L("projects2.panel.edit_save")) { model.saveBodyEdit() }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(theme.toneText("accent"))
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).save", action: { [model] in model.saveBodyEdit() })
            }
        }
        .onAppear { focused = true }
    }
}

/// A key cap.
struct P2Kbd: View {
    let key: String
    @Environment(\.theme) private var theme
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundStyle(theme.ramp.ink2)
            .frame(minWidth: 16).padding(.horizontal, 3).frame(height: 16)
            .background(RoundedRectangle(cornerRadius: 4).fill(theme.ramp.surfaceSunk))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(theme.ramp.hairline, lineWidth: 1))
    }
}

/// Comment times (floating "YYYY-MM-DD HH:MM", book zone) and bodies.
enum P2CommentTime {
    static func relative(_ at: String, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        guard let d = f.date(from: at) else { return at }
        return L10n.relative(d, to: now)
    }

    /// Inline markdown with `@mentions` in the accent.
    static func markdown(_ body: String, theme: ThemeTokens) -> AttributedString {
        var a = (try? AttributedString(markdown: body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(body)
        let s = String(a.characters)
        let re = try? NSRegularExpression(pattern: "@[A-Za-z0-9._-]{1,64}")
        for m in re?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? [] {
            guard let r = Range(m.range, in: s),
                  let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) else { continue }
            a[lo..<hi].foregroundColor = theme.accent
        }
        return a
    }
}

/// A simple wrapping row (paths, visits).
struct P2FlowWrap: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { x = 0; y += line + 4; line = 0 }
            x += z.width + spacing
            maxX = max(maxX, x - spacing)
            line = max(line, z.height)
        }
        return CGSize(width: min(w, maxX), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + z.width > bounds.maxX { x = bounds.minX; y += line + 4; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(z))
            x += z.width + spacing
            line = max(line, z.height)
        }
    }
}
