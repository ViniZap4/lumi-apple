import Testing
import Foundation
import LumiKit
@testable import LumiUI

/// A read socket (M2) seen by the structured host: live, never written.
@MainActor
private final class FakeReadSession: StructuredSession {
    var text: String
    var isEditable: Bool { false }
    var changeHandler: ((DocumentChange) -> Void)?
    var localApplies = 0
    init(_ text: String) { self.text = text }
    func applyLocal(_ edits: [TextEdit]) { localApplies += 1 }
    func undo() -> Bool { false }
    func redo() -> Bool { false }
    func breakUndoGroup() {}
    var phase: EditorSnapshot.Phase { .live }
    var hasSynced: Bool { true }
    var emptyAtSync: Bool { false }
    var termination: SessionTermination? { nil }
    var peers: [PeerPresence] { [] }
    var isDestroyed: Bool { false }
    var mode: SyncMode { .read }
    func initialiseFromFile(_ body: String) -> Bool { false }

    /// A peer's edit arriving on the socket.
    func remote(_ edit: TextEdit) {
        text = RangedEdits.apply([edit], to: text)
        changeHandler?(.remote([edit]))
    }
}

@Suite("Structured views over a read socket (Viewers, mirror books)")
@MainActor
struct StructuredReadSessionTests {
    @Test("canvas: live from the read session, peers' edits show, nothing is ever written")
    func canvasReadsLive() async throws {
        let body = FileOperations.emptyCanvas
        let fake = FakeReadSession(body)
        let state = StructuredHostState(kind: .canvas, body: body)
        state.start(.session(acquire: { .success(fake) }, release: nil))
        for _ in 0..<50 where state.session == nil { try await Task.sleep(nanoseconds: 2_000_000) }
        #expect(state.isLive)
        state.adopt()
        let m = try #require(state.canvas)
        #expect(!m.isEditable)
        #expect(!m.commit(Canvas.addNode(Canvas.textNode(id: "x", text: "x", x: 0, y: 0))))
        #expect(fake.localApplies == 0)
        #expect(fake.structuredStatus == "somente leitura · ao vivo")
        // A peer adds a card on the home: the view follows.
        let next = Canvas.serialize(Canvas.addNode(Canvas.textNode(id: "p", text: "peer", x: 0, y: 0))(Canvas.parse(body).parsed!.data),
                                    style: Canvas.parse(body).parsed!.style)
        fake.remote(RangedEdits.diff(body, next)!)
        #expect(m.nodes.map(\.id) == ["p"])
        #expect(fake.localApplies == 0)
        state.stop()
    }
}
