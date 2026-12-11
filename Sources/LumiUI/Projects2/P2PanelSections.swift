import SwiftUI
import LumiKit

// The floating panel of a note issue (SPEC-QUADRO-VIVO §11): the panel
// IS the note. Top to bottom: the compact header (type icon, key, status,
// title, progress on one line), the properties as chips (secondary ones
// fold), the note body rendered with its tasks as interactive rows inside
// it, the flow strip (daqui vai para + a bounded caminho), then the
// comments GitHub-style with the composer at the very bottom. One scroll;
// `j`/`k` walk one list of rows (properties → tasks → flow → comments),
// highlighted here; the keys live in the view model.

struct P2PanelSections: View {
    @Bindable var model: P2ViewModel
    let row: P2Row
    @Environment(\.theme) private var theme
    @Environment(\.panelNoteEditor) private var noteEditor
    @Environment(\.panelEditorConfig) private var editorConfig
    @Environment(\.lumiMotionPolicy) private var motion

    /// The body is the note's live editor (a host provides it and the
    /// person can write); else the rendered body with tasks as rows.
    private var live: Bool { noteEditor != nil && model.canWrite && model.panelPath != nil }

    /// The device's whole-note preference (the host's `issue_props`).
    @Environment(\.issuePropsFull) private var fullPrefs
    @State private var width: CGFloat = 0

    /// Docked / floating: always the top line (the panel is already a side
    /// column); full screen is a whole note and follows the preference
    /// (SPEC-QUADRO-VIVO §11).
    private var context: IssuePropsPlacement.Context {
        IssuePropsPlacement.context(inPanel: true, zoomed: model.panelZoomed, width: Double(width))
    }
    private var propsHidden: Bool { context == .full && fullPrefs.hidden }
    private var railOn: Bool { !propsHidden && fullPrefs.placement.effective(context) == .rail }

    var body: some View {
        let ramp = theme.ramp
        let cur = model.panelCurrentRow
        ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: 0) {
                layout(cur)
                if railOn {
                    IPRail(fields: model.panelFields, focused: Self.fieldIndex(cur), hidden: model.panelHiddenFields,
                           expanded: model.panelPropsExpanded, hintPrefix: P2PanelHints.prefix(model),
                           tap: { [model] i in model.panelFieldClicked(i) }, toggle: { [model] in model.togglePanelProps() },
                           toTop: { fullPrefs.setPlacement(.top) }, hide: { fullPrefs.setHidden(true) })
                        .popover(isPresented: Binding(get: { model.propEdit != nil }, set: { [model] in if !$0 { model.endPropEdit() } }),
                                 arrowEdge: .leading) { propEditor }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .overlay(alignment: .topTrailing) {
                if propsHidden {
                    Button { fullPrefs.setHidden(false) } label: {
                        Image(systemName: "sidebar.trailing").font(.system(size: 11)).padding(6)
                    }
                    .buttonStyle(.plain).foregroundStyle(ramp.ink3)
                    .help(L("projects2.props.show") + " (␣vp)")
                    .padding(.top, 4).padding(.trailing, 8)
                }
            }
            .onChange(of: model.panelField) { _, _ in
                guard let c = model.panelCurrentRow else { return }
                switch c {
                case let .task(i): proxy.scrollTo("row-task-\(i)")
                case let .comment(id): proxy.scrollTo("row-c-" + id)
                case let .field(i): proxy.scrollTo("row-f-\(i)")
                case let .flow(id): proxy.scrollTo("row-flow-" + id)
                case .body: break
                }
            }
            .onChange(of: model.composerOpen) { _, open in if open { withAnimation { proxy.scrollTo("composer") } } }
        }
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(motion.animation(.glide), value: railOn)
        .foregroundStyle(ramp.ink2)
        // links in the panel open like the reader's, from the issue note (§11)
        .environment(\.markdownLinkAction, MarkdownLinkAction { [model] url in
            model.onLink?(url, model.panelPath ?? "") ?? false
        })
        // hover, click and drag too, from the issue note (§11, LUMI Mac A)
        .markdownLinks(from: model.panelPath, text: model.panelText)
        .onAppear { model.panelLiveBody = live }
        .onChange(of: live) { _, l in model.panelLiveBody = l }
    }

