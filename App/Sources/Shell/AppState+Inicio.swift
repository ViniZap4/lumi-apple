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
    @ObservationIgnored let cache = InicioAgendaCache(ttl: 90, maxConcurrent: 3)
    @ObservationIgnored var loadTask: Task<Void, Never>?
}

extension AppState {
    /// Início fills the window: asked for, or no book open.
    var inicioVisible: Bool { inicio.shown || openBook == nil }

    // MARK: Show / hide

    func showInicio() {
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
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

    /// Esc: back to the open book (nothing when none is open).
    func leaveInicio() {
        guard openBook != nil else { return }
        hideInicio()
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
        [.hoje: inicio.today.count, .recentes: inicio.recents.count,
         .livros: inicioBookList.count, .acoes: InicioAction.allCases.count]
    }

    /// Books in Início's order (grouped by account, like the shelf).
    var inicioBookList: [Book] { bookGroups.flatMap(\.books) }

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
        guard inicio.recents.indices.contains(i) else { return }
        let r = inicio.recents[i]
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

    private func activateInicio() {
        let n = inicio.nav
        switch n.section {
        case .hoje: if inicio.today.indices.contains(n.index) { openInicioToday(inicio.today[n.index]) }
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

    /// j/k move inside a section, Tab / Shift-Tab between sections, Enter
    /// (l, →) opens, x toggles a Hoje item, Esc back to the open book;
    /// `gb`, Space, `?`, `,`, `[ ]`, g1–9 mean what they mean everywhere.
    func handleInicioKey(_ k: KeyStroke) -> Bool {
        if k.command || k.option { return false }
        let counts = inicioCounts
        if k.special == .tab {
            keymap.reset()
            withMotion(.travel) { inicio.nav.cycle(Self.shiftHeld ? -1 : 1, counts) }
            return true
        }
        if k.special == nil, !k.control, k.chars == "x", keymap.pendingDisplay.isEmpty {
            if inicio.nav.section == .hoje, inicio.today.indices.contains(inicio.nav.index) {
                toggleInicioItem(inicio.today[inicio.nav.index])
            }
            return true
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard let action = keymap.feed(k, context: .explorer, now: now) else { return false }
        switch action {
        case let .move(n): withMotion(.travel) { inicio.nav.move(n, counts) }
        case let .halfPage(d), let .page(d): withMotion(.travel) { inicio.nav.move(d * 4, counts) }
        case .top: withMotion(.travel) { inicio.nav.top() }
        case .bottom: withMotion(.travel) { inicio.nav.bottom(counts) }
        case .open, .edit: activateInicio()
        case .clearOrBack: leaveInicio()
        case .parent, .explore:
            if openBook != nil { hideInicio(); openFloatingExplorer() } else { openFloatingExplorer(level: .books) }
        case .filter: runInicioAction(.search)
        case .create: runInicioAction(.newNote)
        case .refresh: reloadInicio(force: true)
        case .pending: return true
        default: return performShared(action)
        }
        return true
    }

    static let inicioLegendItems: [LegendItem] = [
        .init("j k", "mover", .keys("j")), .init("Tab", "seção"), .init("⏎", "abrir", .keys("l")),
        .init("x", "concluir"), .init("gb", "livros", .app("books")), .init("space", "comandos", .keys(" ")),
        .init("␣da", "agenda"), .init("␣dh", "hoje"), .init("R", "atualizar", .keys("R")), .init("?", "teclas", .keys("?")),
    ]
}

/// Início in the main area (LumiUI `InicioView` over the app's data).
struct InicioHost: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme

    var body: some View {
        let s = appState.inicio
        let today = s.today.map { e -> AgendaEntry in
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
                recents: s.recents.map { r in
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
                    select: { n in appState.withMotion(.travel) { appState.inicio.nav = n } }
                )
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
        appState.bookGroups.map { g in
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
                                      isOpen: open)
            })
        }
    }
}
