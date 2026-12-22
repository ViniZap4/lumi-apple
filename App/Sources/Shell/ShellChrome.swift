import SwiftUI
import LumiKit
import LumiUI

/// Minimal top line: the book chip (name, account, sync dot; opens the
/// switcher), then `folder / note`. On macOS it lives in the (glass-free)
/// window toolbar band next to the traffic lights; elsewhere it forms a
/// line on top.
struct ShellTopLine: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            ShellBookChip()
            ExplorerButton()
            ShellBreadcrumb(omitBook: true)
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 14)
        .frame(height: ShellMetrics.topLineHeight)
        .background(theme.background)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

struct ShellBreadcrumb: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    /// macOS toolbar, single pane: the open note's folder and title
    /// (click → rename) follow the book, since there is no note bar.
    var showsNote = false
    /// The book chip leads the bar: the crumbs start at the folder.
    var omitBook = false

    private var noteInline: Bool { showsNote && appState.isNoteOpen && !appState.isSplit }

    var body: some View {
        HStack(spacing: 6) {
            let crumbs = segments
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, seg in
                if i > 0 {
                    Text("/")
                        .font(ShellFont.chrome)
                        .foregroundStyle(theme.textDim.opacity(0.6))
                }
                HStack(spacing: 4) {
                    // A styled folder segment leads with its icon (§7.5).
                    if let st = seg.style { KindIconView(st.icon, tone: st.tone, size: 10) }
                    Text(seg.name)
                        .font(i == crumbs.count - 1 && !noteInline ? ShellFont.chromeBold : ShellFont.chrome)
                        .foregroundStyle(i == crumbs.count - 1 && !noteInline ? theme.text : theme.textDim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(i == crumbs.count - 1 ? 1 : 0)
            }
            if noteInline {
                if !crumbs.isEmpty {
                    Text("/")
                        .font(ShellFont.chrome)
                        .foregroundStyle(theme.textDim.opacity(0.6))
                }
                NoteTitleControl()
                    .layoutPriority(2)
            } else {
                presence
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var segments: [(name: String, style: KindIconStyle?)] {
        guard let book = appState.openBook else { return omitBook ? [] : [("lumi", nil)] }
        var out: [(name: String, style: KindIconStyle?)] = omitBook ? [] : [(book.name, nil)]
        if appState.isNoteOpen {
            // The note bar shows the folder and the title.
            return out
        } else {
            let dir = appState.explorer.nav.dir
            if !dir.isEmpty {
                out += appState.folderCrumbs(dir).map { c in (c.name, c.icon.map { KindIconStyle(icon: $0, tone: c.tone) }) }
            }
        }
        return out
    }

    @ViewBuilder
    private var presence: some View {
        let peers = appState.selectedRemoteNoteID != nil ? appState.remoteVaultsStore.openNotePresence : []
        if !peers.isEmpty {
            HStack(spacing: 4) {
                ForEach(peers.prefix(3)) { peer in
                    Circle().fill(Color(hex: peer.color)).frame(width: 6, height: 6)
                        .help(peer.name)
                }
                Text(peers.count == 1 ? peers[0].name : L("shell.peers_here", peers.count))
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
            }
            .padding(.leading, 8)
        }
    }
}

struct ShellSyncDot: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var showDetails = false

    var body: some View {
        if let book = appState.openBook ?? appState.books.activeBook {
            Button {
                showDetails.toggle()
            } label: {
                BookStatusDot(status: appState.sync.status(for: book), size: 7, pulse: appState.remotePulse)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(book.name): \(appState.sync.status(for: book).label)")
            .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                BookDetailsPanel(book: book)
                    .environment(appState)
                    .environment(\.theme, theme)
            }
        }
    }
}

/// The one bottom bar (web `.statusbar`): the command legend on the left
/// (fitted, clickable; off with `showKeybindsBar`), and on the right,
/// compact, the mode pill, zoom, counts and sync. Without the legend the
/// context (path / filter) fills the left instead.
struct ShellStatusLine: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            if appState.preferences.showKeybindsBar {
                LegendLine(items: appState.legendItems, pending: appState.legendPending) { appState.runLegendAction($0) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(L("shell.legend_a11y"))
                    .transition(appState.transition(.opacity))
            } else {
                Text(context)
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
            }
            HStack(spacing: 10) {
                // Mode pill (web `.sb-mode`): the mode's colour on a 16% tint.
                Text(modeLabel)
                    .font(ShellFont.mode)
                    .tracking(0.6)
                    .foregroundStyle(modeColor)
                    .padding(.horizontal, 7)
                    .frame(height: 16)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(modeColor.opacity(0.16)))
                    // The pill morphs between modes (width, colour, letters).
                    .contentTransition(appState.motionEnabled ? .interpolate : .identity)
                    .animation(appState.animation(.travel), value: modeLabel)
                if appState.isZoomed, !appState.showFloatingExplorer { ZoomBadge() }
                ForEach(Array(right.enumerated()), id: \.offset) { _, item in
                    Text(item)
                        .font(ShellFont.small)
                        .foregroundStyle(theme.textDim)
                        .lineLimit(1)
                        .fixedSize()
                }
                let left = appState.unsentShown
                if left.count > 0 {
                    Button { appState.openUnsentList() } label: {
                        Text(L("sync.list.status", left.count)).font(ShellFont.small)
                            .foregroundStyle(left.refused ? theme.toneText("warning") : theme.textDim).fixedSize()
                    }
                    .buttonStyle(.plain)
                    .help(L("sync.list.title"))
                }
                if let book = appState.openBook {
                    let status = appState.sync.status(for: book)
                    HStack(spacing: 4) {
                        BookStatusDot(status: status, size: 6)
                        Text(syncLabel(status))
                            .font(ShellFont.small)
                            .foregroundStyle(statusColor(status))
                            .fixedSize()
                    }
                }
            }
            .fixedSize()
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(height: ShellMetrics.statusLineHeight)
        .background(theme.overlayBackground.opacity(0.55))
        .overlay(alignment: .top) { Hairline() }
        .animation(appState.animation(.standard), value: appState.preferences.showKeybindsBar)
    }

    private var modeLabel: String {
        if appState.bookSwitcher != nil { return L("shell.mode.books") }
        if appState.showFloatingExplorer { return L("shell.mode.browse") }
        if let leaf = appState.focusedSecondary {
            guard appState.paneView(leaf).isEditing else { return L("shell.mode.read") }
            guard appState.preferences.vimEnabled else { return L("shell.mode.edit") }
            let s = appState.paneVim[leaf] ?? VimStatus()
            if s.mode == .normal, s.pending.op != nil { return "O-PENDING" }
            return s.mode.shortLabel
        }
        if appState.focusedPane == .preview { return L("shell.mode.preview") }
        if appState.focusedPane == .sidebar { return L("shell.mode.books") }
        switch appState.surface {
        case .empty: return L("shell.mode.home")
        case .explorer: return appState.explorer.prompt != nil ? "PROMPT" : "BROWSE"
        case .reader: return L("shell.mode.read")
        case .editor:
            guard appState.preferences.vimEnabled else { return L("shell.mode.edit") }
            let s = appState.liveVimStatus
            if s.insertOneShot, s.mode == .normal { return "(INSERT)" }
            if s.mode == .normal, s.pending.op != nil { return "O-PENDING" }
            return s.mode.shortLabel
        }
    }

    private var modeColor: Color {
        if appState.showFloatingExplorer || appState.bookSwitcher != nil { return theme.accent }
        if let leaf = appState.focusedSecondary {
            guard appState.paneView(leaf).isEditing else { return theme.info }
            return (appState.paneVim[leaf]?.mode ?? .normal).chromeColor(theme)
        }
        if appState.focusedPane == .preview { return theme.info }
        if appState.focusedPane == .sidebar { return theme.accent }
        switch appState.surface {
        case .empty: return theme.textDim
        case .explorer: return theme.accent
        case .reader: return theme.info
        case .editor:
            return appState.liveVimMode.chromeColor(theme)
        }
    }

    private var context: String {
        if appState.showFloatingExplorer {
            let nav = appState.explorer.nav
            let dir = nav.dir.isEmpty ? "/" : "/" + nav.dir
            return nav.filter.isEmpty ? dir : L("shell.context.filter", dir, nav.filter)
        }
        switch appState.surface {
        case .empty: return L("shell.context.home")
        case .explorer:
            return appState.openBook.map { L("shell.context.book", $0.name) } ?? ""
        case .reader, .editor:
            let path = appState.panePath(appState.focusedLeaf) ?? ""
            return appState.isSplit ? L("shell.context.pane", path, paneIndex, appState.visibleLayout.notePanes.count) : path
        }
    }

    private var paneIndex: Int {
        (appState.visibleLayout.leaves.firstIndex(of: appState.focusedLeaf) ?? 0) + 1
    }

    private var right: [String] {
        switch appState.surface {
        case .empty: return []
        case .explorer:
            let nav = appState.explorer.nav
            var out: [String] = []
            guard appState.showFloatingExplorer else {
                if appState.openBookPendingCount > 0 { out.append(L("shell.status.pending", appState.openBookPendingCount)) }
                return out
            }
            if let cached = appState.remoteVaultsStore.staleListingDate, appState.remoteVaultsStore.isOffline,
               !appState.explorer.isLocal {
                out.append(L("shell.status.offline_list", L10n.relative(cached)))
            }
            if appState.openBookPendingCount > 0 { out.append(L("shell.status.pending", appState.openBookPendingCount)) }
            if appState.explorer.yanked != nil { out.append(L("shell.status.yanked")) }
            if nav.showHidden { out.append(L("shell.status.hidden")) }
            let n = nav.entries.count
            out.append(n == 0 ? "0/0" : "\(nav.cursor + 1)/\(n)")
            return out
        case .reader, .editor:
            var out: [String] = []
            if appState.surface == .editor, let r = appState.liveVimStatus.recording {
                out.append(L("shell.status.recording", String(r)))
            }
            if appState.selectedRemoteNoteID != nil {
                out.append(livePhase)
                if !appState.can(NoteCapability.edit) { out.append(L("shell.status.read_only")) }
            } else if appState.editor.isDirty {
                out.append(L("shell.status.modified"))
            }
            let words = MarkdownText.wordCount(appState.openNoteText)
            let minutes = MarkdownText.readingMinutes(words: words)
            out.append(minutes > 0 ? L("shell.status.words_read", L("shell.status.words", words), minutes) : L("shell.status.words", words))
            return out.filter { !$0.isEmpty }
        }
    }

    private var livePhase: String {
        guard let s = appState.remoteVaultsStore.openSession, !s.isDestroyed else { return "" }
        switch s.phase {
        case .live: return s.peers.isEmpty ? L("shell.phase.live") : L("shell.phase.live_peers", s.peers.count + 1)
        case .syncing: return L("shell.phase.syncing")
        case .connecting: return L("shell.phase.connecting")
        case .offline: return s.hasPendingLocalChanges ? L("shell.phase.offline_pending") : L("shell.phase.offline")
        case .closed: return L("shell.phase.closed")
        }
    }

    private func syncLabel(_ s: BookSyncStatus) -> String { s.label }

    private func statusColor(_ s: BookSyncStatus) -> Color {
        switch s {
        case .error: return theme.error
        case .needsSignIn: return theme.warning
        default: return theme.textDim
        }
    }

}

