import Testing
import Foundation
@testable import LumiKit

#if canImport(YSwift)

/// First (client, startClock) of a lib0-v1 update's struct section.
func firstStructID(_ update: Data) throws -> YItemID {
    var off = 0
    let (_, k0) = try YProtocol.readVarUint(update, offset: off); off += k0
    let (_, k1) = try YProtocol.readVarUint(update, offset: off); off += k1
    let (client, k2) = try YProtocol.readVarUint(update, offset: off); off += k2
    let (clock, _) = try YProtocol.readVarUint(update, offset: off)
    return YItemID(client: client, clock: clock)
}

extension YrsSerial {
    @Suite("Relative positions — awareness cursors resolve like Yjs")
    struct RelativePositionTests {
        /// A doc that typed `text` and the ID of its first character.
        private func typed(_ text: String) throws -> (LumiCRDT, YItemID) {
            let doc = LumiCRDT()
            let r = doc.applyLocal(Replica.ins(0, text))
            return (doc, try firstStructID(r.update))
        }

        private func pos(_ id: YItemID, _ offset: UInt64, assoc: Int = 0) -> YRelativePosition {
            YRelativePosition(item: YItemID(client: id.client, clock: id.clock + offset), tname: "content", assoc: assoc)
        }

        @Test("an item resolves to the index of its character; assoc < 0 sits after it")
        func basic() throws {
            let (doc, id) = try typed("hello world")
            let r = doc.resolve([pos(id, 0), pos(id, 6), pos(id, 4, assoc: -1)])
            #expect(r == [0, 6, 5])
            // The replica itself is untouched.
            #expect(doc.text == "hello world")
        }

        @Test("nil item: end of the root type (start with assoc < 0); other types unresolved")
        func endAndForeign() throws {
            let (doc, _) = try typed("abc")
            let end = YRelativePosition(item: nil, tname: "content", assoc: 0)
            let start = YRelativePosition(item: nil, tname: "content", assoc: -1)
            let other = YRelativePosition(item: nil, tname: "other", assoc: 0)
            let nested = YRelativePosition(item: YItemID(client: 1, clock: 0), type: YItemID(client: 1, clock: 0))
            #expect(doc.resolve([end, start, other, nested]) == [3, 0, nil, nil])
        }

        @Test("positions stay on their character while text is inserted before them")
        func stable() throws {
            let (peer, id) = try typed("hello world")
            let me = try Replica.joined(peer)
            let world = pos(id, 6)
            #expect(me.resolve([world]) == [6])
            me.applyLocal(Replica.ins(0, ">> "))
            #expect(me.resolve([world]) == [9])
            me.applyLocal(Replica.del(3, 6)) // removes "hello "
            #expect(me.text == ">> world")
            #expect(me.resolve([world]) == [3])
        }

        @Test("several positions in one pass map back past earlier probes")
        func many() throws {
            let (doc, id) = try typed("abcdefgh")
            let r = doc.resolve([pos(id, 5), pos(id, 1), pos(id, 3), pos(id, 1), pos(id, 7)])
            #expect(r == [5, 1, 3, 1, 7])
        }

        @Test("a deleted character resolves where it was (as Yjs does); an unknown one does not resolve")
        func deletedOrUnknown() throws {
            let (doc, id) = try typed("abc")
            doc.applyLocal(Replica.del(1, 1))
            let r = doc.resolve([pos(id, 1), pos(id, 2), YRelativePosition(item: YItemID(client: 7, clock: 99), tname: "content")])
            #expect(r == [1, 1, nil])
        }

        @Test("relative positions decode from y-codemirror's awareness JSON")
        func decode() throws {
            let json = #"{"type":null,"tname":"content","item":{"client":3735928559,"clock":42},"assoc":0}"#
            let obj = try JSONSerialization.jsonObject(with: Data(json.utf8))
            let p = try #require(YRelativePosition(json: obj))
            #expect(p.item == YItemID(client: 3_735_928_559, clock: 42))
            #expect(p.tname == "content")
            #expect(p.type == nil)
            #expect(!p.sticksLeft)
            #expect(YRelativePosition(json: ["item": ["client": -1, "clock": 0]]) == nil)
            #expect(YRelativePosition(json: [String: Any]()) == nil)
        }

        @Test("local edits shift resolved carets exactly like a re-resolve")
        func mapping() throws {
            let (doc, id) = try typed("hello world")
            let c = RemoteCursor(clientID: 9, name: "Maya", color: "#7aa2f7", colorLight: "#7aa2f733", anchor: 6, head: 6)
            let edits = Replica.ins(6, "big ")
            doc.applyLocal(edits)
            let mapped = RemoteCursorMath.map([c], through: edits, sticksLeft: [:])
            #expect(mapped.first?.head == doc.resolve([pos(id, 6)]).first!)
        }
    }
}

#endif
