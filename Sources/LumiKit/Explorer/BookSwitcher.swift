import Foundation

/// The book switcher: a dropdown under the book chip at the top of the
/// window (owner 2026-12-04, "a seleção de livros … pode ficar em cima").
/// It replaces the explorer's books level; the explorer only walks notes.
///
/// Pure state + keys, shared shape with web and TUI:
/// - a filter input on top, focused and empty when it opens; typing
///   filters by book or account name (case- and accent-insensitive);
/// - books grouped under account headers ("Este aparelho" for local
///   books), headers are never rows;
/// - three footer actions after the books, reachable with the cursor;
/// - the cursor starts on the open book.
///
/// Keys while the input has focus (aligned with web, 2026-12-04):
/// printable keys type, except `j`/`k`, `gg`, `g1`–`g9` and `[`/`]`
/// while the filter is empty (`g` + a letter types both); `q` always
/// types. `⏎` opens the cursor row, `Tab` leaves the input for the list.
/// Out of the input the list keys work: `j`/`k`, counts, `gg`/`G`,
/// `n`/`N`, `l`/`⏎` open, `o` beside, `a` Novo livro, `q` close,
/// `f`/`F` hint mode, `/` or `⇧Tab` back to the input, `h` nothing; any
/// other letter goes back to the input and types itself.
/// Arrows, `⌃n`/`⌃p`, `⌃d`/`⌃u` always move; `Esc` clears the filter,
/// then closes.
public struct BookSwitcher: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        /// 1…9: the `g1`–`g9` key for this book (switcher order).
        public let number: Int?
        public let isOpen: Bool

        public init(id: String, name: String, number: Int? = nil, isOpen: Bool = false) {
            self.id = id
            self.name = name
            self.number = number
            self.isOpen = isOpen
        }
    }

    public struct Group: Sendable, Equatable, Identifiable {
        public let id: String
        /// `user@server`, or "Este aparelho".
        public let title: String
        public let isLocal: Bool
        public let entries: [Entry]

        public init(id: String, title: String, isLocal: Bool = false, entries: [Entry]) {
            self.id = id
            self.title = title
            self.isLocal = isLocal
            self.entries = entries
        }
    }

    /// Footer rows, in order.
    public enum Action: String, CaseIterable, Sendable, Identifiable {
        case newBook, linkBook, accounts

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .newBook: return L("books.switcher.new_book")
            case .linkBook: return L("books.switcher.link_book")
            case .accounts: return L("books.shelf.accounts_servers")
            }
        }

        public var symbol: String {
            switch self {
            case .newBook: return "plus"
            case .linkBook: return "link"
            case .accounts: return "person.2"
            }
        }
    }

    public enum Item: Sendable, Equatable, Hashable {
        case book(String)
        case action(Action)
    }

    public enum Key: Sendable, Equatable {
        /// A printable key (one character, shift applied).
        case char(String)
        case up, down, enter, tab, backTab, escape, backspace
        /// `⌃n` / `⌃p`.
        case next, previous
        /// `⌃d` / `⌃u`.
        case halfDown, halfUp
    }

    public enum Outcome: Sendable, Equatable {
        case none
        case open(String)
        /// `o`: the book's last note beside the current one.
        case openBeside(String)
        case run(Action)
        case close
        /// `[` / `]`.
        case cycle(Int)
        /// `g1`–`g9`.
        case goto(Int)
        /// `f` / `F` out of the input: hint mode over the rows.
        case hints
    }

    public static var localTitle: String { L("books.switcher.this_device") }

    public private(set) var groups: [Group]
    public private(set) var filter: String = ""
    /// The filter input has the keyboard.
    public private(set) var inputFocused = true
    /// Index into `items`.
    public private(set) var cursor = 0
    /// Rows a `⌃d` / `⌃u` moves.
    public var halfPage = 5
    /// Pending `g` / count (list keys); shown in the legend.
    public private(set) var pending = ""

    public init(groups: [Group], openBookID: String?) {
        self.groups = groups
        if let openBookID, let i = items.firstIndex(of: .book(openBookID)) { cursor = i }
    }

    // MARK: Derived

    /// Groups with their entries under the filter; empty groups drop.
    public var visibleGroups: [Group] {
        groups.compactMap { g in
            let entries = g.entries.filter { Self.matches(filter, entry: $0, group: g) }
            return entries.isEmpty ? nil : Group(id: g.id, title: g.title, isLocal: g.isLocal, entries: entries)
        }
    }

    /// Cursor rows: the visible books, then the footer actions.
    public var items: [Item] {
        visibleGroups.flatMap { $0.entries.map { Item.book($0.id) } } + Action.allCases.map(Item.action)
    }

    public var bookCount: Int { visibleGroups.reduce(0) { $0 + $1.entries.count } }

    public var cursorItem: Item? {
        let list = items
        return list.indices.contains(cursor) ? list[cursor] : nil
    }

    /// The input shows a caret and takes printable keys.
    public var typing: Bool { inputFocused }

    /// Case- and accent-insensitive match on the book or the account name.
    public static func matches(_ query: String, entry: Entry, group: Group) -> Bool {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return true }
        return fold(entry.name).contains(q) || fold(group.title).contains(q)
    }

    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    }

    // MARK: Mutations

    /// New data (a book synced, renamed, removed): the cursor stays on
    /// its row when it still exists.
    public mutating func update(groups: [Group]) {
        let keep = cursorItem
        self.groups = groups
        if let keep, let i = items.firstIndex(of: keep) { cursor = i } else { clampCursor() }
    }

    /// The filter takes the keyboard (a click or hint on it).
    public mutating func focusInput() {
        pending = ""
        inputFocused = true
    }

    /// Pointer hover / click.
    public mutating func select(_ item: Item) {
        if let i = items.firstIndex(of: item) { cursor = i }
    }

    public mutating func setFilter(_ text: String) {
        filter = text
        cursor = 0
    }

    /// The outcome of activating the cursor row (`⏎`, `l`, a click).
    public func activate() -> Outcome {
        switch cursorItem {
        case let .book(id)?: return .open(id)
        case let .action(a)?: return .run(a)
        case nil: return .none
        }
    }

    public mutating func press(_ key: Key) -> Outcome {
        // Keys that mean the same in both modes.
        switch key {
        case .up, .previous: pending = ""; move(-1); return .none
        case .down, .next: pending = ""; move(1); return .none
        case .halfDown: pending = ""; move(halfPage); return .none
        case .halfUp: pending = ""; move(-halfPage); return .none
        case .escape:
            pending = ""
            if filter.isEmpty { return .close }
            setFilter("")
            inputFocused = true
            if let open = openItem, let i = items.firstIndex(of: open) { cursor = i }
            return .none
        default: break
        }
        return inputFocused ? pressInInput(key) : pressInList(key)
    }

    // MARK: Private

    private var openItem: Item? {
        groups.lazy.flatMap(\.entries).first(where: \.isOpen).map { Item.book($0.id) }
    }

    private mutating func move(_ d: Int) {
        let n = items.count
        guard n > 0 else { return }
        cursor = max(0, min(n - 1, cursor + d))
    }

    private mutating func clampCursor() {
        cursor = max(0, min(items.count - 1, cursor))
    }

    private mutating func type(_ s: String) {
        guard s.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return }
        setFilter(filter + s)
    }

    private mutating func pressInInput(_ key: Key) -> Outcome {
        switch key {
        case let .char(c):
            if pending == "g" {
                pending = ""
                if c == "g" { cursor = 0; return .none }
                if let n = Int(c), (1...9).contains(n) { return .goto(n) }
                type("g" + c)
                return .none
            }
            if filter.isEmpty {
                switch c {
                case "j": move(1); return .none
                case "k": move(-1); return .none
                case "[": return .cycle(-1)
                case "]": return .cycle(1)
                case "g": pending = "g"; return .none
                case " ": return .none
                default: break
                }
            }
            type(c)
            return .none
        case .backspace:
            pending = ""
            if !filter.isEmpty { setFilter(String(filter.dropLast())) }
            return .none
        case .enter:
            pending = ""
            return activate()
        case .backTab:
            return .none
        case .tab:
            if pending == "g" { pending = ""; type("g") }
            inputFocused = false
            return .none
        default:
            return .none
        }
    }

    private mutating func pressInList(_ key: Key) -> Outcome {
        switch key {
        case .enter: pending = ""; return activate()
        case .tab: pending = ""; return .none
        case .backTab: pending = ""; inputFocused = true; return .none
        case .backspace:
            pending = ""
            inputFocused = true
            if !filter.isEmpty { setFilter(String(filter.dropLast())) }
            return .none
        case let .char(c):
            if pending.hasPrefix("g") {
                pending = ""
                if c == "g" { cursor = 0; return .none }
                if let n = Int(c), (1...9).contains(n) { return .goto(n) }
                return .none
            }
            if let d = Int(c), d > 0 || !pending.isEmpty {
                pending += c
                return .none
            }
            let count = max(1, Int(pending) ?? 1)
            let counted = !pending.isEmpty
            pending = ""
            switch c {
            case "j", "n": move(count)
            case "k", "N": move(-count)
            case "G": if counted { cursor = 0; move(count - 1) } else { cursor = max(0, items.count - 1) }
            case "g": pending = "g"
            case "l": return activate()
            case "o":
                if case let .book(id)? = cursorItem { return .openBeside(id) }
            case "q": return .close
            case "/": inputFocused = true
            case "[": return .cycle(-1)
            case "]": return .cycle(1)
            case "f", "F": return .hints
            case "a": return .run(.newBook)
            case "h", " ": break
            default:
                inputFocused = true
                type(c)
            }
            return .none
        default:
            return .none
        }
    }
}
