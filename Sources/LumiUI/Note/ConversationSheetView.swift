import SwiftUI
import LumiKit

// The conversation sheet (SPEC-QUADRO-VIVO §10.5). It rises from the line
// over the bottom of the same column, with the column's own surface, a
// hairline top edge, no shadow and no scrim. Level 1 lists the open
// threads (newest activity first, then "N resolvidas"); level 2 is one
// thread with its actions once at its end; the composer exists only while
// composing. Keys live in `NoteConversation`; this draws and reports.

public extension EnvironmentValues {
    /// The surface of the column a sheet rises in (the issue panel's, the
    /// pane's): the sheet takes it, so it reads as the same column.
    @Entry var noteColumnSurface: Color? = nil
}

/// The sheet's height for a column: its content, at least 3 rows, at most
/// `min(60 %, column − 160)`; a narrow column (< 360 wide or < 480 tall)
/// gets all of it.
public enum ConversationSheetSize {
    public static func narrow(width: CGFloat, height: CGFloat) -> Bool { width < 360 || height < 480 }

    public static func maxHeight(width: CGFloat, height: CGFloat) -> CGFloat {
        narrow(width: width, height: height) ? height : max(120, min(0.6 * height, height - 160))
    }
}

public struct ConversationSheetView: View {
    @Bindable var conversation: NoteConversation
    /// The column the sheet sits in.
    let column: CGSize
    /// The keyboard is in the sheet (key caps show).
    var keyboard = true
    var hintPrefix: String?
    /// Reports the sheet's height (the note behind gains that padding).
    var onHeight: ((CGFloat) -> Void)?

    public init(conversation: NoteConversation, column: CGSize, keyboard: Bool = true, hintPrefix: String? = nil,
                onHeight: ((CGFloat) -> Void)? = nil) {
        self.conversation = conversation
        self.column = column
        self.keyboard = keyboard
        self.hintPrefix = hintPrefix
        self.onHeight = onHeight
    }

    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @Environment(\.noteColumnSurface) private var surface
    @State private var contentHeight: CGFloat = 0

