import Testing
import Foundation
@testable import LumiKit

#if canImport(YSwift)

/// Relative positions are read from the encoded state, never by
/// mutating a YDoc (crash 2026-12-03: deleting one UTF-16 unit of a
/// surrogate pair in the scratch probe made yrs 0.18 panic on commit,
/// and the panic aborted the app while typing beside an emoji).
extension YrsSerial {
    @Suite("Relative positions — read-only item index")
    struct ItemIndexTests {
        static func fixture() throws -> [String: Any] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/relative-positions.yjs.json")
            return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        }

        static func data(hex: String) -> Data {
            var d = Data()
            var it = hex.makeIterator()
            while let a = it.next(), let b = it.next() { d.append(UInt8(String([a, b]), radix: 16)!) }
            return d
        }

        static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

        @Test("a caret inside or beside a surrogate pair names an item and never aborts (the crash)")
        func surrogatePair() throws {
            let c = LumiCRDT()
            _ = try #require(c.initialiseFromFile("a\u{1F600}b"))
            let rel = c.relativePositions(at: [0, 1, 2, 3, 4, 9, -1])
            #expect(rel[0...3].allSatisfy { $0?.item != nil })
            #expect(Set(rel[0...3].map { $0!.item!.clock }) == [0, 1, 2, 3])
            #expect(rel[4]?.item == nil && rel[4]?.tname == "content")
            #expect(rel[5] == rel[4])
            #expect(rel[6] == nil)
            #expect(c.resolve(rel[0...4].map { $0! }) == [0, 1, 2, 3, 4])
            #expect(c.text == "a\u{1F600}b")
        }

        @Test("empty doc: every index is the end of the root type")
        func empty() {
            let c = LumiCRDT()
            let rel = c.relativePositions(at: [0, 3])
            #expect(rel.allSatisfy { $0 == YRelativePosition(item: nil, tname: "content", assoc: 0) })
        }

        @Test("binary encoding matches lib0 (signed assoc)")
        func binary() {
            #expect(Self.hex(YRelativePosition(item: YItemID(client: 7, clock: 300), tname: "content").encoded()!) == "0007ac0200")
            #expect(Self.hex(YRelativePosition(item: nil, tname: "content", assoc: -1).encoded()!) == "0107636f6e74656e7441")
            #expect(Self.hex(YRelativePosition(item: nil, tname: "content", assoc: 100).encoded()!) == "0107636f6e74656e74a401")
        }

