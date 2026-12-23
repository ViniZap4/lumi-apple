import Testing
import Foundation
@testable import LumiKit

/// Remote caret shapes from the awareness `mode` field
/// (CRDT-CLIENT-PROTOCOL §4.5). The shared vectors
/// `spec/vectors/crdt/presence.cases.json` are read from
/// `$LUMI_SPEC_DIR`, this repo's `spec/` or the umbrella's; skipped
/// when absent. The inline cases below always run.
@Suite("Presence — peer caret shape (awareness mode)")
struct PeerCaretShapeTests {
    static func cases() -> [String: Any]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { dirs.insert(URL(fileURLWithPath: dir), at: 0) }
        for dir in dirs {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("vectors/crdt/presence.cases.json")) {
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        return nil
    }

    @Test("mode parsing: missing, null, unknown and non-string values are none")
    func modes() {
        #expect(PeerMode(awareness: "normal") == .normal)
        #expect(PeerMode(awareness: "replace") == .replace)
        #expect(PeerMode(awareness: nil) == PeerMode.none)
        #expect(PeerMode(awareness: NSNull()) == PeerMode.none)
        #expect(PeerMode(awareness: "NORMAL") == PeerMode.none)
        #expect(PeerMode(awareness: 1) == PeerMode.none)
        #expect(PeerMode(vim: .commandLine(prefix: ":", buffer: ""), vimEnabled: true) == .normal)
        #expect(PeerMode(vim: .visual(.linewise, anchor: 0), vimEnabled: true) == .visual)
        #expect(PeerMode(vim: .normal, vimEnabled: false) == PeerMode.none)
    }

    @Test("cells: block on the character, forward visual on head - 1, line end one space, surrogates whole")
    func cells() {
        func cell(_ m: PeerMode, _ a: Int, _ h: Int, _ t: String) -> PeerCaretCell {
            PeerCaretCell(mode: m, anchor: a, head: h, text: t as NSString)
        }
        #expect(cell(.normal, 2, 2, "hello\nworld") == PeerCaretCell(shape: .block, at: 2, eol: false))
        #expect(cell(.normal, 5, 5, "hello\nworld") == PeerCaretCell(shape: .block, at: 5, eol: true))
        #expect(cell(.visual, 0, 5, "hello world") == PeerCaretCell(shape: .block, at: 4, eol: false))
        #expect(cell(.visual, 5, 1, "hello world") == PeerCaretCell(shape: .block, at: 1, eol: false))
        #expect(cell(.replace, 1, 1, "hello") == PeerCaretCell(shape: .underline, at: 1, eol: false))
        #expect(cell(.insert, 1, 4, "hello") == PeerCaretCell(shape: .bar, at: 4, eol: false))
        #expect(cell(.normal, 2, 2, "a\u{1F600}b") == PeerCaretCell(shape: .block, at: 1, eol: false))
    }

    @Test("shared vectors (spec/vectors/crdt/presence.cases.json)")
    func vectors() throws {
        guard let file = Self.cases() else { return }
        let modes = try #require(file["modes"] as? [[String: Any]])
        for m in modes {
            let missing = (m["missing"] as? Bool) == true
            let got = PeerMode(awareness: missing ? nil : m["value"])
            #expect(got.rawValue == m["expect"] as? String, "mode \(String(describing: m["value"]))")
        }
        let cells = try #require(file["cells"] as? [[String: Any]])
        for c in cells {
            let id = c["id"] as? String ?? "?"
            let e = try #require(c["expect"] as? [String: Any])
            let got = PeerCaretCell(mode: PeerMode(awareness: c["mode"]),
                                    anchor: try #require(c["anchor"] as? Int), head: try #require(c["head"] as? Int),
                                    text: try #require(c["text"] as? String) as NSString)
            #expect(got.shape.rawValue == e["shape"] as? String, "\(id)")
            #expect(got.at == e["at"] as? Int, "\(id)")
            #expect(got.eol == e["eol"] as? Bool, "\(id)")
        }
    }
}

#if canImport(YSwift)

@MainActor
private func presenceSession(_ connector: FakeConnector, user: String, id: String = "") -> NoteSyncSession {
    let s = NoteSyncSession(
        vaultID: UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!,
        noteID: "n1",
        connector: connector,
        user: AwarenessUser(username: user, displayName: user.capitalized, userID: id)
    )
    s.backoff = { _ in 0.01 }
    return s
}

extension YrsSerial {
    @Suite("Presence — the Mac publishes its caret as Yjs relative positions")
    @MainActor
    struct PresencePublishTests {
        @Test("relativePositions(at:) names the character at each index; the end is the root type; resolve round-trips")
        func relativePositions() throws {
            let server = Replica.server("hello world")
            let me = try Replica.joined(server)
            let id = try firstStructID(server.encodeStateAsUpdate())
            let rel = me.relativePositions(at: [0, 6, 11, 6])
            #expect(rel[0]?.item == id)
            #expect(rel[1]?.item == YItemID(client: id.client, clock: id.clock + 6))
            #expect(rel[2]?.item == nil)
            #expect(rel[2]?.tname == "content")
            #expect(rel[3] == rel[1])
            #expect(me.text == "hello world") // the replica is untouched
            // A peer resolves them to the same offsets, and they follow
            // the text when it moves.
            #expect(server.resolve(rel.compactMap { $0 }) == [0, 6, 11, 6])
            server.applyLocal(Replica.ins(0, ">> "))
            #expect(server.resolve([rel[1]!]) == [9])
        }

