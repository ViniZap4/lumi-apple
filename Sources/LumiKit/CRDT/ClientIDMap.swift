import Foundation

/// Client-ID translation for yswift 0.2.1 (CRDT-CLIENT-PROTOCOL §15).
///
/// yswift 0.2.1 embeds yrs 0.18.2, which decodes every client ID of an
/// update as a u32 varint with a wrapping shift. Servers (yrs >= 0.19)
/// authored items under 53-bit IDs until the 32-bit rule, so this
/// replica stores those items under `alias32(id)`. Without translation
/// the replica's SyncStep2 against the server's (correctly decoded)
/// state vector carried the whole text again under the aliases, and the
/// server duplicated the note (incident 2026-12-02).
///
/// The map is learnt from what the server sends (updates and state
/// vectors, read here with a 64-bit decoder) and applied at the replica
/// boundary: every update and state vector leaving `LumiCRDT` names the
/// server's real IDs, and a peer state vector entering `encodeDiff` is
/// aliased the way yrs 0.18 stores it. Incoming updates need nothing:
/// yrs 0.18 aliases them itself, deterministically.
struct ClientIDMap {
    /// alias32(id) → id, for every id > UInt32.max seen from the server.
    private(set) var realByAlias: [UInt64: UInt64] = [:]

    var isEmpty: Bool { realByAlias.isEmpty }

    /// The ID yrs 0.18 decodes for `id`: each 7-bit group OR-ed in at
    /// shift (7·i) mod 32. Identity for ids that fit in 32 bits.
    static func alias32(_ id: UInt64) -> UInt64 {
        var out: UInt32 = 0
        var rest = id
        var shift: UInt32 = 0
        repeat {
            out |= UInt32(rest & 0x7f) << (shift % 32)
            rest >>= 7
            shift += 7
        } while rest != 0
        return UInt64(out)
    }

    mutating func learn(_ ids: some Sequence<UInt64>) {
        for id in ids where id > UInt64(UInt32.max) {
            realByAlias[Self.alias32(id)] = id
        }
    }

    /// Learn the large IDs of a lib0-v1 update. Undecodable input teaches
    /// nothing (yrs rejects it on its own).
    mutating func learn(update: Data) {
        guard let ids = try? YUpdateWalker.clients(in: update) else { return }
        learn(ids)
    }

    /// The real ID of one client as this replica stores it (alias → real).
    func real(_ client: UInt64) -> UInt64 { realByAlias[client] ?? client }

    /// Outgoing update: alias → real server ID.
    func outgoing(update: Data) throws -> Data {
        guard !isEmpty, !update.isEmpty else { return update }
        return try YUpdateWalker.rewrite(update) { realByAlias[$0] ?? $0 }
    }

    /// Outgoing state vector: alias → real server ID.
    func outgoing(stateVector data: Data) throws -> Data {
        guard !isEmpty else { return data }
        let sv = try StateVector(decoding: data)
        var clocks: [UInt64: UInt64] = [:]
        for (client, clock) in sv.clocks {
            let real = realByAlias[client] ?? client
            clocks[real] = max(clocks[real] ?? 0, clock)
        }
        return StateVector(clocks).encoded()
    }

    /// A peer's state vector as yrs 0.18 must see it: real → alias.
    static func incoming(stateVector sv: StateVector) -> Data {
        var clocks: [UInt64: UInt64] = [:]
        for (client, clock) in sv.clocks {
            let alias = alias32(client)
            clocks[alias] = max(clocks[alias] ?? 0, clock)
        }
        return StateVector(clocks).encoded()
    }
}

/// Walks a lib0-v1 update exactly as yrs decodes it (update.rs
/// `Update::decode`, block.rs `ItemContent::decode`) to find, and
/// optionally rewrite, every client ID: struct groups, origins, right
/// origins, parent items and delete-set clients. Everything else is
/// copied byte for byte.
enum YUpdateWalker {
    enum WalkError: Error { case malformed }

    static func clients(in update: Data) throws -> [UInt64] {
        var out: [UInt64] = []
        var w = Walker(bytes: [UInt8](update))
        try w.update { out.append($0); return $0 }
        return out
    }

