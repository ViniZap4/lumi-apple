import Foundation

/// "Livros e servidores" (SPEC-LIVROS-SERVIDORES §7): one row per book with
/// where it lives, your role, the shared 7-state status and the last upload;
/// a per-book action menu whose entries are disabled with a reason when not
/// allowed. This file is the pure part (rows, actions, keys), tested without
/// a window.

/// One action of the per-book menu.
public enum BooksOverviewAction: Hashable, Sendable {
    case open
    case link
    case people
    case rename
    case switchServer(AccountKey)
    case relink(AccountKey, vaultID: String)
    case signIn
    /// Bound book: end the binding (the folder, if any, stays). Destructive.
    case unlink
    /// Local book: drop it from the list (the folder stays). Destructive.
    case remove

    public var isDestructive: Bool { self == .unlink || self == .remove }

    /// The letter that picks it inside the open menu.
    public var key: Character {
        switch self {
        case .open: return "o"
        case .link: return "u"
        case .people: return "p"
        case .rename: return "r"
        case .switchServer: return "s"
        case .relink: return "l"
        case .signIn: return "i"
        case .unlink, .remove: return "x"
        }
    }
}

public struct BooksOverviewMenuItem: Hashable, Sendable, Identifiable {
    public var action: BooksOverviewAction
    public var title: String
    /// Why it is disabled; nil when enabled.
    public var disabledReason: String?
    public var id: String { "\(action)" }
    public var enabled: Bool { disabledReason == nil }
}

/// Everything a row shows. Plain data so the app fills it from its stores.
public struct BooksOverviewRow: Identifiable, Equatable, Sendable {
    public var book: Book
    public var status: BookSyncStatus
    /// Your role on the server (bound and signed in), else nil.
    public var role: String?
    /// Last sync for a bound book, else the accepted first upload.
    public var lastUpload: Date?
    /// A link job that did not finish ("Subida incompleta", §2.6).
    public var uploadIncomplete: Bool
    public var signedIn: Bool
    /// `vault.manage` (rename of a bound book renames it for everyone).
    public var canManage: Bool
    public var alternates: [AccountKey]
    public var relinkChoices: [(key: AccountKey, vaultID: String, name: String)]

    public var id: String { book.id }

    public init(book: Book, status: BookSyncStatus, role: String? = nil, lastUpload: Date? = nil,
                uploadIncomplete: Bool = false, signedIn: Bool = true, canManage: Bool = false,
                alternates: [AccountKey] = [], relinkChoices: [(key: AccountKey, vaultID: String, name: String)] = []) {
        self.book = book
        self.status = status
        self.role = role
        self.lastUpload = lastUpload
        self.uploadIncomplete = uploadIncomplete
        self.signedIn = signedIn
        self.canManage = canManage
        self.alternates = alternates
        self.relinkChoices = relinkChoices
    }

    public static func == (a: BooksOverviewRow, b: BooksOverviewRow) -> Bool {
        a.book == b.book && a.status == b.status && a.role == b.role && a.lastUpload == b.lastUpload
            && a.uploadIncomplete == b.uploadIncomplete && a.signedIn == b.signedIn && a.canManage == b.canManage
            && a.alternates == b.alternates && a.relinkChoices.map(\.vaultID) == b.relinkChoices.map(\.vaultID)
    }

    /// Where it lives: `local`, or the server host with the account.
    public var whereLabel: String {
        switch book.kind {
        case .local: return L("books.overview.where.local")
        case .bound:
            guard let key = book.accountKey else { return L("books.overview.where.local") }
            return "\(ServerURL.displayHost(key.serverURL)) · \(key.username)"
        }
    }

    public var isBound: Bool { book.kind == .bound }

    /// The menu of this row, in the order of SPEC-LIVROS-SERVIDORES §7
    /// (the entries the Mac implements).
    public var menu: [BooksOverviewMenuItem] {
        var items: [BooksOverviewMenuItem] = []
        func add(_ a: BooksOverviewAction, _ title: String, _ reason: String? = nil) {
            items.append(BooksOverviewMenuItem(action: a, title: title, disabledReason: reason))
        }
        add(.open, L("books.overview.act.open"))
        add(.link, L("books.manage.link"), isBound ? L("books.overview.why.already_bound") : nil)
        add(.people, L("books.overview.act.people"),
            !isBound ? L("books.overview.why.local") : (!signedIn ? L("books.overview.why.sign_in") : nil))
        add(.rename, L("books.remote.menu.rename"),
            isBound && !canManage ? L("books.manage.rename_hint") : nil)
        for alt in alternates { add(.switchServer(alt), L("books.overview.act.switch", alt.description)) }
        if book.vaultID == nil { for c in relinkChoices { add(.relink(c.key, vaultID: c.vaultID), "\(L("books.manage.relink")): \(c.name) — \(c.key.description)") } }
        if isBound, !signedIn { add(.signIn, L("books.manage.sign_in")) }
        if isBound {
            add(.unlink, L("books.manage.unlink"))
        } else {
            add(.remove, L("books.manage.remove_local"))
        }
        return items
    }

