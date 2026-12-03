import Foundation

/// Admits remote updates into a yrs 0.18 replica only in shapes yrs
/// 0.18 integrates correctly (CRDT-CLIENT-PROTOCOL §15.2, §15.3).
///
/// yrs 0.18.2 (inside yswift 0.2.1) has two pending-state bugs:
/// - `TransactionMut::apply_delete` stores the not-yet-applicable tail
///   of a delete range `[clock, end)` that straddles the local state as
///   `(clock, end - state)` instead of `(state, end - state)`: once the
///   items arrive it deletes the wrong clocks. The replica diverges, and
///   when the shifted range ends inside a surrogate pair yrs splits the
///   pair at a byte offset past it (`split_str`), leaving a block whose
///   length no longer matches its content — the state then encodes an
///   empty string and later edits can panic in `TransactionMut::commit`.
/// - `apply_update` drops the stashed pending structs whenever a later
///   update integrates completely.
///
/// So yrs never holds anything pending here: the gate keeps the pending
/// structs and delete ranges itself and hands yrs, per round, only the
/// structs whose dependencies are integrated (a per-client chain from
/// the local state) plus the delete ranges below the state those structs
/// reach. Everything else waits in the gate, like Yjs' pending stores.
///
/// Every batch is also checked for cuts inside a UTF-16 surrogate pair
/// (§15.3): yrs 0.18 cannot split one; `LumiCRDT` repairs the replica
/// the way Yjs does (both halves become U+FFFD) before applying.
struct RemoteUpdateGate {
    /// One decoded struct, client IDs as yrs 0.18 stores them (alias32).
    struct Piece {
        var client: UInt64
        var clock: UInt64
        var length: UInt64
        var origin: YItemID?
        var rightOrigin: YItemID?
        var units: [UInt16]?
        var skip: Bool
        var bytes: [UInt8]
        var end: UInt64 { clock + length }
    }

    enum Rejection: Error {
        /// Content this reader does not model (another root, nested
        /// types, embeds): handed to yrs as is (legacy path).
        case unsupported
        /// Not a valid update (or a corrupt one, e.g. an empty string
        /// struct): never handed to yrs.
        case malformed
    }

    /// A round's input for yrs: one lib0-v1 update.
    struct Batch {
        var update: Data
        /// Struct chains per client: `(client, first index, count)`.
        var chains: [(client: UInt64, from: Int, count: Int)]
        var deletes: [UInt64: [Range<UInt64>]]
        /// Boundaries yrs will split at: between `clock - 1` and `clock`.
        var cuts: [YItemID]
        /// UTF-16 units of the batch's string structs.
        var units: [UInt64: [(clock: UInt64, units: [UInt16])]]
    }

    private(set) var pool: [UInt64: [Piece]] = [:]
    private(set) var deletes: [UInt64: [Range<UInt64>]] = [:]

    var isEmpty: Bool { pool.isEmpty && deletes.isEmpty }

    /// Decode `update` into the pool. Throws `Rejection`; the pool is
    /// unchanged on a throw.
    mutating func admit(_ update: Data) throws {
        let bytes = [UInt8](update)
        var reader = YTextItemIndex.Reader(bytes: bytes)
        let decoded: YTextItemIndex.Decoded
        do {
            decoded = try reader.decode(rootName: LumiCRDTRoot.name)
        } catch YTextItemIndex.Unsupported.unsupported {
            throw Rejection.unsupported
        } catch {
            throw Rejection.malformed
        }
        guard reader.i == bytes.count else { throw Rejection.malformed }
        var pool = self.pool
        for (raw, items) in decoded.groups {
            let client = ClientIDMap.alias32(raw)
            var list = pool[client] ?? []
            for it in items {
                var units: [UInt16]?
                if case let .string(u) = it.content { units = u }
                list.append(Piece(
                    client: client, clock: it.clock, length: it.length,
                    origin: it.origin.map { YItemID(client: ClientIDMap.alias32($0.client), clock: $0.clock) },
                    rightOrigin: it.rightOrigin.map { YItemID(client: ClientIDMap.alias32($0.client), clock: $0.clock) },
                    units: units, skip: it.skip, bytes: Array(bytes[it.bytes])))
            }
            list.sort { $0.clock < $1.clock || ($0.clock == $1.clock && $0.length > $1.length) }
            pool[client] = list
        }
        var deletes = self.deletes
        for d in decoded.deletes {
            Self.insert(d.clock..<(d.clock + d.length), into: &deletes[ClientIDMap.alias32(d.client), default: []])
        }
        self.pool = pool
        self.deletes = deletes
    }

