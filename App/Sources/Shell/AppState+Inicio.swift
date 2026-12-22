import Foundation
import Observation
import SwiftUI
import LumiKit
import LumiUI

// Início (HOME.md, owner 2026-12-03): the window's content at launch
// ("Ao abrir o lumi": Início | Última nota aberta), and whenever no book
// is open; `Space g h`, `:inicio` and the palette's "Início" come back
// here. Hoje reads agenda.read across every book on this device (local
// books through the planner, server books through their own account's
// executor), cached and at most three reads in flight; the first paint
// uses the cache. Recents are per device (Application Support), cleared
// on sign-out.

@Observable
@MainActor
final class InicioState {
    var shown = false
    var nav = InicioNav()
    var today: [AgendaEntry] = []
    var todayTotal = 0
    var todayLoading = false
    var day = AgendaCalendar.today()
    var recents: [InicioRecent] = []
    /// `/` (HOME2): the filter over Hoje, Recentes and Livros, and
    /// whether it is being typed.
    var filter = ""
    var filterTyping = false
    /// The cursor's item and whether the user moved it (InicioCursor):
    /// kept while Hoje fills in, and across visits (Space g h comes back).
    var cursorKey: String?
    var cursorTouched = false
    /// The row menu (`m`, the menu key, right click).
    var menu: InicioMenuState?
    @ObservationIgnored let cache = InicioAgendaCache(ttl: 90, maxConcurrent: 3)
    @ObservationIgnored var loadTask: Task<Void, Never>?
}

extension AppState {
    /// Início fills the window: asked for, or no book open.
    var inicioVisible: Bool { inicio.shown || openBook == nil }

    // MARK: Show / hide

    func showInicio() {
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        inicio.filter = ""
        inicio.filterTyping = false
        if dates.isOpen { closeDates() }
        resignTextResponder()
        keymap.reset()
        inicio.menu = nil
        withMotion(.standard) { inicio.shown = true }
        reloadInicio()
        // The remembered row (by item), else the first one.
        settleInicioNav()
    }

    func hideInicio() {
        unsentList = nil
        guard inicio.shown else { return }
        withMotion(.standard) { inicio.shown = false }
    }

    /// Esc: back to the open book (nothing when none is open). With no
    /// note open the explorer comes up over the quiet backdrop: never a
    /// dead end (HOME2).
    func leaveInicio() {
        guard openBook != nil else { return }
        hideInicio()
        if !isNoteOpen { openFloatingExplorer() }
    }

    // MARK: Data

    func reloadInicio(force: Bool = false) {
        let ids = Set(books.books.map(\.id))
        inicio.recents = inicioRecents.all.filter { ids.contains($0.bookID) }
        loadInicioToday(force: force)
        settleInicioNav()
    }

    /// The open note, remembered for Início (title, kind, account).
    func recordInicioRecent(path: String, book: Book) {
        let title = openNoteTitle ?? NoteTree.stem(path)
        inicioRecents.noteOpened(InicioRecent(bookID: book.id, path: path, title: title, kind: openNoteKind,
                                              openedAt: Date(), account: book.accountKey?.description))
    }

    var inicioCounts: [InicioNav.Section: Int] {
        [.livros: inicioBookList.count, .recentes: inicioRecentsVisible.count]
    }

    var inicioFiltering: Bool { inicio.filterTyping || !inicio.filter.isEmpty }

    /// Each section's item ids in display order (the cursor follows ids).
    var inicioIDs: [InicioNav.Section: [String]] {
        [.livros: inicioBookList.map(\.id), .recentes: inicioRecentsVisible.map(\.id)]
    }

    /// The lists changed: the cursor stays on its item (first row until moved).
    func settleInicioNav() {
        let cur = InicioCursor(nav: inicio.nav, key: inicio.cursorKey, touched: inicio.cursorTouched)
        let n = cur.resolve(inicioIDs)
        if n != inicio.nav { inicio.nav = n }
    }

