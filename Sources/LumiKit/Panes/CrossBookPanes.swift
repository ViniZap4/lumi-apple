import Foundation
import Observation

// Cross-book panes (SPEC-PARTE2 §3.1, owner 2026-12-03). A pane can hold
// a note of another book the user can open (any account on this device);
// the open book does not change. Port of the web's `PaneLeaf.vault`,
// `foreign-notes.svelte.ts` and the Início / calendar `o` rules. Pure
// decisions here; the app does the opening.

// MARK: - Where "beside" on another book's note goes

/// What `o` / `⌃v` / ⌘-click on a note does (Início Hoje / Recentes, the
/// calendar's *Todos os livros* mode).
public enum CrossBookOpen: Equatable, Sendable {
    /// The note's book is open with a note on screen: a vertical split
    /// beside it (today's `o`).
    case splitHere
    /// Open the note's own book (its opening: the saved layout's primary
    /// note, else its last note), then put the note in a split beside
    /// that — or just open it when the book opens on nothing.
    case openBookThenSplit(book: String)
    /// The current book stays (opening it first when `openFirst`, with
    /// its opening) and the note joins it in a cross-book pane beside
    /// its note. With nothing to sit beside, the note's own book opens.
    case besideCurrent(current: String, openFirst: Bool)
    /// Open the note in its own book, like `Enter` (the app moves there).
    case openOwnBook
}

public enum CrossBookRules {
    /// Início `o` (SPEC-PARTE2 §2.1). `noteBook`: the row's book;
    /// `current`: the current book (the open one, else the last one
    /// open); `open`: the book open behind Início (nil: none);
    /// `noteOpen`: that book shows a note; `currentUsable`: the current
    /// book can open now (a server book's account is signed in).
    public static func inicioSplit(noteBook: String, current: String?, open: String?, noteOpen: Bool,
                                   currentUsable: Bool = true) -> CrossBookOpen {
        guard let current, current != noteBook, currentUsable else {
            if open == noteBook, noteOpen { return .splitHere }
            return .openBookThenSplit(book: noteBook)
        }
        return .besideCurrent(current: current, openFirst: open != current)
    }

    /// The calendar / agenda opening one of its items. `split`: `o`,
    /// `⌃v`, ⌘-click. An item of the open book keeps today's behaviour
    /// (`.splitHere` stands for "open it here / beside" as before); one
    /// of another book opens beside the open book's note without leaving
    /// it, or in its own book (`Enter`, or nothing to sit beside).
    public static func calendarOpen(noteBook: String, open: String?, split: Bool, noteOpen: Bool) -> CrossBookOpen {
        guard let open, open != noteBook else { return .splitHere }
        guard split, noteOpen else { return .openOwnBook }
        return .besideCurrent(current: open, openFirst: false)
    }

    /// What closing / `⌃w o` / "open here" does with a cross-book pane:
    /// the primary always shows the open book's note, so these open the
    /// pane's note in its own book instead (as `Enter` would).
    public enum PaneAction: Equatable, Sendable {
        case close, only, openHereInPrimary
    }

    /// True when `action` on pane `id` must open that pane's own book
    /// instead of reshaping the tree.
    public static func opensOwnBook(_ action: PaneAction, pane id: PaneLeafID, in tree: PaneTree) -> Bool {
        switch action {
        case .close:
            // The primary goes and only cross-book panes are left.
            return id == tree.mainLeaf && tree.closeLeavesOnlyForeign(id)
        case .only:
            return tree.isForeign(id)
        case .openHereInPrimary:
            return true
        }
    }
}

// MARK: - The note list a pane resolves against

/// Which book's notes a pane's links, hover cards and transclusions
/// resolve against: the open book's, or the cross-book pane's own.
public struct PaneBookScope {
    public var homeNotes: [ExplorerNote]
    public var foreignNotes: (String) -> [ExplorerNote]

    public init(homeNotes: [ExplorerNote], foreignNotes: @escaping (String) -> [ExplorerNote]) {
        self.homeNotes = homeNotes
        self.foreignNotes = foreignNotes
    }

    /// The book pane `leaf` resolves in (nil = the open book).
    public func book(of leaf: PaneLeafID?, in tree: PaneTree) -> String? {
        leaf.flatMap { tree.book($0) }
    }