    static func insert(_ r: Range<UInt64>, into list: inout [Range<UInt64>]) {
        guard !r.isEmpty else { return }
        var lo = r.lowerBound, hi = r.upperBound
        var out: [Range<UInt64>] = []
        for x in list {
            if x.upperBound < lo || x.lowerBound > hi { out.append(x) } else {
                lo = min(lo, x.lowerBound)
                hi = max(hi, x.upperBound)
            }
        }
        out.append(lo..<hi)
        out.sort { $0.lowerBound < $1.lowerBound }
        list = out
    }

    /// The next batch yrs can integrate completely from state vector
    /// `sv` (aliased IDs), or nil when nothing is ready. Does not mutate
    /// the gate (`commit` does, once yrs applied it).
    func nextBatch(stateVector sv: [UInt64: UInt64]) -> Batch? {
        var state = sv
        var chains: [UInt64: (from: Int, count: Int)] = [:]
        func ready(_ dep: YItemID?, _ own: UInt64) -> Bool {
            guard let dep else { return true }
            if dep.client == own { return true } // own lower clocks: contiguity
            return dep.clock < (state[dep.client] ?? 0)
        }
        // Fixpoint: extend each client's chain while its next struct has
        // its dependencies integrated (yrs resolves the order inside one
        // update, Yjs `integrateStructs`).
        var progress = true
        while progress {
            progress = false
            for (client, list) in pool {
                let p = state[client] ?? 0
                var k: Int
                if let c = chains[client] {
                    // Continue exactly at the chain end (clocks in a group
                    // are implicit).
                    k = c.from + c.count
                    guard k < list.count, list[k].clock == p else { continue }
                } else {
                    // First struct: any one covering the state (yrs skips
                    // the part it has, Yjs `offset`).
                    guard let f = list.indices.filter({ list[$0].clock <= p && list[$0].end > p })
                        .max(by: { list[$0].end < list[$1].end }) else { continue }
                    k = f
                }
                let s = list[k]
                guard !s.skip, ready(s.origin, client), ready(s.rightOrigin, client) else { continue }
                if let c = chains[client] { chains[client] = (c.from, c.count + 1) } else { chains[client] = (k, 1) }
                state[client] = s.end
                progress = true
            }
        }
        // Delete ranges below the state the batch reaches.
        var applicable: [UInt64: [Range<UInt64>]] = [:]
        for (client, ranges) in deletes {
            let limit = state[client] ?? 0
            for r in ranges where r.lowerBound < limit {
                applicable[client, default: []].append(r.lowerBound..<min(r.upperBound, limit))
            }
        }
        guard !chains.isEmpty || !applicable.isEmpty else { return nil }
        var w = Writer()
        var cuts: [YItemID] = []
        var units: [UInt64: [(clock: UInt64, units: [UInt16])]] = [:]
        let order = chains.keys.sorted(by: >)
        w.varUint(UInt64(order.count))
        for client in order {
            let c = chains[client]!
            let list = pool[client]!
            w.varUint(UInt64(c.count))
            w.varUint(client)
            w.varUint(list[c.from].clock)
            let have = sv[client] ?? 0
            for s in list[c.from..<(c.from + c.count)] {
                w.bytes.append(contentsOf: s.bytes)
                if let u = s.units { units[client, default: []].append((s.clock, u)) }
                if s.clock < have {
                    // yrs splits the struct at the state (offset).
                    cuts.append(YItemID(client: client, clock: have))
                } else {
                    if let o = s.origin { cuts.append(YItemID(client: o.client, clock: o.clock + 1)) }
                    if let r = s.rightOrigin { cuts.append(r) }
                }
            }
        }
        let dsClients = applicable.keys.sorted(by: >)
        w.varUint(UInt64(dsClients.count))
        for client in dsClients {
            let ranges = applicable[client]!
            w.varUint(client)
            w.varUint(UInt64(ranges.count))
            for r in ranges {
                w.varUint(r.lowerBound)
                w.varUint(r.upperBound - r.lowerBound)
                cuts.append(YItemID(client: client, clock: r.lowerBound))
                cuts.append(YItemID(client: client, clock: r.upperBound))
            }
        }
        return Batch(update: Data(w.bytes), chains: chains.map { ($0.key, $0.value.from, $0.value.count) },
                     deletes: applicable, cuts: cuts, units: units)
    }

    /// yrs applied `batch` from state `sv`: drop what it integrated.
    mutating func commit(_ batch: Batch, newStateVector sv: [UInt64: UInt64]) {
        for (client, ranges) in batch.deletes {
            var list = deletes[client] ?? []
            for r in ranges {
                list = list.flatMap { x -> [Range<UInt64>] in
                    guard x.overlaps(r) else { return [x] }
                    var out: [Range<UInt64>] = []
                    if x.lowerBound < r.lowerBound { out.append(x.lowerBound..<r.lowerBound) }
                    if x.upperBound > r.upperBound { out.append(r.upperBound..<x.upperBound) }
                    return out
                }
            }
            deletes[client] = list.isEmpty ? nil : list
        }
        prune(stateVector: sv)
    }

