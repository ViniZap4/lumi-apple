import Foundation
import Observation
import LumiKit
import LumiUI

// Calendar parity with the web (projects v2b, owner 2026-12-03):
//   - "todos os livros" (`b`, the toolbar): the agenda of every book on
//     this device, read like Início's Hoje (one agenda.read per book, at
//     most 3 in flight, cached); other books' items carry their book's
//     tint and chip, `/` gains a book filter, and every write or open
//     goes to the item's own book;
//   - a timed note's end time comes from its frontmatter (`end:
//     YYYY-MM-DDTHH:MM`), so its block has its real height and dragging
//     the block's bottom edge writes `date.set end` (one op, Desfazer);
//   - each pane keeps its own cursor (view, day, 24 h), and the panes
//     showing the calendar / agenda come back with the book's layout;
//   - a re-read pulses the items that changed.

/// "Todos os livros": the other books' agenda.
@Observable
@MainActor
final class CalendarBooksState {
    static let key = "lumi.calendar.allBooks"
    var on = UserDefaults.standard.bool(forKey: CalendarBooksState.key) {
        didSet { UserDefaults.standard.set(on, forKey: Self.key) }
    }
    /// Items of the books other than the open one.
    var entries: [AgendaEntry] = []
    var failed: [String] = []
    @ObservationIgnored let cache = InicioAgendaCache(ttl: 60, maxConcurrent: 3)
    @ObservationIgnored var loadTask: Task<Void, Never>?
}

extension AppState {
    // MARK: Entries

    /// The calendar's items: the open book's (with their end times and
    /// the book's name), plus every other book's when "todos os livros"
    /// is on.
    var calendarEntries: [AgendaEntry] {
        let name = openBook?.name ?? ""
        let home = dates.entries.map { e -> AgendaEntry in
            var e = e
            if e.bookName.isEmpty { e.bookName = name }
            if e.item.kind == "note", !e.item.time.isEmpty, let d = e.day { e.endTime = dates.noteEnds[e.item.note.str + "|" + d] }
            return e
        }
        return calendarBooks.on ? home + calendarBooks.entries : home
    }

    /// `b` / the toolbar: every book ⇄ this book.
    func toggleCalendarBooks() {
        withMotion(.standard) { calendarBooks.on.toggle() }
        if !calendarBooks.on, dates.filter.book != nil { dates.filter.book = nil }
        showToast(calendarBooks.on ? L("dates.toast.all_books") : L("dates.toast.only_book", openBook?.name ?? L("dates.toast.this_book")), tone: .info)
        reloadCalendarBooks(force: true)
    }

    /// Read the other books' agenda (bounded pool, cached).
    func reloadCalendarBooks(force: Bool = false) {
        calendarBooks.loadTask?.cancel()
        guard calendarBooks.on, let home = openBook?.id else {
            calendarBooks.entries = []
            return
        }
        let query = Self.agendaQuery(today: AgendaCalendar.today())
        let fetches = calendarFetches(query: query, except: home)
        let cache = calendarBooks.cache
        let day = AgendaCalendar.today()
        calendarBooks.loadTask = Task { [weak self] in
            let cached = await cache.cached(books: fetches.map(\.bookID), day: day)
            if let self, !Task.isCancelled, !cached.isEmpty, self.calendarBooks.entries.isEmpty { self.calendarBooks.entries = cached }
            let fresh = await cache.refresh(fetches, day: day, force: force)
            guard let self, !Task.isCancelled else { return }
            self.pulseCalendar(old: self.calendarBooks.entries, new: fresh)
            self.calendarBooks.entries = fresh
        }
    }

