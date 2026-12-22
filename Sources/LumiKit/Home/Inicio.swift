import Foundation

// Início (owner decision 2026-12-03, batch-dates/HOME.md): the screen the
// app opens on — greeting and date, Hoje across every book on this
// device, Recentes, Livros, quick actions. This file is the pure model
// (launch preference, recents store, greeting / dates in pt-BR, the Hoje
// selection and its cache, keyboard navigation); the views live in LumiUI
// and the wiring in the app.

// MARK: - Launch preference

/// "Ao abrir o lumi": Início (default) or the last opened note (the
/// behaviour before 2026-12-03). Same key and values as the TUI's
/// `config.yaml` (`on_launch: home|last`).
public enum LaunchTarget: String, CaseIterable, Identifiable, Sendable {
    case home
    case last

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .home: return L("prefs.launch.home")
        case .last: return L("prefs.launch.last")
        }
    }

    /// Unknown or missing values fall back to Início.
    public static func parse(_ raw: String?) -> LaunchTarget {
        raw.flatMap { LaunchTarget(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? .home
    }
}

// MARK: - Recents (per device, never synced)

/// One note opened on this device.
public struct InicioRecent: Codable, Equatable, Sendable, Identifiable {
    /// books.yaml book id.
    public var bookID: String
    /// Book-relative path (local) or the note's path on the server.
    public var path: String
    public var title: String
    public var kind: NoteKind
    public var openedAt: Date
    /// `user@host` of the account the book syncs through (nil: local).
    public var account: String?

    public var id: String { bookID + "|" + path }

    public init(bookID: String, path: String, title: String, kind: NoteKind, openedAt: Date, account: String? = nil) {
        self.bookID = bookID
        self.path = path
        self.title = title
        self.kind = kind
        self.openedAt = openedAt
        self.account = account
    }
}

/// The last notes opened on this device across books, newest first
/// (`Application Support/lumi/inicio-recents.json`). Local only (LGPD):
/// never synced, cleared for an account on sign-out / removal.
public final class InicioRecentsStore: @unchecked Sendable {
    /// History kept on disk: enough for a per-book filter (HOME2: the
    /// book's recents live on Início now) to still show a full list.
    public static let limit = 60
    /// Rows Início shows (all books, or one book's).
    public static let displayLimit = 12
    public static let shared = InicioRecentsStore(url: defaultURL())

    public static func defaultURL() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("lumi", isDirectory: true).appendingPathComponent("inicio-recents.json")
    }

    private let url: URL
    private let lock = NSLock()
    private var cache: [InicioRecent]?

    public init(url: URL) { self.url = url }

    public var all: [InicioRecent] {
        lock.lock(); defer { lock.unlock() }
        return loadLocked()
    }

    /// A note was opened: it moves to the front (title / kind refreshed).
    public func noteOpened(_ r: InicioRecent) {
        lock.lock(); defer { lock.unlock() }
        var list = loadLocked()
        if let first = list.first, first.id == r.id, first.title == r.title, first.kind == r.kind,
           r.openedAt.timeIntervalSince(first.openedAt) < 60 {
            return
        }
        list.removeAll { $0.id == r.id }
        list.insert(r, at: 0)
        if list.count > Self.limit { list.removeLast(list.count - Self.limit) }
        saveLocked(list)
    }

    /// The note is gone (deleted / moved): forget it.
    public func forget(path: String, book: String) {
        mutate { $0.removeAll { $0.bookID == book && $0.path == path } }
    }

    /// Notes that left the caller's view (SPEC-ENTERPRISE §8.8: hidden by a
    /// folder rule, or absent from the resynced list) are simply absent
    /// here too: forget `paths`, and with `keeping` every recent of the
    /// book whose path is not in it.
    public func forgetHidden(book: String, paths: Set<String> = [], keeping: Set<String>? = nil) {
        mutate { list in
            list.removeAll { r in
                r.bookID == book && (paths.contains(r.path) || keeping.map { !$0.contains(r.path) } == true)
            }
        }
    }

    /// The book left this device.
    public func removeBook(_ id: String) {
        mutate { $0.removeAll { $0.bookID == id } }
    }

    public func forget(books gone: (String) -> Bool) {
        mutate { $0.removeAll { gone($0.bookID) } }
    }

    /// Sign-out / account removal: everything of that account.
    public func clear(account: String) {
        mutate { $0.removeAll { $0.account == account } }
    }

    public func clearAll() { mutate { $0.removeAll() } }

    private func mutate(_ f: (inout [InicioRecent]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var list = loadLocked()
        let before = list
        f(&list)
        if list != before { saveLocked(list) }
    }

    private func saveLocked(_ list: [InicioRecent]) {
        cache = list
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(list) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func loadLocked() -> [InicioRecent] {
        if let cache { return cache }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let loaded = (try? Data(contentsOf: url)).flatMap { try? dec.decode([InicioRecent].self, from: $0) } ?? []
        cache = loaded
        return loaded
    }
}

// MARK: - Greeting, dates, relative time (pt-BR)

public enum InicioClock {
    /// "Bom dia" 05–11, "Boa tarde" 12–17, "Boa noite" otherwise.
    public static func greeting(hour: Int) -> String {
        switch hour {
        case 5..<12: return L("home.greeting.morning")
        case 12..<18: return L("home.greeting.afternoon")
        default: return L("home.greeting.evening")
        }
    }

    public static func greeting(_ now: Date = Date(), zone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return greeting(hour: cal.component(.hour, from: now))
    }

    static let weekdays = ["domingo", "segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado"]
    static let months = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro",
                         "outubro", "novembro", "dezembro"]

    /// "quarta-feira, 2 de dezembro de 2026" (pt-BR long form, no locale
    /// data needed: the same on every Mac).
    public static func longDate(_ now: Date = Date(), zone: TimeZone = .current) -> String {
        if L10n.current == .en {
            // "Wednesday, December 2, 2026": the locale's own long form.
            var style = Date.FormatStyle(date: .complete, time: .omitted, locale: L10n.locale)
            style.timeZone = zone
            return now.formatted(style)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.weekday, .day, .month, .year], from: now)
        let wd = weekdays[((c.weekday ?? 1) - 1) % 7]
        let month = months[((c.month ?? 1) - 1) % 12]
        return "\(wd), \(c.day ?? 1) de \(month) de \(c.year ?? 2026)"
    }

    /// "agora", "há 5 min", "há 2 h", "ontem", "há 3 dias", "12 nov".
    public static func relative(_ date: Date, now: Date = Date(), zone: TimeZone = .current) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return L("home.relative.now") }
        if s < 3600 { return L("home.relative.minutes", Int(s / 60)) }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
        if days == 0 { return L("home.relative.hours", Int(s / 3600)) }
        if days == 1 { return L("home.relative.yesterday") }
        if days < 7 { return L("home.relative.days", days) }
        if L10n.current == .en {
            // "Nov 12" / "Nov 12, 2025".
            var style = Date.FormatStyle(locale: L10n.locale).month(.abbreviated).day()
            if cal.component(.year, from: now) != cal.component(.year, from: date) { style = style.year() }
            style.timeZone = zone
            return date.formatted(style)
        }
        let c = cal.dateComponents([.day, .month, .year], from: date)
        let short = String(months[((c.month ?? 1) - 1) % 12].prefix(3))
        let thisYear = cal.component(.year, from: now) == c.year
        return "\(c.day ?? 1) \(short)" + (thisYear ? "" : " \(c.year ?? 0)")
    }
}