    /// The user put the cursor where it is now: remember its item.
    func touchInicioNav() {
        let c = InicioCursor.at(inicio.nav, ids: inicioIDs)
        inicio.cursorKey = c.key
        inicio.cursorTouched = true
    }

    /// Move the cursor (a key or a click) and remember it.
    func setInicioNav(_ n: InicioNav) {
        withMotion(.travel) { inicio.nav = n }
        touchInicioNav()
    }

    private func bookName(_ id: String) -> String { books.book(id)?.name ?? "" }

    /// Recent notes, only under the `/` filter (HOME3).
    var inicioRecentsVisible: [InicioRecent] {
        guard inicioFiltering else { return [] }
        return InicioFilter.recents(inicio.recents, book: nil, query: inicio.filter, bookName: { self.bookName($0) })
    }

    /// The books in the device's manual order (books.yaml), grouped by
    /// account, under the `/` filter. Never last opened (SPEC-PARTE2 §2.1,
    /// LUMI-292; spec/vectors/home).
    var inicioBookList: [Book] {
        InicioBooks.ordered(books.books)
            .filter { InicioFilter.matches(inicio.filter, $0.name, InicioBooks.groupTitle($0)) }
    }

    /// Account headers show with more than one account (§2.1 item 3).
    var inicioGroupsShown: Bool { accounts.accounts.count > 1 }

    /// A server book's access level for this account (§2.2); nil: local.
    /// With an organization the server's `access` object decides
    /// (SPEC-ENTERPRISE §5.5); a revoked book reads "sem acesso".
    func bookAccess(_ book: Book) -> BookAccessLevel? {
        guard book.kind == .bound else { return nil }
        return EnterpriseAccess.level(of: sync.remote[book.id], canEdit: sync.canEdit[book.id],
                                      revoked: sync.revoked.contains(book.id))
    }

    /// The access chip of a server book: the level word with "via grupo
    /// …" (§6.6), the read-only seal and its reason. Local books: nothing.
    func bookAccessChip(_ book: Book) -> (text: String, sealed: Bool, help: String?) {
        guard let level = bookAccess(book) else { return ("", false, nil) }
        let v = sync.remote[book.id]
        let text = EnterpriseAccess.chip(level: level, access: v?.access, group: v?.group)
        return (text, level.readOnly, EnterpriseAccess.sealReason(v?.access))
    }

    /// The book's kind word ("grupo Engenharia", "organização",
    /// "pessoal"; "" for standard and local books).
    func bookKindWord(_ book: Book) -> String {
        guard book.kind == .bound, let v = sync.remote[book.id] else { return "" }
        return EnterpriseAccess.kindWord(kind: v.kind, group: v.group)
    }

    // MARK: Book actions and reorder (LUMI-144)

    /// `u` / "Ligar livro de um servidor": the existing link flow.
    func inicioLinkBook() {
        signInPrefill = nil
        showAddServer = true
    }

    /// `s` / "Contas e servidores".
    func inicioAccounts() {
        showManageBooks = true
    }

    /// `J` / `K` (`books.move`): the book under the cursor swaps with its
    /// neighbour of the same account group in the per-device order; the
    /// cursor stays on it. Off while the filter is active.
    func inicioMoveBook(_ d: Int) {
        guard !inicioFiltering else {
            showToast(L("home.books.reorder_filtering"))
            return
        }
        let n = inicio.nav
        let list = inicioBookList
        guard n.section == .livros, list.indices.contains(n.index) else { return }
        let id = list[n.index].id
        guard let ids = InicioBooks.move(id, by: d, in: books.books) else { return }
        withMotion(.travel) { _ = books.reorder(ids) }
        inicio.cursorKey = id
        inicio.cursorTouched = true
        settleInicioNav()
    }

