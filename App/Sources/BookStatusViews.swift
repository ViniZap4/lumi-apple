import SwiftUI
import LumiKit
import LumiUI

/// Status glyph for one book (SPEC-LIVROS §4.1 "Indicador" column):
/// folder (local), amber dot (sign in), red dot (error), hollow grey dot
/// (offline), pulsing dot (syncing), lock (read-only), green dot (up to date).
struct BookStatusDot: View {
    let status: BookSyncStatus
    var size: CGFloat = 8
    /// Bumped on a remote change: a ring pulses out once.
    var pulse: Int = 0
    @Environment(\.theme) private var theme
    @Environment(\.lumiMotion) private var motion
    @State private var ring: CGFloat = 1
    @State private var ringOpacity: Double = 0

    var body: some View {
        Group {
            switch status {
            case .local:
                Image(systemName: "folder")
                    .font(.system(size: size + 3))
                    .foregroundStyle(theme.textDim)
            case .readOnly:
                Image(systemName: "lock.fill")
                    .font(.system(size: size + 2))
                    .foregroundStyle(theme.textDim)
            case .offline:
                Circle().stroke(theme.textDim, lineWidth: 1.5).frame(width: size, height: size)
            case .needsSignIn:
                Circle().fill(theme.warning).frame(width: size, height: size)
            case .error:
                Circle().fill(theme.error).frame(width: size, height: size)
            case .syncing:
                if motion {
                    // Breathes while syncing: a Core Animation loop
                    // (<= 30 fps, frozen while occluded or inactive).
                    AmbientLayer(.circle(theme.info),
                                 loop: AmbientLoop([.opacity(from: 1, to: 0.3), .scale(from: 1, to: 0.85)], duration: 0.8))
                        .frame(width: size, height: size)
                } else {
                    Circle().fill(theme.info).frame(width: size, height: size)
                }
            case .upToDate:
                Circle().fill(theme.success).frame(width: size, height: size)
            }
        }
        .frame(width: size + 6, height: size + 6)
        .overlay {
            Circle()
                .stroke(theme.info, lineWidth: 1.2)
                .frame(width: size, height: size)
                .scaleEffect(ring)
                .opacity(ringOpacity)
                .allowsHitTesting(false)
        }
        .onChange(of: pulse) { _, _ in
            // A remote change arrived: one soft ring.
            guard motion else { return }
            ring = 1
            ringOpacity = 0.8
            withAnimation(.easeOut(duration: LumiDuration.flash)) {
                ring = 2.8
                ringOpacity = 0
            }
        }
        .help(status.label)
        .accessibilityLabel(Text(L("sync.status.a11y", status.label)))
    }
}

/// Toolbar item: the open book's state + a details popover (§4.3).
struct SyncStatusIndicator: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var showDetails = false

    var body: some View {
        if let book = appState.openBook ?? appState.books.activeBook {
            let status = appState.sync.status(for: book)
            Button {
                showDetails.toggle()
            } label: {
                HStack(spacing: 6) {
                    BookStatusDot(status: status)
                    Text(status.label)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(theme.textDim)
                        .fixedSize()
                }
            }
            .buttonStyle(.plain)
            .help(L("sync.status.help", book.name))
            .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                BookDetailsPanel(book: book)
                    .environment(appState)
                    .environment(\.theme, theme)
            }
        }
    }
}

/// Why some files are listed, and their paths: on this screen only.
struct FolderPaths: View {
    let text: String
    let paths: [String]
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .font(.system(.caption, design: .monospaced)).foregroundStyle(theme.text)
            .fixedSize(horizontal: false, vertical: true)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(paths, id: \.self) { path in
                    Text(path)
                        .font(.system(.caption2, design: .monospaced)).foregroundStyle(theme.textDim)
                        .lineLimit(1).truncationMode(.middle)
                        .help(path)
                        .accessibilityLabel(Text(path))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: min(120, CGFloat(paths.count) * 16))
    }
}