    /// Whether the unlink/remove entry says "unlink" or "remove from list".
    public func confirmText(_ a: BooksOverviewAction) -> String {
        a == .unlink ? L("books.overview.confirm.unlink", book.name) : L("books.overview.confirm.remove", book.name)
    }
}

public enum BooksOverviewKey: Equatable, Sendable {
    case char(Character)
    case ctrl(Character)
    case command(Character)
    case enter, escape, up, down
}

public enum BooksOverviewEffect: Equatable, Sendable {
    case none
    case close
    case run(BooksOverviewAction, bookID: String)
    /// `Ctrl-o` / `Space [` / `⌘[` and forward (SPEC-NAVEGACAO §1).
    case navBack
    case navForward
    /// `f` / `F` (`split`): hint mode.
    case hints(split: Bool)
}

/// Cursor, menu and inline confirm of the overview. Keys (context
/// `books.overview`): `j/k`, `Enter` (open), `m` or `.` (the menu), `p`
/// (People), `Esc`. Inside the menu `j/k/Enter` and each entry's letter;
/// destructive entries ask `y/Enter` to confirm, anything else cancels.
public struct BooksOverviewModel: Sendable {
    public private(set) var rows: [BooksOverviewRow]
    public private(set) var cursor = 0
    public private(set) var menu: [BooksOverviewMenuItem]?
    public private(set) var menuCursor = 0
    public private(set) var confirming: BooksOverviewAction?
    /// The keymap command of the last key, for the shared vectors.
    public private(set) var lastCommand: String?
    public private(set) var notice: String?
    private var leader = false

    public init(rows: [BooksOverviewRow]) { self.rows = rows }

    public var current: BooksOverviewRow? { rows.indices.contains(cursor) ? rows[cursor] : nil }

    /// Rows are refreshed under the cursor (statuses and roles arrive late).
    public mutating func update(_ new: [BooksOverviewRow]) {
        let id = current?.id
        rows = new
        cursor = id.flatMap { id in new.firstIndex { $0.id == id } } ?? min(cursor, max(0, new.count - 1))
        if menu != nil, let cur = current { menu = cur.menu; menuCursor = min(menuCursor, max(0, (menu?.count ?? 1) - 1)) }
    }

    @discardableResult
    public mutating func press(_ key: BooksOverviewKey) -> BooksOverviewEffect {
        lastCommand = nil
        notice = nil
        if let action = confirming, let row = current {
            confirming = nil
            switch key {
            case .enter, .char("y"): return .run(action, bookID: row.id)
            default: return .none
            }
        }
        if let items = menu, let row = current {
            switch key {
            case .escape: menu = nil; return .none
            case .down, .char("j"): menuCursor = min(items.count - 1, menuCursor + 1); return .none
            case .up, .char("k"): menuCursor = max(0, menuCursor - 1); return .none
            case .enter: return choose(items[menuCursor], row)
            case .char(let c):
                if let item = items.first(where: { $0.action.key == c }) { return choose(item, row) }
                return .none
            case .ctrl, .command: return .none
            }
        }
        if leader {
            leader = false
            switch key {
            case .char("["): lastCommand = "nav.back"; return .navBack
            case .char("]"): lastCommand = "nav.forward"; return .navForward
            default: return .none
            }
        }
        switch key {
        case .char(" "): leader = true; lastCommand = "pending"; return .none
        case .ctrl("o"), .command("["): lastCommand = "nav.back"; return .navBack
        case .ctrl("i"), .command("]"): lastCommand = "nav.forward"; return .navForward
        case .char("f"): lastCommand = "hints.start"; return .hints(split: false)
        case .char("F"): lastCommand = "hints.start"; return .hints(split: true)
        case .escape: return .close
        case .down, .char("j"): cursor = min(rows.count - 1, cursor + 1); return .none
        case .up, .char("k"): cursor = max(0, cursor - 1); return .none
        case .enter:
            guard let row = current else { return .none }
            return .run(.open, bookID: row.id)
        case .char("m"), .char("."):
            guard let row = current else { return .none }
            lastCommand = "menu.open"
            menu = row.menu
            menuCursor = 0
            return .none
        case .char("p"):
            lastCommand = "books.people"
            guard let row = current, let item = row.menu.first(where: { $0.action == .people }) else { return .none }
            return choose(item, row)
        default: return .none
        }
    }

    private mutating func choose(_ item: BooksOverviewMenuItem, _ row: BooksOverviewRow) -> BooksOverviewEffect {
        if let why = item.disabledReason { notice = why; return .none }
        menu = nil
        if item.action.isDestructive { confirming = item.action; return .none }
        return .run(item.action, bookID: row.id)
    }
}