        @Test("the JSON keeps every key (Yjs reads `item !== null`)")
        func json() throws {
            let p = YRelativePosition(item: YItemID(client: 7, clock: 3), tname: "content", assoc: 0)
            let data = try JSONSerialization.data(withJSONObject: p.jsonObject, options: [.sortedKeys])
            #expect(String(decoding: data, as: UTF8.self) == #"{"assoc":0,"item":{"client":7,"clock":3},"tname":"content","type":null}"#)
            let end = YRelativePosition(item: nil, tname: "content", assoc: 0)
            let data2 = try JSONSerialization.data(withJSONObject: end.jsonObject, options: [.sortedKeys])
            #expect(String(decoding: data2, as: UTF8.self) == #"{"assoc":0,"item":null,"tname":"content","type":null}"#)
            #expect(YRelativePosition(json: end.jsonObject) == end)
        }

        @Test("a published caret + mode reaches a peer: cursor, mode and the moved flag")
        func publishReachesPeer() async throws {
            let room = FakeRoom(text: "hello world")
            let connector = FakeConnector(room: room)
            let a = presenceSession(connector, user: "ana")
            let b = presenceSession(connector, user: "bia")
            var updates: [RemoteCursorUpdate] = []
            let token = b.observeRemoteCursors { updates.append($0) }
            a.start()
            b.start()
            #expect(await eventually { a.phase == .live && b.phase == .live && !a.peers.isEmpty })
            a.publishPresence(anchor: 6, head: 6, mode: .normal)
            a.flushPresence()
            #expect(await eventually { updates.last?.cursors.first?.head == 6 })
            #expect(updates.last?.cursors.first?.mode == .normal)
            #expect(updates.last?.cursors.first?.name == "Ana")
            // A mode change alone counts as a move (the tag pops).
            a.publishPresence(anchor: 6, head: 6, mode: .insert)
            a.flushPresence(now: Date().addingTimeInterval(1))
            #expect(await eventually { updates.last?.cursors.first?.mode == .insert })
            #expect(updates.last?.moved.isEmpty == false)
            // The frame on the wire: y-protocols awareness whose state has
            // user + cursor (relative positions) + mode.
            let states = room.received.filter { $0.type == YProtocol.messageAwareness }
                .compactMap { try? AwarenessCodec.decode($0.body) }.flatMap { $0 }.compactMap(\.stateJSON)
            let last = try #require(states.last { $0.contains("\"cursor\"") })
            let obj = try #require(try JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
            #expect(obj["mode"] as? String == "insert")
            let cursor = try #require(obj["cursor"] as? [String: Any])
            #expect(YRelativePosition(json: cursor["head"]) != nil)
            #expect((cursor["head"] as? [String: Any])?.keys.sorted() == ["assoc", "item", "tname", "type"])
            a.destroy()
            b.destroy()
            withExtendedLifetime(token) {}
        }

        @Test("the other window of the same account is known as such; other accounts, and one without a mark, are peers", arguments: [("u1", true), ("u2", false), ("", false)])
        func ownWindow(id: String, isOwn: Bool) async throws {
            let connector = FakeConnector(room: FakeRoom(text: "hello world"))
            let a = presenceSession(connector, user: "ana", id: id), b = presenceSession(connector, user: "ana", id: "u1")
            var updates: [RemoteCursorUpdate] = []
            let token = b.observeRemoteCursors { updates.append($0) }
            a.start()
            b.start()
            #expect(await eventually { a.phase == .live && b.phase == .live && !a.peers.isEmpty })
            a.publishPresence(anchor: 6, head: 6, mode: .normal)
            a.flushPresence()
            #expect(await eventually { updates.last?.cursors.first?.head == 6 })
            #expect(updates.last?.cursors.first?.isOwn == isOwn)
            #expect(a.awarenessLocalJSONForTests?.contains("username") == false)
            a.destroy()
            b.destroy()
            withExtendedLifetime(token) {}
        }

        @Test("unchanged presence sends nothing; read sessions publish nothing")
        func throttleAndReadOnly() async throws {
            let room = FakeRoom(text: "hello")
            let connector = FakeConnector(room: room)
            let a = presenceSession(connector, user: "ana")
            a.start()
            #expect(await eventually { a.phase == .live })
            // Alone: nothing is computed or sent.
            var before = room.received.filter { $0.type == YProtocol.messageAwareness }.count
            a.publishPresence(anchor: 1, head: 1, mode: .normal)
            a.flushPresence()
            #expect(room.received.filter { $0.type == YProtocol.messageAwareness }.count == before)
            #expect(a.awarenessLocalJSONForTests?.contains("cursor") != true)
            // A peer arrives: the caret goes out once, not twice.
            let b = presenceSession(connector, user: "bia")
            b.start()
            #expect(await eventually { !a.peers.isEmpty && a.awarenessLocalJSONForTests?.contains("cursor") == true })
            before = room.received.filter { $0.type == YProtocol.messageAwareness }.count
            a.flushPresence(now: Date().addingTimeInterval(1))
            a.flushPresence(now: Date().addingTimeInterval(2))
            #expect(room.received.filter { $0.type == YProtocol.messageAwareness }.count == before)
            // publishPresence never computes inline (the typing path).
            a.publishPresence(anchor: 2, head: 2, mode: .insert)
            #expect(room.received.filter { $0.type == YProtocol.messageAwareness }.count == before)
            #expect(await eventually { a.awarenessLocalJSONForTests?.contains("insert") == true })
            a.destroy()
            b.destroy()

            let r = NoteSyncSession(vaultID: UUID(), noteID: "n1", connector: connector,
                                    user: AwarenessUser(username: "rui", displayName: "Rui"), mode: .read)
            r.publishPresence(anchor: 1, head: 1, mode: .normal)
            r.flushPresence()
            #expect(r.awarenessLocalJSONForTests == nil)
            r.destroy()
        }
    }
}

#endif
