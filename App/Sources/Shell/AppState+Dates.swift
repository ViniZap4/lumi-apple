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
    @ObservationIgnored var loadTask: Task<Void, Never>?
}

extension AppState {
    // MARK: Open / close

    func openDates(_ tab: DatesSurfaceView.Tab) {
        guard openBook != nil else {
            showToast("Abra um livro para ver a agenda", tone: .warning)
            return
        }
        dates.tab = tab
        dates.today = AgendaCalendar.today()
        if !dates.isOpen { dates.anchor = dates.today }
        withMotion(.standard) { dates.isOpen = true }
        reloadAgenda()
    }

    func closeDates() {
        withMotion(.fast) { dates.isOpen = false }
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
                self.applyBookSettings(settings)
                self.dates.entries = items.map { AgendaEntry(item: $0, bookID: book.id, bookName: "") }
                self.dates.loading = false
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
                    if let fetched { self.applyBookSettings(fetched) }
                    self.dates.entries = items.map { AgendaEntry(item: $0, bookID: book.id, vaultID: vaultID) }
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.showToast((error as? OpError)?.messagePT ?? Self.opsTransportMessage(error), tone: .warning)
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
        applyDateOp(op, to: e, done: e.item.done ? "Reaberta" : "Concluída")
    }

    func rescheduleAgendaItem(_ e: AgendaEntry, to day: String?) {
        applyDateOp(AgendaOps.reschedule(e.item, to: day), to: e,
                    done: day.map { "Reagendada para \(AgendaCalendar.shortLabel($0))" } ?? "Data removida")
    }

    /// Set any date field of an item (the reminder path asks for the
    /// notification permission the first time).
    func setAgendaField(_ e: AgendaEntry, field: String, value: String?) {
        if field == "remind", value != nil { reminders.requestPermissionIfNeeded() }
        applyDateOp(AgendaOps.setField(e.item, field, value), to: e, done: "Data atualizada")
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
            showToast("Nota não encontrada: \(path)", tone: .warning)
            return
        }
        guard let out = planned(op, path: path, text: text, frontmatter: "inline") else { return }
        let after = (try? OpsEdits.applyWire(text, out.edits)) ?? text
        let edits = out.edits.reversed().map(\.textEdit)
        if applyNoteEdits(path, edits, before: text) {
            let inverse = out.inverse.reversed().map(\.textEdit)
            showToast(done, tone: .success, action: ShellToast.Action(title: "Desfazer") { [weak self] in
                guard let self else { return }
                if self.liveNoteText(path) == after, self.applyNoteEdits(path, inverse, before: after) {
                    self.showToast("Desfeito", tone: .info)
                }
                self.reloadAgenda()
            })
        } else {
            showToast("A nota mudou; tente de novo", tone: .warning)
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
            showToast(e.messagePT, tone: .warning)
        } catch {}
        return nil
    }

    private func applyPlanned(_ op: OpRequest, path: String, text: String, frontmatter: String) -> Bool {
        guard let out = planned(op, path: path, text: text, frontmatter: frontmatter), out.meta == nil else { return false }
        return applyNoteEdits(path, out.edits.reversed().map(\.textEdit), before: text)
    }

    // MARK: Open

    func openAgendaItem(_ e: AgendaEntry, split: Bool) {
        closeDates()
        let path = e.item.note.str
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
                    showToast("Nota diária criada: \(r.path)", tone: .success)
                }
                closeDates()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if !self.openNote(atPath: r.path) { self.showToast("Nota não encontrada: \(r.path)", tone: .warning) }
                }
            } catch let e as OpError {
                showToast(e.messagePT, tone: .warning)
            } catch {
                showToast("Não foi possível criar a nota diária", tone: .warning)
            }
        case let .remote(vaultID):
            guard requireOnline("abrir a nota diária") else { return }
            let executor = opsExecutor
            let store = remoteVaultsStore
            Task { @MainActor [weak self] in
                do {
                    let r = try await executor.dailyOpen(vaultID: vaultID, date: date)
                    guard let self else { return }
                    if r.created {
                        await store.selectVault(vaultID)
                        self.showToast("Nota diária criada: \(r.path)", tone: .success)
                    }
                    self.closeDates()
                    if !self.openNote(atPath: r.path) { self.showToast("Nota não encontrada: \(r.path)", tone: .warning) }
                } catch {
                    self?.showToast((error as? OpError)?.messagePT ?? Self.opsTransportMessage(error), tone: .warning)
                }
            }
        case .none:
            showToast("Abra um livro primeiro", tone: .warning)
        }
    }

    /// "Canvas: linha do tempo" from the palette: canvas.layout timeline
    /// on the focused canvas through its live path (one lumi:op).
    func canvasTimeline() {
        guard let path = panePath(focusedLeaf), let text = liveNoteText(path) else {
            showToast("Abra o canvas em modo de edição", tone: .warning)
            return
        }
        let op = OpRequest("canvas.layout", .obj(["algo": .str("timeline")]))
        guard let out = planned(op, path: path, text: text, frontmatter: "inline") else { return }
        if out.edits.isEmpty { return showToast("Nada a reorganizar", tone: .info) }
        if applyNoteEdits(path, out.edits.reversed().map(\.textEdit), before: text) {
            showToast("Linha do tempo: cartões por data (u desfaz)", tone: .success)
        }
    }

    // MARK: Keys inside the surface

    /// j/k move, x toggle, Enter open, ⌃v split, t/m/n/d quick dates,
    /// w month↔week, [ ] navigate, T today, Tab agenda↔calendar, Esc.
    func handleDatesKey(_ key: String, control: Bool) -> Bool {
        let list = dates.tab == .agenda ? AgendaSection.group(agendaEntriesForList, today: dates.today).flatMap(\.1) : []
        let idx = list.firstIndex { $0.id == dates.selection }
        let cur = idx.map { list[$0] }
        switch key {
        case "Escape": closeDates()
        case "j", "ArrowDown": if !list.isEmpty { dates.selection = list[min(list.count - 1, (idx ?? -1) + 1)].id }
        case "k", "ArrowUp": if !list.isEmpty { dates.selection = list[max(0, (idx ?? 1) - 1)].id }
        case "x": if let cur { toggleAgendaItem(cur) }
        case "Enter": if let cur { openAgendaItem(cur, split: false) }
        case "v" where control: if let cur { openAgendaItem(cur, split: true) }
        case "t": if let cur { rescheduleAgendaItem(cur, to: QuickDate.today.date(today: dates.today)) }
        case "m": if let cur { rescheduleAgendaItem(cur, to: QuickDate.tomorrow.date(today: dates.today)) }
        case "n": if let cur { rescheduleAgendaItem(cur, to: QuickDate.nextWeek.date(today: dates.today)) }
        case "d": if let cur { rescheduleAgendaItem(cur, to: nil) }
        case "w": dates.tab = .calendar; dates.mode = dates.mode == .month ? .week : .month
        case "[": dates.anchor = dates.mode == .month ? AgendaCalendar.addMonths(dates.anchor, -1) : AgendaCalendar.add(dates.anchor, -7)
        case "]": dates.anchor = dates.mode == .month ? AgendaCalendar.addMonths(dates.anchor, 1) : AgendaCalendar.add(dates.anchor, 7)
        case "T": dates.anchor = dates.today
        case "Tab": dates.tab = dates.tab == .agenda ? .calendar : .agenda
        default: return false
        }
        return true
    }
}