// MARK: - Hoje

public enum InicioToday {
    /// At most this many items on Início ("Ver agenda" has the rest).
    public static let limit = 8

    /// The agenda.read query Início needs: today, plus overdue.
    public static func query(today: String) -> Ops.AgendaQuery {
        Ops.AgendaQuery(from: GS(today), to: GS(today), include: ["tasks", "cards", "canvas", "notes"],
                        done: false, overdue: true, undated: false)
    }

    /// Today's and overdue undone items across books: overdue first
    /// (oldest first), then today's by time, then title. `total` counts
    /// everything that matched (the "+N" beyond the limit).
    public static func select(_ entries: [AgendaEntry], today: String, limit: Int = InicioToday.limit)
        -> (items: [AgendaEntry], total: Int) {
        let due = entries.filter { e in
            guard !e.item.done, e.item.kind != "daily", let d = e.day else { return false }
            return d == today || d < today || e.item.overdue
        }
        let sorted = due.sorted { a, b in
            let ao = isOverdue(a, today: today), bo = isOverdue(b, today: today)
            if ao != bo { return ao }
            if a.day != b.day { return (a.day ?? "") < (b.day ?? "") }
            let at = a.item.time.str, bt = b.item.time.str
            if at != bt { return at.isEmpty ? false : bt.isEmpty ? true : at < bt }
            if a.title != b.title { return a.title.localizedCompare(b.title) == .orderedAscending }
            return a.id < b.id
        }
        return (Array(sorted.prefix(limit)), sorted.count)
    }