    @ViewBuilder
    private func layout(_ cur: P2PanelRow?) -> some View {
        IPPanelLayout(zoomed: model.panelZoomed, liveBody: live) {
            header
            if !railOn, !propsHidden {
                IPChips(fields: model.panelFields, focused: Self.fieldIndex(cur), hidden: model.panelHiddenFields,
                        expanded: model.panelPropsExpanded, hintPrefix: P2PanelHints.prefix(model),
                        tap: { [model] i in model.panelFieldClicked(i) }, toggle: { [model] in model.togglePanelProps() })
                    .padding(.top, 10)
                    // the typed editor of the property under the cursor
                    // (SPEC-PROPRIEDADES §9: Enter / e, a, Esc)
                    .popover(isPresented: Binding(get: { model.propEdit != nil }, set: { [model] in if !$0 { model.endPropEdit() } }),
                             arrowEdge: .bottom) { propEditor }
            }
            if live { flowStrip(cur) }
        } content: {
            if live { liveBody(cur) } else { noteBody(cur) }
        } footer: {
            if !live { flowStrip(cur) }
            timeline(cur)
        }
    }

    @ViewBuilder
    private var propEditor: some View {
        let sources = model.panelPropSources
        switch model.propEdit {
        case let .edit(key)?:
            let r = model.panelPropRow(key)
            PropEditorView(row: r, sources: sources, commit: { [model] in model.writePanelProp(r, $0) }, cancel: { [model] in model.endPropEdit() })
        case .add?:
            PropAddKeyEditor(present: Set(model.panelPropRows.filter { !$0.isEmpty }.map(\.key)), sources: sources,
                             accept: { [model] in model.propAddKey($0) }, cancel: { [model] in model.endPropEdit() })
        case nil:
            EmptyView()
        }
    }

    static func fieldIndex(_ cur: P2PanelRow?) -> Int? {
        if case let .field(i)? = cur { return i }
        return nil
    }

    // MARK: header