    /// `gb`, the chip, palette "Livros", `h` at the explorer's book root
    /// (`books.open`, LUMI-144): Início with the cursor on the open
    /// book's row and the filter empty. The dropdown switcher is gone.
    func openInicioOnOpenBook() {
        if let id = openBook?.id {
            inicio.cursorKey = id
            inicio.cursorTouched = true
            inicio.nav = InicioNav(section: .livros, index: 0)
        }
        showInicio()
    }

    private func inicioFetches(today: String) -> [InicioAgendaCache.Fetch] {
        let query = InicioToday.query(today: today)
        var out: [InicioAgendaCache.Fetch] = []
        for book in books.books {
            let id = book.id, name = book.name
            if book.kind == .local {
                guard let root = inicioLocalRoot(book) else { continue }
                out.append(.init(bookID: id) {
                    try await Task.detached(priority: .utility) {
                        let s = BookDateSettings.load(root: root)
                        let scan = LinkOps.scanLocalBook(root: root)
                        return try LocalAgenda.read(texts: scan.texts, paths: scan.paths, query: query, today: today, daily: s.daily)
                            .map { AgendaEntry(item: $0, bookID: id, bookName: name) }
                    }.value
                })
            } else if let vault = book.vaultUUID, let key = book.accountKey, accounts.state(key).isSignedIn,
                      let client = accounts.client(for: key) {
                let executor = OpsExecutorClient(client: client)
                out.append(.init(bookID: id) {
                    try await executor.agenda(vaultID: vault, query: query)
                        .map { AgendaEntry(item: $0, bookID: id, bookName: name, vaultID: vault) }
                })
            }
        }
        return out
    }

