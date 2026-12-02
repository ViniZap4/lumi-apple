import Testing
@testable import LumiKit

@Suite("Note capabilities (server names)")
struct NoteCapabilityTests {
    static let editor = ["note.read", "note.create", "note.edit", "note.delete", "note.move"]

    @Test("an Editor role without * gets the edit socket and may move")
    func editor() {
        #expect(NoteCapability.grants(Self.editor, NoteCapability.edit))
        #expect(NoteCapability.grants(Self.editor, NoteCapability.move))
        #expect(NoteCapability.socketMode(Self.editor, mirror: false) == .edit)
        #expect(NoteCapability.socketMode(Self.editor, mirror: true) == .read)
    }

    @Test("Viewer reads; wildcards and the legacy note.write name")
    func others() {
        #expect(NoteCapability.socketMode(["note.read"], mirror: false) == .read)
        #expect(!NoteCapability.grants(["note.read"], NoteCapability.edit))
        #expect(NoteCapability.grants(["*"], NoteCapability.edit))
        #expect(NoteCapability.grants(["note.*"], NoteCapability.delete))
        #expect(NoteCapability.grants(["note.write"], NoteCapability.edit))
        #expect(NoteCapability.grants(Self.editor, "note.write"))
        #expect(!NoteCapability.grants(Self.editor, "members.manage"))
    }
}
