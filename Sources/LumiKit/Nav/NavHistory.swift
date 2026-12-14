import Foundation

/// One place a pane has been (SPEC-NAVEGACAO §1.2). Entries are addresses,
/// never text: a note edited meanwhile restores to the nearest anchor.
public struct NavEntry: Hashable, Codable, Sendable {
    /// Book id (the account key lives in the book), nil = the window's book.
    public var book: String?
    /// What the pane showed: a note path, or a view target such as
    /// `project:<note>`, `calendar`, `home`, `settings`, `books`, `loose:<path>`.
    public var target: String
    /// Display title (history list, toasts).
    public var title: String
    /// Reading | Live | Source | board | canvas (a mode switch updates the
    /// current entry, it never pushes).
    public var mode: String
    /// Scroll anchor (heading slug / block id) and offset fraction 0…1.
    public var anchor: String?
    public var scroll: Double
    /// Cursor line/column (text modes) or a row/card/node index.
    public var line: Int
    public var column: Int
    /// A project pane's view state (SPEC-NAVEGACAO-PROJETOS §5): a view
    /// change updates it, a restore re-applies it. nil elsewhere.
    public var project: ProjectNavState?

    public init(book: String? = nil, target: String, title: String? = nil, mode: String = "reader", anchor: String? = nil,
                scroll: Double = 0, line: Int = 0, column: Int = 0) {
        self.book = book
        self.target = target
        self.title = title ?? target
        self.mode = mode
        self.anchor = anchor
        self.scroll = scroll
        self.line = line
        self.column = column
    }

    /// Same place (book + target): the dedupe key (§1.3).
    public func samePlace(as other: NavEntry) -> Bool { book == other.book && target == other.target }
}

/// What a project entry restores (§5): view, lens, filter, grouping, the
/// cursor issue and, in Ciclo, the viewed cycle's path. Never the panel.
public struct ProjectNavState: Hashable, Codable, Sendable {
    public var view: String
    public var lens = ""
    public var filter = ""
    public var group = ""
    public var cursor = ""
    public var cycle = ""

    public init(view: String, lens: String = "", filter: String = "", group: String = "", cursor: String = "", cycle: String = "") {
        self.view = view
        self.lens = lens
        self.filter = filter
        self.group = group
        self.cursor = cursor
        self.cycle = cycle
    }
}

/// A pane-local, browser-like history (SPEC-NAVEGACAO §1): entries and a
/// cursor. Session only (never persisted: a history is a reading log).
public struct NavHistory: Hashable, Sendable {
    public static let limit = 100

    public private(set) var entries: [NavEntry] = []
    public private(set) var index = -1
    private var stale: Set<Int> = []
    /// What the last `back`/`forward` found.
    public enum Move: Equatable, Sendable {
        case moved(NavEntry)
        /// Nowhere to go: "início do histórico" / "fim do histórico".
        case edge(start: Bool)
    }
    /// A move skipped a dead entry (one toast per move).
    public private(set) var skippedStale = false

    public init() {}

    /// A one-entry history (a restored layout, §1.5).
    public init(restoring entry: NavEntry) { entries = [entry]; index = 0 }

    public var current: NavEntry? { entries.indices.contains(index) ? entries[index] : nil }
    public var backCount: Int { max(0, index) }
    public var forwardCount: Int { entries.isEmpty ? 0 : entries.count - 1 - index }
    public var canGoBack: Bool { backCount > 0 }
    public var canGoForward: Bool { forwardCount > 0 }
    public var titles: [String] { entries.map(\.title) }

    /// A navigation that replaces what the pane shows (§1.1). The same
    /// place as the current entry replaces it (updating scroll / cursor);
    /// a push from the middle drops the entries ahead.
    public mutating func push(_ entry: NavEntry) {
        if let cur = current, cur.samePlace(as: entry) {
            entries[index] = entry
            stale.remove(index)
            return
        }
        if index < entries.count - 1 {
            entries.removeSubrange((index + 1)...)
            stale = stale.filter { $0 <= index }
        }
        entries.append(entry)
        index = entries.count - 1
        if entries.count > Self.limit {
            let drop = entries.count - Self.limit
            entries.removeFirst(drop)
            stale = Set(stale.compactMap { $0 >= drop ? $0 - drop : nil })
            index -= drop
        }
    }

    /// Reading ↔ Live ↔ Source updates the current entry (§1.1).
    public mutating func setMode(_ mode: String) {
        guard entries.indices.contains(index) else { return }
        entries[index].mode = mode
    }

    /// A project view change updates the current entry, never pushes
    /// (SPEC-NAVEGACAO-PROJETOS §5, D2).
    public mutating func setProject(_ state: ProjectNavState) {
        guard entries.indices.contains(index) else { return }
        entries[index].project = state
    }

    /// Where the pane is now (scroll / cursor), saved before leaving.
    public mutating func updateCurrent(anchor: String? = nil, scroll: Double? = nil, line: Int? = nil, column: Int? = nil) {
        guard entries.indices.contains(index) else { return }
        if let anchor { entries[index].anchor = anchor }
        if let scroll { entries[index].scroll = scroll }
        if let line { entries[index].line = line }
        if let column { entries[index].column = column }
    }

    /// A deleted / unreadable target: skipped while moving (§1.3).
    public mutating func markStale(target: String) {
        for (i, e) in entries.enumerated() where e.target == target { stale.insert(i) }
    }

    public mutating func markStale(title: String) {
        for (i, e) in entries.enumerated() where e.title == title { stale.insert(i) }
    }

    public mutating func back() -> Move { move(-1) }
    public mutating func forward() -> Move { move(1) }

    private mutating func move(_ step: Int) -> Move {
        skippedStale = false
        var i = index + step
        while entries.indices.contains(i), stale.contains(i) { i += step; skippedStale = true }
        guard entries.indices.contains(i) else {
            // Past every live entry: stay where we were (no wrap).
            return .edge(start: step < 0)
        }
        index = i
        return .moved(entries[i])
    }

    /// A new split starts with a copy truncated to the current entry (§1.5).
    public func forkedForSplit() -> NavHistory {
        guard let cur = current else { return NavHistory() }
        return NavHistory(restoring: cur)
    }

    /// Entries for the long-press list: newest first, with their index.
    public var listing: [(index: Int, entry: NavEntry, isCurrent: Bool)] {
        entries.enumerated().reversed().map { ($0.offset, $0.element, $0.offset == index) }
    }

    /// Jump straight to an entry of the list.
    public mutating func jump(to i: Int) -> NavEntry? {
        guard entries.indices.contains(i), !stale.contains(i) else { return nil }
        index = i
        return entries[i]
    }

    /// Drop every entry of a book (sign-out, `vault.revoked`).
    public mutating func drop(book: String) {
        let cur = current
        var keep: [NavEntry] = []
        var newIndex = -1
        for (i, e) in entries.enumerated() where e.book != book {
            if i <= index { newIndex = keep.count }
            keep.append(e)
        }
        entries = keep
        stale = []
        index = min(newIndex, keep.count - 1)
        if cur?.book == book, keep.isEmpty { index = -1 }
    }
}