    /// Split the pool's string structs at `cuts` (each inside one of
    /// their pairs), Yjs-style. False when a cut is not inside a pooled
    /// string struct; the pool is then unchanged.
    mutating func splitPairs(at cuts: [YItemID]) -> Bool {
        var pool = self.pool
        for cut in Set(cuts) {
            guard var list = pool[cut.client] else { return false }
            var found = false
            // Every pooled copy holding the cut (a re-sent struct too).
            while let k = list.firstIndex(where: { $0.units != nil && $0.clock < cut.clock && cut.clock < $0.end }) {
                let p = list[k]
                list.replaceSubrange(k...k, with: SurrogateCuts.split(
                    client: p.client, clock: p.clock, origin: p.origin, rightOrigin: p.rightOrigin,
                    units: p.units!, at: [Int(cut.clock - p.clock)]))
                found = true
            }
            guard found else { return false }
            pool[cut.client] = list
        }
        self.pool = pool
        return true
    }

    /// Drop structs the replica already holds.
    mutating func prune(stateVector sv: [UInt64: UInt64]) {
        for (client, list) in pool {
            let have = sv[client] ?? 0
            let rest = list.filter { $0.end > have }
            pool[client] = rest.isEmpty ? nil : rest
        }
    }

    /// Forget everything pending (a fresh replica, or a bound exceeded:
    /// the server's next SyncStep2 resends what is missing, with its
    /// full delete set).
    mutating func reset() {
        pool = [:]
        deletes = [:]
    }

    /// Bytes held in the pool (bounded by the caller).
    var poolBytes: Int { pool.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.bytes.count } } }

    struct Writer {
        var bytes: [UInt8] = []
        mutating func varUint(_ value: UInt64) {
            var v = value
            while v >= 0x80 {
                bytes.append(UInt8(v & 0x7f) | 0x80)
                v >>= 7
            }
            bytes.append(UInt8(v))
        }
        mutating func string(_ units: some Collection<UInt16>) {
            let utf8 = Array(String(decoding: units, as: UTF16.self).utf8)
            varUint(UInt64(utf8.count))
            bytes.append(contentsOf: utf8)
        }
        mutating func id(_ id: YItemID) {
            varUint(id.client)
            varUint(id.clock)
        }
    }
}

/// Root text name, shared by the gate and the replica.
enum LumiCRDTRoot {
    static let name = "content"
}

// MARK: - Surrogate pairs (§15.3)

/// Finds and repairs cuts inside UTF-16 surrogate pairs.
///
/// A Yjs peer may cut inside a pair the replica holds whole: CodeMirror's
/// DOM-change diff keeps a shared high half (😀 → 😁 arrives as "replace
/// the low half"), and Yjs then splits its own item, turning both halves
/// into U+FFFD (`ContentString.splice`, yjs#248). yrs 0.18 cannot split a
/// pair: `split_str` maps the UTF-16 offset past it and the block length
/// stops matching the content (panic on commit → abort across uniffi).
/// The replica is repaired the way Yjs repairs its own: the pair's struct
/// is split at the cut in the encoded state, both halves become U+FFFD,
/// and a fresh doc is loaded from that state. Same IDs, same clocks: the
/// replica converges with Yjs peers.
enum SurrogateCuts {
    static func isHigh(_ u: UInt16) -> Bool { (0xD800...0xDBFF).contains(u) }
    static func isLow(_ u: UInt16) -> Bool { (0xDC00...0xDFFF).contains(u) }

    /// String units of a state, per client (aliased IDs, as yrs 0.18
    /// encodes them).
    struct Units {
        var byClient: [UInt64: [(clock: UInt64, units: [UInt16])]] = [:]

        init(byClient: [UInt64: [(clock: UInt64, units: [UInt16])]]) {
            self.byClient = byClient
        }

        init?(state: Data) {
            var reader = YTextItemIndex.Reader(bytes: [UInt8](state))
            guard let decoded = try? reader.decode(rootName: LumiCRDTRoot.name) else { return nil }
            for (client, items) in decoded.groups {
                for it in items {
                    if case let .string(u) = it.content { byClient[client, default: []].append((it.clock, u)) }
                }
            }
        }

        func unit(_ client: UInt64, _ clock: UInt64) -> UInt16? {
            guard let list = byClient[client] else { return nil }
            for s in list where clock >= s.clock && clock - s.clock < UInt64(s.units.count) {
                return s.units[Int(clock - s.clock)]
            }
            return nil
        }
    }

