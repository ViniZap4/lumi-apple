import Foundation
import Testing
@testable import LumiKit

@MainActor
@Suite("Pessoas — members, roles, keyboard model")
struct PeopleTests {
    static let vault = UUID()
    static let admin = RemoteRole(id: UUID(), vaultID: vault, name: "Admin", capabilities: ["*"], isSeed: true)
    static let editor = RemoteRole(id: UUID(), vaultID: vault, name: "Editor", capabilities: ["note.read", "note.create", "note.edit"], isSeed: true)
    static let viewer = RemoteRole(id: UUID(), vaultID: vault, name: "Viewer", capabilities: ["note.read"], isSeed: true)

    static func member(_ name: String, _ role: RemoteRole, extra: [String] = [], joined: Date? = nil) -> RemoteMember {
        RemoteMember(vaultID: vault, userID: UUID(), username: name, displayName: name.capitalized, roleID: role.id,
                     roleName: role.name, capabilities: role.capabilities + extra, isSeedRole: role.isSeed, joinedAt: joined)
    }

    @Test("capability matching: exact, *, and prefix.*")
    func caps() {
        #expect(PeopleLogic.allows(["*"], "members.manage"))
        #expect(PeopleLogic.allows(["members.*"], "members.manage"))
        #expect(PeopleLogic.allows(["members.manage"], "members.manage"))
        #expect(!PeopleLogic.allows(["members.invite"], "members.manage"))
        #expect(!PeopleLogic.allows(["note.read"], "members.manage"))
    }

    @Test("rows sort by role then name; owner and self are guarded; no capability disables everything")
    func rows() {
        let ana = Self.member("ana", Self.admin), bia = Self.member("bia", Self.viewer)
        let caio = Self.member("caio", Self.editor), dani = Self.member("dani", Self.editor)
        let rows = PeopleLogic.rows(members: [bia, dani, caio, ana], ownerID: ana.userID, meUsername: "ana")
        #expect(rows.map(\.member.username) == ["ana", "caio", "dani", "bia"])
        #expect(rows[0].isOwner && rows[0].isMe && rows[0].changeBlock == .owner && rows[0].removeBlock == .owner)
        #expect(rows[1].changeBlock == nil && rows[1].removeBlock == nil)
        let readOnly = PeopleLogic.rows(members: [ana, bia], ownerID: ana.userID, meUsername: "bia")
        #expect(readOnly.allSatisfy { $0.changeBlock == .noCapability && $0.removeBlock == .noCapability })
        // A non-owner admin cannot remove themselves here.
        let co = Self.member("zed", Self.admin)
        let r2 = PeopleLogic.rows(members: [ana, co], ownerID: ana.userID, meUsername: "zed")
        #expect(r2.first { $0.isMe }?.removeBlock == .yourself && r2.first { $0.isMe }?.changeBlock == nil)
    }

    @Test("invite needs members.invite")
    func invite() {
        let ed = Self.member("e", Self.editor, extra: ["members.invite"])
        #expect(PeopleLogic.canInvite([ed], meUsername: "e"))
        #expect(!PeopleLogic.canInvite([Self.member("v", Self.viewer)], meUsername: "v"))
    }

    @Test("keyboard model: move, role picker applies one change, remove asks first, Esc cancels")
    func model() async {
        let ana = Self.member("ana", Self.admin), bia = Self.member("bia", Self.viewer), caio = Self.member("caio", Self.editor)
        let changes = Calls(), removals = Calls()
        let m = PeopleModel(
            changeRole: { (u, r) async throws(LumiAPIError) in await changes.add("\(u)>\(r)") },
            remove: { (u) async throws(LumiAPIError) in await removals.add("\(u)") })
        m.update(members: [bia, ana, caio], roles: [Self.viewer, Self.admin, Self.editor], ownerID: ana.userID, meUsername: "ana")
        #expect(m.rows.map(\.member.username) == ["ana", "caio", "bia"])
        #expect(m.roles.map(\.name) == ["Admin", "Editor", "Viewer"])
        m.beginRoleChange()                      // owner: blocked
        #expect(m.mode == .browsing)
        m.move(1)                                // caio
        m.beginRoleChange()
        #expect(m.mode == .choosingRole(index: 1))   // starts on their role (Editor)
        m.move(1)                                // Viewer
        m.cancel()
        #expect(await changes.list.isEmpty)
        m.beginRoleChange(); m.move(1)
        await m.applyRole()
        #expect(await changes.list == ["\(caio.userID)>\(Self.viewer.id)"])
        // Same role again is a no-op.
        m.beginRoleChange()
        await m.applyRole()
        #expect(await changes.list.count == 1)
        // Remove: nothing happens without the confirm.
        m.askRemove()
        #expect(m.mode == .confirmingRemove)
        m.cancel()
        #expect(await removals.list.isEmpty)
        m.askRemove()
        await m.confirmRemove()
        #expect(await removals.list == ["\(caio.userID)"])
        // Moving away drops the confirm.
        m.askRemove(); m.move(1)
        #expect(m.mode == .browsing)
    }

    @Test("server guards read as plain messages")
    func errors() async {
        let ana = Self.member("ana", Self.admin), bia = Self.member("bia", Self.viewer)
        let m = PeopleModel(changeRole: { (_, _) async throws(LumiAPIError) in },
                            remove: { (_) async throws(LumiAPIError) in throw .server(status: 409, code: "sole_admin", detail: nil) })
        m.update(members: [ana, bia], roles: [Self.admin, Self.viewer], ownerID: nil, meUsername: "ana")
        m.move(1)
        m.askRemove()
        await m.confirmRemove()
        #expect(m.error == L("books.people.err.sole_admin"))
        #expect(PeopleModel.message(.server(status: 409, code: "owner_protected", detail: "x")) == L("books.people.err.owner"))
    }
}

actor Calls {
    var list: [String] = []
    func add(_ s: String) { list.append(s) }
}
