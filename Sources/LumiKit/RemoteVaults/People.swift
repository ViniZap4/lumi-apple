import Foundation
import Observation

/// Why a "Pessoas" control is disabled (SPEC-LIVROS-SERVIDORES §4: every
/// control is disabled with an explanation, never hidden).
public enum PeopleBlock: Equatable, Sendable {
    /// The caller lacks `members.manage`.
    case noCapability
    /// The vault owner's grant cannot be changed or removed.
    case owner
    /// Removing yourself is not offered here.
    case yourself
}

/// One row of the "Pessoas" list.
public struct PeopleRow: Identifiable, Equatable, Sendable {
    public var member: RemoteMember
    public var isOwner: Bool
    public var isMe: Bool
    public var changeBlock: PeopleBlock?
    public var removeBlock: PeopleBlock?

    public var id: UUID { member.userID }
    public var title: String { member.displayName.isEmpty ? member.username : member.displayName }
}

public enum PeopleLogic {
    /// `cap` is allowed by a capability set: `*`, `x.*` and the exact name.
    public static func allows(_ caps: [String], _ cap: String) -> Bool {
        for c in caps {
            if c == "*" || c == cap { return true }
            if c.hasSuffix(".*"), cap.hasPrefix(c.dropLast(1)) { return true }
        }
        return false
    }

    /// Members sorted by role (more capable first, then name), then by name.
    public static func rows(members: [RemoteMember], ownerID: UUID?, meUsername: String?) -> [PeopleRow] {
        let me = members.first { $0.username == meUsername }
        let canManage = me.map { allows($0.capabilities, "members.manage") } ?? false
        let sorted = members.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            if a.roleName != b.roleName { return a.roleName.localizedCaseInsensitiveCompare(b.roleName) == .orderedAscending }
            return label(a).localizedCaseInsensitiveCompare(label(b)) == .orderedAscending
        }
        return sorted.map { m in
            let owner = m.userID == ownerID
            let isMe = m.username == meUsername
            var change: PeopleBlock?
            var remove: PeopleBlock?
            if !canManage { change = .noCapability; remove = .noCapability }
            else if owner { change = .owner; remove = .owner }
            else if isMe { remove = .yourself }
            return PeopleRow(member: m, isOwner: owner, isMe: isMe, changeBlock: change, removeBlock: remove)
        }
    }

    static func rank(_ m: RemoteMember) -> Int {
        allows(m.capabilities, "*") ? -10_000 : -m.capabilities.count
    }

    static func label(_ m: RemoteMember) -> String { m.displayName.isEmpty ? m.username : m.displayName }

    public static func canInvite(_ members: [RemoteMember], meUsername: String?) -> Bool {
        members.first { $0.username == meUsername }.map { allows($0.capabilities, "members.invite") } ?? false
    }
}

/// Keyboard-driven state of the "Pessoas" tab: `j/k` move, `r` change role
/// (`j/k` pick, Enter applies), `x` remove with an inline confirm (Enter or
/// `y` confirms, Esc cancels), `i` invite by link.
@MainActor
@Observable
public final class PeopleModel {
    public enum Mode: Equatable {
        case browsing
        case choosingRole(index: Int)
        case confirmingRemove
    }

    public private(set) var rows: [PeopleRow] = []
    public private(set) var roles: [RemoteRole] = []
    public private(set) var selection = 0
    public private(set) var mode: Mode = .browsing
    public private(set) var busy = false
    public var error: String?

    @ObservationIgnored private let changeRole: (UUID, UUID) async throws(LumiAPIError) -> Void
    @ObservationIgnored private let remove: (UUID) async throws(LumiAPIError) -> Void

    public init(changeRole: @escaping (UUID, UUID) async throws(LumiAPIError) -> Void,
                remove: @escaping (UUID) async throws(LumiAPIError) -> Void) {
        self.changeRole = changeRole
        self.remove = remove
    }

    public func update(members: [RemoteMember], roles: [RemoteRole], ownerID: UUID?, meUsername: String?) {
        let keep = current?.id
        rows = PeopleLogic.rows(members: members, ownerID: ownerID, meUsername: meUsername)
        self.roles = roles.sorted { a, b in
            let ra = PeopleLogic.allows(a.capabilities, "*") ? Int.max : a.capabilities.count
            let rb = PeopleLogic.allows(b.capabilities, "*") ? Int.max : b.capabilities.count
            return ra != rb ? ra > rb : a.name < b.name
        }
        if let keep, let i = rows.firstIndex(where: { $0.id == keep }) { selection = i }
        else { selection = min(selection, max(0, rows.count - 1)) }
        if current == nil { mode = .browsing }
    }

    public var current: PeopleRow? { rows.indices.contains(selection) ? rows[selection] : nil }

    public func select(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        selection = i
        mode = .browsing
    }

    public func move(_ d: Int) {
        switch mode {
        case .browsing, .confirmingRemove:
            guard !rows.isEmpty else { return }
            selection = max(0, min(rows.count - 1, selection + d))
            mode = .browsing
        case let .choosingRole(i):
            guard !roles.isEmpty else { return }
            mode = .choosingRole(index: max(0, min(roles.count - 1, i + d)))
        }
    }

    public func top() { if mode == .browsing { selection = 0 } }
    public func bottom() { if mode == .browsing { selection = max(0, rows.count - 1) } }

    /// `r`: pick a role for the selected person (starts on their current one).
    public func beginRoleChange() {
        guard let row = current, row.changeBlock == nil, !roles.isEmpty else { return }
        error = nil
        mode = .choosingRole(index: roles.firstIndex { $0.id == row.member.roleID } ?? 0)
    }

    /// Enter in the role picker.
    public func applyRole() async {
        guard case let .choosingRole(i) = mode, let row = current, roles.indices.contains(i) else { return }
        mode = .browsing
        let role = roles[i]
        guard role.id != row.member.roleID else { return }
        busy = true
        defer { busy = false }
        do { try await changeRole(row.member.userID, role.id) } catch { self.error = Self.message(error) }
    }

    /// `x`: ask before removing.
    public func askRemove() {
        guard let row = current, row.removeBlock == nil else { return }
        error = nil
        mode = .confirmingRemove
    }

    public func confirmRemove() async {
        guard mode == .confirmingRemove, let row = current else { return }
        mode = .browsing
        busy = true
        defer { busy = false }
        do { try await remove(row.member.userID) } catch { self.error = Self.message(error) }
    }

    public func cancel() { mode = .browsing }

    /// Readable text for a failed change; owner and sole-admin guards get
    /// their own copy.
    public static func message(_ error: LumiAPIError) -> String {
        if error.isOwnerProtected { return L("books.people.err.owner") }
        if case let .server(409, code, _) = error, code == "sole_admin" { return L("books.people.err.sole_admin") }
        return error.localizedMessage()
    }
}
