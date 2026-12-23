import Foundation

/// A Yjs item ID (`{client, clock}`).
public struct YItemID: Sendable, Hashable {
    public var client: UInt64
    public var clock: UInt64

    public init(client: UInt64, clock: UInt64) {
        self.client = client
        self.clock = clock
    }
}

/// A Yjs `RelativePosition` as y-codemirror publishes it in awareness
/// (`cursor.anchor` / `cursor.head`, the JSON of
/// `Y.createRelativePositionFromTypeIndex(ytext, index)`):
///
///     {"type": null | {client, clock}, "tname": "content" | null,
///      "item": null | {client, clock}, "assoc": 0}
///
/// `item` names the character the position sits *before* (`assoc >= 0`)
/// or *after* (`assoc < 0`); a nil `item` is the end (or, with
/// `assoc < 0`, the start) of the root type `tname`. `type` is set only
/// for nested types, which a note never has.
public struct YRelativePosition: Sendable, Hashable {
    public var item: YItemID?
    public var tname: String?
    public var type: YItemID?
    public var assoc: Int

    public init(item: YItemID?, tname: String? = nil, type: YItemID? = nil, assoc: Int = 0) {
        self.item = item
        self.tname = tname
        self.type = type
        self.assoc = assoc
    }

    /// Decode the JSON object form. Nil for anything that is not a
    /// relative position.
    public init?(json: Any?) {
        guard let obj = json as? [String: Any] else { return nil }
        func id(_ v: Any?) -> YItemID?? {
            guard let v, !(v is NSNull) else { return .some(nil) }
            guard let o = v as? [String: Any],
                  let client = Self.uint(o["client"]), let clock = Self.uint(o["clock"])
            else { return nil }
            return .some(YItemID(client: client, clock: clock))
        }
        guard let item = id(obj["item"]), let type = id(obj["type"]) else { return nil }
        self.item = item
        self.type = type
        self.tname = obj["tname"] as? String
        self.assoc = (obj["assoc"] as? NSNumber)?.intValue ?? 0
        // A position needs an anchor: an item or a root type.
        if item == nil, tname == nil, type == nil { return nil }
    }

    /// Yjs IDs are uint32 client ids and non-negative clocks; JSON
    /// numbers arrive as NSNumber.
    private static func uint(_ v: Any?) -> UInt64? {
        guard let n = v as? NSNumber else { return nil }
        let d = n.doubleValue
        guard d >= 0, d.rounded() == d, d < 9_007_199_254_740_992 else { return nil }
        return n.uint64Value
    }

    /// The JSON object Yjs serialises (`JSON.stringify` of a
    /// `RelativePosition`): every key present, `null` where unset —
    /// Yjs reads `rpos.item !== null`, so a missing key would break it.
    public var jsonObject: [String: Any] {
        func id(_ v: YItemID?) -> Any { v.map { ["client": $0.client, "clock": $0.clock] as [String: Any] } ?? NSNull() }
        return ["type": id(type), "tname": tname.map { $0 as Any } ?? NSNull(), "item": id(item), "assoc": assoc]
    }

    /// Yjs `encodeRelativePosition` (lib0 v1): `0, ID` for an item,
    /// `1, varString` for a root type name, `2, ID` for a nested type,
    /// then `assoc` as a signed varint. Nil for a position with no
    /// anchor.
    public func encoded() -> Data? {
        var d = Data()
        if let item {
            d.append(0)
            YProtocol.writeVarUint(item.client, into: &d)
            YProtocol.writeVarUint(item.clock, into: &d)
        } else if let tname {
            d.append(1)
            let utf8 = Data(tname.utf8)
            YProtocol.writeVarUint(UInt64(utf8.count), into: &d)
            d.append(utf8)
        } else if let type {
            d.append(2)
            YProtocol.writeVarUint(type.client, into: &d)
            YProtocol.writeVarUint(type.clock, into: &d)
        } else {
            return nil
        }
        // lib0 writeVarInt: sign in bit 6 of the first byte.
        var n = UInt64(assoc.magnitude)
        d.append((n > 0x3f ? 0x80 : 0) | (assoc < 0 ? 0x40 : 0) | UInt8(n & 0x3f))
        n >>= 6
        while n > 0 {
            d.append((n > 0x7f ? 0x80 : 0) | UInt8(n & 0x7f))
            n >>= 7
        }
        return d
    }

    /// Sticks to the character on its left (`assoc < 0`).
    public var sticksLeft: Bool { assoc < 0 }

    /// Whether the position addresses the note's root `Y.Text`.
    public func addresses(rootText name: String) -> Bool {
        type == nil && (tname == nil || tname == name) && !(item == nil && tname == nil)
    }
}

/// A peer's published cursor (awareness `cursor`), before resolution.
public struct PeerCursorState: Sendable, Equatable {
    public let peer: PeerPresence
    public let colorLight: String
    public let anchor: YRelativePosition
    public let head: YRelativePosition
    /// The peer's editing mode (awareness `mode`; caret shape).
    public var mode: PeerMode = .none
}

