import Foundation
import Observation
import LumiKit
import LumiUI

// Agenda, calendar and daily notes of the open book (SPEC-DATES §7.3;
// keys proposed in batch-dates/KEYMAP-PROPOSAL-mac.md: Space d a / d c /
// d h). Reads: agenda.read on the executor (server books) or the local
// planner over the book's files. Writes: one op per gesture — the live
// path (`applyNoteEdits`, origin lumi:op) when the note is open or local,
// else the executor with a "Desfazer" toast.

/// The dates surface's state (one per window).
@Observable
@MainActor
final class DatesState {
    var isOpen = false
    var tab: DatesSurfaceView.Tab = .agenda
    var mode: CalendarMode = .month
    var anchor = AgendaCalendar.today()
    var selection: String?
    var entries: [AgendaEntry] = []
    var loading = false
    var today = AgendaCalendar.today()
    /// The open book's date settings (daily folder, zone).
    var settings = BookDateSettings()
    /// The calendar pane's cursor (view, day, hour, item), filter and
    /// pending quick add (redesign 2026-12-03).
    var cursor = CalendarCursor(day: AgendaCalendar.today())
    var filter = CalendarFilter()
    var quickAdd: CalendarQuickAdd?
    var filterFocusTick = 0
    /// The pane whose cursor `cursor` is (the focused calendar pane).
    var cursorOwner: PaneLeafID?
    /// Timed notes' end "HH:MM" by "path|day" (their frontmatter `end`).
    var noteEnds: [String: String] = [:]
    @ObservationIgnored var endAsked: Set<String> = []
    /// Items that changed at the last re-read (they pulse once).
    var pulsed: Set<String> = []
    var pulseTick = 0
    /// A restored calendar in the primary pane survives the book
    /// reopening its last note under it (until then).
    @ObservationIgnored var keepPrimaryUntil: Date?
    @ObservationIgnored var loadTask: Task<Void, Never>?
}

extension AppState {
    // MARK: Open / close

    /// Agenda / Calendário open like a view in the focused pane (`split`:
    /// beside it), not over the shell. The tab stays with the pane.
    func openDates(_ tab: DatesSurfaceView.Tab, split: Bool = false) {
        guard openBook != nil else {
            showToast(L("dates.toast.open_book_agenda"), tone: .warning)
            return
        }
        hideInicio()
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        dates.tab = tab
        dates.today = AgendaCalendar.today()
        if !dates.isOpen { dates.cursor = CalendarCursor(day: dates.today, view: dates.cursor.view) }
        var leaf = isNoteOpen ? focusedLeaf : primaryLeaf
        if split, isNoteOpen, let p = panePath(focusedLeaf) {
            splitPane(.vertical, note: p, view: .reading, target: focusedLeaf)
            leaf = focusedLeaf
        }
        if paneSurfaces[leaf] == nil, dates.cursorOwner != nil, dates.cursorOwner != leaf {
            // A new calendar pane starts from today, its own cursor.
            if let o = dates.cursorOwner { paneCalendarCursors[o] = dates.cursor }
            dates.cursor = CalendarCursor(day: dates.today, view: dates.cursor.view)
        }
        dates.cursorOwner = leaf
        withMotion(.standard) {
            paneSurfaces[leaf] = tab
            dates.isOpen = true
        }
        persistCalendarPanes()
        reloadAgenda()
        reloadCalendarBooks()
    }

    /// Close the dates view of a pane (the focused one), back to its note.
    func closeDates(_ leaf: PaneLeafID? = nil) {
        let l = leaf ?? (paneSurfaces[focusedLeaf] != nil ? focusedLeaf : paneSurfaces.keys.first)
        withMotion(.fast) {
            if let l { paneSurfaces[l] = nil }
            dates.isOpen = !paneSurfaces.isEmpty
            dates.quickAdd = nil
        }
        if let l {
            paneCalendarCursors[l] = nil
            if dates.cursorOwner == l { dates.cursorOwner = nil }
        }
        persistCalendarPanes()
    }