    public static func isOverdue(_ e: AgendaEntry, today: String) -> Bool {
        e.item.overdue || (e.day.map { $0 < today } ?? false)
    }

    /// The book Hoje's "Nota de hoje" and the quick actions act on: the
    /// active book, else the first book in switcher order.
    public static func defaultBook(_ books: [Book], active: String?) -> Book? {
        if let active, let b = books.first(where: { $0.id == active }) { return b }
        return BookSwitcherOrder.flattened(books).first
    }
}

/// Hoje's agenda per book, cached (cheap first paint: the cache shows at
/// once, stale books refresh in the background with at most
/// `maxConcurrent` reads in flight).
public actor InicioAgendaCache {
    public struct Fetch: Sendable {
        public let bookID: String
        public let run: @Sendable () async throws -> [AgendaEntry]
        public init(bookID: String, run: @escaping @Sendable () async throws -> [AgendaEntry]) {
            self.bookID = bookID
            self.run = run
        }
    }

    struct Slot {
        var entries: [AgendaEntry]
        var at: Date
        var day: String
    }

    public let ttl: TimeInterval
    public let maxConcurrent: Int
    private var slots: [String: Slot] = [:]

    public init(ttl: TimeInterval = 90, maxConcurrent: Int = 3) {
        self.ttl = ttl
        self.maxConcurrent = max(1, maxConcurrent)
    }

    /// Cached entries of these books for `day` (nothing for other days).
    public func cached(books: [String], day: String) -> [AgendaEntry] {
        books.flatMap { id in slots[id].flatMap { $0.day == day ? $0.entries : nil } ?? [] }
    }

    public func invalidate(_ bookID: String? = nil) {
        if let bookID { slots[bookID]?.at = .distantPast } else { for k in slots.keys { slots[k]?.at = .distantPast } }
    }

    /// Refresh the stale books (or every book with `force`); books not
    /// listed are dropped. A failing book keeps its last entries.
    /// Returns the merged entries in `fetches` order.
    public func refresh(_ fetches: [Fetch], day: String, now: Date = Date(), force: Bool = false) async -> [AgendaEntry] {
        let wanted = Set(fetches.map(\.bookID))
        for k in slots.keys where !wanted.contains(k) { slots[k] = nil }
        let stale = fetches.filter { f in
            guard !force, let s = slots[f.bookID], s.day == day else { return true }
            return now.timeIntervalSince(s.at) >= ttl
        }
        var results: [String: [AgendaEntry]] = [:]
        await withTaskGroup(of: (String, [AgendaEntry]?).self) { group in
            var next = 0
            func add() {
                guard next < stale.count else { return }
                let f = stale[next]
                next += 1
                group.addTask { (f.bookID, try? await f.run()) }
            }
            for _ in 0..<min(maxConcurrent, stale.count) { add() }
            while let (id, entries) = await group.next() {
                if let entries { results[id] = entries }
                add()
            }
        }
        for (id, entries) in results { slots[id] = Slot(entries: entries, at: now, day: day) }
        return cached(books: fetches.map(\.bookID), day: day)
    }
}

// MARK: - Quick actions

