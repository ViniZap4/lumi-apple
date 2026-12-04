import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// The book chip and its switcher (owner 2026-12-04, "a seleção de livros
// … pode ficar em cima"): the chip leads the window's top bar; `gb`, a
// click on it, palette "Livros" and `h` at the explorer's book root drop
// the switcher under it. The explorer has no books level any more.

extension AppState {
    // MARK: Data

    /// The switcher's groups: local books under "Este aparelho", then
    /// each account as `user@server`; groups with no books drop.
    var switcherGroups: [BookSwitcher.Group] {
        let shortcuts = books.shortcutBooks.map(\.id)
        let open = openBook?.id
        return bookGroups.compactMap { g in
            guard !g.books.isEmpty else { return nil }
            let local = g.id == "local"
            let title = local ? BookSwitcher.localTitle : g.id == "other" ? g.title : "\(g.title)@\(g.subtitle)"
            return BookSwitcher.Group(id: g.id, title: title, isLocal: local, entries: g.books.map { b in
                let n = shortcuts.firstIndex(of: b.id).map { $0 + 1 }
                return BookSwitcher.Entry(id: b.id, name: b.name, number: n.flatMap { $0 <= 9 ? $0 : nil }, isOpen: b.id == open)
            })
        }
    }

    /// Per-row details: the badge (only when it says something), the
    /// note count and the last-opened time.
    func switcherRows(_ theme: ThemeTokens) -> [String: BookSwitcherRowInfo] {
        let lastOpened = InicioFilter.lastOpened(inicioRecents.all)
        let now = Date()
        var out: [String: BookSwitcherRowInfo] = [:]
        for book in books.books {
            let status = sync.status(for: book)
            let open = book.id == openBook?.id
            let quiet = status == .upToDate || status == .local
            let badge: String? = quiet ? (open ? L("books.switcher.open_badge") : nil) : InicioHost.statusPT(status)
            let count = open ? explorer.tree.noteCount : bookNoteCounts[book.id]
            out[book.id] = BookSwitcherRowInfo(
                isLocal: book.kind == .local,
                badge: badge,
                badgeColor: quiet ? theme.primary : BookStatusStyle.color(status, theme),
                notes: count.flatMap { $0 > 0 ? BooksShelf.notes($0) : nil },
                when: lastOpened[book.id].map { InicioClock.relative($0, now: now) } ?? ""
            )
        }
        return out
    }

    /// The chip's account line: `user@server`, or "este aparelho".
    static func chipAccount(_ book: Book) -> String {
        if book.kind == .local { return L("books.this_device") }
        return "\(book.account ?? "")@\(book.serverURL.map(ServerURL.displayHost) ?? "")"
    }

    // MARK: Open / close

    func openBookSwitcher() {
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        if showPalette { showPalette = false }
        if bookSwitcher == nil { floatingReturnSlot = currentSlot }
        bookChipFrame = chipFrameInShell()
        hoverIntentStore?.hide()
        resignTextResponder()
        keymap.reset()
        let model = BookSwitcher(groups: switcherGroups, openBookID: openBook?.id)
        withMotion(.fast) { bookSwitcher = model }
    }

    func closeBookSwitcher(restore: Bool = true) {
        guard bookSwitcher != nil else { return }
        keymap.reset()
        if motionEnabled {
            withAnimation(motionPolicy.exit) { bookSwitcher = nil }
        } else {
            bookSwitcher = nil
        }
        if restore, isNoteOpen { focusSlot(floatingReturnSlot) }
    }

    func toggleBookSwitcher() {
        if bookSwitcher != nil { closeBookSwitcher() } else { openBookSwitcher() }
    }

    // MARK: Keys

    /// Keys while the switcher shows: it is modal (plain keys never reach
    /// what is behind it); ⌘ shortcuts pass.
    func handleBookSwitcherKey(_ k: KeyStroke) -> Bool {
        guard var model = bookSwitcher else { return false }
        if k.command { return false }
        var keys: [BookSwitcher.Key] = []
        if let special = k.special {
            switch special {
            case .up: keys = [.up]
            case .down: keys = [.down]
            case .enter: keys = [.enter]
            case .escape: keys = [.escape]
            case .backspace: keys = [.backspace]
            case .tab: keys = [Self.shiftHeld ? .backTab : .tab]
            case .pageDown: keys = [.halfDown]
            case .pageUp: keys = [.halfUp]
            default: break
            }
        } else if k.control {
            switch k.chars?.lowercased() {
            case "n", "j": keys = [.next]
            case "p", "k": keys = [.previous]
            case "d": keys = [.halfDown]
            case "u": keys = [.halfUp]
            case "c", "[": keys = [.escape]
            default: break
            }
        } else if let chars = k.chars {
            keys = chars.map { .char(String($0)) }
        }
        var outcome: BookSwitcher.Outcome = .none
        for key in keys {
            outcome = model.press(key)
            if outcome != .none { break }
        }
        if model != bookSwitcher { withMotion(.travel) { bookSwitcher = model } }
        runSwitcher(outcome)
        return true
    }

    /// A row picked by the pointer (hover moves the cursor, click opens).
    func switcherHover(_ item: BookSwitcher.Item) {
        guard var model = bookSwitcher, model.cursorItem != item else { return }
        model.select(item)
        bookSwitcher = model
    }