    /// The dates view a pane shows, if any.
    func paneSurface(_ leaf: PaneLeafID) -> DatesSurfaceView.Tab? {
        guard let t = paneSurfaces[leaf] else { return nil }
        // Without a note open only the primary pane exists.
        if !isNoteOpen, leaf != primaryLeaf { return nil }
        return t
    }

    // MARK: Read

    /// The agenda query: a window around today wide enough for the
    /// calendar (≤ 366 days), with overdue, undated and done items (the
    /// agenda hides done ones; the calendar shows them struck through).
    static func agendaQuery(today: String) -> Ops.AgendaQuery {
        Ops.AgendaQuery(from: GS(AgendaCalendar.add(today, -120)), to: GS(AgendaCalendar.add(today, 240)),
                        done: true, overdue: true, undated: true)
    }

    func reloadAgenda(soon: Bool = false) {
        guard let book = openBook else { return }
        dates.loadTask?.cancel()
        let today = AgendaCalendar.today()
        dates.today = today
        let query = Self.agendaQuery(today: today)
        dates.loading = true
        switch explorer.source {
        case let .local(root):
            flushLocalDocs()
            var live: [String: String] = [:]
            for p in localDocs.keys { if let t = liveNoteText(p) { live[p] = t } }
            let liveTexts = live
            dates.loadTask = Task { [weak self] in
                let (items, settings) = await Task.detached(priority: .userInitiated) { () -> ([Ops.AgendaItem], BookDateSettings) in
                    let settings = BookDateSettings.load(root: root)
                    var scan = LinkOps.scanLocalBook(root: root)
                    for (p, t) in liveTexts { scan.texts[p] = t }
                    let items = (try? LocalAgenda.read(texts: scan.texts, paths: scan.paths, query: query, today: today,
                                                       daily: settings.daily)) ?? []
                    return (items, settings)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.dates.settings = settings
                if let read = try? BookDateSettings.read(root: root) { self.applyBookSettings(read, for: book.id) }
                let fresh = items.map { AgendaEntry(item: $0, bookID: book.id, bookName: "") }
                self.pulseCalendar(old: self.dates.entries, new: fresh)
                self.dates.entries = fresh
                self.dates.loading = false
                self.loadCalendarNoteEnds()
            }
        case let .remote(vaultID):
            let executor = opsExecutor
            let client = remoteVaultsStore.apiClient
            dates.loadTask = Task { [weak self] in
                if soon { try? await Task.sleep(for: .milliseconds(400)) }
                do {
                    let items = try await executor.agenda(vaultID: vaultID, query: query)
                    let fetched = try? await client.bookSettings(vaultID: vaultID)
                    let settings = fetched ?? BookDateSettings()
                    guard let self, !Task.isCancelled else { return }
                    self.dates.settings = settings
                    if let fetched { self.applyBookSettings(fetched, for: book.id) }
                    let fresh = items.map { AgendaEntry(item: $0, bookID: book.id, vaultID: vaultID) }
                    self.pulseCalendar(old: self.dates.entries, new: fresh)
                    self.dates.entries = fresh
                    self.dates.endAsked = []
                    self.loadCalendarNoteEnds()
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.showToast((error as? OpError)?.localizedMessage ?? Self.opsTransportMessage(error), tone: .warning)
                }
                self?.dates.loading = false
            }
        case .none:
            dates.loading = false
        }
    }

    /// The agenda list hides done items; the calendar keeps them.
    var agendaEntriesForList: [AgendaEntry] { dates.entries.filter { !$0.item.done && $0.item.kind != "daily" || $0.item.kind == "daily" && $0.day == dates.today } }

    // MARK: Write

    var datesActions: AgendaActions {
        AgendaActions(
            toggle: { [weak self] e in self?.toggleAgendaItem(e) },
            reschedule: { [weak self] e, day in self?.rescheduleAgendaItem(e, to: day) },
            open: { [weak self] e, split in self?.openAgendaItem(e, split: split) },
            openDay: { [weak self] day in self?.openDaily(day) },
            promote: { [weak self] e in self?.promoteAgendaEntry(e) }
        )
    }

    func toggleAgendaItem(_ e: AgendaEntry) {
        guard let op = AgendaOps.toggle(e.item, checked: !e.item.done, today: dates.today) else { return }
        applyDateOp(op, to: e, done: e.item.done ? L("dates.toast.reopened") : L("dates.toast.completed"))
    }

    func rescheduleAgendaItem(_ e: AgendaEntry, to day: String?) {
        applyDateOp(AgendaOps.reschedule(e.item, to: day), to: e,
                    done: day.map { L("dates.toast.rescheduled", AgendaCalendar.shortLabel($0)) } ?? L("dates.toast.date_removed"))
    }

    /// Set any date field of an item (the reminder path asks for the
    /// notification permission the first time).
    func setAgendaField(_ e: AgendaEntry, field: String, value: String?) {
        if field == "remind", value != nil { reminders.requestPermissionIfNeeded() }
        applyDateOp(AgendaOps.setField(e.item, field, value), to: e, done: L("dates.toast.date_updated"))
    }

    /// The note kind the planners need for a path.
    static func opKind(_ path: String, text: String) -> String {
        Ops.kindOfPath(GS(path), GS(text)).str
    }

    /// Apply one date / toggle op to an agenda item's note.
    func applyDateOp(_ op: OpRequest, to e: AgendaEntry, done: String) {
        defer { reminders.replanSoon() }
        let path = e.item.note.str
        let frontmatterTarget = e.item.addr?["note"]?.b == true
        if case let .remote(vaultID) = explorer.source {
            // A live session plans locally (one lumi:op transaction); the
            // frontmatter lives outside the CRDT: executor.
            if !frontmatterTarget, let text = liveNoteText(path), applyPlanned(op, path: path, text: text, frontmatter: "external") {
                showToast(done, tone: .success)
            } else {
                runHeadlessOps(vaultID: vaultID, [OpCall(op: op.name, note: e.noteRef, args: op.args)], done: done)
            }
            reloadAgenda(soon: true)
            return
        }
        guard let text = liveNoteText(path) else {
            showToast(L("dates.toast.note_not_found", path), tone: .warning)
            return
        }
        guard let out = planned(op, path: path, text: text, frontmatter: "inline") else { return }
        let after = (try? OpsEdits.applyWire(text, out.edits)) ?? text
        let edits = out.edits.reversed().map(\.textEdit)
        if applyNoteEdits(path, edits, before: text) {
            let inverse = out.inverse.reversed().map(\.textEdit)
            showToast(done, tone: .success, action: ShellToast.Action(title: L("dates.toast.undo")) { [weak self] in
                guard let self else { return }
                if let cur = self.liveNoteText(path), NoteHeader.same(cur, after), self.applyNoteEdits(path, inverse, before: after) {
                    self.showToast(L("dates.toast.undone"), tone: .info)
                }
                self.reloadAgenda()
            })
        } else {
            showToast(L("dates.toast.note_changed"), tone: .warning)
        }
        reloadAgenda()
    }

    private func planned(_ op: OpRequest, path: String, text: String, frontmatter: String) -> OpOutput? {
        let ctx = OpsLive.context(kind: Self.opKind(path, text: text), frontmatter: frontmatter,
                                  meta: frontmatter == "inline" ? Ops.readFrontmatter(GS(text)) : nil)
        ctx.daily = dates.settings.daily
        do {
            return try Ops.run(op.name, GS(text), op.args, ctx)
        } catch let e as OpError {
            showToast(e.localizedMessage, tone: .warning)
        } catch {}
        return nil
    }

    private func applyPlanned(_ op: OpRequest, path: String, text: String, frontmatter: String) -> Bool {
        guard let out = planned(op, path: path, text: text, frontmatter: frontmatter), out.meta == nil else { return false }
        return applyNoteEdits(path, out.edits.reversed().map(\.textEdit), before: text)
    }

    // MARK: Open

    func openAgendaItem(_ e: AgendaEntry, split: Bool) {
        let path = e.item.note.str
        if !split { closeDates() }
        openNoteIn(path, where: split ? .vsplit : .current, from: focusedLeaf)
    }

    /// `daily.open` (create from the book template when missing), then
    /// open the note. "Hoje" is today's.
    func openDaily(_ day: String? = nil) {
        let date = day ?? AgendaCalendar.today()
        switch explorer.source {
        case let .local(root):
            let settings = BookDateSettings.load(root: root)
            let scan = LinkOps.scanLocalBook(root: root)
            do {
                let r = try LocalAgenda.dailyOpen(date: date, texts: scan.texts, paths: scan.paths, daily: settings.daily)
                if let text = r.create {
                    guard can("note.create") else { return }
                    let url = try LumiOpenURL.localNoteURL(r.path, in: root)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                    explorer.rescanLocal()
                    showToast(L("dates.toast.daily_created", r.path), tone: .success)
                }
                closeDates()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if !self.openNote(atPath: r.path) { self.showToast(L("dates.toast.note_not_found", r.path), tone: .warning) }
                }
            } catch let e as OpError {
                showToast(e.localizedMessage, tone: .warning)
            } catch {
                showToast(L("dates.toast.daily_failed"), tone: .warning)
            }
        case let .remote(vaultID):
            guard requireOnline(L("dates.online.open_daily")) else { return }
            let executor = opsExecutor
            let store = remoteVaultsStore
            Task { @MainActor [weak self] in
                do {
                    let r = try await executor.dailyOpen(vaultID: vaultID, date: date)
                    guard let self else { return }
                    if r.created {
                        await store.selectVault(vaultID)
                        self.showToast(L("dates.toast.daily_created", r.path), tone: .success)
                    }
                    self.closeDates()
                    if !self.openNote(atPath: r.path) { self.showToast(L("dates.toast.note_not_found", r.path), tone: .warning) }
                } catch {
                    self?.showToast((error as? OpError)?.localizedMessage ?? Self.opsTransportMessage(error), tone: .warning)
                }
            }
        case .none:
            showToast(L("dates.toast.open_book_first"), tone: .warning)
        }
    }