public enum InicioAction: String, CaseIterable, Identifiable, Sendable {
    case newNote, agenda, calendar, today, palette, search

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .newNote: return L("home.action.new_note")
        case .agenda: return L("home.action.agenda")
        case .calendar: return L("home.action.calendar")
        case .today: return L("home.action.today")
        case .palette: return L("home.action.palette")
        case .search: return L("home.action.search")
        }
    }

    /// The key that does the same anywhere (SPEC-KEYMAP §3.1).
    public var keys: String {
        switch self {
        case .newNote: return "␣nn"
        case .agenda: return "␣da"
        case .calendar: return "␣dc"
        case .today: return "␣dh"
        case .palette: return "␣␣"
        case .search: return "/"
        }
    }

    public var symbol: String {
        switch self {
        case .newNote: return "square.and.pencil"
        case .agenda: return "checklist"
        case .calendar: return "calendar"
        case .today: return "sun.max"
        case .palette: return "command"
        case .search: return "magnifyingglass"
        }
    }
}

// MARK: - Keyboard

/// Where the keyboard is on Início: a section and an item in it.
/// HOME2 (owner 2026-12-03, "vim motions everywhere"): Início reads as
/// ONE list — `j`/`k` (with counts) cross section boundaries in the
/// order Hoje → Recentes → Livros → Ações and stop at the ends; `gg`/`G`
/// are its first and last item; `Tab`/`Shift-Tab` jump between the
/// non-empty sections. Same contract as web and TUI.
public struct InicioNav: Equatable, Sendable {
    public enum Section: String, CaseIterable, Sendable {
        case livros, recentes, hoje, acoes

        public var title: String {
            switch self {
            case .hoje: return L("home.section.today")
            case .recentes: return L("home.section.recent")
            case .livros: return L("home.section.books")
            case .acoes: return L("home.section.actions")
            }
        }
    }

    public var section: Section
    public var index: Int

    public init(section: Section = .livros, index: Int = 0) {
        self.section = section
        self.index = index
    }

    /// The first non-empty section (Ações is never empty).
    public static func start(_ counts: [Section: Int]) -> InicioNav {
        let s = Section.allCases.first { (counts[$0] ?? 0) > 0 } ?? .acoes
        return InicioNav(section: s, index: 0)
    }

    /// Keep the cursor on something that exists after the lists change.
    public mutating func clamp(_ counts: [Section: Int]) {
        if (counts[section] ?? 0) == 0 { self = Self.start(counts); return }
        index = max(0, min(index, (counts[section] ?? 1) - 1))
    }

    /// The cursor's position in the flat list (nil: nothing to stand on).
    public func flat(_ counts: [Section: Int]) -> Int? {
        var n = 0
        for s in Section.allCases {
            let c = counts[s] ?? 0
            if s == section { return c > 0 ? n + min(index, c - 1) : nil }
            n += c
        }
        return nil
    }

    /// The item at flat position `i` (clamped to the list).
    public static func at(_ i: Int, _ counts: [Section: Int]) -> InicioNav? {
        let total = Section.allCases.reduce(0) { $0 + (counts[$1] ?? 0) }
        guard total > 0 else { return nil }
        var r = max(0, min(total - 1, i))
        for s in Section.allCases {
            let c = counts[s] ?? 0
            if r < c { return InicioNav(section: s, index: r) }
            r -= c
        }
        return nil
    }

    /// `j`/`k` with a count: across sections, stopping at the ends.
    public mutating func move(_ n: Int, _ counts: [Section: Int]) {
        guard let i = flat(counts) ?? (Self.at(0, counts).flatMap { $0.flat(counts) }),
              let to = Self.at(i + n, counts) else { return }
        self = to
    }

    /// `gg`: the first item of Início.
    public mutating func top(_ counts: [Section: Int]) {
        if let to = Self.at(0, counts) { self = to }
    }

    /// `G`: the last item of Início.
    public mutating func bottom(_ counts: [Section: Int]) {
        if let to = Self.at(Int.max / 2, counts) { self = to }
    }

    /// `n`/`N` with a filter: next / previous item, wrapping.
    public mutating func cycleItem(_ d: Int, _ counts: [Section: Int]) {
        let total = Section.allCases.reduce(0) { $0 + (counts[$1] ?? 0) }
        guard total > 0, let i = flat(counts) else { top(counts); return }
        if let to = Self.at(((i + d) % total + total) % total, counts) { self = to }
    }