    /// One agenda.read per book on this device (not `except`): local
    /// books plan over their files; server books use their account.
    private func calendarFetches(query: Ops.AgendaQuery, except: String) -> [InicioAgendaCache.Fetch] {
        let today = AgendaCalendar.today()
        var out: [InicioAgendaCache.Fetch] = []
        for book in books.books where book.id != except {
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

    // MARK: Note end times

    /// Timed notes: their frontmatter `end` on the same day (agenda.read
    /// carries `end` as a date). Read once per note and day.
    func loadCalendarNoteEnds() {
        for e in dates.entries where e.item.kind == "note" && !e.item.time.isEmpty {
            guard let day = e.day else { continue }
            let path = e.item.note.str, k = path + "|" + day
            guard !dates.endAsked.contains(k) else { continue }
            dates.endAsked.insert(k)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .remote = self.explorer.source, let id = self.remoteNoteID(path),
                   self.remoteVaultsStore.frontmatters[id] == nil {
                    await self.remoteVaultsStore.refreshFrontmatter(noteID: id)
                }
                guard let end = self.tableFrontmatter(path: path)?.pmString("end"),
                      let r = end.range(of: #"^\d{4}-\d{2}-\d{2}[T ]\d{1,2}:\d{2}"#, options: .regularExpression) else { return }
                let s = String(end[r])
                guard s.hasPrefix(day) else { return }
                var hm = String(s.dropFirst(11))
                if hm.count == 4 { hm = "0" + hm }
                if self.dates.noteEnds[k] != hm { self.dates.noteEnds[k] = hm }
            }
        }
    }

    /// Drag a timed note's bottom edge: `date.set end` with the time (one
    /// op, Desfazer), in the note's own book.
    func resizeCalendarItem(_ e: AgendaEntry, end: String) {
        guard let day = e.day else { return }
        let k = e.item.note.str + "|" + day
        withMotion(.fast) { dates.noteEnds[k] = end }
        let op = AgendaOps.setField(e.item, "end", "\(day)T\(end)")
        if isOtherBook(e) {
            runInicioOp(e, op, done: L("dates.toast.ends_at", end))
            calendarOtherBookChanged(e)
        } else {
            applyDateOp(op, to: e, done: L("dates.toast.ends_at", end))
        }
    }

    // MARK: Writes and opens in the item's own book

    func isOtherBook(_ e: AgendaEntry) -> Bool { openBook.map { e.bookID != $0.id } ?? false }

    private func calendarOtherBookChanged(_ e: AgendaEntry) {
        reminders.replanSoon()
        Task { [weak self] in
            await self?.calendarBooks.cache.invalidate(e.bookID)
            try? await Task.sleep(for: .milliseconds(500))
            self?.reloadCalendarBooks()
        }
    }

    func calendarToggle(_ e: AgendaEntry) {
        guard isOtherBook(e) else { return toggleAgendaItem(e) }
        guard let op = AgendaOps.toggle(e.item, checked: !e.item.done, today: dates.today) else { return }
        if runInicioOp(e, op, done: e.item.done ? L("dates.toast.reopened") : L("dates.toast.completed")) { calendarOtherBookChanged(e) }
    }

    func calendarReschedule(_ e: AgendaEntry, to day: String?) {
        guard isOtherBook(e) else { return rescheduleAgendaItem(e, to: day) }
        if runInicioOp(e, AgendaOps.reschedule(e.item, to: day),
                       done: day.map { L("dates.toast.rescheduled", AgendaCalendar.shortLabel($0)) } ?? L("dates.toast.date_removed")) {
            calendarOtherBookChanged(e)
        }
    }

    func calendarRetime(_ e: AgendaEntry, day: String, time: String?) {
        guard isOtherBook(e) else { return retimeAgendaItem(e, day: day, time: time) }
        guard let first = AgendaOps.retimeOps(e.item, day: day, time: time).first else { return }
        if runInicioOp(e, first, done: L("dates.toast.moved_to", AgendaCalendar.shortLabel(day) + (time.map { " " + $0 } ?? ""))) {
            calendarOtherBookChanged(e)
        }
    }

    /// Open an item: this book's in the pane (or beside it). Another
    /// book's (*Todos os livros*, `b`): `o` / `⌃v` / ⌘-click put it in a
    /// cross-book pane beside the open book's note without leaving it
    /// (SPEC-PARTE2 §3.1); `Enter`, or nothing to sit beside, opens it in
    /// its own book (like Início's Hoje).
    func calendarOpen(_ e: AgendaEntry, split: Bool) {
        guard isOtherBook(e) else { return openAgendaItem(e, split: split) }
        guard books.book(e.bookID) != nil else {
            showToast(L("dates.toast.book_gone"), tone: .warning)
            return
        }
        let path = e.item.note.str
        // The calendar's own pane is what sits beside: the note goes next
        // to it (the open book's note stays the primary).
        switch CrossBookRules.calendarOpen(noteBook: e.bookID, open: openBook?.id, split: split, noteOpen: isNoteOpen) {
        case .besideCurrent:
            openCrossBookBeside(book: e.bookID, path: path, target: focusedLeaf)
        default:
            closeDates()
            openNoteInOwnBook(e.bookID, path: path)
        }
    }

    // MARK: Per-pane cursor and persistence

    /// The cursor a pane shows (the focused pane edits `dates.cursor`).
    func calendarCursor(_ leaf: PaneLeafID) -> CalendarCursor {
        leaf == dates.cursorOwner || dates.cursorOwner == nil ? dates.cursor : paneCalendarCursors[leaf] ?? dates.cursor
    }

    func setCalendarCursor(_ c: CalendarCursor, for leaf: PaneLeafID) {
        if leaf == dates.cursorOwner || dates.cursorOwner == nil {
            dates.cursor = c
            dates.cursorOwner = leaf
        } else {
            paneCalendarCursors[leaf] = c
        }
        persistCalendarPanes()
    }

    /// Focus moved: the focused calendar pane takes the shared cursor
    /// (the keys move it); the one it left keeps its own. Idempotent.
    func syncCalendarCursor() {
        let f = focusedLeaf
        guard paneSurface(f) != nil, dates.cursorOwner != f else { return }
        if let o = dates.cursorOwner { paneCalendarCursors[o] = dates.cursor }
        if let mine = paneCalendarCursors[f] { dates.cursor = mine }
        dates.cursorOwner = f
    }

    private func calendarPanesKey(_ book: String? = nil) -> String { "lumi.calendarPanes." + (book ?? openBook?.id ?? "") }

    /// Save which panes show the calendar / agenda and their cursors.
    func persistCalendarPanes() {
        guard openBook != nil else { return }
        var out: [String: [String: Any]] = [:]
        for (leaf, tab) in paneSurfaces {
            let c = leaf == dates.cursorOwner ? dates.cursor : paneCalendarCursors[leaf] ?? dates.cursor
            out[String(leaf.raw)] = ["tab": tab == .agenda ? "agenda" : "calendar", "view": c.view.rawValue, "day": c.day, "full": c.fullDay]
        }
        UserDefaults.standard.set(out, forKey: calendarPanesKey())
    }

    /// The book's layout came back: its calendar / agenda panes too.
    func restoreCalendarPanes(leaves: [PaneLeafID], book: String) {
        paneSurfaces = [:]
        paneCalendarCursors = [:]
        dates.cursorOwner = nil
        guard let saved = UserDefaults.standard.dictionary(forKey: calendarPanesKey(book)) as? [String: [String: Any]] else {
            dates.isOpen = false
            return
        }
        for leaf in leaves {
            guard let s = saved[String(leaf.raw)] else { continue }
            paneSurfaces[leaf] = (s["tab"] as? String) == "agenda" ? .agenda : .calendar
            var c = CalendarCursor(day: (s["day"] as? String) ?? AgendaCalendar.today(),
                                   view: (s["view"] as? String).flatMap(CalendarViewKind.init(rawValue:)) ?? .month)
            c.fullDay = s["full"] as? Bool ?? false
            paneCalendarCursors[leaf] = c
        }
        dates.isOpen = !paneSurfaces.isEmpty
        if paneSurfaces[primaryLeaf] != nil {
            // The book reopening its last note keeps the calendar over it.
            dates.keepPrimaryUntil = Date().addingTimeInterval(4)
        }
    }

    /// The pane's calendar is on screen: read the book's agenda (and the
    /// other books' when asked) once the book's source is known.
    var datesSourceKey: String {
        switch explorer.source {
        case let .local(root): return root.path
        case let .remote(id): return id.uuidString
        case .none: return ""
        }
    }

    // MARK: Re-read pulse

    /// Items that are new or changed since the last read pulse once.
    func pulseCalendar(old: [AgendaEntry], new: [AgendaEntry]) {
        guard !old.isEmpty else { return }
        let before = Dictionary(old.map { ($0.id, Self.pulseSig($0)) }, uniquingKeysWith: { a, _ in a })
        let changed = Set(new.filter { before[$0.id] != Self.pulseSig($0) }.map(\.id))
        guard !changed.isEmpty, changed.count < 40 else { return }
        dates.pulsed = changed
        dates.pulseTick += 1
    }

    private static func pulseSig(_ e: AgendaEntry) -> String {
        let it = e.item
        return "\(it.title.str)|\(it.date.str)|\(it.time.str)|\(it.done)|\(it.due.str)|\(it.end.str)"
    }
}
