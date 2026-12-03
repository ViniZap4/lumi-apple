import Foundation

/// Read-only map between UTF-16 indexes of the note's root `Y.Text` and
/// the Yjs item IDs `(client, clock)` of its characters, rebuilt from a
/// lib0-v1 full state (`encodeStateAsUpdate`).
///
/// yswift 0.2.1 exposes neither item IDs nor StickyIndex. The previous
/// approach deleted characters in a scratch YDoc to read their IDs from
/// the delete set; deleting one UTF-16 unit of a surrogate pair (a caret
/// beside an emoji) made yrs 0.18 panic in `TransactionMut::commit`
/// (block_store.rs index out of bounds), and a Rust panic across uniffi
/// aborts the app (crash 2026-12-03). This type never touches a YDoc: it
/// decodes the update and replays Yjs' YATA integration
/// (`Item.integrate`) over the decoded structs, applies the delete set
/// and lists the visible runs in document order. Every failure is a nil
/// index, never a trap.
///
/// IDs are in the replica's own (yrs 0.18, aliased) client IDs; callers
/// translate with `ClientIDMap` (§15).
struct YTextItemIndex {
    /// A visible run in document order: `length` UTF-16 units starting
    /// at `index`, named `(client, clock ..< clock + length)`.
    struct Run: Equatable {
        var index: Int
        var client: UInt64
        var clock: UInt64
        var length: Int
    }

    /// Any integrated struct of a client (visible or not), with the
    /// number of visible units before it in the text.
    struct Span {
        var clock: UInt64
        var length: UInt64
        var index: Int
        var visible: Bool
    }

    let runs: [Run]
    let spans: [UInt64: [Span]]
    /// Visible text, UTF-16 (for the caller's consistency check).
    let utf16: [UInt16]
    var length: Int { utf16.count }