    func switcherActivate(_ item: BookSwitcher.Item) {
        guard var model = bookSwitcher else { return }
        model.select(item)
        bookSwitcher = model
        runSwitcher(model.activate())
    }

    private func runSwitcher(_ outcome: BookSwitcher.Outcome) {
        switch outcome {
        case .none:
            break
        case let .open(id):
            guard let book = books.book(id) else { return }
            openBookFromOverlay(book)
        case let .openBeside(id):
            guard let book = books.book(id) else { return }
            guard let last = bookMemory.lastNote(forBook: id) else {
                showToast(L("books.switcher.no_last_note", book.name))
                return
            }
            closeBookSwitcher(restore: false)
            inicioOpenBeside(book: id, path: last)
        case let .run(action):
            closeBookSwitcher(restore: false)
            switch action {
            case .newBook: showNewBook = true
            case .linkBook:
                signInPrefill = nil
                showAddServer = true
            case .accounts: showManageBooks = true
            }
        case .close:
            closeBookSwitcher()
        case let .cycle(d):
            closeBookSwitcher(restore: false)
            cycleBook(d)
        case let .goto(n):
            closeBookSwitcher(restore: false)
            selectBook(number: n)
        case .hints:
            startHints()
        }
    }

    // MARK: Geometry

    /// The chip's frame in the shell's hint space. On the Mac the chip
    /// lives in the window toolbar (another hosting view), so it is
    /// measured in AppKit and mapped through the shell's window origin.
    func chipFrameInShell() -> CGRect {
        #if os(macOS)
        if let view = chipProbe.view, let window = view.window, let content = window.contentView {
            let r = view.convert(view.bounds, to: nil)
            let origin = hintRegistry.globalOrigin
            return CGRect(x: r.minX - origin.x, y: content.bounds.height - r.maxY - origin.y, width: r.width, height: r.height)
        }
        #endif
        return bookChipFrame
    }

    /// Hint mode's target for the chip: on the Mac the chip sits above
    /// the shell, so its label hangs just under it.
    var chipHintTarget: HintTarget? {
        let f = chipFrameInShell()
        guard f.width > 2, f.height > 2 else { return nil }
        let bounds = hintRegistry.bounds
        let frame = f.midY < bounds.minY ? CGRect(x: f.minX, y: bounds.minY + 2, width: f.width, height: 16) : f
        return HintTarget(id: "chip.book", frame: frame) { [weak self] in self?.toggleBookSwitcher() }
    }
}

/// Weak handle on the chip's AppKit probe (not observed).
@MainActor
final class ChipProbeHandle {
    #if os(macOS)
    weak var view: NSView?
    #endif
}

// MARK: - Views

/// The chip at the leading edge of the top bar.
struct ShellBookChip: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var showDetails = false

    var body: some View {
        let book = appState.openBook
        BookChip(name: book?.name, account: book.map(AppState.chipAccount) ?? "", open: appState.bookSwitcher != nil,
                 action: { appState.toggleBookSwitcher() }) {
            if let book {
                BookStatusDot(status: appState.sync.status(for: book), size: 7, pulse: appState.remotePulse)
            }
        }
        #if os(macOS)
        .background(ChipProbe(handle: appState.chipProbe))
        #else
        .hintTarget("chip.book") { appState.toggleBookSwitcher() }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(shellHintSpace)) } action: { appState.bookChipFrame = $0 }
        #endif
        .contextMenu {
            Button(L("books.switcher.switch")) { appState.openBookSwitcher() }
            if book != nil {
                Button(L("books.switcher.sync")) { showDetails = true }
            }
        }
        .popover(isPresented: $showDetails, arrowEdge: .bottom) {
            if let book {
                BookDetailsPanel(book: book)
                    .environment(appState)
                    .environment(\.theme, theme)
            }
        }
    }
}

#if os(macOS)
/// Hands the chip's NSView to AppState so the dropdown and hint mode can
/// measure it in window coordinates.
private struct ChipProbe: NSViewRepresentable {
    let handle: ChipProbeHandle

    func makeNSView(context: Context) -> NSView {
        let v = PassThroughView()
        handle.view = v
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { handle.view = v }

    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif

/// The dropdown, hung under the chip; a click outside closes it.
struct BookSwitcherOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        if let model = appState.bookSwitcher {
            GeometryReader { geo in
                let chip = appState.bookChipFrame
                let width = BookSwitcherView.width
                let x = chip.width > 0 ? min(max(8, chip.minX), max(8, geo.size.width - width - 8)) : 12
                let top = max(6, chip.maxY + 6)
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { appState.closeBookSwitcher() }
                    BookSwitcherView(model: model, rows: appState.switcherRows(theme),
                                     maxListHeight: max(160, geo.size.height - top - 100),
                                     onHover: { appState.switcherHover($0) },
                                     onActivate: { appState.switcherActivate($0) },
                                     onFilter: { appState.bookSwitcher?.focusInput() })
                        .modifier(BookSwitcherDrop())
                        .padding(.leading, x)
                        .padding(.top, top)
                }
            }
            .environment(\.lumiHints, LumiHintRegistrar(
                space: shellHintSpace,
                set: { id, frame, action in appState.hintRegistry.set(id, frame: frame, action: action) },
                remove: { appState.hintRegistry.remove($0) }
            ))
            .onChange(of: appState.switcherGroups) { _, groups in appState.bookSwitcher?.update(groups: groups) }
            .transition(appState.transition(.opacity))
        }
    }
}