/// A remote collaborator's caret and selection resolved to UTF-16
/// offsets in the current replica text (= the editor's text).
public struct RemoteCursor: Sendable, Equatable, Identifiable {
    public let clientID: UInt64
    public let name: String
    /// `#rrggbb` caret / tag colour.
    public let color: String
    /// Selection tint (`#rrggbbaa`, web `colorLight`).
    public let colorLight: String
    public var anchor: Int
    public var head: Int
    /// The peer's editing mode: block / underline / line caret.
    public var mode: PeerMode
    /// It says it is another window or device of this account: drawn quietly,
    /// and nothing more (`PeerPresence.selfMark`).
    public var isOwn: Bool
    public var id: UInt64 { clientID }

    public init(clientID: UInt64, name: String, color: String, colorLight: String, anchor: Int, head: Int, mode: PeerMode = .none, isOwn: Bool = false) {
        self.clientID = clientID
        self.name = name
        self.color = color
        self.colorLight = colorLight
        self.anchor = anchor
        self.head = head
        self.mode = mode
        self.isOwn = isOwn
    }

    /// The selected span (empty for a bare caret).
    public var selection: NSRange {
        NSRange(location: min(anchor, head), length: abs(head - anchor))
    }
}

/// One delivery of remote cursors to an editor.
public struct RemoteCursorUpdate: Sendable, Equatable {
    /// Every visible remote cursor, sorted by clientID.
    public var cursors: [RemoteCursor]
    /// Peers whose caret moved on its own (their move, their edit, an
    /// edit from a third peer): these glide and pop their name tag.
    /// Others only shifted because *this* user typed and must snap —
    /// the local typing path never animates.
    public var moved: Set<UInt64>

    public init(cursors: [RemoteCursor], moved: Set<UInt64>) {
        self.cursors = cursors
        self.moved = moved
    }

    public static let empty = RemoteCursorUpdate(cursors: [], moved: [])
}

/// A document that can report where remote collaborators' carets are.
/// Several editors (split panes) may observe one source.
@MainActor
public protocol RemoteCursorSource: AnyObject {
    /// The latest cursors (for an editor mounting late).
    var currentRemoteCursors: RemoteCursorUpdate { get }
    /// Register a handler; it lives as long as the returned token.
    func observeRemoteCursors(_ handler: @escaping @MainActor (RemoteCursorUpdate) -> Void) -> RemoteCursorObservation
}

/// Keeps a remote-cursor handler registered while referenced.
@MainActor
public final class RemoteCursorObservation {
    let handler: @MainActor (RemoteCursorUpdate) -> Void
    init(_ handler: @escaping @MainActor (RemoteCursorUpdate) -> Void) { self.handler = handler }
}

/// Fan-out of remote-cursor updates to weakly held observations.
@MainActor
final class RemoteCursorBroadcaster {
    private struct Weak { weak var obs: RemoteCursorObservation? }
    private var observers: [Weak] = []
    private(set) var last = RemoteCursorUpdate.empty

    func observe(_ handler: @escaping @MainActor (RemoteCursorUpdate) -> Void) -> RemoteCursorObservation {
        let o = RemoteCursorObservation(handler)
        observers.removeAll { $0.obs == nil }
        observers.append(Weak(obs: o))
        return o
    }

    func send(_ update: RemoteCursorUpdate) {
        guard update != last || !update.moved.isEmpty else { return }
        last = update
        observers.removeAll { $0.obs == nil }
        for w in observers { w.obs?.handler(update) }
    }
}

public enum RemoteCursorMath {
    /// Map resolved cursors through *local* sequential edits (the user
    /// typed): the same result Yjs gives when the relative positions are
    /// re-resolved, without touching the doc.
    public static func map(_ cursors: [RemoteCursor], through edits: [TextEdit],
                           sticksLeft: [UInt64: (anchor: Bool, head: Bool)]) -> [RemoteCursor] {
        cursors.map { c in
            var c = c
            let s = sticksLeft[c.clientID] ?? (false, false)
            c.anchor = PositionMapper.map(c.anchor, through: edits, assoc: s.anchor ? .before : .after)
            c.head = PositionMapper.map(c.head, through: edits, assoc: s.head ? .before : .after)
            return c
        }
    }
}

extension AwarenessState {
    /// Peers that publish a y-codemirror `cursor` (`{anchor, head}`), the
    /// first `PeerText.maxCarets` of them.
    public var peerCursors: [PeerCursorState] {
        let byID = Dictionary(peers.map { ($0.clientID, $0) }, uniquingKeysWith: { a, _ in a })
        return remoteStates.compactMap { id, json -> PeerCursorState? in
            guard let peer = byID[id],
                  let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let cursor = obj["cursor"] as? [String: Any],
                  let anchor = YRelativePosition(json: cursor["anchor"]),
                  let head = YRelativePosition(json: cursor["head"])
            else { return nil }
            let user = obj["user"] as? [String: Any]
            let light = PeerText.color(user?["colorLight"]) ?? String(peer.color.prefix(7)) + "33"
            return PeerCursorState(peer: peer, colorLight: light, anchor: anchor, head: head,
                                   mode: PeerMode(awareness: obj["mode"]))
        }
        .sorted { $0.peer.clientID < $1.peer.clientID }
        .prefix(PeerText.maxCarets).map { $0 }
    }
}