/// Files that were not sent, by what the server answered: on this screen
/// only.
struct FolderHeldList: View {
    let files: [FolderHeld]
    @Environment(\.theme) private var theme

    var body: some View {
        let old = files.filter(\.isOldCopy).map(\.path), others = files.filter { !$0.isOldCopy }
        if !old.isEmpty {
            Divider()
            FolderPaths(text: L("sync.mirror.holding_retired", old.count), paths: old)
        }
        ForEach(Set(others.map { $0.code ?? "" }).sorted(), id: \.self) { code in
            let some = others.filter { ($0.code ?? "") == code }.map(\.path)
            Divider()
            FolderPaths(text: L("sync.mirror.holding", some.count), paths: some)
            if !code.isEmpty {
                Text(L("sync.mirror.holding_code", code))
                    .font(.system(.caption2, design: .monospaced)).foregroundStyle(theme.textDim)
                    .textSelection(.enabled)
            }
        }
    }
}

/// Files in the book's folder whose note left, by reason, with their paths:
/// on this screen only. What may go up again has its button.
struct FolderLeftList: View {
    let bookID: String
    let files: [FolderLeft]
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    /// Nobody knows why these left: sending them is asked once more. Kept by
    /// the panel, which may lay this out in more than one way.
    @Binding var asking: Bool
    /// The question's row, to bring it into view.
    static let question = "sync.mirror.confirm"

    private static let order: [FolderMirrorCache.Left.Reason] = [.deleted, .renamed, .unknown, .hidden, .rekeyed]

    var body: some View {
        ForEach(Self.order, id: \.self) { reason in
            let some = files.filter { $0.reason == reason }
            if !some.isEmpty { section(reason, some) }
        }
    }

    @ViewBuilder
    private func section(_ reason: FolderMirrorCache.Left.Reason, _ some: [FolderLeft]) -> some View {
        Divider()
        FolderPaths(text: Self.text(reason, some.count), paths: some.map(\.path))
        if some.contains(where: \.maySend) {
            HStack(spacing: 8) {
                if reason == .unknown, asking {
                    Text(L("sync.mirror.confirm", some.count)).foregroundStyle(theme.toneText("warning"))
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L("sync.mirror.send")) { asking = false; appState.sendLeft(bookID, some) }
                    Button(L("books.common.cancel")) { asking = false }
                } else {
                    Button(L("sync.mirror.send")) { if reason == .unknown { asking = true } else { appState.sendLeft(bookID, some) } }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(.system(.caption, design: .monospaced))
            .id(reason == .unknown ? Self.question : "\(reason)")
        }
    }

    private static func text(_ reason: FolderMirrorCache.Left.Reason, _ n: Int) -> String {
        switch reason {
        case .deleted: L("sync.mirror.ask", n)
        case .renamed: L("sync.mirror.renamed", n)
        case .unknown: L("sync.mirror.unknown", n)
        case .hidden: L("sync.mirror.hidden", n)
        case .rekeyed: L("sync.mirror.rekeyed", n)
        }
    }
}

/// Its first view as tall as the second, up to a limit. The second is a
/// hidden copy of what scrolls in the first, measured at the real width: a
/// scroll view does not say how tall its content is, and `ViewThatFits`
/// measures a sentence as one line.
private struct HeightLimit: Layout {
    let max: CGFloat
    /// What scroll bars that are always shown take from the width.
    private static let bar: CGFloat = 17

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let copy = subviews.last else { return .zero }
        let size = copy.sizeThatFits(ProposedViewSize(width: proposal.width.map { Swift.max(0, $0 - Self.bar) }, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, max))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for v in subviews { v.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Details popover: server, account, role, state, last sync, cursor/head,
/// alternates, last 5 errors, actions.
struct BookDetailsPanel: View {
    let book: Book
    @State private var asking = false
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let status = appState.sync.status(for: book)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                BookStatusDot(status: status, size: 10)
                Text(book.name).font(.system(.headline, design: .monospaced))
                Spacer()
                Text(status.label)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            }
            if case let .needsSignIn(reason) = status { reasonLine(reason) }
            if case let .error(reason) = status { reasonLine(reason) }

            if book.kind == .bound {
                grid
            } else {
                row(L("sync.details.folder"), book.path ?? L("sync.details.bookmark_only"))
                Text(L("sync.details.local_hint"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            }

            // What to know about the book: as tall as it is, up to a limit,
            // and then it scrolls. The actions stay in sight.
            if hasNotices {
                HeightLimit(max: 340) {
                    scrolling
                    notices.hidden().accessibilityHidden(true)
                }
            }

            Divider()
            actions(status)
        }
        .padding(14)
        // A popover takes the ideal width: a sentence's would be one long line.
        .frame(minWidth: 340, idealWidth: 380, alignment: .leading)
        .background(theme.background)
        // Another list is another question.
        .onChange(of: appState.sync.folderLeft[book.id]) { asking = false }
    }

    /// The question may be asked below what is in sight, or be what makes
    /// the panel scroll: either way it comes into view.
    private var scrolling: some View {
        ScrollViewReader { scroll in
            ScrollView { notices }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: asking) {
                    guard asking else { return }
                    // After the layout that has the row.
                    Task { @MainActor in scroll.scrollTo(FolderLeftList.question) }
                }
        }
    }

