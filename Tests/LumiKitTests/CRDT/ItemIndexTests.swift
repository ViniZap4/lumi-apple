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
        /// per doc, so a failing run is replayed from the bytes it dumps,
        /// not from the seed alone: `LUMI_FUZZ_DUMP=<file>` appends one
        /// JSON line per failure with every update the failing replica
        /// applied, in delivery order, each tagged with its creation
        /// order (`seq`). Paste it into `Fixtures/fuzz-replays.json`
        /// and `replays()` keeps it as a deterministic regression.
        /// Loop seeds: `LUMI_FUZZ_SEEDS=a-b swift test --filter
        /// ItemIndexTests/fuzz`.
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

        /// One update a replica applied: its bytes and when it was made.
        struct Logged {
            var seq: Int
            var update: Data
        }

        func fuzz(seed: UInt64) throws {
            let env = ProcessInfo.processInfo.environment
            print("item index fuzz seed: \(seed) (LUMI_FUZZ_SEED=\(seed) to replay the op sequence)")
            var rng = RNG(state: seed)
            let pieces = ["a", "olá ", "\u{1F600}", "e\u{301}", "\n", "x\u{1F469}\u{200D}\u{1F4BB}y", "ção", " ", "##"]
            var replicas = [LumiCRDT(), LumiCRDT(), LumiCRDT()]
            var inbox: [[Logged]] = [[], [], []]
            // What each replica applied, in order (its replay).
            var logs: [[Logged]] = [[], [], []]
            var seq = 0
            var rounds = 0
            for round in 0..<2400 {
                // A fresh trio every 400 rounds keeps the debug-build
                // rebuilds short (each round changes the state).
                if round % 400 == 0, round > 0 {
                    replicas = [LumiCRDT(), LumiCRDT(), LumiCRDT()]
                    inbox = [[], [], []]
                    logs = [[], [], []]
                }
                let k = Int.random(in: 0..<replicas.count, using: &rng)
                let r = replicas[k]
                let text = r.text as NSString
                // Local edit on composed-character boundaries (as the editor does).
                let res: LocalEditResult
                if text.length > 0, Bool.random(using: &rng) {
                    let at = text.rangeOfComposedCharacterSequence(at: Int.random(in: 0..<text.length, using: &rng))
                    let upto = text.rangeOfComposedCharacterSequence(at: min(text.length - 1, at.location + Int.random(in: 0..<4, using: &rng)))
                    let len = NSMaxRange(upto) - at.location
                    res = r.applyLocal([TextEdit(location: at.location, length: len, replacement: "")])
                } else {
                    var at = Int.random(in: 0...text.length, using: &rng)
                    if at < text.length { at = text.rangeOfComposedCharacterSequence(at: at).location }
                    res = r.applyLocal([TextEdit(location: at, length: 0, replacement: pieces.randomElement(using: &rng)!)])
                }
                seq += 1
                logs[k].append(Logged(seq: seq, update: res.update))
                for j in replicas.indices where j != k { inbox[j].append(Logged(seq: seq, update: res.update)) }
                // Deliver some pending updates, in order or shuffled.
                let j = Int.random(in: 0..<replicas.count, using: &rng)
                if Bool.random(using: &rng) {
                    var batch = inbox[j]
                    inbox[j] = []
                    if Bool.random(using: &rng) { batch.shuffle(using: &rng) }
                    for u in batch {
                        logs[j].append(u)
                        _ = try replicas[j].applyRemote(update: u.update)
                    }
                }
                // Now and then a replica is restored from its own state.
                if round % 97 == 0 {
                    let restored = LumiCRDT()
                    let state = replicas[j].encodeStateAsUpdate()
                    try restored.applyRemote(update: state)
                    replicas[j] = restored
                    logs[j] = [Logged(seq: seq, update: state)]
                }
                // Positions: every unit boundary, the end, past it, negatives.
                let m = Int.random(in: 0..<replicas.count, using: &rng)
                let me = replicas[m]
                let n = me.length
                var idx = [0, n, n + 3, -1]
                for _ in 0..<6 { idx.append(Int.random(in: 0...max(0, n), using: &rng)) }
                let rel = me.relativePositions(at: idx)
                // One resolve per round (one state encode, not one per index).
                let resolved = me.resolve(zip(idx, rel).filter { $0.0 >= 0 }.compactMap { $0.1 })
                var next = resolved.makeIterator()
                for (i, p) in zip(idx, rel) {
                    if i < 0 { #expect(p == nil); continue }
                    if p == nil, let dump = env["LUMI_FUZZ_DUMP"] {
                        Self.dump(to: dump, name: "seed \(seed) round \(round) index \(i) of \(n)", log: logs[m])
                    }
                    _ = try #require(p, "seed \(seed) round \(round) index \(i) of \(n)")
                    #expect(next.next() == min(i, n), "round \(round) index \(i)")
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

        /// Append one replay (a `Fixtures/fuzz-replays.json` entry) to `path`.
        static func dump(to path: String, name: String, log: [Logged]) {
            let entry: [String: Any] = ["name": name,
                                        "sequence": log.map { ["seq": $0.seq, "update": hex($0.update)] }]
            guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
            line.append(0x0A)
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(line); h.closeFile() }
            else { FileManager.default.createFile(atPath: path, contents: line) }
        }

        /// Fuzz failures kept as byte replays (client IDs included, so they
        /// are deterministic). Each replica applies the updates in the order
        /// the failing replica received them (out of order, shuffled,
        /// restores) and a second one in creation order: both must agree,
        /// and every index must name an item and resolve back to itself.
        /// The first entry is the fuzz failure of yrs 0.18's pending-delete
        /// bug (§15.2): replayed without `RemoteUpdateGate`, the replica
        /// deletes the wrong clocks and its state no longer decodes.
        @Test("fuzz replays (Fixtures/fuzz-replays.json): delivery order converges with creation order, every index round-trips")
        func replays() throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/fuzz-replays.json")
            let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let replays = try #require(root["replays"] as? [[String: Any]])
            #expect(!replays.isEmpty)
            for replay in replays {
                let name = replay["name"] as? String ?? "?"
                let log = try #require(replay["sequence"] as? [[String: Any]]).map {
                    Logged(seq: $0["seq"] as! Int, update: Self.data(hex: $0["update"] as! String))
                }
                let delivered = LumiCRDT()
                for u in log { _ = try delivered.applyRemote(update: u.update) }
                let ordered = LumiCRDT()
                for u in log.enumerated().sorted(by: { ($0.element.seq, $0.offset) < ($1.element.seq, $1.offset) }) {
                    _ = try ordered.applyRemote(update: u.element.update)
                }
                #expect(delivered.text == ordered.text, "\(name): delivery order diverged")
                let all = Array(0...delivered.length)
                let rel = delivered.relativePositions(at: all)
                #expect(rel.allSatisfy { $0 != nil }, "\(name): an index names no item")
                #expect(delivered.resolve(rel.compactMap { $0 }) == all, "\(name): positions round-trip")
                #expect(ordered.resolve(rel.compactMap { $0 }) == all, "\(name): positions resolve on the peer")
            }
        }
    }
}

#endif
