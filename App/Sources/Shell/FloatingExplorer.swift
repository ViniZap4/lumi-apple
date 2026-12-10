import SwiftUI
import LumiKit
import LumiUI

/// The shared-element open: a ghost that grows from the explorer row into
/// the note area while the note fades in.
struct OpenMorph: Equatable, Identifiable {
    let id = UUID()
    var from: CGRect
    var title: String
}

/// One account (or this device) and its books.
struct BookGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let books: [Book]
    let signedIn: Bool
}

// MARK: - State and keys

extension AppState {
    var bookGroups: [BookGroup] {
        let all = BookSwitcherOrder.flattened(books.books)
        var out: [BookGroup] = []
        let local = all.filter { $0.kind == .local }
        if !local.isEmpty {
            out.append(BookGroup(id: "local", title: L("explorer.group.local"), subtitle: L("explorer.group.local_sub"), icon: "laptopcomputer",
                                 books: local, signedIn: true))
        }
        var seen = Set<String>()
        for acc in accounts.accounts {
            let key = acc.key
            seen.insert(key.description)
            let host = ServerURL.displayHost(key.serverURL)
            out.append(BookGroup(id: key.description, title: key.username, subtitle: host, icon: "person.crop.circle",
                                 books: all.filter { $0.kind == .bound && $0.accountKey == key },
                                 signedIn: accounts.state(key).isSignedIn))
        }
        let orphans = all.filter { $0.kind == .bound && !seen.contains($0.accountKey?.description ?? "") }
        if !orphans.isEmpty {
            out.append(BookGroup(id: "other", title: L("explorer.group.other"), subtitle: L("explorer.group.other_sub"),
                                 icon: "person.crop.circle.badge.questionmark", books: orphans, signedIn: false))
        }
        return out
    }

    /// `-`, `<leader>e`, `:explore`, the toolbar button, the palette.
    /// Starts at the current note's folder. No book open: the book
    /// switcher (the explorer only walks a book's notes).
    func openFloatingExplorer() {
        // A loose file has no explorer: say so, offer a book (§7.1).
        if looseFile != nil {
            showToast(L("nav.file.no_book"), tone: .info,
                      action: ShellToast.Action(title: L("nav.file.add_to_book")) { [weak self] in self?.registerLooseAsBook() })
            return
        }
        if openBook == nil || explorer.source == .none {
            openBookSwitcher()
            return
        }
        if bookSwitcher != nil { closeBookSwitcher(restore: false) }
        if !showFloatingExplorer {
            floatingReturnSlot = currentSlot
            LumiSignposts.untilNextFrame("explorer.open")
        }
        if let path = panePath(focusedLeaf) { explorer.revealPath(path) }
        hoverIntentStore?.hide()
        resignTextResponder()
        keymap.reset()
        withMotion(.standard) { showFloatingExplorer = true }
    }

    func closeFloatingExplorer(restore: Bool = true) {
        guard showFloatingExplorer else { return }
        if explorer.prompt != nil { cancelPrompt() }
        explorer.pendingDelete = nil
        if folderPick != nil { closeFolderPick() }
        keymap.reset()
        withMotion(.fast) { showFloatingExplorer = false }
        if restore, isNoteOpen { focusSlot(floatingReturnSlot) }
    }

    /// Open a note from the overlay: here, or in a split.
    func floatingOpen(_ entry: ExplorerEntry, _ target: LinkOpenWhere, edit: Bool = false) {
        guard entry.kind == .note else {
            _ = explorer.nav.right()
            return
        }
        let path = entry.path.isEmpty ? (entry.note?.id ?? entry.path) : entry.path
        if let frame = rowFrames[entry.key], target == .current {
            openMorph = OpenMorph(from: frame, title: entry.name)
        }
        closeFloatingExplorer(restore: true)
        if !isNoteOpen {
            open(entry, edit: edit)
            return
        }
        openNoteIn(path, where: target, from: focusedLeaf)
        if edit, target == .current { setPaneView(focusedLeaf, preferences.editMode == .live ? .live : .source) }
    }

