import Foundation
import UserNotifications
import LumiKit

/// Reminders as local notifications (contract §4, SPEC-DATES §2): the
/// undone items with a reminder in the next 14 days, across the books on
/// this device, at most 64 pending (nearest first), re-planned on feed
/// changes and when the app becomes active. Actions: Concluir, Adiar
/// 10 min, Adiar 1 h, Amanhã — each one op (toggle / date.set) on the
/// item's note: the live path for local books, the executor for server
/// books.
///
/// Permission is asked only when the user first sets a reminder (card
/// detail, agenda) or presses "Permitir notificações" in Preferences —
/// never at launch. Local notifications need no entitlement, so the
/// ad-hoc signed build works; see the report for the limits.
@MainActor
final class ReminderScheduler: NSObject {
    static let category = "lumi.reminder"
    static let prefix = "lumi.remind."

    private weak var app: AppState?
    private var replanTask: Task<Void, Never>?
    private var started = false

    init(app: AppState) {
        self.app = app
    }

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    /// Install the delegate and the category; plan if already allowed.
    func start() {
        guard !started, Bundle.main.bundleIdentifier != nil else { return }
        started = true
        center.delegate = self
        let actions = [
            UNNotificationAction(identifier: "done", title: L("dates.reminder.done"), options: []),
            UNNotificationAction(identifier: "snooze10", title: L("dates.reminder.snooze10"), options: []),
            UNNotificationAction(identifier: "snooze60", title: L("dates.reminder.snooze60"), options: []),
            UNNotificationAction(identifier: "tomorrow", title: L("dates.reminder.tomorrow"), options: []),
        ]
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: actions, intentIdentifiers: [],
                                                                 options: [])])
        replanSoon()
    }

    /// First reminder set by the user: ask once (a no-op when decided).
    func requestPermissionIfNeeded() {
        guard started, app?.preferences.remindersEnabled == true else { return }
        Task { @MainActor in
            let s = await center.notificationSettings()
            guard s.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            replanSoon()
        }
    }

    /// Current permission, for Preferences.
    func authorizationStatus() async -> UNAuthorizationStatus {
        guard started else { return .notDetermined }
        return await center.notificationSettings().authorizationStatus
    }

    /// Debounced re-plan (feed bursts collapse into one).
    func replanSoon() {
        guard started else { return }
        replanTask?.cancel()
        replanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.replan()
        }
    }

    func replan() async {
        guard let app else { return }
        guard app.preferences.remindersEnabled else {
            await removeAll()
            return
        }
        let s = await center.notificationSettings()
        guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
        let plan = ReminderPlanner.plan(await gather())
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        let want = Set(plan.map(\.id))
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { !want.contains($0) })
        let have = Set(pending)
        for r in plan where !have.contains(r.id) {
            let content = UNMutableNotificationContent()
            content.title = r.title
            content.body = r.body
            content.sound = .default
            content.categoryIdentifier = Self.category
            content.userInfo = r.userInfo
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: r.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: r.id, content: content, trigger: trigger))
        }
    }

    func removeAll() async {
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }

    /// Reminders of every book on this device (local folders through the
    /// planner, server books through agenda.read).
    private func gather() async -> [AgendaEntry] {
        guard let app else { return [] }
        let today = AgendaCalendar.today()
        let query = Ops.AgendaQuery(from: GS(today), to: GS(AgendaCalendar.add(today, ReminderPlanner.horizonDays)),
                                    include: ["tasks", "cards", "canvas", "notes"], overdue: false)
        var out: [AgendaEntry] = []
        for book in app.books.books {
            if book.kind == .local, let root = localRoot(book) {
                let items = await Task.detached(priority: .utility) { () -> [Ops.AgendaItem] in
                    let s = BookDateSettings.load(root: root)
                    let scan = LinkOps.scanLocalBook(root: root)
                    return (try? LocalAgenda.read(texts: scan.texts, paths: scan.paths, query: query, today: today, daily: s.daily)) ?? []
                }.value
                out += items.map { AgendaEntry(item: $0, bookID: book.id, bookName: book.name) }
            } else if let vault = book.vaultUUID, let key = book.accountKey, let client = app.accounts.client(for: key) {
                if let items = try? await OpsExecutorClient(client: client).agenda(vaultID: vault, query: query) {
                    out += items.map { AgendaEntry(item: $0, bookID: book.id, bookName: book.name, vaultID: vault) }
                }
            }
        }
        return out
    }

    private func localRoot(_ book: Book) -> URL? {
        if let app, app.openBook?.id == book.id, case let .local(root) = app.explorer.source { return root }
        guard let path = book.path else { return nil }
        let url = URL(fileURLWithPath: expandHomeRelative(path), isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Actions

    /// One notification action → one op on the item's note.
    func handle(action: String, info: [String: String]) async {
        guard let app, let bookID = info["book"], let book = app.books.book(bookID) else { return }
        let addr = info["addr"].flatMap { try? JV.parse($0) } ?? .emptyObj()
        let kind = info["kind"] ?? ""
        let remind = info["remind"] ?? ""
        let op: OpRequest
        switch action {
        case "done":
            switch kind {
            case "task": op = OpRequest("task.toggle", .obj(["task": addr, "checked": .bool(true)]))
            case "card": op = OpRequest("card.toggle", .obj(["card": addr, "checked": .bool(true)]))
            default: return
            }
        case "snooze10", "snooze60":
            let v = ReminderPlanner.snoozed(minutes: action == "snooze10" ? 10 : 60)
            op = OpRequest("date.set", .obj(["target": addr, "field": .str("remind"), "value": .str(GS(v))]))
        case "tomorrow":
            op = OpRequest("date.set", .obj(["target": addr, "field": .str("remind"), "value": .str(GS(ReminderPlanner.tomorrow(remind)))]))
        case UNNotificationDefaultActionIdentifier:
            await open(book: book, path: info["path"] ?? "")
            return
        default:
            return
        }
        if let vault = book.vaultUUID, let key = book.accountKey, let client = app.accounts.client(for: key) {
            let call = OpCall(op: op.name, note: info["note"], args: op.args)
            if let r = try? await OpsExecutorClient(client: client).run(vaultID: vault, ops: [call]), let e = r.firstError {
                app.showToast(e.localizedMessage, tone: .warning)
            }
        } else if let root = localRoot(book), let path = info["path"] {
            applyLocal(op, root: root, path: path, openBook: app.openBook?.id == book.id)
        }
        replanSoon()
    }

    /// A local note: through the app's live path when its book is open
    /// (editor / document pool), else the file itself.
    private func applyLocal(_ op: OpRequest, root: URL, path: String, openBook: Bool) {
        guard let app, let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return }
        let text = openBook ? app.liveNoteText(path) : try? String(contentsOf: url, encoding: .utf8)
        guard let text else { return }
        let ctx = OpsLive.context(kind: AppState.opKind(path, text: text), frontmatter: "inline", meta: Ops.readFrontmatter(GS(text)))
        guard let out = try? Ops.run(op.name, GS(text), op.args, ctx), !out.edits.isEmpty else { return }
        let edits = out.edits.reversed().map(\.textEdit)
        if openBook {
            app.applyNoteEdits(path, edits, before: text)
        } else {
            try? Data(TextEdit.apply(edits, to: text).utf8).write(to: url, options: .atomic)
        }
    }

    private func open(book: Book, path: String) async {
        guard let app else { return }
        if app.openBook?.id != book.id { await app.selectBook(book) }
        _ = app.openNote(atPath: path)
    }
}

extension ReminderScheduler: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        var info: [String: String] = [:]
        for (k, v) in response.notification.request.content.userInfo {
            if let k = k as? String, let v = v as? String { info[k] = v }
        }
        let action = response.actionIdentifier
        await handle(action: action, info: info)
    }
}