    /// The cuts of `cuts` that fall between the halves of a pair: the
    /// unit before is a high surrogate and the unit at the cut is a low
    /// one. Units come from `units` (the state first, then the batch).
    static func unsafe(_ cuts: [YItemID], state: Units, batch: Units) -> [YItemID] {
        var seen = Set<YItemID>()
        return cuts.filter { cut in
            guard cut.clock > 0, seen.insert(cut).inserted else { return false }
            let before = state.unit(cut.client, cut.clock - 1) ?? batch.unit(cut.client, cut.clock - 1)
            let at = state.unit(cut.client, cut.clock) ?? batch.unit(cut.client, cut.clock)
            guard let before, let at else { return false }
            return isHigh(before) && isLow(at)
        }
    }

    /// One string struct split at `offsets` (each inside a pair): both
    /// halves of each pair become U+FFFD, every piece after the first has
    /// the previous unit as origin and keeps the right origin (Yjs
    /// `splitItem` + `ContentString.splice`).
    static func split(client: UInt64, clock: UInt64, origin: YItemID?, rightOrigin: YItemID?,
                      units: [UInt16], at offsets: [Int]) -> [RemoteUpdateGate.Piece] {
        var u = units
        let at = offsets.sorted()
        for k in at {
            u[k - 1] = 0xFFFD
            u[k] = 0xFFFD
        }
        var out: [RemoteUpdateGate.Piece] = []
        var start = 0
        for k in at + [u.count] where k > start {
            var w = RemoteUpdateGate.Writer()
            let o = start == 0 ? origin : YItemID(client: client, clock: clock + UInt64(start) - 1)
            w.bytes.append(4 | (o != nil ? 0x80 : 0) | (rightOrigin != nil ? 0x40 : 0))
            if let o { w.id(o) }
            if let rightOrigin { w.id(rightOrigin) }
            if o == nil, rightOrigin == nil {
                w.varUint(1)
                w.string(Array(LumiCRDTRoot.name.utf16))
            }
            let piece = Array(u[start..<k])
            w.string(piece)
            out.append(RemoteUpdateGate.Piece(client: client, clock: clock + UInt64(start), length: UInt64(piece.count),
                                              origin: o, rightOrigin: rightOrigin, units: piece, skip: false,
                                              bytes: w.bytes))
            start = k
        }
        return out
    }

    /// Rewrite a full state so every cut in `cuts` (all inside pairs of
    /// the state's own string structs) is a struct boundary, with both
    /// halves replaced by U+FFFD: Yjs `splitItem` + `ContentString.splice`.
    /// Nil when a cut is not inside one of the state's string structs.
    static func repair(state: Data, cuts: [YItemID]) -> Data? {
        let bytes = [UInt8](state)
        var reader = YTextItemIndex.Reader(bytes: bytes)
        guard let decoded = try? reader.decode(rootName: LumiCRDTRoot.name), reader.i == bytes.count else { return nil }
        var pending = Set(cuts)
        var w = RemoteUpdateGate.Writer()
        // Groups in the state's order (yrs: descending client).
        let clients = decoded.groups.keys.sorted(by: >)
        w.varUint(UInt64(clients.count))
        for client in clients {
            let items = decoded.groups[client]!
            var out: [[UInt8]] = []
            for it in items {
                let here = pending.filter { $0.client == client && $0.clock > it.clock && $0.clock < it.clock + it.length }
                guard case let .string(units) = it.content, !here.isEmpty else {
                    out.append(Array(bytes[it.bytes]))
                    continue
                }
                for piece in SurrogateCuts.split(client: client, clock: it.clock, origin: it.origin,
                                                 rightOrigin: it.rightOrigin, units: units,
                                                 at: here.map { Int($0.clock - it.clock) }) {
                    out.append(piece.bytes)
                }
                pending.subtract(here)
            }
            w.varUint(UInt64(out.count))
            w.varUint(client)
            w.varUint(items.first?.clock ?? 0)
            for o in out { w.bytes.append(contentsOf: o) }
        }
        guard pending.isEmpty else { return nil }
        // The delete set, verbatim: it is everything after the structs.
        w.bytes.append(contentsOf: bytes[structsEnd(bytes)...])
        return Data(w.bytes)
    }

    /// Offset where a lib0-v1 update's delete set starts.
    private static func structsEnd(_ bytes: [UInt8]) -> Int {
        var reader = YTextItemIndex.Reader(bytes: bytes)
        guard let decoded = try? reader.decode(rootName: LumiCRDTRoot.name) else { return bytes.count }
        // The decoder consumed the delete set too; re-read it to find its
        // start: the last struct's end, or right after the group count.
        let last = decoded.groups.values.flatMap { $0 }.map(\.bytes.upperBound).max()
        if let last { return last }
        var r = YTextItemIndex.Reader(bytes: bytes)
        _ = try? r.varUint()
        return r.i
    }
}