    /// "Canvas: linha do tempo" from the palette: canvas.layout timeline
    /// on the focused canvas through its live path (one lumi:op).
    func canvasTimeline() {
        guard let path = panePath(focusedLeaf), let text = liveNoteText(path) else {
            showToast(L("dates.toast.canvas_edit"), tone: .warning)
            return
        }
        let op = OpRequest("canvas.layout", .obj(["algo": .str("timeline")]))
        guard let out = planned(op, path: path, text: text, frontmatter: "inline") else { return }
        if out.edits.isEmpty { return showToast(L("dates.toast.nothing_to_arrange"), tone: .info) }
        if applyNoteEdits(path, out.edits.reversed().map(\.textEdit), before: text) {
            showToast(L("dates.toast.timeline"), tone: .success)
        }
    }

    // MARK: Calendar writes

    var calendarActions: CalendarActions {
        CalendarActions(
            // Writes and opens go to the item's own book ("todos os livros").
            base: AgendaActions(
                toggle: { [weak self] e in self?.calendarToggle(e) },
                reschedule: { [weak self] e, day in self?.calendarReschedule(e, to: day) },
                open: { [weak self] e, split in self?.calendarOpen(e, split: split) },
                openDay: { [weak self] day in self?.openDaily(day) },
                promote: { [weak self] e in self?.promoteAgendaEntry(e) }
            ),
            retime: { [weak self] e, day, time in self?.calendarRetime(e, day: day, time: time) },
            // A timed note's end (its frontmatter `end`): date.set end.
            resize: can("note.edit") ? { [weak self] e, end in self?.resizeCalendarItem(e, end: end) } : nil,
            quickAdd: { [weak self] day, minute, title in self?.quickAddTask(day: day, minute: minute, title: title) }
        )
    }