        @Test("byte-for-byte with Yjs createRelativePositionFromTypeIndex (Fixtures/relative-positions.yjs.json)")
        func crossCheckYjs() throws {
            let docs = try #require(Self.fixture()["docs"] as? [[String: Any]])
            #expect(docs.count >= 14)
            #expect(docs.filter { $0["sequence"] != nil }.count == 3)
            for doc in docs {
                let name = doc["name"] as? String ?? "?"
                let c = LumiCRDT()
                if let sequence = doc["sequence"] as? [String] {
                    // Regression replays: the updates in the order one
                    // replica received them (pending structs / deletes).
                    for u in sequence { try c.applyRemote(update: Self.data(hex: u)) }
                } else {
                    try c.applyRemote(update: Self.data(hex: try #require(doc["update"] as? String)))
                }
                let text = try #require(doc["text"] as? String)
                #expect(Array(c.text.utf16) == Array(text.utf16), "\(name) text")
                let positions = try #require(doc["positions"] as? [[String: Any]])
                let got = c.relativePositions(at: positions.map { $0["index"] as! Int })
                for (p, g) in zip(positions, got) {
                    let want = try #require(YRelativePosition(json: p["json"]), "\(name) json")
                    #expect(g == want, "\(name) @\(p["index"]!)")
                    #expect(g.flatMap { $0.encoded() }.map(Self.hex) == p["bin"] as? String, "\(name) bin @\(p["index"]!)")
                    // Resolving our own position gives the index back.
                    if let g, let i = p["index"] as? Int {
                        #expect(c.resolve([g]) == [min(i, text.utf16.count)], "\(name) resolve @\(i)")
                    }
                }
                for r in doc["resolves"] as? [[String: Any]] ?? [] {
                    let pos = try #require(YRelativePosition(json: r["json"]))
                    #expect(c.resolve([pos]) == [r["expect"] as? Int], "\(name) stale \(r["json"]!)")
                }
            }
        }

        /// Deterministic PRNG (SplitMix64).
        struct RNG: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }

        /// The op sequence follows the seed; the yrs client IDs are random
        /// per doc, so a failing run is replayed from the bytes it dumps
        /// (`LUMI_FUZZ_DUMP=<file>`: the failing replica's state), not
        /// from the seed alone. Loop: `LUMI_FUZZ_SEED=<n> swift test
        /// --filter ItemIndexTests/fuzz` for n in 1...200.
        @Test("fuzz: 2400 rounds of concurrent edits, syncs, restores and positions never abort and round-trip")
        func fuzz() throws {
            let env = ProcessInfo.processInfo.environment
            // LUMI_FUZZ_SEEDS=a-b loops seeds a...b in one process.
            if let range = env["LUMI_FUZZ_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }), range.count == 2 {
                for seed in range[0]...range[1] { try fuzz(seed: seed) }
                return
            }
            let seed = env["LUMI_FUZZ_SEED"].flatMap { UInt64($0) } ?? UInt64.random(in: 0..<1_000_000)
            try fuzz(seed: seed)
        }

        func fuzz(seed: UInt64) throws {
            let env = ProcessInfo.processInfo.environment
            print("item index fuzz seed: \(seed) (LUMI_FUZZ_SEED=\(seed) to replay the op sequence)")
            var rng = RNG(state: seed)
            let pieces = ["a", "olá ", "\u{1F600}", "e\u{301}", "\n", "x\u{1F469}\u{200D}\u{1F4BB}y", "ção", " ", "##"]
            var replicas = [LumiCRDT(), LumiCRDT(), LumiCRDT()]
            var inbox: [[Data]] = [[], [], []]
            var rounds = 0
            for round in 0..<2400 {
                // A fresh trio every 400 rounds keeps the debug-build
                // rebuilds short (each round changes the state).
                if round % 400 == 0, round > 0 {
                    replicas = [LumiCRDT(), LumiCRDT(), LumiCRDT()]
                    inbox = [[], [], []]
                }
                let k = Int.random(in: 0..<replicas.count, using: &rng)
                let r = replicas[k]
                let text = r.text as NSString
                // Local edit on composed-character boundaries (as the editor does).
                if text.length > 0, Bool.random(using: &rng) {
                    let at = text.rangeOfComposedCharacterSequence(at: Int.random(in: 0..<text.length, using: &rng))
                    let upto = text.rangeOfComposedCharacterSequence(at: min(text.length - 1, at.location + Int.random(in: 0..<4, using: &rng)))
                    let len = NSMaxRange(upto) - at.location
                    let res = r.applyLocal([TextEdit(location: at.location, length: len, replacement: "")])
                    for j in replicas.indices where j != k { inbox[j].append(res.update) }
                } else {
                    var at = Int.random(in: 0...text.length, using: &rng)
                    if at < text.length { at = text.rangeOfComposedCharacterSequence(at: at).location }
                    let res = r.applyLocal([TextEdit(location: at, length: 0, replacement: pieces.randomElement(using: &rng)!)])
                    for j in replicas.indices where j != k { inbox[j].append(res.update) }
                }
                // Deliver some pending updates, in order or shuffled.
                let j = Int.random(in: 0..<replicas.count, using: &rng)
                if Bool.random(using: &rng) {
                    var batch = inbox[j]
                    inbox[j] = []
                    if Bool.random(using: &rng) { batch.shuffle(using: &rng) }
                    for u in batch { _ = try replicas[j].applyRemote(update: u) }
                }
                // Now and then a replica is restored from its own state.
                if round % 97 == 0 {
                    let restored = LumiCRDT()
                    try restored.applyRemote(update: replicas[j].encodeStateAsUpdate())
                    replicas[j] = restored
                }
                // Positions: every unit boundary, the end, past it, negatives.
                let me = replicas[Int.random(in: 0..<replicas.count, using: &rng)]
                let n = me.length
                var idx = [0, n, n + 3, -1]
                for _ in 0..<6 { idx.append(Int.random(in: 0...max(0, n), using: &rng)) }
                let rel = me.relativePositions(at: idx)
                for (i, p) in zip(idx, rel) {
                    if i < 0 { #expect(p == nil); continue }
                    if p == nil, let dump = env["LUMI_FUZZ_DUMP"] {
                        let line = "seed=\(seed) round=\(round) index=\(i) n=\(n) state=\(Self.hex(me.encodeStateAsUpdate()))\n"
                        if let h = FileHandle(forWritingAtPath: dump) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
                        else { FileManager.default.createFile(atPath: dump, contents: Data(line.utf8)) }
                    }
                    let p = try #require(p, "seed \(seed) round \(round) index \(i) of \(n)")
                    #expect(me.resolve([p]) == [min(i, n)], "round \(round) index \(i)")
                }
                rounds += 1
            }
            // Converge and check every index on every replica.
            // (A restored replica dropped its pending structs: exchange
            // full states, as a reconnect's SyncStep2 does.)
            for _ in 0..<2 {
                for a in replicas { for b in replicas where a !== b { _ = try b.applyRemote(update: a.encodeStateAsUpdate()) } }
            }
            let started = Date()
            _ = replicas[0].relativePositions(at: [0])
            print("item index: \(replicas[0].length) units, \(replicas[0].encodeStateAsUpdate().count) bytes, rebuilt in \(Date().timeIntervalSince(started) * 1000) ms")
            let text = replicas[0].text
            #expect(replicas.allSatisfy { $0.text == text })
            let all = Array(0...replicas[0].length)
            let rel = replicas[0].relativePositions(at: all).map { $0! }
            for r in replicas { #expect(r.resolve(rel) == all) }
            #expect(rounds == 2400)
        }
    }
}

#endif
