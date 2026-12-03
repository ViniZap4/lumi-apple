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
    /// `f`: the book Recentes is pinned to (nil: every book).
    var recentsBook: String?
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
        withMotion(.standard) { inicio.shown = true }
        reloadInicio()
        inicio.nav = InicioNav.start(inicioCounts)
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
        inicio.nav.clamp(inicioCounts)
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
        inicio.nav.clamp(inicioCounts)
    }

    // MARK: Actions

    /// `x` / the checkbox: one toggle op on the item's note. The open
    /// book goes through the live path (editor, undo toast); other local
    /// books write the file; server books use their own account.
    func toggleInicioItem(_ e: AgendaEntry) {
        guard let book = books.book(e.bookID) else { return }
        let checked = !(e.item.done || inicio.toggled.contains(e.id))
        guard let op = AgendaOps.toggle(e.item, checked: checked, today: inicio.day) else {
            showToast("Só tarefas e cartões são marcados aqui", tone: .info)
            return
        }
        if openBook?.id == book.id {
            toggleAgendaItem(e)
        } else if let vault = book.vaultUUID, let key = book.accountKey, let client = accounts.client(for: key) {
            let call = OpCall(op: op.name, note: e.noteRef, args: op.args)
            Task { @MainActor [weak self] in
                do {
                    let r = try await OpsExecutorClient(client: client).run(vaultID: vault, ops: [call], idempotencyKey: ULID.make())
                    if let err = r.firstError { self?.showToast(err.messagePT, tone: .warning) }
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
            } catch let err as OpError {
                showToast(err.messagePT, tone: .warning)
                return
            } catch {
                showToast("Não foi possível marcar a tarefa", tone: .warning)
                return
            }
        } else {
            showToast("Livro indisponível: \(book.name)", tone: .warning)
            return
        }
        withMotion(.fast) {
            if checked { inicio.toggled.insert(e.id) } else { inicio.toggled.remove(e.id) }
        }
        if openBook?.id != book.id { showToast(checked ? "Concluída" : "Reaberta", tone: .success) }
        reminders.replanSoon()
        Task { await inicio.cache.invalidate(book.id) }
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
        guard let book = books.book(e.bookID) else { return }
        Task { @MainActor in
            await inicioEnter(book, explore: false)
            if !openNote(atPath: e.item.note.str) { showToast("Nota não encontrada: \(e.item.note.str)", tone: .warning) }
        }
    }

    func openInicioRecent(_ i: Int) {
        let list = inicioRecentsVisible
        guard list.indices.contains(i) else { return }
        let r = list[i]
        guard let book = books.book(r.bookID) else { return }
        Task { @MainActor in
            await inicioEnter(book, explore: false)
            if !openNote(atPath: r.path) {
                inicioRecents.forget(path: r.path, book: r.bookID)
                showToast("Nota não encontrada: \(r.title)", tone: .warning)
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
                showToast("Crie ou vincule um livro primeiro", tone: .warning)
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

    /// HOME2 vim motions (same contract as web and TUI): one flat list
    /// across sections — j/k (counts), gg/G, ⌃d/⌃u half page; Tab /
    /// Shift-Tab between sections; l / Enter open, `o` in a vsplit; `/`
    /// filters (n/N); `b` pins Recentes to a book (on a Livros row: that
    /// book; elsewhere it cycles); `h` / Esc clear the filter, then the
    /// book; Esc then goes back to the open book; x toggles a Hoje item;
    /// `f` hints, as everywhere. `gb` goes to Livros; Space, `?`, `,`,
    /// `[ ]`, g1–9 mean what they mean everywhere.
    func handleInicioKey(_ k: KeyStroke) -> Bool {
        if k.command || k.option { return false }
        if inicio.filterTyping { return handleInicioFilterKey(k) }
        if k.special == .tab {
            keymap.reset()
            let counts = inicioCounts
            withMotion(.travel) { inicio.nav.cycle(Self.shiftHeld ? -1 : 1, counts) }
            return true
        }
        if k.special == nil, !k.control, keymap.pendingDisplay.isEmpty, let c = k.chars {
            switch c {
            case "x":
                let list = inicioTodayVisible
                if inicio.nav.section == .hoje, list.indices.contains(inicio.nav.index) {
                    toggleInicioItem(list[inicio.nav.index])
                }
                return true
            case "b":
                cycleInicioRecentsBook()
                return true
            case "o":
                openInicioInSplit()
                return true
            case "r":
                reloadInicio(force: true)
                return true
            case "-":
                if openBook != nil { hideInicio(); openFloatingExplorer() } else { openFloatingExplorer(level: .books) }
                return true
            default: break
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard let action = keymap.feed(k, context: .explorer, now: now) else { return false }
        let counts = inicioCounts
        let half = max(1, inicioHalfPage)
        switch action {
        case let .move(n): withMotion(.travel) { inicio.nav.move(n, counts) }
        case let .halfPage(d): withMotion(.travel) { inicio.nav.move(d * half, counts) }
        case let .page(d): withMotion(.travel) { inicio.nav.move(d * half * 2, counts) }
        case .top: withMotion(.travel) { inicio.nav.top(counts) }
        case .bottom: withMotion(.travel) { inicio.nav.bottom(counts) }
        case .open, .edit: activateInicio()
        case .parent:
            _ = inicioBack()
        case .clearOrBack:
            if !inicioBack() { leaveInicio() }
        case .explore:
            if openBook != nil { hideInicio(); openFloatingExplorer() } else { openFloatingExplorer(level: .books) }
        case .filter:
            withMotion(.fast) { inicio.filterTyping = true }
        case .nextMatch, .prevMatch:
            let d = action == .nextMatch ? 1 : -1
            if inicioFiltering { withMotion(.travel) { inicio.nav.cycleItem(d, counts) } }
        case .books:
            if counts[.livros, default: 0] > 0 {
                withMotion(.travel) { inicio.nav = InicioNav(section: .livros, index: 0) }
            } else {
                openFloatingExplorer(level: .books)
            }
        case .create: runInicioAction(.newNote)
        case .refresh: reloadInicio(force: true)
        case .hints: startHints()
        case .rename, .delete, .yank, .paste, .toggleHidden, .togglePreview, .contextMenu: return true
        case .pending: return true
        default: return performShared(action)
        }
        return true
    }

    /// `h` / Esc: clear the filter, then the Recentes book. False when
    /// there was nothing to clear (Esc then leaves Início).
    func inicioBack() -> Bool {
        if inicioFiltering { clearInicioFilter(); return true }
        if inicio.recentsBook != nil {
            withMotion(.standard) { inicio.recentsBook = nil }
            inicio.nav.clamp(inicioCounts)
            return true
        }
        return false
    }

    /// `o`: the note under the cursor (Hoje / Recentes) in a vertical
    /// split beside what is open; with nothing open, or a note of
    /// another book, it just opens.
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
        guard openBook?.id == target.book, isNoteOpen else { activateInicio(); return }
        hideInicio()
        openNoteIn(target.path, where: .vsplit, from: focusedLeaf)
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
        inicio.nav.clamp(inicioCounts)
    }

    /// `b`: on a Livros row, pin Recentes to that book and go there;
    /// elsewhere cycle "Todos os livros" → each book with recents.
    func cycleInicioRecentsBook() {
        let n = inicio.nav
        let list = inicioBookList
        if n.section == .livros, list.indices.contains(n.index) {
            let id = list[n.index].id
            withMotion(.standard) { inicio.recentsBook = id }
            if !inicioRecentsVisible.isEmpty { withMotion(.travel) { inicio.nav = InicioNav(section: .recentes, index: 0) } }
            return
        }
        var order: [String] = []
        let known = Set(books.books.map(\.id))
        for b in BookSwitcherOrder.flattened(books.books) where inicio.recents.contains(where: { $0.bookID == b.id }) {
            order.append(b.id)
        }
        let next = InicioFilter.cycleBook(inicio.recentsBook.flatMap { known.contains($0) ? $0 : nil }, order: order)
        withMotion(.standard) { inicio.recentsBook = next }
        inicio.nav.clamp(inicioCounts)
    }

    static let inicioLegendItems: [LegendItem] = [
        .init("j k", "mover", .keys("j")), .init("Tab", "seção"), .init("⏎", "abrir", .keys("l")),
        .init("/", "filtrar", .keys("/")), .init("b", "recentes por livro", .keys("b")), .init("x", "concluir"),
        .init("gb", "livros", .keys("gb")), .init("space", "comandos", .keys(" ")),
        .init("␣da", "agenda"), .init("␣dh", "hoje"), .init("r", "atualizar", .keys("r")), .init("?", "teclas", .keys("?")),
    ]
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
                    select: { n in appState.withMotion(.travel) { appState.inicio.nav = n } },
                    promote: { appState.promoteAgendaEntry($0) }
                ),
                filter: s.filter, filterTyping: s.filterTyping,
                recentsScope: appState.inicioRecentsBook.flatMap { appState.books.book($0)?.name } ?? "Todos os livros"
            )
        }
        .onAppear { appState.reloadInicio() }
        .onChange(of: appState.books.books.map(\.id)) { _, _ in appState.reloadInicio() }
    }

    /// The 7-state reducer's status in pt-BR.
    static func statusPT(_ s: BookSyncStatus) -> String {
        switch s {
        case .local: return "neste Mac"
        case .needsSignIn: return "entrar de novo"
        case .error: return "erro de sincronização"
        case .offline: return "offline"
        case .syncing: return "sincronizando"
        case .readOnly: return "somente leitura"
        case .upToDate: return "atualizado"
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
                if let count, count > 0 { parts.append(BooksShelf.plural(count, "nota", "notas")) }
                if let last = appState.bookMemory.lastNote(forBook: book.id) { parts.append("última: " + NoteTree.stem(last)) }
                if parts.isEmpty {
                    parts.append(book.kind == .local
                        ? (book.path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "neste Mac")
                        : book.serverURL.map(ServerURL.displayHost) ?? "")
                }
                return InicioBookCard(id: book.id, name: book.name, isLocal: book.kind == .local, statusLabel: Self.statusPT(status),
                                      statusColor: BooksColumns.color(status, theme), detail: parts.joined(separator: " · "),
                                      isOpen: open, account: BooksColumns.accountLine(book),
                                      notes: count.flatMap { $0 > 0 ? BooksShelf.plural($0, "nota", "notas") : nil },
                                      when: lastOpened[book.id].map { InicioClock.relative($0, now: now) } ?? "",
                                      syncing: status == .syncing)
            })
        }
    }
}