    public var body: some View {
        let ramp = theme.ramp
        let maxH = ConversationSheetSize.maxHeight(width: column.width, height: column.height)
        let narrow = ConversationSheetSize.narrow(width: column.width, height: column.height)
        VStack(alignment: .leading, spacing: 0) {
            head
            ScrollViewReader { proxy in
                ScrollView {
                    levelBody
                        .id(levelKey)
                        // a level change swaps at once; the new one slides 8 pt in
                        .transition(motion.allowed ? .asymmetric(insertion: .offset(x: levelKey == "list" ? -8 : 8).combined(with: .opacity),
                                                                 removal: .identity) : .opacity)
                        .padding(.horizontal, 14).padding(.bottom, 10)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: narrow ? nil : min(max(contentHeight, 90), maxH - 40 - (conversation.composing ? 120 : 0)))
                .onChange(of: conversation.cursor) { _, c in withAnimation(motion.animation(.snappy)) { proxy.scrollTo("row-\(c)") } }
            }
            if conversation.composing {
                ConversationComposer(conversation: conversation, hintPrefix: hintPrefix)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: narrow ? .infinity : nil, alignment: .top)
        .background(surface ?? theme.background)
        .overlay(alignment: .top) { Rectangle().fill(ramp.hairline).frame(height: 1) }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight?($0) }
        .animation(motion.animation(.snappy) ?? .linear(duration: 0.1), value: levelKey)
        .animation(motion.animation(.snappy), value: conversation.rows)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("note.sheet.title"))
    }

    private var levelKey: String {
        if case let .thread(r) = conversation.level { return "t-" + r }
        return "list"
    }

    // MARK: head

    @ViewBuilder
    private var head: some View {
        let ramp = theme.ramp
        HStack(spacing: 12) {
            if case .thread = conversation.level {
                link("‹ " + L("note.sheet.title"), id: "back", help: L("note.sheet.back")) { conversation.back() }
            } else {
                Text(L("note.sheet.title")).foregroundStyle(ramp.ink2)
            }
            Spacer(minLength: 0)
            if case .list = conversation.level, !conversation.comments.isEmpty {
                link(conversation.showRaw ? L("note.sheet.threads") : L("note.sheet.raw"), id: "raw") { conversation.toggleRaw() }
            }
            link("×", id: "close", help: L("note.sheet.close")) { conversation.close() }
                .font(.system(size: 15))
        }
        .font(.system(size: LumiType.xs))
        .foregroundStyle(ramp.ink3)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 6)
    }

    @ViewBuilder
    private func link(_ title: String, id: String, help: String? = nil, _ action: @escaping () -> Void) -> some View {
        let b = Button(action: action) { Text(title) }.buttonStyle(.plain).help(help ?? title)
        if let hintPrefix { b.lumiHintTarget("\(hintPrefix).sheet.\(id)", action: action) } else { b }
    }

    // MARK: levels

    @ViewBuilder
    private var levelBody: some View {
        if conversation.showRaw, case .list = conversation.level {
            Text(conversation.raw).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.ramp.ink2)
                .textSelection(.enabled).padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if case let .thread(r) = conversation.level, let t = conversation.thread(r) {
            thread(t)
        } else {
            list
        }
    }

    @ViewBuilder
    private var list: some View {
        let rows = conversation.rows
        VStack(alignment: .leading, spacing: 0) {
            let alone = conversation.queuedAlone, elsewhere = conversation.refusedElsewhere
            if rows.isEmpty, alone.isEmpty, elsewhere.isEmpty {
                Text(L("note.sheet.empty")).font(.system(size: LumiType.sm)).foregroundStyle(theme.ramp.ink3)
                    .padding(.horizontal, 6).padding(.vertical, 8)
            }
            ForEach(Array(rows.enumerated()), id: \.element) { i, row in
                listRow(i, row).id("row-\(i)")
            }
            ForEach(alone) { unsent($0) }
            ForEach(elsewhere) { unsent($0, elsewhere: true) }
        }
    }

    @ViewBuilder
    private func listRow(_ i: Int, _ row: NoteConversation.Row) -> some View {
        let ramp = theme.ramp
        let on = keyboard && !conversation.composing && conversation.cursor == i
        let content: AnyView = {
            switch row {
            case let .resolved(n):
                return AnyView(Text((conversation.showResolved ? "▾ " : "▸ ") + L("note.conv.resolved", n))
                    .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3))
            case let .thread(r):
                guard let t = conversation.thread(r) else { return AnyView(EmptyView()) }
                let root = conversation.comment(t.root)
                let n = t.replies.count
                return AnyView(HStack(spacing: 8) {
                    if t.resolved {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.toneIcon("success"))
                            .frame(width: 18)
                    } else {
                        ConversationDisc(author: root?.author ?? "", agent: root?.agent ?? false, size: 18)
                    }
                    Text("@" + (root?.author ?? "")).font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink1).fixedSize()
                    Text(root.map { Self.excerpt($0.body) } ?? L("note.sheet.removed"))
                        .font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink2).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text((n > 0 ? "↳ \(n) · " : "") + P2CommentTime.relative(conversation.lastAt(t)))
                        .font(.system(size: LumiType.xs).monospacedDigit()).foregroundStyle(ramp.ink3).fixedSize()
                }
                .opacity(t.resolved ? 0.6 : 1))
            }
        }()
        let b = content
            .padding(.horizontal, 6).frame(minHeight: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? ramp.accentWash : .clear))
            .contentShape(Rectangle())
            .onTapGesture { conversation.tap(i) }
        if let hintPrefix { b.lumiHintTarget("\(hintPrefix).sheet.row.\(i)", action: { conversation.tap(i) }) } else { b }
    }

    private func unsent(_ q: UnsentOp, elsewhere: Bool = false) -> some View {
        UnsentRowView(op: q, elsewhere: elsewhere, canSend: conversation.canComment, hintPrefix: hintPrefix.map { $0 + ".sheet" },
                      retry: { conversation.retry(q) }, discard: { conversation.discard(q) })
    }

    /// The first line with text, without its block markers (`##`, `>`, `-`).
    static func excerpt(_ body: String) -> String {
        let line = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return String(line.drop { "#>-*+ ".contains($0) })
    }

    private func thread(_ t: QVCommentThread) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 2) {
            if t.rootMissing {
                Text(L("note.sheet.removed")).italic().font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
                    .padding(.horizontal, 6).padding(.vertical, 4)
            }
            ForEach(conversation.messages(t), id: \.id) { c in
                ConversationMessage(comment: c, fresh: conversation.fresh == c.id, unverified: conversation.unverified.contains(c.id), done: { conversation.clearFresh() })
            }
            ForEach(conversation.queued(in: t)) { unsent($0) }
            HStack(spacing: 16) {
                Spacer(minLength: 0)
                action("r", L("projects2.comment.reply"), id: "reply") { conversation.beginCompose(reply: t.root) }
                action("x", L(t.resolved ? "projects2.comment.reopen" : "projects2.comment.resolve"), id: "resolve") {
                    conversation.resolveToggle()
                }
            }
            .padding(.horizontal, 6).padding(.top, 2).padding(.bottom, 6)
        }
    }

    @ViewBuilder
    private func action(_ key: String, _ title: String, id: String, _ run: @escaping () -> Void) -> some View {
        let b = Button(action: run) {
            HStack(spacing: 4) {
                if keyboard { P2Kbd(key) }
                Text(title)
            }
            .font(.system(size: LumiType.xs)).foregroundStyle(theme.ramp.ink3)
        }
        .buttonStyle(.plain)
        if let hintPrefix { b.lumiHintTarget("\(hintPrefix).sheet.\(id)", action: run) } else { b }
    }
}

