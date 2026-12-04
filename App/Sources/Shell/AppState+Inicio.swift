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
    /// Items checked off here, struck through until the next read.
    var toggled: Set<String> = []
    /// `/` (HOME2): the filter over Hoje, Recentes and Livros, and
    /// whether it is being typed.
    var filter = ""
    var filterTyping = false
    /// `b`: the book Recentes is pinned to (nil: every book).
    var recentsBook: String?
    /// The cursor's item and whether the user moved it (InicioCursor):
    /// kept while Hoje fills in, and across visits (Space g h comes back).
    var cursorKey: String?
    var cursorTouched = false
    /// `m` / the menu key / right click: the row menu; `gS`: the status
    /// picker (keyboard pass, owner 2026-12-03).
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
        [.hoje: inicioTodayVisible.count, .recentes: inicioRecentsVisible.count,
         .livros: inicioBookList.count, .acoes: inicioFiltering ? 0 : InicioAction.allCases.count]
    }

    var inicioFiltering: Bool { inicio.filterTyping || !inicio.filter.isEmpty }

    /// Each section's item ids in display order (the cursor follows ids).
    var inicioIDs: [InicioNav.Section: [String]] {
        [.hoje: inicioTodayVisible.map(\.id), .recentes: inicioRecentsVisible.map(\.id),
         .livros: inicioBookList.map(\.id), .acoes: inicioFiltering ? [] : InicioAction.allCases.map(\.rawValue)]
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

    /// Hoje under the `/` filter.
    var inicioTodayVisible: [AgendaEntry] {
        inicio.today.filter { InicioFilter.matches(inicio.filter, $0.title, $0.bookName) }
    }

    /// The book Recentes shows: pinned with `f`, else the book under the
    /// cursor in Livros (a preview), else every book.
    var inicioRecentsBook: String? {
        if let pinned = inicio.recentsBook { return pinned }
        if inicio.nav.section == .livros, inicioBookList.indices.contains(inicio.nav.index) {
            return inicioBookList[inicio.nav.index].id
        }
        return nil
    }

    var inicioRecentsVisible: [InicioRecent] {
        InicioFilter.recents(inicio.recents, book: inicioRecentsBook, query: inicio.filter, bookName: { self.bookName($0) })
    }

    /// Books in Início's order (grouped by account, like the shelf),
    /// under the `/` filter.
    var inicioBookList: [Book] {
        bookGroups.flatMap(\.books).filter { InicioFilter.matches(inicio.filter, $0.name) }
    }

    /// Groups with the filtered books (the view's Livros).
    var inicioBookGroups: [BookGroup] {
        bookGroups.map { g in
            BookGroup(id: g.id, title: g.title, subtitle: g.subtitle, icon: g.icon,
                      books: g.books.filter { InicioFilter.matches(inicio.filter, $0.name) }, signedIn: g.signedIn)
        }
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
            self.inicio.toggled = []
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

    /// `x` / the checkbox: one toggle op on the item's note. The open
    /// book goes through the live path (editor, undo toast); other local
    /// books write the file; server books use their own account.
    func toggleInicioItem(_ e: AgendaEntry) {
        guard let book = books.book(e.bookID) else { return }
        let checked = !(e.item.done || inicio.toggled.contains(e.id))
        guard let op = AgendaOps.toggle(e.item, checked: checked, today: inicio.day) else {
            showToast(L("home.toast.only_tasks_check"), tone: .info)
            return
        }
        if openBook?.id == book.id {
            toggleAgendaItem(e)
        } else if !runInicioOp(e, op, done: checked ? L("home.toast.completed") : L("home.toast.reopened")) {
            return
        }
        withMotion(.fast) {
            if checked { inicio.toggled.insert(e.id) } else { inicio.toggled.remove(e.id) }
        }
        reminders.replanSoon()
        Task { await inicio.cache.invalidate(book.id) }
        loadInicioToday(soon: true)
    }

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
                  let text = try? String(contentsOf: url, encoding: .utf8) {
            let ctx = OpsLive.context(kind: Self.opKind(e.item.note.str, text: text), frontmatter: "inline",
                                      meta: Ops.readFrontmatter(GS(text)))
            do {
                let out = try Ops.run(op.name, GS(text), op.args, ctx)
                try Data(TextEdit.apply(out.edits.reversed().map(\.textEdit), to: text).utf8).write(to: url, options: .atomic)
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

    /// Reagendar from Início (the row menu): date.set on the item's field.
    func rescheduleInicioItem(_ e: AgendaEntry, to q: QuickDate) {
        let day = q.date(today: inicio.day)
        guard runInicioOp(e, AgendaOps.reschedule(e.item, to: day),
                          done: day.map { L("home.toast.rescheduled", AgendaCalendar.shortLabel($0)) } ?? L("home.toast.date_removed")) else { return }
        if let id = books.book(e.bookID)?.id { Task { await inicio.cache.invalidate(id) } }
        reminders.replanSoon()
        loadInicioToday(soon: true)
    }

    /// The status picker's pick (`gS`, "Mudar status…"): task.setStatus /
    /// card.setStatus on the item, one op.
    func setInicioItemStatus(_ e: AgendaEntry, _ change: TaskStatusChange) {
        guard let addr = e.item.addr, e.item.kind == "task" || e.item.kind == "card" else {
            showToast(L("home.toast.only_tasks_status"), tone: .info)
            return
        }
        let board = e.item.kind == "card"
        guard runInicioOp(e, change.op(board ? "card" : "task", addr, board: board), done: L("home.toast.status_changed")) else { return }
        if let id = books.book(e.bookID)?.id { Task { await inicio.cache.invalidate(id) } }
        loadInicioToday(soon: true)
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

    func openInicioToday(_ e: AgendaEntry) {
        // ⌘-click: beside, like `o` (SPEC-PARTE2 §2.1, §3.1).
        if clickWhere != .current { return inicioOpenBeside(book: e.bookID, path: e.item.note.str) }
        guard let book = books.book(e.bookID) else { return }
        Task { @MainActor in
            await inicioEnter(book, explore: false)
            if !openNote(atPath: e.item.note.str) { showToast(L("home.toast.note_not_found", e.item.note.str), tone: .warning) }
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

    /// Quick actions, "Ver agenda" and "Nota de hoje". The book ones act
    /// on the open book, else the default one (active, else the first).
    func runInicioAction(_ a: InicioAction) {
        switch a {
        case .palette:
            openPalette()
        case .search:
            openPalette()
        case .newNote, .agenda, .calendar, .today:
            guard let book = openBook ?? InicioToday.defaultBook(books.books, active: books.activeBookID) else {
                showToast(L("home.toast.create_book_first"), tone: .warning)
                showNewBook = true
                return
            }
            Task { @MainActor in
                await inicioEnter(book, explore: false)
                switch a {
                case .newNote: runLeader(.newNote)
                case .agenda: openDates(.agenda)
                case .calendar: openDates(.calendar)
                default: openDaily()
                }
            }
        }
    }

    func activateInicio() {
        let n = inicio.nav
        switch n.section {
        case .hoje:
            let list = inicioTodayVisible
            if list.indices.contains(n.index) { openInicioToday(list[n.index]) }
        case .recentes: openInicioRecent(n.index)
        case .livros:
            let list = inicioBookList
            if list.indices.contains(n.index) { openInicioBook(list[n.index].id) }
        case .acoes:
            let all = InicioAction.allCases
            if all.indices.contains(n.index) { runInicioAction(all[n.index]) }
        }
    }

    // MARK: Keys

    /// HOME2 vim motions + the keyboard pass (owner 2026-12-03), same
    /// contract as web (SPEC-KEYMAP `home`, LumiKit InicioKeys): one flat
    /// list across sections — j/k (counts), gg/G, ⌃d/⌃u half page; Tab /
    /// Shift-Tab between sections (Ações last); l / Enter / e / i open (on
    /// an action: run it), `o` in a vsplit; `/` filters (n/N); `b` pins
    /// Recentes to a book; `h` / Esc / q clear the filter, then the book,
    /// then Esc goes back to the open book; x toggles a Hoje item; `m`
    /// (the menu key, ⇧F10) the row menu; `gS` the status picker; `f` / `F`
    /// hints. `gb` goes to Livros; Space, `?`, `,`, `[ ]`, g1–9 mean what
    /// they mean everywhere.
    func handleInicioKey(_ k: KeyStroke) -> Bool {
        if k.command || k.option { return false }
        if inicio.menu != nil { return handleInicioMenuKey(k) }
        if inicio.filterTyping { return handleInicioFilterKey(k) }
        let now = ProcessInfo.processInfo.systemUptime
        guard let cmd = InicioKeys.route(k, shift: Self.shiftHeld, keymap: &keymap, now: now) else { return false }
        let counts = inicioCounts
        switch cmd {
        case .pending: return true
        case let .section(d):
            withMotion(.travel) { inicio.nav.cycle(d, counts) }
            touchInicioNav()
        case .toggle:
            let list = inicioTodayVisible
            if inicio.nav.section == .hoje, list.indices.contains(inicio.nav.index) {
                toggleInicioItem(list[inicio.nav.index])
            } else {
                showToast(L("home.toast.x_completes"), tone: .info)
            }
        case .recentsBook: cycleInicioRecentsBook()
        case .split: touchInicioNav(); openInicioInSplit()
        case .refresh: reloadInicio(force: true)
        case .explore:
            if openBook != nil { hideInicio(); openFloatingExplorer() } else { openBookSwitcher() }
        case .menu: openInicioMenu()
        case .statusPick: openInicioStatusPicker()
        case .hints: startHints()
        case .back:
            if !inicioBack() { leaveInicio() }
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
            if counts[.livros, default: 0] > 0 {
                setInicioNav(InicioNav(section: .livros, index: 0))
            } else {
                openBookSwitcher()
            }
        case .create: runInicioAction(.newNote)
        case .refresh: reloadInicio(force: true)
        case .hints: startHints()
        case .contextMenu: openInicioMenu()
        case .rename, .delete, .yank, .paste, .toggleHidden, .togglePreview: return true
        case .historyBack, .historyForward: return true
        case .pending: return true
        default: return performShared(action)
        }
        return true
    }

    /// The Hoje entry under the cursor.
    var inicioCursorEntry: AgendaEntry? {
        let list = inicioTodayVisible
        guard inicio.nav.section == .hoje, list.indices.contains(inicio.nav.index) else { return nil }
        return list[inicio.nav.index]
    }

    private func inicioBookReadOnly(_ e: AgendaEntry) -> Bool {
        guard let b = books.book(e.bookID) else { return true }
        return sync.status(for: b) == .readOnly
    }

    /// `m` / the menu key: the cursor row's menu, under the row.
    func openInicioMenu() {
        let n = inicio.nav
        touchInicioNav()
        let title: String
        switch n.section {
        case .hoje: title = inicioCursorEntry?.title ?? L("home.section.today")
        case .recentes: title = inicioRecentsVisible.indices.contains(n.index) ? inicioRecentsVisible[n.index].title : L("home.section.recent")
        case .livros: title = inicioBookList.indices.contains(n.index) ? inicioBookList[n.index].name : L("home.section.books")
        case .acoes:
            showToast(L("home.toast.actions_no_menu"), tone: .info)
            return
        }
        let entries = InicioMenu.entries(n.section, entry: inicioCursorEntry,
                                         readOnly: inicioCursorEntry.map(inicioBookReadOnly) ?? false, today: inicio.day)
        guard !entries.isEmpty else { return }
        keymap.reset()
        withMotion(.fast) { inicio.menu = InicioMenuState(title: title, entries: entries, anchor: n) }
    }

    /// `gS` / "Mudar status…": the status picker of the Hoje task / card.
    func openInicioStatusPicker() {
        guard let e = inicioCursorEntry, e.item.addr != nil, e.item.kind == "task" || e.item.kind == "card" else {
            showToast(L("home.toast.gs_today"), tone: .info)
            return
        }
        if inicioBookReadOnly(e) {
            showToast(L("home.toast.read_only"), tone: .warning)
            return
        }
        let symbol = e.item.status?.symbol.str ?? (e.item.done ? "x" : " ")
        let modifier = e.item.status?.modifier.str ?? ""
        keymap.reset()
        withMotion(.fast) {
            inicio.menu = InicioMenuState(kind: .status, title: L("home.menu.status_title"), entries: InicioMenu.statuses(OpsLive.activeStatuses, symbol: symbol, modifier: modifier),
                                          anchor: inicio.nav)
        }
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
        let n = inicio.nav
        let entry = inicioCursorEntry
        switch a {
        case .open: activateInicio()
        case .split: openInicioInSplit()
        case .linked: if let l = entry?.linkedEntry { openInicioToday(l) }
        case .toggle: if let entry { toggleInicioItem(entry) }
        case .status: openInicioStatusPicker()
        case .promote: if let entry { promoteAgendaEntry(entry) }
        case let .reschedule(q): if let entry { rescheduleInicioItem(entry, to: q) }
        case let .setStatus(sym): if let entry { setInicioItemStatus(entry, .set(symbol: sym, modifier: nil)) }
        case let .setModifier(mod): if let entry { setInicioItemStatus(entry, .set(symbol: nil, modifier: mod)) }
        case .recentsBook:
            var book: String?
            if n.section == .livros, inicioBookList.indices.contains(n.index) { book = inicioBookList[n.index].id }
            if n.section == .recentes, inicioRecentsVisible.indices.contains(n.index) { book = inicioRecentsVisible[n.index].bookID }
            guard let book else { return }
            withMotion(.standard) { inicio.recentsBook = book }
            setInicioNav(InicioNav(section: .recentes, index: 0))
        }
    }

    /// `h` / Esc: clear the filter, then the Recentes book. False when
    /// there was nothing to clear (Esc then leaves Início).
    func inicioBack() -> Bool {
        if inicioFiltering { clearInicioFilter(); return true }
        if inicio.recentsBook != nil {
            withMotion(.standard) { inicio.recentsBook = nil }
            settleInicioNav()
            return true
        }
        return false
    }

    /// `o`: the note under the cursor (Hoje / Recentes) in a vertical
    /// split (SPEC-PARTE2 §2.1): beside the current book's note; a note
    /// of another book joins the current book in a cross-book pane
    /// (§3.1) — the app does not move to the other book.
    func openInicioInSplit() {
        let n = inicio.nav
        var target: (book: String, path: String)?
        switch n.section {
        case .hoje:
            let list = inicioTodayVisible
            if list.indices.contains(n.index) { target = (list[n.index].bookID, list[n.index].item.note.str) }
        case .recentes:
            let list = inicioRecentsVisible
            if list.indices.contains(n.index) { target = (list[n.index].bookID, list[n.index].path) }
        default:
            activateInicio()
            return
        }
        guard let target else { return }
        inicioOpenBeside(book: target.book, path: target.path)
    }

    /// `o` / ⌘-click on a Hoje / Recentes note (SPEC-PARTE2 §2.1, §3.1).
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

    /// `b`: on a Livros row, pin Recentes to that book and go there;
    /// elsewhere cycle "Todos os livros" → each book with recents.
    func cycleInicioRecentsBook() {
        let n = inicio.nav
        let list = inicioBookList
        if n.section == .livros, list.indices.contains(n.index) {
            let id = list[n.index].id
            withMotion(.standard) { inicio.recentsBook = id }
            if !inicioRecentsVisible.isEmpty { setInicioNav(InicioNav(section: .recentes, index: 0)) }
            return
        }
        var order: [String] = []
        let known = Set(books.books.map(\.id))
        for b in BookSwitcherOrder.flattened(books.books) where inicio.recents.contains(where: { $0.bookID == b.id }) {
            order.append(b.id)
        }
        let next = InicioFilter.cycleBook(inicio.recentsBook.flatMap { known.contains($0) ? $0 : nil }, order: order)
        withMotion(.standard) { inicio.recentsBook = next }
        settleInicioNav()
    }

    static var inicioLegendItems: [LegendItem] { [
        .init("j k", L("home.legend.move"), .keys("j")), .init("Tab", L("home.legend.section")), .init("⏎", L("home.legend.open"), .keys("l")),
        .init("x", L("home.legend.complete")), .init("m", L("home.legend.menu"), .keys("m")), .init("gS", L("home.legend.status")),
        .init("f", L("home.legend.hints"), .keys("f")),
        .init("/", L("home.legend.filter"), .keys("/")), .init("b", L("home.legend.recents_by_book"), .keys("b")),
        .init("gb", L("home.legend.books"), .keys("gb")), .init("space", L("home.legend.commands"), .keys(" ")),
        .init("␣da", L("home.legend.agenda")), .init("␣dh", L("home.legend.today")), .init("r", L("home.legend.refresh"), .keys("r")),
        .init("?", L("home.legend.keys"), .keys("?")),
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
        let today = appState.inicioTodayVisible.map { e -> AgendaEntry in
            guard s.toggled.contains(e.id) else { return e }
            var c = e
            c.item.done.toggle()
            return c
        }
        TimelineView(.everyMinute) { ctx in
            InicioView(
                greeting: InicioClock.greeting(ctx.date), date: InicioClock.longDate(ctx.date),
                accounts: accountDots, today: today, todayTotal: s.todayTotal, day: s.day,
                todayLoading: s.todayLoading && s.today.isEmpty,
                recents: appState.inicioRecentsVisible.map { r in
                    InicioRecentRow(id: r.id, title: r.title, book: appState.books.book(r.bookID)?.name ?? "",
                                    when: InicioClock.relative(r.openedAt, now: ctx.date), kind: r.kind)
                },
                groups: groups,
                nav: appState.showFloatingExplorer || appState.showPalette ? nil : s.nav,
                callbacks: InicioCallbacks(
                    toggle: { appState.toggleInicioItem($0) },
                    openToday: { appState.openInicioToday($0) },
                    openRecent: { appState.openInicioRecent($0) },
                    openBook: { appState.openInicioBook($0) },
                    action: { appState.runInicioAction($0) },
                    newBook: { appState.showNewBook = true },
                    linkBook: { appState.showLinkFolder = true },
                    select: { n in appState.inicio.menu = nil; appState.setInicioNav(n) },
                    promote: { appState.promoteAgendaEntry($0) },
                    menuPick: { appState.runInicioMenu($0) }
                ),
                filter: s.filter, filterTyping: s.filterTyping,
                recentsScope: appState.inicioRecentsBook.flatMap { appState.books.book($0)?.name } ?? L("home.recents.all_books"),
                menu: s.menu
            )
        }
        // f / F: Início's rows, actions and links join hint mode.
        .environment(\.lumiHints, LumiHintRegistrar(
            space: shellHintSpace,
            set: { id, frame, action in appState.hintRegistry.set(id, frame: frame, action: action) },
            remove: { appState.hintRegistry.remove($0) }
        ))
        .onAppear { appState.reloadInicio() }
        .onChange(of: appState.books.books.map(\.id)) { _, _ in appState.reloadInicio() }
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

    private var accountDots: [InicioAccountDot] {
        appState.accounts.accounts.map { acc in
            let key = acc.key
            let statuses = appState.books.books.filter { $0.accountKey == key }.map { appState.sync.status(for: $0) }
            let color: Color
            let codes = Set(statuses.map(\.code))
            if !appState.accounts.state(key).isSignedIn || codes.contains("needs_sign_in") {
                color = theme.warning
            } else if codes.contains("error") {
                color = theme.error
            } else if statuses.contains(.syncing) {
                color = theme.info
            } else if statuses.contains(.offline) {
                color = theme.ramp.ink3
            } else {
                color = Color.green.opacity(0.85)
            }
            return InicioAccountDot(id: key.description, label: key.description, color: color)
        }
    }

    private var groups: [InicioBookGroup] {
        let lastOpened = InicioFilter.lastOpened(appState.inicio.recents)
        let now = Date()
        return appState.inicioBookGroups.map { g in
            InicioBookGroup(id: g.id, title: g.title, subtitle: g.subtitle, books: g.books.map { book in
                let status = appState.sync.status(for: book)
                let open = book.id == appState.openBook?.id
                let count = open ? appState.explorer.tree.noteCount : appState.bookNoteCounts[book.id]
                var parts: [String] = []
                if let count, count > 0 { parts.append(BooksShelf.notes(count)) }
                if let last = appState.bookMemory.lastNote(forBook: book.id) { parts.append(L("home.books.last_note", NoteTree.stem(last))) }
                if parts.isEmpty {
                    parts.append(book.kind == .local
                        ? (book.path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? L("home.status.local"))
                        : book.serverURL.map(ServerURL.displayHost) ?? "")
                }
                return InicioBookCard(id: book.id, name: book.name, isLocal: book.kind == .local, statusLabel: Self.statusPT(status),
                                      statusColor: BookStatusStyle.color(status, theme), detail: parts.joined(separator: " · "),
                                      isOpen: open, account: BookStatusStyle.accountLine(book),
                                      notes: count.flatMap { $0 > 0 ? BooksShelf.notes($0) : nil },
                                      when: lastOpened[book.id].map { InicioClock.relative($0, now: now) } ?? "",
                                      syncing: status == .syncing)
            })
        }
    }
}
