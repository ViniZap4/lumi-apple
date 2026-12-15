import Foundation

// Início's book list (SPEC-PARTE2 §2.1, §2.2; LUMI-144, LUMI-165): the
// access level and read-only seal of a server book, the account groups
// (headers only with more than one account) and `J`/`K` reorder within
// an account group (`books.move`, per-device books.yaml order). Início
// lists that same manual order, never last opened (LUMI-292;
// spec/vectors/home).

/// What the signed-in account may do in a book (§2.2 table; the first
/// match wins). Local books are always full access (nil).
public enum BookAccessLevel: String, Sendable, Equatable {
    case mirror, comments, read, admin, edit
    /// No access left (`vault.revoked`, absent from `hello`): "sem acesso"
    /// (SPEC-ENTERPRISE §6.7).
    case none

    public static func of(role: String?, canEdit: Bool?, mirror: Bool, owner: Bool = false) -> BookAccessLevel {
        if mirror { return .mirror }
        if canEdit == false {
            return role?.caseInsensitiveCompare("Commenter") == .orderedSame ? .comments : .read
        }
        if owner || role?.caseInsensitiveCompare("Admin") == .orderedSame { return .admin }
        return .edit
    }

    /// Read-only for this account: the seal shows.
    public var readOnly: Bool { self == .mirror || self == .comments || self == .read || self == .none }

    /// The word on the Início row ("" = nothing: full access, or the
    /// plain read seal).
    public var rowWord: String {
        switch self {
        case .mirror: return L("home.access.mirror")
        case .comments: return L("home.access.comments")
        case .read, .admin: return ""
        case .edit: return L("home.access.edit")
        case .none: return L("home.access.none")
        }
    }

    /// The level's own word (row menu "Acesso: <level> (<role>)").
    public var word: String {
        switch self {
        case .mirror: return L("home.access.mirror")
        case .comments: return L("home.access.comments")
        case .read: return L("home.access.read")
        case .admin: return "admin"
        case .edit: return L("home.access.edit")
        case .none: return L("home.access.none")
        }
    }
}

public enum InicioBooks {
    /// The account group a book belongs to ("local" for this device).
    public static func groupKey(_ b: Book) -> String {
        b.accountKey?.description ?? "local"
    }

    /// The header text of a group: `user@server`, or "Este aparelho".
    public static func groupTitle(_ b: Book) -> String {
        b.accountKey?.description ?? L("home.group.this_device")
    }

    /// The list grouped by account, keeping its order inside each group;
    /// the group of the first book first.
    public static func grouped(_ list: [Book]) -> [Book] {
        var order: [String] = []
        var by: [String: [Book]] = [:]
        for b in list {
            let k = groupKey(b)
            if by[k] == nil { order.append(k) }
            by[k, default: []].append(b)
        }
        return order.flatMap { by[$0] ?? [] }
    }

    /// Início's list: the device's manual order (books.yaml: `sort`, then
    /// id), grouped by account (groups in the order of their first book).
    /// Never last opened (SPEC-PARTE2 §2.1, LUMI-292).
    public static func ordered(_ books: [Book]) -> [Book] {
        grouped(books.sorted(by: Book.registryOrder))
    }

    /// Headers show only with more than one group.
    public static func showsHeaders(_ list: [Book]) -> Bool {
        Set(list.map(groupKey)).count > 1
    }

    /// `J` (+1) / `K` (-1): the book swaps places with its neighbour of
    /// the same account group in the registry order (its `g<n>` number).
    /// The new order (ids, every book), or nil when it cannot move (the
    /// group's edge, or while the `/` filter is active). Never touches
    /// `last_opened_at`.
    public static func move(_ id: String, by d: Int, in books: [Book], filtering: Bool = false) -> [String]? {
        guard !filtering else { return nil }
        var ids = books.sorted(by: Book.registryOrder).map(\.id)
        let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let b = byID[id], let at = ids.firstIndex(of: id), d != 0 else { return nil }
        let key = groupKey(b)
        var j = at + d.signum()
        while ids.indices.contains(j) {
            if let n = byID[ids[j]], groupKey(n) == key {
                ids.swapAt(at, j)
                return ids
            }
            j += d.signum()
        }
        return nil
    }
}