    public func notes(for leaf: PaneLeafID?, in tree: PaneTree) -> [ExplorerNote] {
        book(of: leaf, in: tree).map(foreignNotes) ?? homeNotes
    }

    /// `LinkRouting.classify` in pane `leaf`'s own book.
    public func classify(_ href: String, from leaf: PaneLeafID?, fromPath: String, in tree: PaneTree,
                         wiki: Bool = false) -> LinkTarget {
        LinkRouting.classify(notes(for: leaf, in: tree), from: fromPath, href: href, wiki: wiki)
    }
}

// MARK: - Other books' note lists (in memory, on demand)

/// Note lists of OTHER books, for cross-book panes (web
/// `foreign-notes.svelte.ts`). Loaded on demand while a pane needs them,
/// refreshed when that book's feed reports a change, kept in memory only
/// and dropped with the last pane (LGPD).
@Observable
@MainActor
public final class ForeignNoteLists {
    public struct List: Equatable, Sendable {
        public var notes: [ExplorerNote] = []
        public var loading = false
        public var error: String?
        /// A full list arrived at least once.
        public var loaded = false
        public init() {}
    }

    public typealias Fetch = @MainActor (String) async throws -> [ExplorerNote]

    public private(set) var lists: [String: List] = [:]
    @ObservationIgnored private var inflight: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let fetch: Fetch

    public init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    public func get(_ book: String) -> List { lists[book] ?? List() }

    public func notes(_ book: String) -> [ExplorerNote] { lists[book]?.notes ?? [] }

    /// Whether `path` (a path or a note id) is in `book`'s list; nil
    /// while that list is not loaded (or the last load failed).
    public func contains(_ path: String, in book: String) -> Bool? {
        guard let l = lists[book], l.loaded, l.error == nil else { return nil }
        return l.notes.contains { $0.path == path || $0.id == path }
    }

    /// Load `book`'s list unless it is already loaded (or loading).
    public func ensure(_ book: String) async {
        if lists[book]?.loaded == true { return }
        await refresh(book)
    }

    /// Fetch `book`'s whole list again (one request in flight per book).
    public func refresh(_ book: String) async {
        if let running = inflight[book] { return await running.value }
        var cur = lists[book] ?? List()
        cur.loading = true
        cur.error = nil
        lists[book] = cur
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let out = try await self.fetch(book)
                // Dropped while loading (its pane closed): stay dropped.
                guard self.lists[book] != nil else { return }
                var seen = Set<String>()
                var l = List()
                l.notes = out.filter { seen.insert($0.id).inserted }
                l.loaded = true
                self.lists[book] = l
            } catch {
                guard var l = self.lists[book] else { return }
                // Offline / gone: keep what we had (the pane still shows its note).
                l.loading = false
                l.error = String(describing: error)
                self.lists[book] = l
            }
        }
        inflight[book] = task
        await task.value
        inflight[book] = nil
    }

    /// Forget every book not in `keep` (no pane needs it any more).
    public func retain(_ keep: Set<String>) {
        for b in lists.keys where !keep.contains(b) {
            lists[b] = nil
            inflight[b]?.cancel()
            inflight[b] = nil
        }
    }

    /// Sign-out / tests.
    public func clear() {
        lists = [:]
        for t in inflight.values { t.cancel() }
        inflight = [:]
    }
}

// MARK: - Cross-book keys (transclusion hosts, pooled local buffers)

/// A note of another book named in places keyed by a plain path (the
/// transclusion host and note keys, the pooled local buffers): the book
/// id and the path in one string that never collides with a book path.
public enum CrossBookKey {
    static let prefix = "\u{1}lumi-book:"

    public static func make(book: String, path: String) -> String { prefix + book + "\u{1}" + path }

    /// `(book, path)` of a key `make` built; nil for a plain path.
    public static func parse(_ key: String) -> (book: String, path: String)? {
        guard key.hasPrefix(prefix) else { return nil }
        let rest = key.dropFirst(prefix.count)
        guard let sep = rest.firstIndex(of: "\u{1}") else { return nil }
        let book = String(rest[..<sep])
        let path = String(rest[rest.index(after: sep)...])
        guard !book.isEmpty, !path.isEmpty else { return nil }
        return (book, path)
    }
}