    func inicioLocalRoot(_ book: Book) -> URL? {
        if openBook?.id == book.id, case let .local(root) = explorer.source { return root }
        guard let path = book.path else { return nil }
        let url = URL(fileURLWithPath: expandHomeRelative(path), isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func loadInicioToday(force: Bool = false, soon: Bool = false) {
        let today = AgendaCalendar.today()
        inicio.day = today
        let fetches = inicioFetches(today: today)
        let ids = fetches.map(\.bookID)
        let cache = inicio.cache
        inicio.loadTask?.cancel()
        inicio.todayLoading = true
        inicio.loadTask = Task { [weak self] in
            // First paint from the cache, then the fresh reads.
            let cached = await cache.cached(books: ids, day: today)
            if let self, !Task.isCancelled, !cached.isEmpty { self.applyInicioToday(cached, today: today) }
            if soon { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            let fresh = await cache.refresh(fetches, day: today, force: force)
            guard let self, !Task.isCancelled else { return }
                        self.applyInicioToday(fresh, today: today)
            self.inicio.todayLoading = false
        }
    }

    private func applyInicioToday(_ entries: [AgendaEntry], today: String) {
        let (items, total) = InicioToday.select(entries, today: today)
        withMotion(.standard) {
            inicio.today = items
            inicio.todayTotal = total
        }
        settleInicioNav()
    }

    // MARK: Actions

    /// One op on a Hoje item of ANY book: the open book through its live
    /// path (editor, undo toast); a server book through its own account's
    /// executor; a local book by writing the file. False when it could
    /// not start (the toast says why).
    @discardableResult
    func runInicioOp(_ e: AgendaEntry, _ op: OpRequest, done: String) -> Bool {
        guard let book = books.book(e.bookID) else { return false }
        if openBook?.id == book.id {
            applyDateOp(op, to: e, done: done)
        } else if let vault = book.vaultUUID, let key = book.accountKey, let client = accounts.client(for: key) {
            let call = OpCall(op: op.name, note: e.noteRef, args: op.args)
            Task { @MainActor [weak self] in
                do {
                    let r = try await OpsExecutorClient(client: client).run(vaultID: vault, ops: [call], idempotencyKey: ULID.make())
                    if let err = r.firstError { self?.showToast(err.localizedMessage, tone: .warning) } else { self?.showToast(done, tone: .success) }
                } catch {
                    self?.showToast(Self.opsTransportMessage(error), tone: .warning)
                }
            }
        } else if let root = inicioLocalRoot(book), let url = try? LumiOpenURL.localNoteURL(e.item.note.str, in: root),
                  let text = try? NoteFile.text(at: url) {
            let ctx = OpsLive.context(kind: Self.opKind(e.item.note.str, text: text), frontmatter: "inline",
                                      meta: Ops.readFrontmatter(GS(text)))
            do {
                let out = try Ops.run(op.name, GS(text), op.args, ctx)
                guard NoteFile.replace(text, with: TextEdit.apply(out.edits.reversed().map(\.textEdit), to: text), at: url) else { throw CocoaError(.fileWriteUnknown) }
                showToast(done, tone: .success)
            } catch let err as OpError {
                showToast(err.localizedMessage, tone: .warning)
                return false
            } catch {
                showToast(L("home.toast.change_failed"), tone: .warning)
                return false
            }
        } else {
            showToast(L("home.toast.book_unavailable", book.name), tone: .warning)
            return false
        }
        return true
    }

    /// Open a book (selecting it unless it is the one already open, which
    /// Início only covers).
    private func inicioEnter(_ book: Book, explore: Bool) async {
        if openBook?.id == book.id {
            hideInicio()
        } else {
            await selectBook(book, explore: explore)
        }
    }

    func openInicioRecent(_ i: Int) {
        let list = inicioRecentsVisible
        guard list.indices.contains(i) else { return }
        let r = list[i]
        if clickWhere != .current { return inicioOpenBeside(book: r.bookID, path: r.path) }
        guard let book = books.book(r.bookID) else { return }
        Task { @MainActor in
            await inicioEnter(book, explore: false)
            if !openNote(atPath: r.path) {
                inicioRecents.forget(path: r.path, book: r.bookID)
                showToast(L("home.toast.note_not_found", r.title), tone: .warning)
                if openBook?.id == book.id, !isNoteOpen { showLastNoteOrHome(book) }
            }
        }
    }

    func openInicioBook(_ id: String) {
        guard let book = books.book(id) else { return }
        if openBook?.id == book.id {
            hideInicio()
            if !isNoteOpen { showLastNoteOrHome(book) }
            return
        }
        Task { await selectBook(book) }
    }

    /// `t` / the tasks segment: the agenda, over the open book else the
    /// default one (active, else the first).
    func openInicioAgenda() {
        guard let book = openBook ?? InicioToday.defaultBook(books.books, active: books.activeBookID) else {
            showToast(L("home.toast.create_book_first"), tone: .warning)
            showNewBook = true
            return
        }
        Task { @MainActor in
            await inicioEnter(book, explore: false)
            openDates(.agenda)
        }
    }

    func activateInicio() {
        let n = inicio.nav
        switch n.section {
        case .recentes: openInicioRecent(n.index)
        case .livros:
            let list = inicioBookList
            if list.indices.contains(n.index) { openInicioBook(list[n.index].id) }
        case .hoje, .acoes: break
        }
    }

    // MARK: Keys

    /// HOME3 (SPEC-PARTE2 §2.1, SPEC-KEYMAP `home`): the explorer's motions
    /// over ONE list: j/k (counts), gg/G, ⌃d/⌃u; l / Enter / e / i open; `o`
    /// in a vsplit; `/` filters (n/N); `h` / Esc / q clear the filter, then
    /// go back to the open book; `t` the agenda; `a` a new book; `m` the
    /// row menu; `f` / `F` hints; `r` refreshes. `gb`, Space, `?`, `,`,
    /// `[ ]`, g1–9 mean what they mean everywhere.
    func handleInicioKey(_ k: KeyStroke) -> Bool {
        if k.command || k.option { return false }
        if inicio.menu != nil { return handleInicioMenuKey(k) }
        if inicio.filterTyping { return handleInicioFilterKey(k) }
        let now = ProcessInfo.processInfo.systemUptime
        guard let cmd = InicioKeys.route(k, shift: Self.shiftHeld, keymap: &keymap, now: now) else { return false }
        let counts = inicioCounts
        switch cmd {
        case .pending: return true
        case .agenda: openInicioAgenda()
        case .split: touchInicioNav(); openInicioInSplit()
        case .refresh: reloadInicio(force: true)
        case .explore:
            if openBook != nil { hideInicio(); openFloatingExplorer() }
        case .menu: openInicioMenu()
        case .hints: startHints()
        case .back:
            if !inicioBack() { leaveInicio() }
        case .linkBook: inicioLinkBook()
        case .accounts: inicioAccounts()
        case let .moveBook(d): inicioMoveBook(d)
        case let .shell(action):
            return runInicioShell(action, counts: counts)
        }
        return true
    }

    private func runInicioShell(_ action: ShellAction, counts: [InicioNav.Section: Int]) -> Bool {
        let half = max(1, inicioHalfPage)
        switch action {
        case let .move(n): withMotion(.travel) { inicio.nav.move(n, counts) }; touchInicioNav()
        case let .halfPage(d): withMotion(.travel) { inicio.nav.move(d * half, counts) }; touchInicioNav()
        case let .page(d): withMotion(.travel) { inicio.nav.move(d * half * 2, counts) }; touchInicioNav()
        case .top: withMotion(.travel) { inicio.nav.top(counts) }; touchInicioNav()
        case .bottom: withMotion(.travel) { inicio.nav.bottom(counts) }; touchInicioNav()
        case .home: withMotion(.travel) { inicio.nav.top(counts) }; touchInicioNav()
        case .open, .edit: touchInicioNav(); activateInicio()
        case .parent:
            _ = inicioBack()
        case .clearOrBack:
            if !inicioBack() { leaveInicio() }
        case .filter:
            withMotion(.fast) { inicio.filterTyping = true }
        case .nextMatch, .prevMatch:
            let d = action == .nextMatch ? 1 : -1
            if inicioFiltering { withMotion(.travel) { inicio.nav.cycleItem(d, counts) }; touchInicioNav() }
        case .books:
            // `gb` on Início: clear the filter, back to the open book's row.
            if inicioFiltering {
                inicio.filter = ""
                inicio.filterTyping = false
            }
            if let id = openBook?.id {
                inicio.cursorKey = id
                inicio.cursorTouched = true
                settleInicioNav()
            } else if counts[.livros, default: 0] > 0 {
                setInicioNav(InicioNav(section: .livros, index: 0))
            }
        case .create: showNewBook = true
        case .refresh: reloadInicio(force: true)
        case .hints: startHints()
        case .contextMenu: openInicioMenu()
        case .rename, .delete, .yank, .paste, .toggleHidden, .togglePreview, .folderStyle: return true
        case .historyBack, .historyForward: return true
        case .pending: return true
        default: return performShared(action)
        }
        return true
    }

    /// `m` / the menu key: the cursor row's menu, under the row.
    func openInicioMenu() {
        let n = inicio.nav
        touchInicioNav()
        let title: String
        switch n.section {
        case .recentes: title = inicioRecentsVisible.indices.contains(n.index) ? inicioRecentsVisible[n.index].title : L("home.section.recent")
        case .livros: title = inicioBookList.indices.contains(n.index) ? inicioBookList[n.index].name : L("home.section.books")
        case .hoje, .acoes: return
        }
        var entries = InicioMenu.entries(n.section)
        guard !entries.isEmpty else { return }
        // A server book: "Acesso: <level> (<role>)", read-only (§2.2).
        if n.section == .livros, inicioBookList.indices.contains(n.index) {
            let book = inicioBookList[n.index]
            if let level = bookAccess(book) {
                let v = sync.remote[book.id]
                let role = v?.role ?? "—"
                entries.insert(InicioMenuEntry(.open, L("home.access.menu", level.word, role), key: "", disabled: true), at: 0)
                let via = EnterpriseAccess.viaPhrase(v?.access, group: v?.group)
                if !via.isEmpty {
                    entries.insert(InicioMenuEntry(.open, via, key: "", disabled: true), at: 1)
                }
            }
        }
        keymap.reset()
        withMotion(.fast) { inicio.menu = InicioMenuState(title: title, entries: entries, anchor: n) }
    }

    private func handleInicioMenuKey(_ k: KeyStroke) -> Bool {
        guard var m = inicio.menu else { return false }
        let out = m.key(k, shift: Self.shiftHeld)
        switch out {
        case .none:
            withMotion(.fast) { inicio.menu = m }
        case .close:
            withMotion(.fast) { inicio.menu = nil }
        case let .run(a):
            withMotion(.fast) { inicio.menu = nil }
            runInicioMenu(a)
        }
        return true
    }

    /// One row-menu action on the cursor row.
    func runInicioMenu(_ a: InicioMenuAction) {
        inicio.menu = nil
        switch a {
        case .open: activateInicio()
        case .split: openInicioInSplit()
        default: break
        }
    }

    /// `h` / Esc: clear the filter. False when there was nothing to
    /// clear (Esc then leaves Início).
    func inicioBack() -> Bool {
        if inicioFiltering { clearInicioFilter(); return true }
        return false
    }

    /// `o`: a recent note in a vertical split (SPEC-PARTE2 §2.1): beside
    /// the current book's note; a note of another book joins the current
    /// book in a cross-book pane (§3.1). On a book: its last note in a
    /// split when it is the current book, else like Enter.
    func openInicioInSplit() {
        let n = inicio.nav
        switch n.section {
        case .recentes:
            let list = inicioRecentsVisible
            guard list.indices.contains(n.index) else { return }
            inicioOpenBeside(book: list[n.index].bookID, path: list[n.index].path)
        case .livros:
            let list = inicioBookList
            guard list.indices.contains(n.index) else { return }
            let book = list[n.index]
            if book.id == openBook?.id, let last = bookMemory.lastNote(forBook: book.id), noteExists(last) {
                inicioOpenBeside(book: book.id, path: last)
            } else {
                activateInicio()
            }
        case .hoje, .acoes:
            break
        }
    }

    /// `o` / ⌘-click on a recent note (SPEC-PARTE2 §2.1, §3.1).
    /// The current book is the open one, else the last one open.
    func inicioOpenBeside(book noteBook: String, path: String) {
        guard books.book(noteBook) != nil else {
            showToast(L("home.toast.book_gone"), tone: .warning)
            return
        }
        let current = openBook?.id ?? books.activeBookID
        let usable = current.flatMap { books.book($0) }.map { b in
            b.kind == .local || (b.accountKey.map { accounts.state($0).isSignedIn } ?? false)
        } ?? false
        switch CrossBookRules.inicioSplit(noteBook: noteBook, current: current, open: openBook?.id,
                                          noteOpen: isNoteOpen, currentUsable: usable) {
        case .splitHere:
            hideInicio()
            if openNotePath != path { openNoteIn(path, where: .vsplit, from: focusedLeaf) }
        case let .openBookThenSplit(book):
            Task { @MainActor in
                // The book's own opening, then the note beside it (or just
                // the note when the book opens on nothing).
                await inicioOpenWithOpening(book)
                if !isNoteOpen {
                    if !openNote(atPath: path) { showToast(L("home.toast.note_not_found", NoteTree.stem(path)), tone: .warning) }
                } else if openNotePath != path {
                    openNoteIn(path, where: .vsplit, from: primaryLeaf)
                }
            }
        case let .besideCurrent(current, openFirst):
            Task { @MainActor in
                if openFirst { await inicioOpenWithOpening(current) } else { hideInicio() }
                // Nothing to sit beside: the note's own book opens instead.
                openCrossBookBeside(book: noteBook, path: path, target: primaryLeaf)
            }
        case .openOwnBook:
            openNoteInOwnBook(noteBook, path: path)
        }
    }

    /// Open book `id` with its opening (the saved layout's primary note,
    /// else its last note; nothing when it has none) without the
    /// explorer coming up.
    private func inicioOpenWithOpening(_ id: String) async {
        guard let book = books.book(id) else { return }
        if openBook?.id != book.id {
            bookOpenOverride = .lastNote
            await selectBook(book, explore: false)
            bookOpenOverride = nil
        }
        hideInicio()
        guard !isNoteOpen else { return }
        let candidates = [noteLayout.notePath(noteLayout.mainLeaf), bookMemory.lastNote(forBook: book.id)].compactMap { $0 }
        for path in candidates where noteExists(path) {
            if openNote(atPath: path, edit: false) { return }
        }
    }

    /// Rows a half page moves (about half of what a window shows).
    var inicioHalfPage: Int { 6 }

    /// Typing the `/` filter: characters narrow live, ⌫ deletes, ⏎ keeps
    /// it (cursor on the first match), Esc clears it.
    private func handleInicioFilterKey(_ k: KeyStroke) -> Bool {
        if k.control { return true }
        switch k.special {
        case .escape?:
            clearInicioFilter()
        case .enter?:
            withMotion(.fast) { inicio.filterTyping = false }
            inicio.nav = InicioNav.start(inicioCounts)
            touchInicioNav()
        case .backspace?:
            if inicio.filter.isEmpty { withMotion(.fast) { inicio.filterTyping = false } } else { inicio.filter.removeLast() }
            inicio.nav = InicioNav.start(inicioCounts)
        case nil:
            if let c = k.chars, !c.isEmpty, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                inicio.filter += c
                inicio.nav = InicioNav.start(inicioCounts)
            }
        default:
            break
        }
        return true
    }

    func clearInicioFilter() {
        withMotion(.fast) {
            inicio.filter = ""
            inicio.filterTyping = false
        }
        settleInicioNav()
    }

    static var inicioLegendItems: [LegendItem] { [
        .init("j k", L("home.legend.move"), .keys("j")), .init("⏎", L("home.legend.open"), .keys("l")),
        .init("o", L("home.legend.open_beside"), .keys("o")), .init("t", L("home.legend.agenda"), .keys("t")),
        .init("a", L("home.legend.new_book"), .keys("a")), .init("m", L("home.legend.menu"), .keys("m")),
        .init("f", L("home.legend.hints"), .keys("f")), .init("/", L("home.legend.filter"), .keys("/")),
        .init("gb", L("home.legend.books"), .keys("gb")), .init("space", L("home.legend.commands"), .keys(" ")),
        .init("r", L("home.legend.refresh"), .keys("r")), .init("?", L("home.legend.keys"), .keys("?")),
    ] }

    /// While the row menu / status picker is open: its own keys.
    static var inicioMenuLegendItems: [LegendItem] { [
        .init("j k", L("home.legend.move")), .init("⏎", L("home.legend.run")), .init(L("home.legend.letter_key"), L("home.legend.row_shortcut")),
        .init("Esc", L("home.legend.close")),
    ] }
}

/// Início in the main area (LumiUI `InicioView` over the app's data).
struct InicioHost: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let s = appState.inicio
        TimelineView(.everyMinute) { ctx in
            InicioView(
                status: status,
                books: cards(now: ctx.date),
                recents: appState.inicioRecentsVisible.map { r in
                    InicioRecentRow(id: r.id, title: r.title, book: appState.books.book(r.bookID)?.name ?? "",
                                    when: InicioClock.relative(r.openedAt, now: ctx.date), kind: r.kind,
                                    style: appState.recentStyle(r))
                },
                nav: appState.showFloatingExplorer || appState.showPalette ? nil : s.nav,
                callbacks: InicioCallbacks(
                    openRecent: { appState.openInicioRecent($0) },
                    openBook: { appState.openInicioBook($0) },
                    agenda: { appState.openInicioAgenda() },
                    newBook: { appState.showNewBook = true },
                    linkBook: { appState.inicioLinkBook() },
                    select: { n in appState.inicio.menu = nil; appState.setInicioNav(n) },
                    menuPick: { appState.runInicioMenu($0) },
                    way: { way in
                        switch way {
                        case .explorer: appState.openFloatingExplorer()
                        case .books: appState.openBookSwitcher()
                        case .palette, .search: appState.openPalette()
                        case .help: appState.showHelp = true
                        case .inicio, .create: break
                        }
                    },
                    accounts: { appState.inicioAccounts() }
                ),
                filter: s.filter, filterTyping: s.filterTyping, menu: s.menu
            )
        }
        // f / F: Início's rows and links join hint mode.
        .environment(\.lumiHints, LumiHintRegistrar(
            space: shellHintSpace,
            set: { id, frame, action in appState.hintRegistry.set(id, frame: frame, action: action) },
            remove: { appState.hintRegistry.remove($0) }
        ))
        .onAppear { appState.reloadInicio() }
        .onChange(of: appState.books.books.map(\.id)) { _, _ in appState.reloadInicio() }
    }