    /// Drag / `+` `-` / `>` `<`: a new day and time in one gesture (local
    /// and live notes: one planned edit, one undo; else the executor).
    func retimeAgendaItem(_ e: AgendaEntry, day: String, time: String?) {
        let path = e.item.note.str
        let label = L("dates.toast.moved_to", AgendaCalendar.shortLabel(day) + (time.map { " " + $0 } ?? ""))
        defer { reminders.replanSoon() }
        if case .local = explorer.source, let text = liveNoteText(path) {
            do {
                let after = try AgendaOps.retime(text: text, path: path, item: e.item, day: day, time: time, today: dates.today)
                guard after != text, let edit = TextDiff.edit(from: text, to: after) else { return }
                if applyNoteEdits(path, [edit], before: text) {
                    showToast(label, tone: .success, action: ShellToast.Action(title: L("dates.toast.undo")) { [weak self] in
                        guard let self, let cur = self.liveNoteText(path), NoteHeader.same(cur, after), let back = TextDiff.edit(from: after, to: text) else { return }
                        if self.applyNoteEdits(path, [back], before: after) { self.showToast(L("dates.toast.undone"), tone: .info) }
                        self.reloadAgenda()
                    })
                } else {
                    showToast(L("dates.toast.note_changed"), tone: .warning)
                }
            } catch let err as OpError {
                showToast(err.localizedMessage, tone: .warning)
            } catch {}
            reloadAgenda()
            return
        }
        // Server books: one op per call (the second needs the fresh line).
        let ops = AgendaOps.retimeOps(e.item, day: day, time: time)
        guard let first = ops.first else { return }
        applyDateOp(first, to: e, done: label)
        if ops.count > 1 { showToast(L("dates.toast.day_moved"), tone: .info) }
    }