    /// Keys while the overlay shows. Always consumes plain keys (it is
    /// modal); ⌘ shortcuts pass.
    func handleFloatingKey(_ k: KeyStroke) -> Bool {
        if k.command { return false }
        if folderPick != nil { return handleFolderPickKey(k) }
        if explorer.pendingDelete != nil {
            if k.chars == "y" || k.chars == "Y" || k.special == .enter { confirmDelete() } else { explorer.pendingDelete = nil }
            return true
        }
        if explorer.prompt != nil { return false }

        let ex = explorer
        if k.special == .escape {
            if !ex.nav.filter.isEmpty { ex.nav.setFilter("") } else { closeFloatingExplorer() }
            return true
        }
        if k.control, let c = k.chars?.lowercased() {
            switch c {
            case "v", "s":
                if let cur = ex.nav.current, cur.kind == .note { floatingOpen(cur, c == "v" ? .vsplit : .hsplit) }
                return true
            case "d": ex.nav.move(max(1, ex.pageRows / 2)); return true
            case "u": ex.nav.move(-max(1, ex.pageRows / 2)); return true
            default: return true
            }
        }
        if k.chars == "q", ex.nav.filter.isEmpty { closeFloatingExplorer(); return true }
        let now = ProcessInfo.processInfo.systemUptime
        guard let action = keymap.feed(k, context: .explorer, now: now) else { return true }
        switch action {
        case .open:
            if let cur = ex.nav.current {
                if cur.kind == .note { floatingOpen(cur, .current) } else { _ = ex.nav.right() }
            }
        case .edit:
            if let cur = ex.nav.current, cur.kind == .note { floatingOpen(cur, .current, edit: true) }
        case .parent:
            // Up from the book root: the book switcher under the chip
            // (owner 2026-12-04; the explorer has no books level).
            if ex.nav.dir.isEmpty { openBookSwitcher() } else { ex.nav.left() }
        case .books:
            openBookSwitcher()
        case .close, .clearOrBack:
            closeFloatingExplorer()
        case .palette, .command:
            closeFloatingExplorer(restore: false)
            _ = performShared(action)
        case .pane, .paneKey, .explore:
            break
        default:
            _ = performExplorer(action)
        }
        return true
    }

    /// Open a book from the switcher (or Início): the open one just
    /// closes the switcher, another follows "Ao abrir um livro".
    func openBookFromOverlay(_ book: Book) {
        closeFloatingExplorer(restore: false)
        closeBookSwitcher(restore: book.id == openBook?.id)
        if book.id == openBook?.id { return }
        Task { await selectBook(book) }
    }

    /// "Ao abrir um livro" (HOME.md "Opening a BOOK"): the root
    /// navigation (default), the last note's folder with it selected, or
    /// the last note in its saved layout. `explore: false` (a deep link
    /// opens its own target) skips the navigation.
    func showLastNoteOrHome(_ book: Book, explore: Bool = true) {
        guard explore else { return }
        let last = bookMemory.lastNote(forBook: book.id)
        let known = explorer.source != .none && !(book.kind == .bound && remoteVaultsStore.notes.isEmpty)
        if let last, known, !noteExists(last) { bookMemory.forget(last, inBook: book.id) }
        let target = bookOpenTarget
        switch BookOpenPlan.resolve(target, lastNote: last, exists: { self.noteExists($0) }) {
        case let .note(path):
            if openNote(atPath: path, edit: false) { return }
            guard explorer.source != .none else { return }
            explorer.nav.goTo("")
            openFloatingExplorer()
        case let .explore(dir, select):
            guard explorer.source != .none else { return }
            if let select { explorer.revealPath(select) } else { explorer.nav.goTo(dir); explorer.nav.top() }
            openFloatingExplorer()
        }
    }