    /// Group and organization books read apart at a glance (§5.1).
    static func kindSymbol(_ kind: String?, local: Bool) -> String? {
        guard !local else { return nil }
        switch BookKind(wire: kind) {
        case .standard: return nil
        case .group: return "person.2"
        case .org: return "building.2"
        case .personal: return "person.crop.circle"
        }
    }

    /// The 7-state reducer's status in pt-BR.
    static func statusPT(_ s: BookSyncStatus) -> String {
        switch s {
        case .local: return L("home.status.local")
        case .needsSignIn: return L("home.status.needs_sign_in")
        case .error: return L("home.status.error")
        case .offline: return L("home.status.offline")
        case .syncing: return L("home.status.syncing")
        case .readOnly: return L("home.status.read_only")
        case .upToDate: return L("home.status.up_to_date")
        }
    }

    /// The most urgent state over every book.
    private var status: InicioStatus {
        let all = appState.books.books
        let statuses = all.map { appState.sync.status(for: $0) }
        let urgency = ["error", "needs_sign_in", "offline", "syncing", "read_only", "up_to_date", "local"]
        let top = statuses.min { (urgency.firstIndex(of: $0.code) ?? 99) < (urgency.firstIndex(of: $1.code) ?? 99) }
        return InicioStatus(label: top.map(Self.statusPT) ?? "", color: top.map { BookStatusStyle.color($0, theme) },
                            syncing: top == .syncing, books: all.count, tasks: appState.inicio.todayTotal)
    }