    /// Next (+1) or previous (-1) non-empty section, wrapping.
    public mutating func cycle(_ d: Int, _ counts: [Section: Int]) {
        let all = Section.allCases
        guard var i = all.firstIndex(of: section) else { return }
        for _ in 0..<all.count {
            i = (i + (d >= 0 ? 1 : all.count - 1)) % all.count
            if (counts[all[i]] ?? 0) > 0 {
                section = all[i]
                index = 0
                return
            }
        }
    }
}

// MARK: - Filter (`/`) and the Recentes book filter (`b`)

public enum InicioFilter {
    /// Case- and accent-insensitive fold ("Ação" ~ "acao").
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    }

    /// Whether any of `fields` contains the query (empty query: all).
    public static func matches(_ query: String, _ fields: String...) -> Bool {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return true }
        return fields.contains { fold($0).contains(q) }
    }

    /// `b` off a Livros row: "Todos os livros" → each book with recents
    /// (in `order`) → back to all.
    public static func cycleBook(_ current: String?, order: [String]) -> String? {
        guard !order.isEmpty else { return nil }
        guard let current, let i = order.firstIndex(of: current) else { return order.first }
        return i + 1 < order.count ? order[i + 1] : nil
    }

    /// The Recentes rows for a book filter (nil: every book), at most
    /// `InicioRecentsStore.displayLimit`.
    public static func recents(_ all: [InicioRecent], book: String?, query: String = "",
                               bookName: (String) -> String = { _ in "" },
                               limit: Int = InicioRecentsStore.displayLimit) -> [InicioRecent] {
        Array(all
            .filter { book == nil || $0.bookID == book }
            .filter { matches(query, $0.title, bookName($0.bookID)) }
            .prefix(limit))
    }

    /// When each book was last opened on this device (from the recents).
    public static func lastOpened(_ all: [InicioRecent]) -> [String: Date] {
        var out: [String: Date] = [:]
        for r in all where (out[r.bookID] ?? .distantPast) < r.openedAt { out[r.bookID] = r.openedAt }
        return out
    }
}

// MARK: - Opening a book

/// "Ao abrir um livro" (HOME.md "Opening a BOOK", owner 2026-12-03):
/// what opening a book shows. Same key and values as the TUI's
/// `config.yaml` (`on_book_open: root|last_folder|last_note`).
public enum BookOpenTarget: String, CaseIterable, Identifiable, Sendable {
    /// The floating explorer open at the book root, over a quiet
    /// backdrop (HOME2: the per-book home is gone; recents are on Início).
    case root
    /// Same, in the folder of the book's last note, that note selected.
    case lastFolder = "last_folder"
    /// The saved layout (splits, panes, views) and the last note.
    case lastNote = "last_note"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .root: return L("prefs.book_open.root")
        case .lastFolder: return L("prefs.book_open.last_folder")
        case .lastNote: return L("prefs.book_open.last_note")
        }
    }

    /// Unknown or missing values fall back to the root.
    public static func parse(_ raw: String?) -> BookOpenTarget {
        raw.flatMap { BookOpenTarget(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? .root
    }

    /// Whether the saved split layout comes back.
    public var restoresLayout: Bool { self == .lastNote }
}

/// What opening a book does, resolved against the book's memory.
public enum BookOpenPlan: Equatable, Sendable {
    /// Open this note (the saved layout around it).
    case note(String)
    /// The floating explorer in `dir`, `select` on that row (nil: first).
    case explore(dir: String, select: String?)

    /// `lastNote` is the book's last opened note on this device;
    /// `exists` says whether it is still in the book.
    public static func resolve(_ target: BookOpenTarget, lastNote: String?, exists: (String) -> Bool) -> BookOpenPlan {
        guard let last = lastNote, exists(last) else { return .explore(dir: "", select: nil) }
        switch target {
        case .root: return .explore(dir: "", select: nil)
        case .lastFolder: return .explore(dir: NoteTree.dirOf(NoteTree.normalizePath(last)), select: last)
        case .lastNote: return .note(last)
        }
    }

    /// The navigation part only: a note that was not (or could not be)
    /// opened falls back to the root (SPEC-PARTE2 §2, "else root
    /// navigation") — the book never ends on nothing.
    public var exploring: BookOpenPlan {
        if case .note = self { return .explore(dir: "", select: nil) }
        return self
    }
}