    /// Quick add: a task on that day (and time) in the day's daily note.
    func quickAddTask(day: String, minute: Int?, title: String) {
        let text = minute.map { "\(title) [due:: \(day) \(CalendarTiming.hm($0))]" } ?? "\(title) 📅 \(day)"
        let op = OpRequest("task.add", .obj(["text": .str(GS(text))]))
        switch explorer.source {
        case let .local(root):
            let settings = BookDateSettings.load(root: root)
            let scan = LinkOps.scanLocalBook(root: root)
            do {
                let r = try LocalAgenda.dailyOpen(date: day, texts: scan.texts, paths: scan.paths, daily: settings.daily)
                if let t = r.create {
                    guard can("note.create") else { return }
                    let url = try LumiOpenURL.localNoteURL(r.path, in: root)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(t.utf8).write(to: url, options: .withoutOverwriting)
                    explorer.rescanLocal()
                }
                guard let cur = liveNoteText(r.path), let out = planned(op, path: r.path, text: cur, frontmatter: "inline") else { return }
                if applyNoteEdits(r.path, out.edits.reversed().map(\.textEdit), before: cur) {
                    showToast(L("dates.toast.task_created_in", NoteTree.stem(r.path)), tone: .success)
                }
            } catch let e as OpError {
                showToast(e.localizedMessage, tone: .warning)
            } catch {
                showToast(L("dates.toast.task_failed"), tone: .warning)
            }
            reloadAgenda()
        case let .remote(vaultID):
            guard requireOnline(L("dates.online.create_task")) else { return }
            let executor = opsExecutor
            Task { @MainActor [weak self] in
                do {
                    let r = try await executor.dailyOpen(vaultID: vaultID, date: day)
                    guard let self else { return }
                    if r.created { await self.remoteVaultsStore.selectVault(vaultID) }
                    self.runHeadlessOps(vaultID: vaultID, [OpCall(op: op.name, note: r.noteID ?? r.path, args: op.args)], done: L("dates.toast.task_created"))
                    self.reloadAgenda(soon: true)
                } catch {
                    self?.showToast((error as? OpError)?.localizedMessage ?? Self.opsTransportMessage(error), tone: .warning)
                }
            }
        case .none:
            break
        }
    }

    /// The day view's daily note text (when the book has one that day).
    func dailyPreview(_ day: String) -> String? {
        guard let p = dates.entries.first(where: { $0.item.kind == "daily" && $0.day == day })?.item.note.str else { return nil }
        return liveNoteText(p)
    }

    // MARK: Keys inside the pane

    /// The calendar's items on the cursor day, in display order (Tab).
    private var cursorDayItems: [String] {
        let all = calendarEntries
        let es = dates.filter.isEmpty ? all : all.filter { $0.item.kind == "daily" || dates.filter.matches($0) }
        let day = dates.cursor.day
        let spans = es.filter { e in CalendarTiming.of(e).map { $0.isSpan && $0.first <= day && $0.last >= day } ?? false }
        return (spans + CalendarLayout.singles(es, on: day)).map(\.id)
    }

