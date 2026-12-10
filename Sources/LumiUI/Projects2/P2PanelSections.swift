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

    var body: some View {
        let ramp = theme.ramp
        let cur = model.panelCurrentRow
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    props(cur)
                    Rectangle().fill(ramp.hairlineSoft).frame(height: 1).padding(.vertical, 12)
                    noteBody(cur)
                    flowStrip(cur)
                    comments(cur)
                    composer
                }
                .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 14)
            }
            .onChange(of: model.panelField) { _, _ in
                guard let c = model.panelCurrentRow else { return }
                switch c {
                case let .task(i): proxy.scrollTo("row-task-\(i)")
                case let .comment(id): proxy.scrollTo("row-c-" + id)
                case let .field(i): proxy.scrollTo("row-f-\(i)")
                case let .flow(id): proxy.scrollTo("row-flow-" + id)
                }
            }
            .onChange(of: model.composerOpen) { _, open in if open { withAnimation { proxy.scrollTo("composer") } } }
        }
        .frame(maxHeight: .infinity)
        .foregroundStyle(ramp.ink2)
    }

    // MARK: header

    private var header: some View {
        let st = model.registry.status(row.status)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                P2TypeIcon(type: row.type, registry: model.registry, size: 13)
                if !row.key.isEmpty {
                    Text(row.key).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.ramp.ink3)
                }
                IPStatusPill(name: st?.name ?? row.status, symbol: P2StatusIcon.symbol(st?.icon ?? "", category: row.category),
                             tone: st.map(P2ViewModel.stageTone) ?? "muted")
                Spacer(minLength: 0)
            }
            Text(row.title).font(.system(size: LumiType.md, weight: .semibold)).foregroundStyle(theme.ramp.ink1)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let p = model.panelInfo.progress, p.counts.total > 0 || p.counts.canceled > 0 {
                IPProgressLine(counts: p.counts, late: p.late)
            }
        }
    }

    // MARK: properties

    private func props(_ cur: P2PanelRow?) -> some View {
        P2FlowWrap(spacing: 5) {
            ForEach(Array(model.panelFields.enumerated()), id: \.offset) { i, f in
                IPPropChip(label: f.label, value: f.value, focused: cur == .field(i))
                    .contentShape(Rectangle())
                    .onTapGesture { model.panelFieldClicked(i) }
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).field.\(i)", action: { [model] in model.panelFieldClicked(i) })
                    .id("row-f-\(i)")
            }
            if model.panelHiddenFields > 0 || model.panelPropsExpanded {
                Button { model.togglePanelProps() } label: {
                    Text(model.panelPropsExpanded ? L("projects2.ipanel.less") : L("projects2.ipanel.more", model.panelHiddenFields))
                        .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.accent)
                        .padding(.horizontal, 7).frame(height: 22)
                }
                .buttonStyle(.plain)
                .help(L("projects2.ipanel.props_help"))
                .lumiHintTarget("\(P2PanelHints.prefix(model)).props", action: { [model] in model.togglePanelProps() })
            }
        }
        .padding(.top, 10)
    }

    // MARK: the note body (tasks inside it)

    private func noteBody(_ cur: P2PanelRow?) -> some View {
        var focused: Int?
        if case let .task(i)? = cur { focused = i }
        return IPBody(segments: model.panelInfo.segments, tasks: model.panelInfo.tasks, today: model.panelToday,
                      focusedTask: focused, editable: model.canWrite, hintPrefix: P2PanelHints.prefix(model),
                      emptyText: model.panelBody.isEmpty && model.panelText.isEmpty ? " " : L("nav.panel.empty"),
                      cycle: { [model] i in model.panelRowClicked(.task(i)); model.runPanelTask(i, .cycle) },
                      pick: { [model] i, ch in model.panelRowClicked(.task(i)); model.runPanelTask(i, ch) },
                      focus: { [model] i in model.panelRowClicked(.task(i)) })
    }

    // MARK: flow strip

    @ViewBuilder
    private func flowStrip(_ cur: P2PanelRow?) -> some View {
        if let t = model.panelTargets {
            IPHead(L("projects2.panel.goes_to"))
            P2FlowWrap(spacing: 6) {
                ForEach(t.forward, id: \.self) { target("L", $0, cur) }
                ForEach(t.branch, id: \.self) { target("J", $0, cur) }
                ForEach(t.ret, id: \.self) { target("H", $0, cur, ret: true) }
                if t.ret.isEmpty {
                    if t.start {
                        Text(L("projects2.flow.start")).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
                            .frame(height: 24)
                    } else {
                        HStack(spacing: 6) {
                            P2Kbd("H")
                            Text(L("projects2.panel.reopen_hint")).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
                        }
                        .frame(height: 24)
                    }
                }
            }
            caminho
        }
    }

    private func target(_ key: String, _ id: String, _ cur: P2PanelRow?, ret: Bool = false) -> some View {
        let on = cur == .flow(id)
        return Button { model.panelFlowClicked(id) } label: {
            HStack(spacing: 6) {
                P2Kbd(key)
                Circle().fill(theme.toneIcon(model.tone(ofStatus: id))).frame(width: 7, height: 7)
                Text((ret ? "↺ " : "") + model.statusLabel(id)).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink1)
            }
            .padding(.horizontal, 7).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? theme.accent.opacity(0.08) : theme.ramp.surface3))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(on ? theme.accent.opacity(0.55) : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id("row-flow-" + id)
        .lumiHintTarget("\(P2PanelHints.prefix(model)).flow.\(id)", action: { [model] in model.panelFlowClicked(id) })
    }

    @ViewBuilder
    private var caminho: some View {
        if let v = model.panelTrail, !v.shown.isEmpty {
            let ramp = theme.ramp
            P2FlowWrap(spacing: 5) {
                Text(L("projects2.panel.path") + ":").font(.system(size: 11)).foregroundStyle(ramp.ink3)
                if v.before > 0 {
                    Text(L("projects2.panel.path_before", v.before)).italic().font(.system(size: 11, design: .monospaced)).foregroundStyle(ramp.ink3)
                }
                ForEach(Array(v.shown.enumerated()), id: \.offset) { i, id in
                    if i > 0 {
                        Text(i < v.returnHops.count + 1 && v.returnHops.indices.contains(i - 1) && v.returnHops[i - 1] ? "→ ↺" : "→")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(v.returnHops.indices.contains(i - 1) && v.returnHops[i - 1] ? theme.toneIcon("warning") : ramp.ink3)
                    }
                    Text(model.statusLabel(id)).font(.system(size: 11, design: .monospaced)).foregroundStyle(ramp.ink2)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(ramp.surface3))
                }
            }
            .padding(.top, 8)
            if v.before > 0, !v.visits.isEmpty {
                P2FlowWrap(spacing: 10) {
                    ForEach(v.visits, id: \.id) { vis in
                        HStack(spacing: 5) {
                            Circle().fill(theme.toneIcon(model.tone(ofStatus: vis.id))).frame(width: 6, height: 6)
                            Text("\(model.statusLabel(vis.id)) ×\(vis.n)")
                        }
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(ramp.ink3)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    // MARK: comments

    @ViewBuilder
    private func comments(_ cur: P2PanelRow?) -> some View {
        let info = model.panelInfo
        IPHead(L("projects2.panel.comments") + (info.comments.isEmpty ? "" : " · \(info.comments.count)"),
               trailing: info.comments.isEmpty ? nil : AnyView(
                Button(model.showRawComments ? L("projects2.panel.hide_raw") : L("projects2.panel.show_raw")) { model.toggleRawComments() }
                    .buttonStyle(.plain).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.accent)))
        if model.showRawComments {
            Text(model.rawComments).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.ramp.ink2)
                .textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.ramp.surfaceSunk))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.ramp.hairline, lineWidth: 1))
        } else if info.comments.isEmpty {
            Text(L("projects2.panel.no_comments")).font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10).padding(.horizontal, 10)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(theme.ramp.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(info.threads, id: \.root) { t in thread(t, cur) }
            }
        }
    }

    private func thread(_ t: QVCommentThread, _ cur: P2PanelRow?) -> some View {
        let ramp = theme.ramp
        let folded = t.resolved && !model.expandedThreads.contains(t.root)
        let root = model.comment(t.root)
        let n = (root == nil ? 0 : 1) + t.replies.count
        return VStack(alignment: .leading, spacing: 0) {
            if folded, let root {
                Button { model.toggleThread(t.root) } label: {
                    Text("✓ " + L("projects2.comment.resolved_line", root.author, String(root.body.replacingOccurrences(of: "\n", with: " ").prefix(48)), n))
                        .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 8).fill(cur == .comment(t.root) ? theme.accent.opacity(0.08) : .clear))
                .id("row-c-" + t.root)
            } else {
                if t.rootMissing {
                    Text(L("projects2.comment.root_missing")).font(.system(size: LumiType.xxs)).italic().foregroundStyle(ramp.ink3).padding(.bottom, 4)
                } else if let root {
                    message(root, reply: false, on: cur == .comment(root.id), resolved: t.resolved)
                }
                ForEach(t.replies, id: \.self) { id in
                    if let c = model.comment(id) { message(c, reply: true, on: cur == .comment(id), resolved: t.resolved) }
                }
            }
        }
        .padding(folded ? 0 : 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(folded ? .clear : ramp.surface3))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(ramp.hairline, style: StrokeStyle(lineWidth: 1, dash: folded ? [4, 3] : [])))
    }

    private func message(_ c: QVComment, reply: Bool, on: Bool, resolved: Bool) -> some View {
        let ramp = theme.ramp
        let agentTone = theme.toneIcon("secondary")
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 9) {
                Text(String(c.author.prefix(1)).uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.background)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(c.agent ? agentTone : theme.accent))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("@" + c.author).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                        if c.agent {
                            Text(L("projects2.comment.agent")).font(.system(size: 10, design: .monospaced)).foregroundStyle(agentTone)
                                .padding(.horizontal, 4)
                                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(agentTone.opacity(0.4), lineWidth: 1))
                        }
                        if c.edited { Text(L("projects2.comment.edited")).font(.system(size: 10)).foregroundStyle(ramp.ink3) }
                        Spacer(minLength: 0)
                        Text(P2CommentTime.relative(c.at)).font(.system(size: 11)).foregroundStyle(ramp.ink3)
                    }
                    Text(P2CommentTime.markdown(c.body, theme: theme))
                        .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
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
            .font(.system(size: 11.5)).foregroundStyle(ramp.ink3)
            .padding(.leading, 33)
        }
        .padding(.vertical, 4)
        .padding(.leading, reply ? 12 : 0)
        .overlay(alignment: .leading) { if reply { Rectangle().fill(ramp.hairline).frame(width: 2) } }
        .padding(.leading, reply ? 16 : 0)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? theme.accent.opacity(0.08) : .clear).padding(-3))
        .contentShape(Rectangle())
        .onTapGesture { model.panelRowClicked(.comment(c.id)) }
        .id("row-c-" + c.id)
    }

    // MARK: composer

    private var composer: some View {
        P2Composer(model: model).id("composer").padding(.top, 12)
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
                    .frame(minHeight: 44, maxHeight: 120)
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
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(ramp.ink3)
                Spacer()
                Button(L("projects2.comment.send")) { model.sendComment() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.background)
                    .padding(.horizontal, 12).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.accent.opacity(model.composerText.isEmpty ? 0.5 : 1)))
                    .disabled(model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .lumiHintTarget("\(P2PanelHints.prefix(model)).send", action: { [model] in model.sendComment() })
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ramp.surfaceSunk))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(focused ? theme.accent.opacity(0.55) : ramp.hairline, lineWidth: 1))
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