    static func rewrite(_ update: Data, _ map: (UInt64) -> UInt64) throws -> Data {
        var w = Walker(bytes: [UInt8](update))
        try w.update(map)
        w.flush()
        return Data(w.out)
    }

    private struct Walker {
        let bytes: [UInt8]
        var i = 0
        var out: [UInt8] = []
        var copied = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
            out.reserveCapacity(bytes.count + 16)
        }

        mutating func u8() throws -> UInt8 {
            guard i < bytes.count else { throw WalkError.malformed }
            defer { i += 1 }
            return bytes[i]
        }

        mutating func varUint() throws -> UInt64 {
            var v: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                let b = try u8()
                guard shift < 64 else { throw WalkError.malformed }
                v |= UInt64(b & 0x7f) << shift
                if b & 0x80 == 0 { return v }
                shift += 7
            }
        }

        mutating func skipVarInt() throws { _ = try varUint() }

        mutating func skip(_ n: UInt64) throws {
            guard n <= UInt64(bytes.count - i) else { throw WalkError.malformed }
            i += Int(n)
        }

        mutating func buf() throws { try skip(try varUint()) }

        /// A client-ID varint: read it, and replace it in `out` when the
        /// map changes it.
        mutating func client(_ map: (UInt64) -> UInt64) throws {
            let start = i
            let id = try varUint()
            let mapped = map(id)
            guard mapped != id else { return }
            out.append(contentsOf: bytes[copied..<start])
            var v = mapped
            while v >= 0x80 {
                out.append(UInt8(v & 0x7f) | 0x80)
                v >>= 7
            }
            out.append(UInt8(v))
            copied = i
        }

        mutating func flush() {
            out.append(contentsOf: bytes[copied..<bytes.count])
            copied = bytes.count
        }

        mutating func id(_ map: (UInt64) -> UInt64) throws {
            try client(map)
            _ = try varUint() // clock
        }

        mutating func any(_ depth: Int) throws {
            guard depth <= 64 else { throw WalkError.malformed }
            let tag = try u8()
            switch tag {
            case 127, 126, 121, 120: return
            case 125: try skipVarInt()
            case 124: try skip(4)
            case 123, 122: try skip(8)
            case 119: try buf()
            case 118:
                for _ in 0..<(try count()) { try buf(); try any(depth + 1) }
            case 117:
                for _ in 0..<(try count()) { try any(depth + 1) }
            case 116: try buf()
            default: throw WalkError.malformed
            }
        }

        mutating func count() throws -> UInt64 {
            let n = try varUint()
            guard n <= UInt64(bytes.count - i) + 1 else { throw WalkError.malformed }
            return n
        }

        mutating func block(_ map: (UInt64) -> UInt64) throws {
            let info = try u8()
            if info == 0 || info == 10 { // GC, Skip: length only
                _ = try varUint()
                return
            }
            if info & 0x80 != 0 { try id(map) }
            if info & 0x40 != 0 { try id(map) }
            if info & 0xC0 == 0 {
                if try varUint() == 1 { try buf() } else { try id(map) }
                if info & 0x20 != 0 { try buf() }
            }
            switch info & 0x0f {
            case 1: _ = try varUint() // deleted
            case 2: // JSON: yrs reads len+1 strings
                let n = try count()
                for _ in 0...n { try buf() }
            case 3, 4, 5: try buf() // binary, string, embed
            case 6: try buf(); try buf() // format
            case 7: // type
                let ref = try u8()
                if ref == 3 || ref == 5 { try buf() } // xml element / hook name
            case 8:
                for _ in 0..<(try count()) { try any(0) }
            default: throw WalkError.malformed // subdocs, move: never produced by lumi
            }
        }

        mutating func update(_ map: (UInt64) -> UInt64) throws {
            for _ in 0..<(try count()) {
                let blocks = try count()
                try client(map)
                _ = try varUint() // starting clock
                for _ in 0..<blocks { try block(map) }
            }
            for _ in 0..<(try count()) { // delete set
                try client(map)
                for _ in 0..<(try count()) { _ = try varUint(); _ = try varUint() }
            }
        }
    }
}