    /// Keys on a book with no note open (HOME2: a quiet backdrop, not a
    /// destination): `-` / `l` / ⏎ / `h` / `/` the explorer, `gb` the
    /// book switcher, `a` create, Esc / `q` Início — never a dead end.
    func handleHomeKey(_ k: KeyStroke) -> Bool {
        if k.special == nil, !k.control, k.chars == "q", keymap.pendingDisplay.isEmpty {
            showInicio()
            return true
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard let action = keymap.feed(k, context: .explorer, now: now) else { return false }
        switch action {
        case .clearOrBack, .close: showInicio()
        case .move, .halfPage, .page, .top, .bottom, .open, .edit, .parent, .explore, .filter, .home:
            openFloatingExplorer()
        case .books: openBookSwitcher()
        case .create: beginCreateFromHome()
        case .refresh: refreshBook()
        case let .pane(c): performPane(c)
        case let .paneKey(d): performPane(.move(d))
        default: return performShared(action)
        }
        return true
    }

    /// `a` on the home: the explorer with its create prompt.
    private func beginCreateFromHome() {
        openFloatingExplorer()
        beginCreate()
    }
}

// MARK: - Views

/// The floating overlay: the open book's Miller columns + preview.
struct FloatingExplorerOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 720
            FloatingPanel(title: appState.openBook?.name ?? L("explorer.title"), path: path, hints: [], compact: compact,
                          origin: UnitPoint(x: 0.12, y: 0), icon: BooksShelf.symbol(.book),
                          onDismiss: { appState.closeFloatingExplorer() }) {
                ExplorerColumns(floating: true)
            } footer: {
                // The navigation legend: clickable, fitted, with the count.
                FloatingExplorerLegend()
            }
            // Dragging a note onto a pane edge: the panes underneath take
            // the drop, so the overlay steps aside.
            .opacity(appState.noteDrag == nil ? 1 : 0.1)
            .allowsHitTesting(appState.noteDrag == nil)
            .animation(appState.animation(.fast), value: appState.noteDrag == nil)
        }
    }

    private var path: String {
        let dir = appState.explorer.nav.dir
        let filter = appState.explorer.nav.filter
        return "/" + dir + (filter.isEmpty ? "" : L("explorer.filter_suffix", filter))
    }
}

/// Book status helpers shared by Início, the book home and the switcher.
enum BookStatusStyle {
    /// The hero's account line: `user@host`, or this Mac and the folder.
    static func accountLine(_ book: Book) -> String {
        if book.kind == .local {
            return L("explorer.this_mac") + (book.path.map { " · " + ($0 as NSString).abbreviatingWithTildeInPath } ?? "")
        }
        return "\(book.account ?? "")@\(book.serverURL.map(ServerURL.displayHost) ?? "")"
    }

    static func color(_ s: BookSyncStatus, _ theme: ThemeTokens) -> Color {
        switch s {
        case .local, .readOnly, .offline: return theme.ramp.ink3
        case .needsSignIn: return theme.warning
        case .error: return theme.error
        case .syncing: return theme.info
        case .upToDate: return Color.green.opacity(0.85)
        }
    }
}

// MARK: - Shared-element ghost

/// The explorer row grows into the note area (≤ 220 ms, then fades);
/// nothing under Reduce Motion.
struct OpenMorphGhost: View {
    let morph: OpenMorph
    let target: CGRect
    let onDone: () -> Void
    @State private var progress: CGFloat = 0
    @State private var gone = false

    var body: some View {
        OpenMorphView(from: morph.from, to: target, progress: progress, title: morph.title)
            .opacity(gone ? 0 : 1)
            .allowsHitTesting(false)
            .onAppear {
                // The row grows into the note on glide (1% overshoot reads
                // as weight); the ghost leaves at exit speed once the
                // note has arrived (70 ms behind, §6.2.6).
                withAnimation(LumiSpring.glide.animation) { progress = 1 }
                withAnimation(.easeOut(duration: LumiDuration.exit).delay(0.2)) { gone = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { onDone() }
            }
    }
}