    /// The ID of the character at `index`; nil at/after the end or for a
    /// negative index.
    func id(at index: Int) -> YItemID? {
        guard index >= 0, index < length, !runs.isEmpty else { return nil }
        var lo = 0, hi = runs.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if runs[mid].index <= index { lo = mid } else { hi = mid - 1 }
        }
        let r = runs[lo]
        guard index >= r.index, index < r.index + r.length else { return nil }
        return YItemID(client: r.client, clock: r.clock + UInt64(index - r.index))
    }

    /// Yjs `createAbsolutePositionFromRelativePosition` for an item:
    /// the character's index (+1 when `assoc < 0`); a deleted or
    /// non-countable item resolves to where it was. Nil when the item
    /// is not in this state.
    func index(of id: YItemID, assoc: Int) -> Int? {
        guard let list = spans[id.client], !list.isEmpty else { return nil }
        var lo = 0, hi = list.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if list[mid].clock <= id.clock { lo = mid } else { hi = mid - 1 }
        }
        let s = list[lo]
        guard id.clock >= s.clock, id.clock - s.clock < s.length else { return nil }
        guard s.visible else { return s.index }
        return s.index + Int(id.clock - s.clock) + (assoc < 0 ? 1 : 0)
    }

    // MARK: - Building

    /// Rebuild from a full state. Nil for anything this reader does not
    /// model (another root type, nested types, embeds, missing
    /// dependencies, malformed input): the caller publishes no caret.
    init?(state: Data, rootName: String) {
        var reader = Reader(bytes: [UInt8](state))
        guard let decoded = try? reader.decode(rootName: rootName) else { return nil }
        var b = Builder()
        guard b.integrateAll(decoded.groups) else { return nil }
        b.applyDeleteSet(decoded.deletes)
        (runs, spans, utf16) = b.materialise()
    }

    // MARK: Decoding (lib0 v1, Yjs `readClientsStructRefs`)

    enum Content {
        case string([UInt16])
        case deleted
        case format
    }

    struct RawItem {
        var client: UInt64
        var clock: UInt64
        var length: UInt64
        var origin: YItemID?
        var rightOrigin: YItemID?
        var content: Content
        /// GC / Skip: occupies clocks, never in the list.
        var placeholder: Bool
        /// Skip (ref 10): a hole in an update, never integrated.
        var skip = false
        /// The struct's bytes in the decoded buffer (re-encoding).
        var bytes: Range<Int> = 0..<0
    }

    struct Decoded {
        var groups: [UInt64: [RawItem]]
        var deletes: [(client: UInt64, clock: UInt64, length: UInt64)]
    }

    enum Unsupported: Error { case malformed, unsupported }

    struct Reader {
        let bytes: [UInt8]
        var i = 0

        mutating func u8() throws -> UInt8 {
            guard i < bytes.count else { throw Unsupported.malformed }
            defer { i += 1 }
            return bytes[i]
        }

        mutating func varUint() throws -> UInt64 {
            var v: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                let b = try u8()
                guard shift < 64 else { throw Unsupported.malformed }
                v |= UInt64(b & 0x7f) << shift
                if b & 0x80 == 0 { return v }
                shift += 7
            }
        }

        mutating func bytesOf(_ n: UInt64) throws -> ArraySlice<UInt8> {
            guard n <= UInt64(bytes.count - i) else { throw Unsupported.malformed }
            defer { i += Int(n) }
            return bytes[i..<(i + Int(n))]
        }

        mutating func string() throws -> String {
            String(decoding: try bytesOf(try varUint()), as: UTF8.self)
        }

        mutating func id() throws -> YItemID {
            let client = try varUint()
            return YItemID(client: client, clock: try varUint())
        }

        mutating func count() throws -> UInt64 {
            let n = try varUint()
            guard n <= UInt64(bytes.count - i) + 1 else { throw Unsupported.malformed }
            return n
        }

        mutating func decode(rootName: String) throws -> Decoded {
            var groups: [UInt64: [RawItem]] = [:]
            for _ in 0..<(try count()) {
                let n = try count()
                let client = try varUint()
                var clock = try varUint()
                var list = groups[client] ?? []
                for _ in 0..<n {
                    let start = i
                    let info = try u8()
                    let ref = info & 0x1f
                    if ref == 0 || ref == 10 { // GC / Skip
                        let len = try varUint()
                        guard len > 0 else { throw Unsupported.malformed }
                        list.append(RawItem(client: client, clock: clock, length: len, origin: nil,
                                            rightOrigin: nil, content: .deleted, placeholder: true,
                                            skip: ref == 10, bytes: start..<i))
                        clock += len
                        continue
                    }
                    let origin: YItemID? = info & 0x80 != 0 ? try id() : nil
                    let rightOrigin: YItemID? = info & 0x40 != 0 ? try id() : nil
                    if info & 0xC0 == 0 {
                        // Parent: only the root text is modelled.
                        guard try varUint() == 1 else { throw Unsupported.unsupported }
                        guard try string() == rootName else { throw Unsupported.unsupported }
                        if info & 0x20 != 0 { throw Unsupported.unsupported } // map entry
                    }
                    let content: Content
                    let len: UInt64
                    switch ref {
                    case 1:
                        len = try varUint()
                        content = .deleted
                    case 4:
                        let units = Array(try string().utf16)
                        len = UInt64(units.count)
                        content = .string(units)
                    case 6:
                        _ = try string()
                        _ = try string()
                        len = 1
                        content = .format
                    default:
                        throw Unsupported.unsupported // embeds, types, JSON: not a lumi note
                    }
                    guard len > 0 else { throw Unsupported.malformed }
                    list.append(RawItem(client: client, clock: clock, length: len, origin: origin,
                                        rightOrigin: rightOrigin, content: content, placeholder: false,
                                        bytes: start..<i))
                    clock += len
                }
                groups[client] = list
            }
            var deletes: [(client: UInt64, clock: UInt64, length: UInt64)] = []
            for _ in 0..<(try count()) {
                let client = try varUint()
                for _ in 0..<(try count()) {
                    let clock = try varUint()
                    let len = try varUint()
                    if len > 0 { deletes.append((client, clock, len)) }
                }
            }
            return Decoded(groups: groups, deletes: deletes)
        }
    }

    // MARK: Integration (Yjs `Item.integrate`, YATA)

    struct Node {
        var client: UInt64
        var clock: UInt64
        var length: UInt64
        var origin: YItemID?
        var rightOrigin: YItemID?
        var text: ArraySlice<UInt16>?
        var countable: Bool
        var deleted: Bool
        var left = -1
        var right = -1
    }

    struct Builder {
        var nodes: [Node] = []
        /// Integrated nodes per client, ascending clock.
        var byClient: [UInt64: [Int]] = [:]
        var start = -1

        /// Position in `byClient[client]` of the node containing clock.
        func position(_ client: UInt64, _ clock: UInt64) -> Int? {
            guard let list = byClient[client], !list.isEmpty else { return nil }
            var lo = 0, hi = list.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if nodes[list[mid]].clock <= clock { lo = mid } else { hi = mid - 1 }
            }
            let n = nodes[list[lo]]
            guard clock >= n.clock, clock - n.clock < n.length else { return nil }
            return lo
        }

        func find(_ id: YItemID) -> Int? {
            position(id.client, id.clock).map { byClient[id.client]![$0] }
        }

        /// Split node `n` so it keeps `diff` units; returns the right part.
        mutating func split(_ n: Int, at diff: UInt64) -> Int {
            let old = nodes[n]
            var r = old
            r.clock = old.clock + diff
            r.length = old.length - diff
            r.origin = YItemID(client: old.client, clock: old.clock + diff - 1)
            if let t = old.text {
                let cut = t.startIndex + Int(diff)
                r.text = t[cut...]
                nodes[n].text = t[..<cut]
            }
            nodes[n].length = diff
            r.left = n
            r.right = old.right
            let ri = nodes.count
            nodes.append(r)
            if old.right != -1 { nodes[old.right].left = ri }
            nodes[n].right = ri
            if let p = position(old.client, old.clock) {
                byClient[old.client]!.insert(ri, at: p + 1)
            }
            return ri
        }

        mutating func cleanEnd(_ id: YItemID) -> Int? {
            guard let n = find(id) else { return nil }
            let diff = id.clock - nodes[n].clock
            if diff + 1 < nodes[n].length { _ = split(n, at: diff + 1) }
            return n
        }

        mutating func cleanStart(_ id: YItemID) -> Int? {
            guard let n = find(id) else { return nil }
            let diff = id.clock - nodes[n].clock
            return diff > 0 ? split(n, at: diff) : n
        }

        mutating func integrate(_ item: RawItem) -> Bool {
            var left = -1, right = -1
            if let o = item.origin {
                guard let l = cleanEnd(o) else { return false }
                left = l
            }
            if let ro = item.rightOrigin {
                guard let r = cleanStart(ro) else { return false }
                right = r
            }
            let me = nodes.count
            var countable = true, deleted = false, text: ArraySlice<UInt16>? = nil
            switch item.content {
            case let .string(u): text = u[...]
            case .deleted: countable = false; deleted = true
            case .format: countable = false
            }
            nodes.append(Node(client: item.client, clock: item.clock, length: item.length, origin: item.origin,
                              rightOrigin: item.rightOrigin, text: text, countable: countable, deleted: deleted))
            if (left == -1 && (right == -1 || nodes[right].left != -1)) || (left != -1 && nodes[left].right != right) {
                var o = left != -1 ? nodes[left].right : start
                var conflicting = Set<Int>()
                var beforeOrigin = Set<Int>()
                while o != -1 && o != right {
                    beforeOrigin.insert(o)
                    conflicting.insert(o)
                    let on = nodes[o]
                    if on.origin == item.origin {
                        if on.client < item.client {
                            left = o
                            conflicting.removeAll()
                        } else if on.rightOrigin == item.rightOrigin {
                            break
                        }
                    } else if let oo = on.origin, let g = find(oo), beforeOrigin.contains(g) {
                        if !conflicting.contains(g) {
                            left = o
                            conflicting.removeAll()
                        }
                    } else {
                        break
                    }
                    o = on.right
                }
            }
            nodes[me].left = left
            let r: Int
            if left != -1 {
                r = nodes[left].right
                nodes[left].right = me
            } else {
                r = start
                start = me
            }
            nodes[me].right = r
            if r != -1 { nodes[r].left = me }
            byClient[item.client, default: []].append(me)
            return true
        }

        /// Integrate every client's structs in clock order, each after
        /// the items its origins name (Yjs `integrateStructs`).
        mutating func integrateAll(_ groups: [UInt64: [RawItem]]) -> Bool {
            var next: [UInt64: Int] = [:]
            var state: [UInt64: UInt64] = [:]
            for (c, list) in groups {
                next[c] = 0
                state[c] = 0
                // Full state: every client starts at 0 with no gaps.
                var clock: UInt64 = 0
                for it in list {
                    guard it.clock == clock else { return false }
                    clock += it.length
                }
            }
            func missing(_ it: RawItem) -> YItemID? {
                for dep in [it.origin, it.rightOrigin] {
                    guard let dep else { continue }
                    if dep.client == it.client, dep.clock < it.clock { continue }
                    if (state[dep.client] ?? 0) <= dep.clock { return dep }
                }
                return nil
            }
            // A dependency client is integrated only up to the clock
            // needed, then control returns to the waiting client.
            for root in groups.keys.sorted(by: >) {
                var stack: [(client: UInt64, until: UInt64)] = [(root, .max)]
                var onStack: Set<UInt64> = [root]
                while let top = stack.last {
                    let list = groups[top.client]!
                    let k = next[top.client]!
                    guard k < list.count, state[top.client]! <= top.until else {
                        stack.removeLast()
                        onStack.remove(top.client)
                        continue
                    }
                    let it = list[k]
                    if !it.placeholder, let dep = missing(it) {
                        guard let depList = groups[dep.client], next[dep.client]! < depList.count,
                              !onStack.contains(dep.client) else {
                            return false
                        }
                        stack.append((dep.client, dep.clock))
                        onStack.insert(dep.client)
                        continue
                    }
                    if !it.placeholder, !integrate(it) { return false }
                    next[top.client] = k + 1
                    state[top.client] = it.clock + it.length
                }
            }
            return true
        }

        mutating func applyDeleteSet(_ deletes: [(client: UInt64, clock: UInt64, length: UInt64)]) {
            for d in deletes {
                let end = d.clock + d.length
                var c = d.clock
                while c < end {
                    guard let p = position(d.client, c) else {
                        // A gap (GC / not received): skip to the next node.
                        guard let list = byClient[d.client],
                              let nextNode = list.first(where: { nodes[$0].clock > c }) else { break }
                        c = nodes[nextNode].clock
                        continue
                    }
                    var n = byClient[d.client]![p]
                    if nodes[n].clock < c { n = split(n, at: c - nodes[n].clock) }
                    if nodes[n].clock + nodes[n].length > end { _ = split(n, at: end - nodes[n].clock) }
                    nodes[n].deleted = true
                    c = nodes[n].clock + nodes[n].length
                }
            }
        }

        func materialise() -> ([Run], [UInt64: [Span]], [UInt16]) {
            var runs: [Run] = []
            var spans: [UInt64: [Span]] = [:]
            var utf16: [UInt16] = []
            var n = start
            var guardSteps = nodes.count
            while n != -1, guardSteps >= 0 {
                let node = nodes[n]
                let visible = node.countable && !node.deleted
                spans[node.client, default: []].append(Span(clock: node.clock, length: node.length,
                                                            index: utf16.count, visible: visible))
                if visible {
                    runs.append(Run(index: utf16.count, client: node.client, clock: node.clock, length: Int(node.length)))
                    utf16.append(contentsOf: node.text ?? [])
                }
                n = node.right
                guardSteps -= 1
            }
            for k in spans.keys { spans[k]!.sort { $0.clock < $1.clock } }
            return (runs, spans, utf16)
        }
    }
}