    private func cards(now: Date) -> [InicioBookCard] {
        let lastOpened = InicioFilter.lastOpened(appState.inicio.recents)
        let number = Dictionary(uniqueKeysWithValues: BookSwitcherOrder.flattened(appState.books.books).prefix(9).enumerated().map { ($1.id, $0 + 1) })
        let grouped = appState.inicioGroupsShown
        return appState.inicioBookList.map { book in
            let st = appState.sync.status(for: book)
            let access = appState.bookAccess(book)
            let chip = appState.bookAccessChip(book)
            let kind = appState.bookKindWord(book)
            // Read-only reads as the seal, not a "somente leitura" badge.
            let quiet = st == .upToDate || st == .local || (st == .readOnly && access?.readOnly == true)
            return InicioBookCard(id: book.id, name: book.name, isLocal: book.kind == .local,
                                  badge: quiet ? "" : Self.statusPT(st),
                                  isOpen: book.id == appState.openBook?.id,
                                  when: lastOpened[book.id].map { InicioClock.relative($0, now: now) } ?? "",
                                  number: number[book.id] ?? 0,
                                  group: grouped ? InicioBooks.groupTitle(book) : "",
                                  access: [kind, chip.text].filter { !$0.isEmpty }.joined(separator: " · "),
                                  sealed: access?.readOnly == true,
                                  symbol: Self.kindSymbol(appState.sync.remote[book.id]?.kind, local: book.kind == .local))
        }
    }
}