/// An author's initial disc (accent; agents in `secondary` with `✦`).
struct ConversationDisc: View {
    let author: String
    var agent = false
    var size: CGFloat = 22
    @Environment(\.theme) private var theme

    var body: some View {
        Text(agent ? "✦" : String(author.prefix(1)).uppercased())
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(theme.background)
            .frame(width: size, height: size)
            .background(Circle().fill(agent ? theme.toneIcon("secondary") : theme.accent))
    }
}

/// One message of a thread: disc, `@author` (+ agente), time (· editado),
/// the body rendered by the shared renderer at panel scale.
struct ConversationMessage: View {
    let comment: QVComment
    var fresh = false
    /// The server's ledger does not back this author (§10.5, `comment.list`).
    var unverified = false
    let done: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @State private var flash = 0.0

    var body: some View {
        let ramp = theme.ramp
        let c = comment
        HStack(alignment: .top, spacing: 10) {
            ConversationDisc(author: c.author, agent: c.agent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("@" + c.author).foregroundStyle(ramp.ink1)
                    if c.agent { Text(L("projects2.comment.agent")).font(.system(size: 10.5)).foregroundStyle(theme.toneText("secondary")) }
                    Text("· " + P2CommentTime.relative(c.at) + (c.edited ? " · " + L("projects2.comment.edited") : "")).foregroundStyle(ramp.ink3)
                    if unverified {
                        Text(L("note.sheet.unverified")).font(.system(size: 10.5)).foregroundStyle(theme.toneText("warning"))
                            .help(L("note.sheet.unverified_help"))
                    }
                }
                .font(.system(size: LumiType.xs))
                CompactProse(text: c.body, scale: 0.9)
                    .environment(\.markdownEmbedCompact, true)
                    .environment(\.markdownHeadingsCompact, true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.accent.opacity(0.24 * flash)))
        .onAppear {
            guard fresh else { return }
            flash = 1
            withAnimation(.easeOut(duration: LumiDuration.flash)) { flash = 0 }
            done()
        }
    }
}

