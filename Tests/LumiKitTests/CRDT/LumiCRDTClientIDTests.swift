import Testing
import Foundation
@testable import LumiKit

/// CRDT-CLIENT-PROTOCOL §15 / lumi-spec vectors/crdt/clientid.cases.json.
/// Incident 2026-12-02: yswift 0.2.1 (yrs 0.18) stored the server's
/// 53-bit clients under 32-bit aliases and re-sent the whole text under
/// them on the next SyncStep1, duplicating five notes of "Exemplos".
@Suite("Client IDs (§15)")
struct ClientIDMapTests {
    static func hex(_ s: String) -> Data {
        var d = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            d.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        return d
    }

    @Test func alias32MatchesIncident() {
        let pairs: [(UInt64, UInt64)] = [
            (0, 0), (4_294_967_295, 4_294_967_295),
            (851_754_565_545_425, 2_421_403_641),
            (5_514_230_460_317_859, 3_554_645_931),
            (8_981_624_602_592_586, 1_879_043_578),
            (8_010_754_598_450_509, 641_562_109),
            (7_519_011_326_313_778, 1_060_829_106),
            (3_595_377_014_619_851, 4_056_875_003),
        ]
        for (id, alias) in pairs { #expect(ClientIDMap.alias32(id) == alias) }
    }

    @Test func walkerFindsAndRewritesClients() throws {
        // The spec's "alias-resend" SyncStep2 (recorded from ywasm 0.18.2).
        let step2 = Self.hex("0101fadbffff0600040107636f6e74656e740e2320436f6d65636520617175690a00")
        #expect(try YUpdateWalker.clients(in: step2) == [1_879_043_578])
        #expect(try YUpdateWalker.rewrite(step2) { $0 } == step2)
        let real = try YUpdateWalker.rewrite(step2) { $0 == 1_879_043_578 ? 8_981_624_602_592_586 : $0 }
        // = the server's own state: the bytes name the real client again.
        #expect(real == Self.hex("0101ca8ac6ffd697fa0f00040107636f6e74656e740e2320436f6d65636520617175690a00"))
    }

    @Test func lineageReadsOldAliasedAcks() {
        let server = StateVector([8_981_624_602_592_586: 14, 77: 3])
        let oldAck = StateVector([1_879_043_578: 14, 77: 3])
        #expect(ReplicaLineage.sameLineage(serverSV: server, acknowledged: oldAck))
        #expect(!ReplicaLineage.sameLineage(serverSV: server, acknowledged: StateVector([1_879_043_578: 15])))
        #expect(!ReplicaLineage.sameLineage(serverSV: server, acknowledged: StateVector([5: 1])))
    }
}

#if canImport(YSwift)
extension YrsSerial {
    @Suite("Client IDs on yrs 0.18 (§15)")
    struct ClientIDReplicaTests {
        static let serverState = ClientIDMapTests.hex("0101ca8ac6ffd697fa0f00040107636f6e74656e740e2320436f6d65636520617175690a00")
        static let serverSV = ClientIDMapTests.hex("01ca8ac6ffd697fa0f0e")
        static let real: UInt64 = 8_981_624_602_592_586
        static let alias: UInt64 = 1_879_043_578

        /// The incident: join, then answer the server's SyncStep1 again
        /// (reconnect / reopen). The answer must carry nothing.
        @Test func reconnectSendsNothingBack() throws {
            let mac = LumiCRDT()
            _ = try mac.encodeDiff(againstStateVector: Self.serverSV) // join #1 (empty doc)
            try mac.applyRemote(update: Self.serverState)
            #expect(mac.text == "# Comece aqui\n")
            let step2 = try mac.encodeDiff(againstStateVector: Self.serverSV) // join #2
            #expect(try YUpdateWalker.clients(in: step2).isEmpty, "re-sent the text: \(step2 as NSData)")
            // Our SyncStep1 names the server's real client.
            let sv = try StateVector(decoding: mac.stateVector())
            #expect(sv.clocks[Self.real] == 14)
            #expect(sv.clocks[Self.alias] == nil)
        }

        /// Local edits and undo reference the server's items by their
        /// real IDs, so the server integrates them.
        @Test func localEditsReferenceRealIDs() throws {
            let mac = LumiCRDT()
            _ = try mac.encodeDiff(againstStateVector: Self.serverSV)
            try mac.applyRemote(update: Self.serverState)
            let edit = mac.applyLocal(Replica.ins(2, "X"))
            let ids = try YUpdateWalker.clients(in: edit.update)
            #expect(ids.contains(Self.real))
            #expect(!ids.contains(Self.alias))
            // A replica rebuilt from the sent updates (offline restore)
            // converges on the same text.
            let restored = LumiCRDT()
            try restored.applyRemote(update: Self.serverState)
            try restored.applyRemote(update: edit.update)
            #expect(restored.text == mac.text)
            mac.breakUndoGroup()
            let undo = try #require(mac.undo())
            #expect(!(try YUpdateWalker.clients(in: undo.update)).contains(Self.alias))
            // Full state for an empty peer vector also uses real IDs.
            let full = try mac.encodeDiff(againstStateVector: Data())
            #expect(!(try YUpdateWalker.clients(in: full)).contains(Self.alias))
        }
    }
}
#endif