extension VimMode {
    var shortLabel: String {
        switch self {
        case .normal: return "NORMAL"
        case .insert: return "INSERT"
        case .replace: return "REPLACE"
        case let .visual(kind, _):
            switch kind {
            case .characterwise: return "VISUAL"
            case .linewise: return "V-LINE"
            case .block: return "V-BLOCK"
            }
        case .commandLine: return "COMMAND"
        }
    }

    /// Mode colour for the status pill (web `.sb-mode`): normal primary,
    /// insert accent, visual secondary, replace error, command warning.
    func chromeColor(_ theme: ThemeTokens) -> Color {
        switch self {
        case .insert: return theme.accent
        case .replace: return theme.error
        case .visual: return theme.secondary
        case .commandLine: return theme.warning
        case .normal: return theme.primary
        }
    }
}

/// Transient message + persistent decisions (federation) in the bottom
/// trailing corner. Fixed max width, at most two lines — never wraps one
/// syllable per line.
struct ShellToastOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let notice = appState.sync.pendingNotices.first {
                federation(notice)
            }
            // Toasts slide up and stack with weight: the newest lands on
            // bouncy, older ones settle back (smaller, dimmer) on gentle
            // — stack physics, not a list. Errors shake once.
            let toasts = appState.toasts
            ForEach(Array(toasts.enumerated()), id: \.element.id) { i, toast in
                let depth = Double(toasts.count - 1 - i)
                HStack(spacing: 8) {
                    Circle().fill(color(toast.tone)).frame(width: 6, height: 6)
                        .lumiEnter(.pop, spring: .bouncy, delay: 0.06)
                    Text(toast.text)
                        .font(ShellFont.chrome)
                        .foregroundStyle(theme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let action = toast.action {
                        Button(action.title) {
                            appState.toasts.removeAll { $0.id == toast.id }
                            action.run()
                        }
                        .buttonStyle(.borderless)
                        .font(ShellFont.chrome.weight(.semibold))
                        .foregroundStyle(theme.toneText("accent"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: 380, alignment: .leading)
                .lumiGlass(theme: theme, radius: 18, level: .menu, accentEdge: false)
                .scaleEffect(1 - 0.035 * min(3, depth), anchor: .bottomTrailing)
                .opacity(1 - 0.18 * min(3, depth))
                .lumiShake(trigger: toast.id, onAppear: toast.tone == .error)
                .onTapGesture { appState.toasts.removeAll { $0.id == toast.id } }
                .transition(appState.transition(.asymmetric(
                    insertion: .modifier(active: ToastIn(p: 0), identity: ToastIn(p: 1)),
                    removal: .move(edge: .trailing).combined(with: .opacity).animation(appState.motionPolicy.exit))))
            }
        }
        .padding(.trailing, 14)
        .padding(.bottom, ShellMetrics.statusLineHeight + 10)
        .animation(appState.animation(.settle), value: appState.toasts)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: LumiRadius.md, style: .continuous)
            .fill(theme.overlayBackground)
            .lumiElevation(.menu, radius: LumiRadius.md, ramp: theme.ramp)
    }

    private func color(_ tone: ShellToast.Tone) -> Color {
        switch tone {
        case .info: return theme.info
        case .success: return theme.success
        case .warning: return theme.warning
        case .error: return theme.error
        }
    }

    private func federation(_ notice: FederationNotice) -> some View {
        let also = notice.alsoOn.map { ServerURL.displayHost($0.serverURL) }.joined(separator: ", ")
        let via = ServerURL.displayHost(notice.syncsVia.serverURL)
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("shell.federation.notice", also, via))
                .font(ShellFont.chrome)
                .foregroundStyle(theme.text)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button(L("shell.federation.keep")) { appState.sync.pendingNotices.removeFirst() }
                Menu(L("shell.federation.switch")) {
                    ForEach(notice.alsoOn, id: \.self) { alt in
                        Button(alt.description) {
                            appState.sync.pendingNotices.removeFirst()
                            Task { await appState.switchServer(notice.bookID, to: alt) }
                        }
                    }
                }
                .fixedSize()
            }
            .buttonStyle(.plain)
            .font(ShellFont.chromeBold)
            .foregroundStyle(theme.primary)
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(card)
    }
}

/// Toast entrance: up 16 pt from below, scale 0.96 → 1.
struct ToastIn: ViewModifier {
    let p: Double
    func body(content: Content) -> some View {
        content
            .offset(y: 16 * (1 - p))
            .scaleEffect(0.96 + 0.04 * p, anchor: .bottomTrailing)
            .opacity(p)
    }
}