/// The composer at the sheet's foot (§10.5): 1 to 8 lines, `⌘⏎` sends,
/// `Enter` is a new line, `Esc` leaves (the draft stays); `@` lists the
/// book's members. An empty body shakes the box once.
struct ConversationComposer: View {
    @Bindable var conversation: NoteConversation
    var hintPrefix: String?
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotionPolicy) private var motion
    @FocusState private var focused: Bool
    @State private var shakeX: CGFloat = 0

    var body: some View {
        let ramp = theme.ramp
        let mentions = conversation.mentions
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let re = conversation.replyTo {
                    Text(L("projects2.comment.replying", conversation.comment(re)?.author ?? ""))
                    Button("×") { conversation.dropReply() }.buttonStyle(.plain).help(L("note.compose.to_new"))
                } else {
                    Text(L("note.compose.new", conversation.me))
                }
            }
            .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink3)
            ZStack(alignment: .topLeading) {
                if conversation.draft.isEmpty {
                    Text(L("note.compose.placeholder")).font(.system(size: LumiType.sm)).foregroundStyle(ramp.ink3)
                        .padding(.horizontal, 5).padding(.top, 1).allowsHitTesting(false)
                }
                TextEditor(text: $conversation.draft)
                    .font(.system(size: LumiType.sm))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 21, maxHeight: 8 * 21)
                    .fixedSize(horizontal: false, vertical: true)
                    .focused($focused)
                    .onKeyPress(phases: .down) { key(mentions, $0) }
                    .lumiOnExit {
                        if !mentions.isEmpty { conversation.closeMention() } else { conversation.leaveComposer(); focused = false }
                    }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ramp.surfaceSunk))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(focused ? theme.accent : ramp.hairline, lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if !mentions.isEmpty { mentionList(mentions).alignmentGuide(.top) { $0[.bottom] + 4 } }
            }
            .offset(x: shakeX)
            HStack(spacing: 12) {
                Text(L("note.compose.keys"))
                Spacer(minLength: 0)
                let send = Button(L("projects2.comment.send")) { conversation.send() }
                    .buttonStyle(.plain).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(theme.toneText("accent"))
                if let hintPrefix { send.lumiHintTarget("\(hintPrefix).sheet.send", action: { conversation.send() }) } else { send }
            }
            .font(.system(size: 11)).foregroundStyle(ramp.ink3)
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 10)
        .overlay(alignment: .top) { Rectangle().fill(ramp.hairline).frame(height: 1) }
        .onAppear { focused = true }
        .onChange(of: focused) { _, f in if !f { conversation.flush() } }
        .onChange(of: conversation.shake) { _, _ in shake() }
    }

    /// `⌘⏎` sends; with the mention list open, `↓ ↑ Ctrl-n Ctrl-p Tab Enter` act on it.
    private func key(_ mentions: [String], _ press: KeyPress) -> KeyPress.Result {
        if press.key == .return, press.modifiers.contains(.command) { conversation.send(); return .handled }
        guard !mentions.isEmpty else { return .ignored }
        let ctrl = press.modifiers.contains(.control)
        switch press.key {
        case .downArrow: conversation.moveMention(1)
        case .upArrow: conversation.moveMention(-1)
        case .tab, .return: conversation.acceptMention()
        case KeyEquivalent("n") where ctrl: conversation.moveMention(1)
        case KeyEquivalent("p") where ctrl: conversation.moveMention(-1)
        default: return .ignored
        }
        return .handled
    }

    private func mentionList(_ names: [String]) -> some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                Text("@" + n).font(.system(size: LumiType.sm)).foregroundStyle(i == conversation.mentionCursor ? ramp.ink1 : ramp.ink2)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .frame(minWidth: 200, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 5).fill(i == conversation.mentionCursor ? ramp.accentWash : .clear))
                    .onTapGesture { conversation.mentionCursor = i; conversation.acceptMention() }
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ramp.surface2))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ramp.hairline, lineWidth: 1))
        .fixedSize()
    }

    /// Once, on snappy; Reduce Motion: none.
    private func shake() {
        guard motion.allowed else { return }
        let steps: [CGFloat] = [-5, 4, -2.5, 1, 0]
        for (i, x) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.07) {
                withAnimation(.easeOut(duration: 0.07)) { shakeX = x }
            }
        }
    }
}

/// A note column with its conversation line pinned to the bottom and the
/// sheet rising over it (§10.5). The note behind keeps scrolling: the
/// line and the sheet are a bottom inset, so its last lines stay reachable.
public struct ConversationColumn: ViewModifier {
    let conversation: NoteConversation
    var lineFocused = false
    /// The keyboard is in the sheet (key caps show).
    var keyboard = true
    var hintPrefix: String?
    /// The reading measure of a whole note (nil: the column's width).
    var measure: CGFloat?
    let tapLine: () -> Void

    public init(conversation: NoteConversation, lineFocused: Bool = false, keyboard: Bool = true, hintPrefix: String? = nil,
                measure: CGFloat? = nil, tapLine: @escaping () -> Void) {
        self.conversation = conversation
        self.lineFocused = lineFocused
        self.keyboard = keyboard
        self.hintPrefix = hintPrefix
        self.measure = measure
        self.tapLine = tapLine
    }

    @Environment(\.lumiMotionPolicy) private var motion
    @State private var column: CGSize = .zero

    public func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { column = $0 }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ZStack(alignment: .bottom) {
                    if conversation.isOpen {
                        ConversationSheetView(conversation: conversation, column: column, keyboard: keyboard, hintPrefix: hintPrefix)
                            .frame(maxWidth: measure.map { $0 + 48 } ?? .infinity)
                            // rises on snappy (translate only, the text never
                            // reflows), leaves on exit; Reduzido: a dissolve
                            .transition(motion.allowed
                                        ? .asymmetric(insertion: .move(edge: .bottom), removal: .opacity.animation(motion.exit ?? .default))
                                        : .opacity.animation(.linear(duration: 0.1)))
                    } else {
                        ConversationLineView(conversation: conversation, focused: lineFocused,
                                             hintID: hintPrefix.map { $0 + ".conversation" }, tap: tapLine)
                            .padding(.horizontal, measure == nil ? 10 : 24)
                            .frame(maxWidth: measure.map { $0 + 48 } ?? .infinity)
                    }
                }
                .frame(maxWidth: .infinity)
                .animation(motion.animation(.snappy) ?? .linear(duration: 0.1), value: conversation.isOpen)
            }
    }
}