    private var header: some View {
        let st = model.registry.status(row.status)
        return IPHeaderBlock(key: row.key,
                             status: (st?.name ?? row.status, P2StatusIcon.symbol(st?.icon ?? "", category: row.category),
                                      st.map(P2ViewModel.stageTone) ?? "muted"),
                             progress: model.panelInfo.progress) {
            P2TypeIcon(type: row.type, registry: model.registry, size: 13)
        } title: {
            Text(row.title).font(.system(size: model.panelZoomed ? LumiType.lg : LumiType.md, weight: .semibold)).foregroundStyle(theme.ramp.ink1)
                .lineLimit(model.panelZoomed ? 4 : 3).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: the note body: the live editor (§11), else rendered

    @ViewBuilder
    private func liveBody(_ cur: P2PanelRow?) -> some View {
        if let make = noteEditor, let path = model.panelPath {
            let on = cur == .body && !model.panelEditing
            make.make(PanelNoteEditorRequest(path: path, hooks: hooks(path), config: editorConfig))
                .id(path)
                .padding(.vertical, 4)
                .modifier(IPBodyFocus(on: on))
                .lumiHintTarget("\(P2PanelHints.prefix(model)).body", action: { [model] in model.beginBodyEdit() })
        }
    }

    private func hooks(_ path: String) -> PanelEditorHooks {
        let model = model
        return PanelEditorHooks(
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
            focusToken: model.panelEditorFocus)
    }

    @ViewBuilder
    private func noteBody(_ cur: P2PanelRow?) -> some View {
        if model.bodyDraft != nil {
            P2BodyEditor(model: model)
        } else {
            IPBody(segments: model.panelInfo.segments, tasks: model.panelInfo.tasks, today: model.panelToday,
                   focusedTask: Self.taskIndex(cur), editable: model.canWrite, hintPrefix: P2PanelHints.prefix(model),
                   emptyText: model.panelBody.isEmpty && model.panelText.isEmpty ? " " : L("nav.panel.empty"),
                   cycle: { [model] i in model.panelRowClicked(.task(i)); model.runPanelTask(i, .cycle) },
                   pick: { [model] i, ch in model.panelRowClicked(.task(i)); model.runPanelTask(i, ch) },
                   focus: { [model] i in model.panelRowClicked(.task(i)) })
                .environment(\.markdownScale, model.panelZoomed ? 1.0 : 0.94)
        }
    }

    static func flowID(_ cur: P2PanelRow?) -> String? {
        if case let .flow(id)? = cur { return id }
        return nil
    }

    static func taskIndex(_ cur: P2PanelRow?) -> Int? {
        if case let .task(i)? = cur { return i }
        return nil
    }

    // MARK: flow strip

    @ViewBuilder
    private func flowStrip(_ cur: P2PanelRow?) -> some View {
        if let t = model.panelTargets {
            IPFlowStrip(targets: IPFlowTargets(forward: t.forward, branch: t.branch, ret: t.ret, start: t.start),
                        focused: Self.flowID(cur), hintPrefix: P2PanelHints.prefix(model),
                        label: { [model] in model.statusLabel($0) }, tone: { [model] in model.tone(ofStatus: $0) },
                        go: { [model] in model.panelFlowClicked($0) })
        }
    }

    // MARK: the timeline (§11: trail hops + comments, one rule)

    @ViewBuilder
    private func timeline(_ cur: P2PanelRow?) -> some View {
        let info = model.panelInfo
        let events = model.panelTimeline
        IPHead(L("projects2.panel.activity"),
               trailing: info.comments.isEmpty ? nil : AnyView(
                Button(model.showRawComments ? L("projects2.panel.hide_raw") : L("projects2.panel.show_raw")) { model.toggleRawComments() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(theme.ramp.ink3)))
        if model.showRawComments {
            Text(model.rawComments).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.ramp.ink2)
                .textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.ramp.surfaceSunk))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(events.enumerated()), id: \.offset) { _, e in event(e, cur) }
                if info.comments.isEmpty {
                    P2TimelineRow(marker: .dot(theme.ramp.hairline)) {
                        Text(L("projects2.panel.no_comments")).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
                            .padding(.vertical, 6)
                    }
                }
                P2TimelineRow(marker: .avatar(model.commentAuthor, agent: false, size: 22), last: true) {
                    P2Composer(model: model).id("composer")
                }
                .padding(.top, 6)
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func event(_ e: P2TimelineEvent, _ cur: P2PanelRow?) -> some View {
        let ramp = theme.ramp
        switch e {
        case let .before(n):
            P2TimelineRow(marker: .dot(ramp.hairline)) {
                Text(L("projects2.timeline.before", n)).font(.system(size: 11.5)).foregroundStyle(ramp.ink3).padding(.vertical, 5)
            }
        case let .start(id):
            P2TimelineRow(marker: .dot(theme.toneIcon(model.tone(ofStatus: id)))) {
                hopText(L("projects2.timeline.start", model.statusLabel(id)), at: nil, ret: false)
            }
        case let .hop(to, ret, at):
            P2TimelineRow(marker: .dot(theme.toneIcon(model.tone(ofStatus: to)))) {
                hopText(L(ret ? "projects2.timeline.returned" : "projects2.timeline.moved", model.statusLabel(to)), at: at, ret: ret)
            }
        case let .thread(root):
            if let t = model.panelInfo.threads.first(where: { $0.root == root }) { thread(t, cur) }
        }
    }

    private func hopText(_ s: String, at: String?, ret: Bool) -> some View {
        let ramp = theme.ramp
        return HStack(spacing: 5) {
            if ret { Text("↺").foregroundStyle(theme.toneIcon("warning")) }
            Text(P2CommentTime.markdown(s, theme: theme)).foregroundStyle(ramp.ink2)
            if let at { Text("· " + P2CommentTime.relative(at)).foregroundStyle(ramp.ink3) }
        }
        .font(.system(size: 11.5))
        .padding(.vertical, 5)
    }

    @ViewBuilder
    private func thread(_ t: QVCommentThread, _ cur: P2PanelRow?) -> some View {
        let ramp = theme.ramp
        let folded = t.resolved && !model.expandedThreads.contains(t.root)
        let root = model.comment(t.root)
        let n = (root == nil ? 0 : 1) + t.replies.count
        if folded, let root {
            P2TimelineRow(marker: .symbol("checkmark.circle.fill", theme.toneIcon("success"))) {
                Button { model.toggleThread(t.root) } label: {
                    Text(L("projects2.comment.resolved_line", root.author, String(root.body.replacingOccurrences(of: "\n", with: " ").prefix(48)), n))
                        .font(.system(size: 11.5)).foregroundStyle(ramp.ink3).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6).padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(cur == .comment(t.root) ? theme.accent.opacity(0.10) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .id("row-c-" + t.root)
        } else {
            if t.rootMissing {
                P2TimelineRow(marker: .dot(ramp.hairline)) {
                    Text(L("projects2.comment.root_missing")).font(.system(size: 11.5)).italic().foregroundStyle(ramp.ink3).padding(.vertical, 5)
                }
            } else if let root {
                message(root, reply: false, on: cur == .comment(root.id), resolved: t.resolved)
            }
            ForEach(t.replies, id: \.self) { id in
                if let c = model.comment(id) { message(c, reply: true, on: cur == .comment(id), resolved: t.resolved) }
            }
        }
    }

    private func message(_ c: QVComment, reply: Bool, on: Bool, resolved: Bool) -> some View {
        let ramp = theme.ramp
        let agentTone = theme.toneIcon("secondary")
        return P2TimelineRow(marker: .avatar(c.author, agent: c.agent, size: reply ? 18 : 22)) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("@" + c.author).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                    if c.agent {
                        Text(L("projects2.comment.agent")).font(.system(size: 10.5)).foregroundStyle(agentTone)
                    }
                    if reply { Text(L("projects2.timeline.replied")).font(.system(size: 11.5)).foregroundStyle(ramp.ink3) }
                    Text("· " + P2CommentTime.relative(c.at)).font(.system(size: 11.5)).foregroundStyle(ramp.ink3)
                    if c.edited { Text("· " + L("projects2.comment.edited")).font(.system(size: 11.5)).foregroundStyle(ramp.ink3) }
                    Spacer(minLength: 0)
                }
                // the body renders like a note (headings, lists, code)
                CompactProse(text: c.body, scale: model.panelZoomed ? 0.96 : 0.88)
                    .environment(\.markdownEmbedCompact, true)
                    .environment(\.markdownHeadingsCompact, true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 12) {
                    Button(L("projects2.comment.reply")) { model.replyClicked(c.id) }
                        .lumiHintTarget("\(P2PanelHints.prefix(model)).reply.\(c.id)", action: { [model] in model.replyClicked(c.id) })
                    if !reply {
                        Button(resolved ? L("projects2.comment.reopen") : L("projects2.comment.resolve")) {
                            model.resolveThread(c.id, reopen: resolved)
                        }
                        .lumiHintTarget("\(P2PanelHints.prefix(model)).resolve.\(c.id)", action: { [model] in model.resolveThread(c.id, reopen: resolved) })
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11)).foregroundStyle(on ? ramp.ink2 : ramp.ink3.opacity(0.8))
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? theme.accent.opacity(0.08) : .clear))
            .padding(.leading, -6)
            .contentShape(Rectangle())
            .onTapGesture { model.panelRowClicked(.comment(c.id)) }
        }
        .id("row-c-" + c.id)
    }
}