    /// A key while the focused pane shows the agenda / calendar. False:
    /// the shell gets it (leader, `:`, `?`, `f` hints, `-`).
    func handleDatesPaneKey(_ k: KeyStroke) -> Bool {
        guard let tab = paneSurface(focusedLeaf), !k.command else { return false }
        if dates.quickAdd != nil { return false }
        let key: String
        switch k.special {
        case .escape: key = "Escape"
        case .enter: key = "Enter"
        case .down: key = tab == .agenda ? "ArrowDown" : "Down"
        case .up: key = tab == .agenda ? "ArrowUp" : "Up"
        case .left: key = "Left"
        case .right: key = "Right"
        case .tab: key = "Tab"
        case .some: return false
        case nil:
            guard let c = k.chars, !k.control || c == "v" else { return false }
            key = c
        }
        if tab == .agenda {
            if key == "q" { closeDates(focusedLeaf); return true }
            return handleDatesKey(key, control: k.control)
        }
        syncCalendarCursor()
        let today = dates.today
        var c = dates.cursor
        guard let cmd = c.handle(key, today: today, items: cursorDayItems, shift: Self.shiftHeld) else { return false }
        let all = calendarEntries
        let entry = { (id: String) in all.first { $0.id == id } }
        withMotion(.fast) { dates.cursor = c }
        dates.cursorOwner = focusedLeaf
        switch cmd {
        case .none: break
        case let .open(id, split): if let e = entry(id) { calendarOpen(e, split: split) }
        case let .openDaily(day, _): openDaily(day)
        case let .quickAdd(day, minute): withMotion(.standard) { dates.quickAdd = CalendarQuickAdd(day: day, minute: minute) }
        case let .toggle(id): if let e = entry(id) { calendarToggle(e) }
        case let .moveDays(id, n):
            if let e = entry(id), let d = e.day { calendarReschedule(e, to: AgendaCalendar.add(d, n)) }
        case let .moveMinutes(id, n):
            if let e = entry(id), let t = CalendarTiming.of(e), let s = t.start {
                calendarRetime(e, day: t.first, time: CalendarTiming.hm(max(0, s + n)))
            } else {
                showToast(L("dates.toast.no_time"), tone: .info)
            }
        case .focusFilter: dates.filterFocusTick += 1
        case .close: closeDates(focusedLeaf)
        case .toggleBooks: toggleCalendarBooks()
        }
        persistCalendarPanes()
        return true
    }

    /// j/k move, x toggle, Enter open, ⌃v split, t/m/n/d quick dates,
    /// Tab → calendar, Esc closes (the agenda pane).
    func handleDatesKey(_ key: String, control: Bool) -> Bool {
        let list = AgendaSection.group(agendaEntriesForList, today: dates.today).flatMap(\.1)
        let idx = list.firstIndex { $0.id == dates.selection }
        let cur = idx.map { list[$0] }
        switch key {
        case "Escape": closeDates(focusedLeaf)
        case "j", "ArrowDown": if !list.isEmpty { dates.selection = list[min(list.count - 1, (idx ?? -1) + 1)].id }
        case "k", "ArrowUp": if !list.isEmpty { dates.selection = list[max(0, (idx ?? 1) - 1)].id }
        case "x": if let cur { toggleAgendaItem(cur) }
        case "Enter": if let cur { openAgendaItem(cur, split: false) }
        case "o": if let cur { openAgendaItem(cur, split: true) }
        case "v" where control: if let cur { openAgendaItem(cur, split: true) }
        case "t": if let cur { rescheduleAgendaItem(cur, to: QuickDate.today.date(today: dates.today)) }
        case "m": if let cur { rescheduleAgendaItem(cur, to: QuickDate.tomorrow.date(today: dates.today)) }
        case "n": if let cur { rescheduleAgendaItem(cur, to: QuickDate.nextWeek.date(today: dates.today)) }
        case "d": if let cur { rescheduleAgendaItem(cur, to: nil) }
        case "Tab": withMotion(.standard) { paneSurfaces[focusedLeaf] = .calendar }
        default: return false
        }
        return true
    }
}