    private var hasNotices: Bool {
        let s = appState.sync, id = book.id
        func any<T>(_ list: [T]?) -> Bool { list?.isEmpty == false }
        return any(s.alternates[id]) || any(s.recentErrors[id]) || s.folderPauses[id] != nil || s.folderKeeper[id] != nil
            || any(s.folderLeft[id]) || any(s.folderHeld[id]) || any(s.folderDiffers[id])
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let alts = appState.sync.alternates[book.id], !alts.isEmpty {
                Divider()
                Text(L("sync.details.also_on")).font(.system(.caption, design: .monospaced)).foregroundStyle(theme.textDim)
                ForEach(alts, id: \.self) { alt in
                    Text(alt.description).font(.system(.caption, design: .monospaced))
                }
            }

            if let errors = appState.sync.recentErrors[book.id], !errors.isEmpty {
                Divider()
                Text(L("sync.details.recent_errors")).font(.system(.caption, design: .monospaced)).foregroundStyle(theme.textDim)
                ForEach(errors, id: \.self) { e in
                    Text(e).font(.system(.caption2, design: .monospaced)).foregroundStyle(theme.toneText("danger"))
                        .lineLimit(2)
                }
            }

            if let why = appState.sync.folderKeeper[book.id] {
                Divider()
                Text(why).font(.system(.caption, design: .monospaced)).foregroundStyle(theme.toneText("warning"))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let until = appState.sync.folderPauses[book.id] {
                Divider()
                Text(L("sync.mirror.paused", until.formatted(date: .omitted, time: .shortened)))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let files = appState.sync.folderLeft[book.id], !files.isEmpty {
                FolderLeftList(bookID: book.id, files: files, asking: $asking)
            }
            if let files = appState.sync.folderHeld[book.id], !files.isEmpty { FolderHeldList(files: files) }
            if let files = appState.sync.folderDiffers[book.id], !files.isEmpty {
                ForEach(FolderMirrorCache.HeaderFault.allCases, id: \.self) { why in
                    let some = files.filter { $0.why == why }.map(\.path)
                    if !some.isEmpty {
                        Divider()
                        FolderPaths(text: Self.text(why, some.count), paths: some)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func text(_ why: FolderMirrorCache.HeaderFault, _ n: Int) -> String {
        switch why {
        case .comment: L("sync.mirror.differs_comment", n)
        case .number: L("sync.mirror.differs_number", n)
        case .other: L("sync.mirror.differs_other", n)
        }
    }

    @ViewBuilder
    private var grid: some View {
        let key = book.accountKey
        row(L("sync.details.server"), book.serverURL.map(ServerURL.displayHost) ?? "—")
        if let s = book.serverURL, ServerURL.isInsecure(s) {
            Text(L("sync.details.plain_http"))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(theme.toneText("warning"))
        }
        row(L("sync.details.account"), book.account ?? "—")
        row(L("sync.details.role"), appState.sync.remote[book.id]?.role ?? "—")
        row(L("sync.details.feed"), key.flatMap { appState.sync.feedState[$0] }.map(feedLabel) ?? L("sync.details.not_connected"))
        row(L("sync.details.last_sync"), appState.sync.lastSyncedAt[book.id].map { L10n.relative($0) } ?? L("sync.details.never"))
        let cu = appState.sync.catchUp[book.id]
        row(L("sync.details.cursor"), "\(appState.sync.cursor(book.id)) / \(cu?.head.map(String.init) ?? "?")")
        let pending = appState.sync.pendingReplicas[book.id] ?? 0
        row(L("sync.details.pending"), pending == 0 ? L("sync.details.nothing_unsent") : L("sync.details.pending_notes", pending))
    }

    private func feedLabel(_ s: AccountFeedState) -> String {
        switch s {
        case .connecting: return L("sync.feed.connecting")
        case .open: return L("sync.feed.open")
        case let .backoff(attempt, retry): return L("sync.feed.backoff", attempt, Int(retry.rounded()))
        case .authDead: return L("sync.feed.auth_dead")
        case .disabled: return L("sync.feed.disabled")
        }
    }

    @ViewBuilder
    private func actions(_ status: BookSyncStatus) -> some View {
        HStack(spacing: 10) {
            if book.kind == .bound {
                Button(L("sync.details.try_now")) { Task { await appState.sync.retryNow(book) } }
                if case .needsSignIn = status {
                    Button(L("account.title.sign_in")) {
                        appState.signInPrefill = book.accountKey
                        appState.showAddServer = true
                    }
                }
                if let alts = appState.sync.alternates[book.id], !alts.isEmpty {
                    Menu(L("books.manage.switch_server")) {
                        ForEach(alts, id: \.self) { alt in
                            Button(alt.description) { Task { if await !appState.switchServer(book.id, to: alt) { dismiss() } } }
                        }
                    }
                    .fixedSize()
                }
                Button(L("sync.details.unlink")) {
                    // the question shows over the window
                    if appState.bookWithheld(book) > 0 { dismiss() }
                    appState.unlinkBook(book)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .font(.system(.caption, design: .monospaced))
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(theme.textDim)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(theme.text)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func reasonLine(_ reason: String) -> some View {
        Text(reason)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(theme.textDim)
    }
}

/// Shown in the content area when a bound book can't be opened (§5 empty
/// states: sign in / revoked / incomplete link).
struct BookUnavailableView: View {
    let book: Book
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let status = appState.sync.status(for: book)
        VStack(spacing: 14) {
            BookStatusDot(status: status, size: 14)
            Text(book.name).font(.system(.title3, design: .monospaced))
            switch status {
            case .needsSignIn:
                message(L("sync.unavailable.sign_in", book.serverURL.map(ServerURL.displayHost) ?? L("sync.unavailable.the_server")))
                Button(L("account.title.sign_in")) {
                    appState.signInPrefill = book.accountKey
                    appState.showAddServer = true
                }
                .buttonStyle(.borderedProminent)
            case .error where appState.sync.revoked.contains(book.id):
                message(L("sync.unavailable.revoked"))
                Button(L("books.manage.remove")) {
                    if appState.removeBook(book) { appState.selectedRemoteVaultID = nil }
                }
                .buttonStyle(.bordered)
            case .error where book.vaultID == nil:
                message(L("sync.unavailable.incomplete"))
                Button(L("sync.unavailable.relink")) { appState.showManageBooks = true }
                    .buttonStyle(.bordered)
            case .local:
                message(L("sync.unavailable.folder"))
                Button(L("sync.unavailable.open_folder")) { appState.showNewBook = true }
                    .buttonStyle(.bordered)
            default:
                ProgressView().controlSize(.small)
                message(status.label)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .foregroundStyle(theme.textDim)
            .multilineTextAlignment(.center)
    }
}
