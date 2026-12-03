import Testing
import Foundation
@testable import LumiKit
#if canImport(YSwift)
import YSwift

/// Remote updates that cut inside a UTF-16 surrogate pair the replica
/// holds whole (CRDT protocol §15.3). A Yjs peer produces them (its
/// CodeMirror DOM-change diff keeps a shared high half; Yjs then splits
/// its own item into two U+FFFD halves). Handed to yrs 0.18 as is, they
/// panic in `TransactionMut::commit` and abort the app.
/// Fixture: `Fixtures/surrogate-updates.yjs.json` (gen-surrogate-updates.cjs).
extension YrsSerial {
    @Suite("Remote updates — surrogate pairs and pending state (§15.2, §15.3)")
    struct SurrogateUpdateTests {
        struct Case {
            let name: String
            let safe: Bool
            let update: Data
            let utf16: [UInt16]
            let positions: [(index: Int, json: Any)]
        }

        static func fixture() throws -> (base: Data, cases: [Case]) {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/surrogate-updates.yjs.json")
            let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let cases = try #require(root["cases"] as? [[String: Any]]).map { c in
                Case(name: c["name"] as! String, safe: c["safe"] as! Bool,
                     update: ItemIndexTests.data(hex: c["update"] as! String),
                     utf16: (c["utf16"] as! [Int]).map { UInt16($0) },
                     positions: (c["positions"] as! [[String: Any]]).map { ($0["index"] as! Int, $0["json"]!) })
            }
            return (ItemIndexTests.data(hex: try #require(root["base"] as? String)), cases)
        }

        @Test("raw yrs 0.18 aborts on a remote delete of one half of a pair (the reproduction)")
        func rawYrsAborts() async {
            await #expect(processExitsWith: .failure) {
                let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Fixtures/surrogate-updates.yjs.json")
                let root = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                let unsafe = (root["cases"] as! [[String: Any]]).first { $0["name"] as? String == "delete-low-half" }!
                let doc = YDocument()
                _ = doc.getOrCreateText(named: "content")
                for hex in [root["base"] as! String, unsafe["update"] as! String] {
                    let bytes = Array(ItemIndexTests.data(hex: hex))
                    doc.transactSync { txn in try? txn.transactionApplyUpdate(update: bytes) }
                }
            }
        }

        @Test("every case, both delivery orders: never aborts, converges with Yjs, positions match Yjs")
        func casesConverge() throws {
            let (base, cases) = try Self.fixture()
            #expect(cases.count >= 10)
            for c in cases {
                for baseFirst in [true, false] {
                    let label = "\(c.name) \(baseFirst ? "base first" : "update first")"
                    let r = LumiCRDT()
                    for u in baseFirst ? [base, c.update] : [c.update, base] { try r.applyRemote(update: u) }
                    #expect(Array(r.text.utf16) == c.utf16, "\(label) text")
                    #expect((r.repairedSurrogatePairs > 0) == !c.safe, "\(label) repaired \(r.repairedSurrogatePairs)")
                    let got = r.relativePositions(at: c.positions.map(\.index))
                    for (p, g) in zip(c.positions, got) {
                        #expect(g == YRelativePosition(json: p.json), "\(label) @\(p.index)")
                        if let g { #expect(r.resolve([g]) == [p.index], "\(label) resolve @\(p.index)") }
                    }
                    // The repaired replica keeps working: local edits,
                    // a restore from its own state, the same text.
                    _ = r.applyLocal([TextEdit(location: 0, length: 0, replacement: "\u{1F600}")])
                    let restored = LumiCRDT()
                    try restored.applyRemote(update: r.encodeStateAsUpdate())
                    #expect(restored.text == r.text, "\(label) restore")
                }
            }
        }

        @Test("the editor receives ranged edits that turn the pair into two U+FFFD halves")
        func editorEdits() throws {
            let (base, cases) = try Self.fixture()
            let c = try #require(cases.first { $0.name == "delete-low-half" })
            let r = LumiCRDT()
            try r.applyRemote(update: base)
            let before = r.text
            let edits = try r.applyRemote(update: c.update)
            #expect(TextEdit.apply(edits, to: before) == r.text)
            #expect(!r.canUndo)
        }

        @Test("a repair drops the undo history but never a peer's edit")
        func repairAfterLocalEdits() throws {
            let (base, cases) = try Self.fixture()
            let r = LumiCRDT()
            try r.applyRemote(update: base)
            _ = r.applyLocal([TextEdit(location: 0, length: 0, replacement: "z")])
            #expect(r.canUndo)
            try r.applyRemote(update: try #require(cases.first { $0.name == "insert-between-halves" }).update)
            #expect(r.text.hasPrefix("za\u{FFFD}X\u{FFFD}b"))
            #expect(!r.canUndo)
            // Local edits after the repair still reach a Yjs-shaped peer.
            let peer = LumiCRDT()
            try peer.applyRemote(update: r.encodeDiff(againstStateVector: Data()))
            #expect(peer.text == r.text)
        }

        @Test("a malformed update (an empty string struct: a corrupt split) is quarantined, never handed to yrs")
        func quarantine() throws {
            let (base, _) = try Self.fixture()
            let r = LumiCRDT()
            try r.applyRemote(update: base)
            // client 9, clock 0: string "" with origin (7, 0).
            let bad = Data([1, 1, 9, 0, 0x84, 7, 0, 0, 0])
            #expect(throws: LumiCRDT.RemoteUpdateError.quarantined) { try r.applyRemote(update: bad) }
            #expect(r.text == "a\u{1F600}b\u{1F469}\u{200D}\u{1F4BB}c")
        }

        @Test("structs and deletes that arrive before what they depend on wait in the gate, not in yrs")
        func pendingOrder() throws {
            let a = LumiCRDT()
            let u1 = a.applyLocal([TextEdit(location: 0, length: 0, replacement: "ab\u{1F600}cd")]).update
            let u2 = a.applyLocal([TextEdit(location: 2, length: 2, replacement: "")]).update
            let u3 = a.applyLocal([TextEdit(location: 4, length: 0, replacement: "X")]).update
            for order in [[u3, u2, u1], [u2, u3, u1], [u2, u1, u3], [u3, u1, u2]] {
                let b = LumiCRDT()
                for u in order { try b.applyRemote(update: u) }
                #expect(b.text == "abcdX", "order")
                #expect(b.repairedSurrogatePairs == 0)
                let rel = b.relativePositions(at: Array(0...5))
                #expect(rel.allSatisfy { $0 != nil })
            }
        }
    }
}

#endif