/// One row of the timeline: its marker sits on the vertical rule that
/// connects every event (§11); the content beside it.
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
                .onExitCommand { model.cancelBodyEdit() }
                .padding(.vertical, 6).padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ramp.surfaceSunk.opacity(0.6)))
            HStack(spacing: 10) {
                Text(L("projects2.panel.edit_hint")).font(.system(size: 11)).foregroundStyle(ramp.ink3)
                Spacer()
                Button(L("projects2.panel.edit_cancel")) { model.cancelBodyEdit() }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(ramp.ink3)
                Button(L("projects2.panel.edit_save")) { model.saveBodyEdit() }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(theme.accent)
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).save", action: { [model] in model.saveBodyEdit() })
            }
        }
        .onAppear { focused = true }
    }
}

/// The comment composer (§11): markdown, ⌘⏎ sends, Esc leaves (the draft stays).
struct P2Composer: View {
    @Bindable var model: P2ViewModel
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 4) {
            if let re = model.replyTo {
                HStack {
                    Text(L("projects2.comment.replying", model.comment(re)?.author ?? "")).font(.system(size: 11.5)).foregroundStyle(theme.accent)
                    Spacer()
                    Button { model.cancelReply() } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                        .buttonStyle(.plain).foregroundStyle(ramp.ink3)
                }
            }
            ZStack(alignment: .topLeading) {
                if model.composerText.isEmpty {
                    Text(L("projects2.comment.prompt")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).padding(.top, 1).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $model.composerText)
                    .font(.system(size: LumiType.xs))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: model.panelZoomed && model.composerFocused ? 220 : 44,
                           maxHeight: model.panelZoomed ? 420 : 120)
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        model.sendComment()
                        return .handled
                    }
                    .onExitCommand { model.leaveComposer(); focused = false }
            }
            HStack {
                Text(model.commentAuthor.isEmpty ? "" : L("projects2.comment.as", model.commentAuthor))
                    .font(.system(size: 11)).foregroundStyle(ramp.ink3)
                Spacer()
                if !model.panelZoomed {
                    Button { model.composerFullScreen() } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 10, weight: .medium))
                            .foregroundStyle(ramp.ink3).frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("projects2.comment.expand"))
                    .accessibilityLabel(L("projects2.comment.expand"))
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).composer.full", action: { [model] in model.composerFullScreen() })
                }
                Button(L("projects2.comment.send")) { model.sendComment() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(theme.accent.opacity(model.composerText.isEmpty ? 0.45 : 1))
                    .padding(.horizontal, 6).frame(height: 20)
                    .disabled(model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).send", action: { [model] in model.sendComment() })
            }
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(focused ? theme.accent.opacity(0.45) : ramp.hairline, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { model.focusComposer(); focused = true }
        .onChange(of: model.composerFocused) { _, f in if focused != f { focused = f } }
        .onChange(of: focused) { _, f in
            if f, !model.composerFocused { model.focusComposer() }
        }
        .onAppear { if model.composerFocused { focused = true } }
        .lumiHintTarget("\(P2PanelHints.prefix(model)).composer", action: { [model] in model.focusComposer() })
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
