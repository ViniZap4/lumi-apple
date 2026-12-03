import Foundation
import Synchronization

/// Outcome of a local edit applied to the replica.
public struct LocalEditResult: Sendable, Equatable {
    /// lib0-v1 update carrying exactly this transaction's ops. Empty when
    /// the edits were no-ops.
    public let update: Data
    /// False when an edit was out of bounds — the editor and the replica
    /// disagree and the editor must resync from `text` (should never
    /// happen; guarded so a bug cannot crash yrs with a panic).
    public let applied: Bool
}

/// Outcome of a remote update / undo / redo applied to the replica.
public struct ReplicaChange: Sendable, Equatable {
    /// Sequential ranged edits to replay on the editor (UTF-16).
    public let edits: [TextEdit]
    /// lib0-v1 update to send to peers. Empty for remote updates (they
    /// are never echoed); the undo/redo ops for undo/redo.
    public let update: Data
}

#if canImport(YSwift)
@preconcurrency import YSwift

/// One Yjs replica of a server note: a single root `Y.Text` named
/// `content` (CRDT-CLIENT-PROTOCOL §1 "Doc layout").
///
/// Rules enforced by the API shape:
/// - **Never seed** (§0 rule 1): there is no initializer taking text. A
///   new replica is empty and learns the body from the server's
///   SyncStep2. The only way to write text without a sync is
///   `initialiseFromFile`, an explicit user action (§2.2.5).
/// - **Ranged ops only** (§3): `applyLocal` takes ranged edits; the
///   whole-text path `replaceText` diffs against the *current* Y.Text in
///   the same transaction.
/// - Remote updates come back as ranged `TextEdit`s mapped from the
///   yrs delta (§4.2) so the editor can replay them in place.
///
/// Isolation: a plain non-`Sendable` class. It is owned by exactly one
/// `NoteSyncSession` on the main actor, which serialises local edits and
/// remote applies so the editor buffer and the replica always move in
/// lockstep (§3.2 "remote updates must not interleave between the read
/// and the write"). yswift runs each transaction synchronously on its
/// own queue; yrs work for a keystroke is microseconds.
public final class LumiCRDT {
    public static let isSupported = true
    /// Root text name shared with the server (`crdt.rootBranchName`) and
    /// the web client (`doc.getText('content')`).
    public static let textName = "content"

    /// Origin of local editor transactions — tracked by the undo
    /// manager (§6, §8).
    static let editorOrigin = makeOrigin("lumi:editor")
    /// Origin of a planned structured op applied locally (SPEC-OPS §11,
    /// protocol §14): one transaction per op, tracked like editor edits,
    /// so `u` / ⌘Z undoes one op as one step and never a peer's.
    static let opOrigin = makeOrigin("lumi:op")
    /// Origin of an AI proposal the person accepted (`ga`, SPEC-AI R2):
    /// one transaction, tracked like the user's own edits, so `u` / ⌘Z
    /// undoes the whole accepted proposal as one step.
    static let aiOrigin = makeOrigin("ai:mac")
    static let remoteOrigin = makeOrigin("lumi:remote")
    static let initOrigin = makeOrigin("lumi:init-from-file")

    // `var`: a surrogate-pair repair (§15.3) reloads the replica into a
    // fresh doc from a rewritten state.
    private var doc: YDocument
    private var ytext: YText
    private let collector = DeltaCollector()
    private var textSubscription: YSubscription?
    private var undoManager: YUndoManager<UndoMeta>
    private var undoSubscription: YSubscription?
    /// Remote structs / delete ranges yrs 0.18 cannot integrate yet
    /// (§15.2): kept here, never in yrs' own buggy pending stores.
    private var gate = RemoteUpdateGate()
    /// Pending bytes past which the gate forgets (the server's next
    /// SyncStep2 resends what is missing, with its full delete set).
    static let gateLimit = 4 << 20
    /// Surrogate pairs split by a remote cut and repaired Yjs-style
    /// (both halves U+FFFD, §15.3). Read by the session for its notice.
    public private(set) var repairedSurrogatePairs = 0
    /// Set once any surrogate unit entered the replica (local or
    /// remote): until then no cut can split a pair and the gate skips
    /// decoding the state.
    private var mayHoldSurrogates = false

    private static func hasSurrogates(_ units: some Sequence<UInt16>) -> Bool {
        units.contains { UTF16.isLeadSurrogate($0) || UTF16.isTrailSurrogate($0) }
    }
    /// Number of undo-stack items each vim change group produced
    /// (yrs merges edits closer than 500 ms into one item, and a long
    /// insert session can span several items).
    private var undoGroups: [Int] = []
    private var redoGroups: [Int] = []
    private var groupOpen = false
    private let itemsAdded = ItemCounter()
    /// Server client IDs this yrs 0.18 replica stores aliased (§15).
    private var clientIDs = ClientIDMap()

    public init() {
        let doc = YDocument()
        let ytext = doc.getOrCreateText(named: Self.textName)
        self.doc = doc
        self.ytext = ytext
        self.undoManager = doc.undoManager(trackedRefs: [ytext])
        attach()
    }

    /// Undo origins and observers of the current doc.
    private func attach() {
        undoManager.addOrigin(Self.editorOrigin)
        undoManager.addOrigin(Self.opOrigin)
        undoManager.addOrigin(Self.aiOrigin)
        let collector = self.collector
        textSubscription = ytext.observe { changes in
            collector.record(changes)
        }
        let counter = itemsAdded
        undoSubscription = undoManager.observeAdded { event, meta in
            // Counted only across local transactions (reset before,
            // read after), so the event kind — which yswift 0.2.1
            // reports inverted — does not matter.
            _ = event
            counter.value.withLock { $0 += 1 }
            return meta
        }
    }

    /// Replace the doc with a fresh one loaded from `state` (a repaired
    /// encoding of this replica: same IDs and clocks). The undo history
    /// does not survive: it names items of the old doc.
    private func reload(from state: Data) throws {
        let fresh = YDocument()
        let text = fresh.getOrCreateText(named: Self.textName)
        let result: Result<Void, Error> = fresh.transactSync(origin: Self.remoteOrigin) { txn in
            do {
                try txn.transactionApplyUpdate(update: Array(state))
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        try result.get()
        textSubscription?.cancel()
        undoSubscription?.cancel()
        doc = fresh
        ytext = text
        undoManager = fresh.undoManager(trackedRefs: [text])
        attach()
        undoGroups.removeAll()
        redoGroups.removeAll()
        groupOpen = false
        itemIndexCache = nil
    }

    deinit {
        textSubscription?.cancel()
        undoSubscription?.cancel()
    }

    // MARK: - Reading

    /// Current text of the replica.
    public var text: String {
        let ytext = self.ytext
        return doc.transactSync { txn in ytext.getString(in: txn) }
    }

    /// UTF-16 length of the replica text.
    public var length: Int {
        let ytext = self.ytext
        return Int(doc.transactSync { txn in ytext.length(in: txn) })
    }

    /// lib0-v1 state vector (SyncStep1 body), naming the server's real
    /// client IDs (§15).
    public func stateVector() -> Data {
        let raw = rawStateVector()
        return (try? clientIDs.outgoing(stateVector: raw)) ?? raw
    }

    /// The state vector as yrs 0.18 holds it (aliased IDs).
    private func rawStateVector() -> Data {
        doc.transactSync { txn in Data(txn.transactionStateVector()) }
    }

    /// An update leaving the replica, translated to the server's real
    /// client IDs (§15). Empty when it cannot be translated: sending it
    /// as is would re-insert the server's text under aliased IDs.
    private func outgoing(_ update: Data) -> Data {
        (try? clientIDs.outgoing(update: update)) ?? Data()
    }

    /// Full state as one update.
    public func encodeStateAsUpdate() -> Data {
        doc.transactSync { txn in Data(txn.transactionEncodeStateAsUpdate()) }
    }

    /// Diff against a peer's state vector (SyncStep2 body). An empty
    /// vector yields the full state.
    public func encodeDiff(againstStateVector remote: Data) throws -> Data {
        if remote.isEmpty { return try clientIDs.outgoing(update: encodeStateAsUpdate()) }
        // yrs 0.18 decodes a state vector's clients as 64-bit but stores
        // the items it received under alias32(id): alias the peer's
        // vector first, or the diff re-sends everything the server has
        // under the aliases (incident 2026-12-02, §15).
        let peer = try StateVector(decoding: remote)
        clientIDs.learn(peer.clocks.keys)
        return try clientIDs.outgoing(update: rawEncodeDiff(ClientIDMap.incoming(stateVector: peer)))
    }

    /// yrs diff against a state vector already in this replica's IDs.
    private func rawEncodeDiff(_ remote: Data) throws -> Data {
        let result: Result<Data, Error> = doc.transactSync { txn in
            do {
                return .success(Data(try txn.transactionEncodeStateAsUpdateFromSv(stateVector: Array(remote))))
            } catch {
                return .failure(error)
            }
        }
        return try result.get()
    }

    // MARK: - Relative positions (read-only, CRDT protocol §4.5)

    /// Resolve Yjs relative positions (a peer's awareness `cursor`) to
    /// UTF-16 offsets in the current text — Yjs
    /// `createAbsolutePositionFromRelativePosition`. Nil when a position
    /// cannot be resolved here: another type, or an item we have not
    /// received yet. A deleted character resolves to where it was.
    ///
    /// Never mutates a YDoc (crash 2026-12-03): reads the cached
    /// `YTextItemIndex` of the current state.
    public func resolve(_ positions: [YRelativePosition]) -> [Int?] {
        guard !positions.isEmpty else { return [] }
        readOnlyDepth += 1
        defer { readOnlyDepth -= 1 }
        let index = itemIndex()
        let length = index?.length ?? self.length
        return positions.map { p -> Int? in
            guard p.addresses(rootText: Self.textName) else { return nil }
            guard let item = p.item else { return p.assoc >= 0 ? length : 0 }
            // Peers name real IDs; this replica stores them aliased (§15).
            let local = YItemID(client: ClientIDMap.alias32(item.client), clock: item.clock)
            return index?.index(of: local, assoc: p.assoc).map { min(length, $0) }
        }
    }

    /// Yjs `createRelativePositionFromTypeIndex(ytext, index)` (assoc 0)
    /// for each UTF-16 index: the ID of the character at the index, or
    /// the end of the root type at/after the end. IDs name the server's
    /// real client IDs (§15), so peers resolve them. Nil for a negative
    /// index or when the state cannot be read.
    ///
    /// Never mutates a YDoc (crash 2026-12-03: the old scratch-delete
    /// probe split a surrogate pair and yrs panicked on commit). One
    /// state encode per call; the item index is rebuilt only when the
    /// state changed, then each lookup is a binary search.
    public func relativePositions(at indexes: [Int]) -> [YRelativePosition?] {
        readOnlyDepth += 1
        defer { readOnlyDepth -= 1 }
        let index = itemIndex()
        let length = index?.length ?? self.length
        return indexes.map { idx -> YRelativePosition? in
            guard idx >= 0 else { return nil }
            if idx >= length { return YRelativePosition(item: nil, tname: Self.textName, assoc: 0) }
            guard let id = index?.id(at: idx) else { return nil }
            return YRelativePosition(item: YItemID(client: clientIDs.real(id.client), clock: id.clock),
                                     tname: Self.textName, assoc: 0)
        }
    }

    /// The item index of the current state, cached by the state bytes
    /// (a delete changes only the delete set, not the state vector).
    /// Nil when the state uses something the reader does not model or
    /// the rebuilt text disagrees with the replica: no caret beats a
    /// wrong one.
    private func itemIndex() -> YTextItemIndex? {
        let state = encodeStateAsUpdate()
        if let cache = itemIndexCache, cache.state == state { return cache.index }
        var index = YTextItemIndex(state: state, rootName: Self.textName)
        if let built = index, built.utf16.elementsEqual(text.utf16) == false {
            assertionFailure("YTextItemIndex disagrees with the replica text")
            index = nil
        }
        itemIndexCache = (state, index)
        return index
    }

    /// Presence reads in progress; every mutating entry point asserts it
    /// is zero (debug), so presence can never reach a yrs write.
    private var readOnlyDepth = 0
    private var itemIndexCache: (state: Data, index: YTextItemIndex?)?

    private func assertMutable(_ function: StaticString = #function) {
        assert(readOnlyDepth == 0, "\(function): presence code must never mutate the replica")
    }

    // MARK: - Remote

    /// Merge a peer update (SyncStep2 / Update frame, REST snapshot
    /// `state`). Idempotent. Returns the resulting change as ranged
    /// edits for the editor; empty when nothing changed (V13).
    ///
    /// Goes through `RemoteUpdateGate` (§15.2): yrs only ever receives
    /// structs it can integrate now and delete ranges below its state;
    /// the rest waits in the gate. A cut inside a surrogate pair the
    /// replica holds whole is repaired first, Yjs-style (§15.3). Throws
    /// `RemoteUpdateError.quarantined` for an update that is malformed
    /// or would split a pair inside itself: it is never handed to yrs.
    @discardableResult
    public func applyRemote(update: Data) throws -> [TextEdit] {
        assertMutable()
        guard !update.isEmpty else { return [] }
        clientIDs.learn(update: update)
        let saved = gate
        do {
            try gate.admit(update)
        } catch RemoteUpdateGate.Rejection.unsupported {
            // Not a lumi note body (nested types, embeds): legacy path.
            collector.begin()
            let result = rawApply(update)
            let edits = collector.end()
            try result.get()
            return edits
        } catch {
            throw RemoteUpdateError.quarantined
        }
        var edits: [TextEdit] = []
        collector.begin()
        defer { if gate.poolBytes > Self.gateLimit { gate.reset() } }
        var sv = rawClocks()
        var rounds = 0
        while rounds < 64, let batch = gate.nextBatch(stateVector: sv) {
            rounds += 1
            if !mayHoldSurrogates, batch.units.values.contains(where: { $0.contains { Self.hasSurrogates($0.units) } }) {
                mayHoldSurrogates = true
            }
            if mayHoldSurrogates, !batch.cuts.isEmpty, let units = SurrogateCuts.Units(state: encodeStateAsUpdate()) {
                let bad = SurrogateCuts.unsafe(batch.cuts, state: units, batch: SurrogateCuts.Units(byClient: batch.units))
                if !bad.isEmpty {
                    // Pairs still in the gate are split there; pairs the
                    // replica holds are split in its state (reload).
                    let inState = bad.filter { units.unit($0.client, $0.clock) != nil }
                    let inPool = bad.filter { units.unit($0.client, $0.clock) == nil }
                    var ok = inPool.isEmpty || gate.splitPairs(at: inPool)
                    if ok, !inState.isEmpty {
                        edits += collector.end()
                        let shown = text
                        if let repaired = SurrogateCuts.repair(state: encodeStateAsUpdate(), cuts: inState),
                           (try? reload(from: repaired)) != nil {
                            // The editor still shows the pair: one edit
                            // turns it into the two U+FFFD halves.
                            if let e = TextDiff.edit(from: shown, to: text) { edits.append(e) }
                        } else {
                            ok = false
                        }
                        collector.begin()
                    }
                    guard ok else {
                        // Not a pair any Yjs peer can cut: drop the update.
                        edits += collector.end()
                        gate = saved
                        gate.prune(stateVector: sv)
                        throw RemoteUpdateError.quarantined
                    }
                    repairedSurrogatePairs += bad.count
                    continue // re-plan the round on the repaired pieces
                }
            }
            try rawApply(batch.update).get()
            let next = rawClocks()
            gate.commit(batch, newStateVector: next)
            if next == sv, batch.deletes.isEmpty { break } // yrs made no progress
            sv = next
        }
        edits += collector.end()
        return edits
    }

    /// The replica's state vector as yrs 0.18 holds it (aliased IDs).
    private func rawClocks() -> [UInt64: UInt64] {
        (try? StateVector(decoding: rawStateVector()))?.clocks ?? [:]
    }

    /// One yrs apply in a remote-origin transaction.
    private func rawApply(_ update: Data) -> Result<Void, Error> {
        doc.transactSync(origin: Self.remoteOrigin) { txn in
            do {
                try txn.transactionApplyUpdate(update: Array(update))
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    /// A remote update the replica refused (never handed to yrs).
    public enum RemoteUpdateError: Error, Equatable {
        /// Malformed, or it would split a surrogate pair inside itself
        /// (§15.3). The session keeps its replica and shows a notice;
        /// the next SyncStep2 retries.
        case quarantined
    }

    // MARK: - Local

    /// Who authored a local transaction.
    public enum LocalOrigin: Sendable {
        /// The editor's own keystrokes (`lumi:editor`).
        case editor
        /// A planned structured op (`lumi:op`, SPEC-OPS §11).
        case op
        /// An accepted AI proposal (`ai:mac`).
        case ai
    }

    /// Apply sequential ranged edits from the editor in **one**
    /// transaction tagged `lumi:editor` (or `lumi:op` for a planned op)
    /// and return the update to send.
    @discardableResult
    public func applyLocal(_ edits: [TextEdit], origin: LocalOrigin = .editor) -> LocalEditResult {
        assertMutable()
        let live = edits.filter { !$0.isNoOp }
        guard !live.isEmpty else { return LocalEditResult(update: Data(), applied: true) }
        if live.contains(where: { Self.hasSurrogates($0.replacement.utf16) }) { mayHoldSurrogates = true }
        noteLocalChange()
        let ytext = self.ytext
        defer { attributeAddedItems() }
        let result = doc.transactSync(origin: origin == .op ? Self.opOrigin : origin == .ai ? Self.aiOrigin : Self.editorOrigin) { txn in
            var length = Int(ytext.length(in: txn))
            for e in live {
                guard e.location >= 0, e.length >= 0, e.location + e.length <= length else {
                    return LocalEditResult(update: Data(txn.transactionEncodeUpdate()), applied: false)
                }
                if e.length > 0 {
                    ytext.removeRange(start: UInt32(e.location), length: UInt32(e.length), in: txn)
                }
                if !e.replacement.isEmpty {
                    ytext.insert(e.replacement, at: UInt32(e.location), in: txn)
                }
                length += e.delta
            }
            return LocalEditResult(update: Data(txn.transactionEncodeUpdate()), applied: true)
        }
        return LocalEditResult(update: outgoing(result.update), applied: result.applied)
    }

    /// Whole-text path (§3.2): diff `newText` against the **current**
    /// replica text and apply the single ranged edit in the same
    /// transaction. Never delete-all + insert-all (V6/V7).
    @discardableResult
    public func replaceText(with newText: String) -> (edit: TextEdit?, update: Data) {
        assertMutable()
        if Self.hasSurrogates(newText.utf16) { mayHoldSurrogates = true }
        noteLocalChange()
        let ytext = self.ytext
        defer { attributeAddedItems() }
        let result = doc.transactSync(origin: Self.editorOrigin) { txn -> (edit: TextEdit?, update: Data) in
            let current = ytext.getString(in: txn)
            guard let edit = TextDiff.edit(from: current, to: newText) else { return (nil, Data()) }
            if edit.length > 0 {
                ytext.removeRange(start: UInt32(edit.location), length: UInt32(edit.length), in: txn)
            }
            if !edit.replacement.isEmpty {
                ytext.insert(edit.replacement, at: UInt32(edit.location), in: txn)
            }
            return (edit, Data(txn.transactionEncodeUpdate()))
        }
        return (result.edit, outgoing(result.update))
    }

    /// Legacy-note recovery (§2.2.5): insert the REST body into an empty,
    /// synced replica. Explicit user action only. Returns nil when the
    /// replica is not empty.
    public func initialiseFromFile(_ body: String) -> Data? {
        assertMutable()
        if Self.hasSurrogates(body.utf16) { mayHoldSurrogates = true }
        let ytext = self.ytext
        let update = doc.transactSync(origin: Self.initOrigin) { txn -> Data? in
            guard ytext.length(in: txn) == 0, !body.isEmpty else { return nil }
            ytext.insert(body, at: 0, in: txn)
            return Data(txn.transactionEncodeUpdate())
        }
        return update.map(outgoing)
    }

    // MARK: - Undo (§8)

    /// Close the current undo group: the next local edit starts a new
    /// one. The editor calls this at every vim change boundary.
    public func breakUndoGroup() {
        groupOpen = false
    }

    public var canUndo: Bool { undoGroups.contains { $0 > 0 } }
    public var canRedo: Bool { !redoGroups.isEmpty }

    /// Undo this user's last change group as CRDT ops (never reverts a
    /// peer's edit). Returns the editor edits + the update to send.
    public func undo() -> ReplicaChange? {
        while let last = undoGroups.last, last == 0 { undoGroups.removeLast() }
        guard let items = undoGroups.popLast() else { return nil }
        groupOpen = false
        let change = runUndo(items: items) { try $0.undo() }
        redoGroups.append(items)
        return change
    }

    public func redo() -> ReplicaChange? {
        guard let items = redoGroups.popLast() else { return nil }
        groupOpen = false
        let change = runUndo(items: items) { try $0.redo() }
        undoGroups.append(items)
        return change
    }

    private func runUndo(items: Int, _ step: (YUndoManager<UndoMeta>) throws -> Bool) -> ReplicaChange {
        assertMutable()
        let before = rawStateVector()
        collector.begin()
        for _ in 0..<items {
            _ = try? step(undoManager)
        }
        let edits = collector.end()
        // A pure deletion does not advance the state vector; the diff
        // still carries the full delete set, so peers receive it.
        let update = outgoing((try? rawEncodeDiff(before)) ?? Data())
        itemsAdded.value.withLock { $0 = 0 }
        return ReplicaChange(edits: edits, update: update)
    }

    /// Bookkeeping before a local transaction: open a new undo group
    /// (forcing yrs to start a new stack item) when the previous one was
    /// closed.
    private func noteLocalChange() {
        itemsAdded.value.withLock { $0 = 0 }
        if !groupOpen {
            undoManager.wrap()
            undoGroups.append(0)
            redoGroups.removeAll()
            groupOpen = true
        }
    }

    /// After a local transaction committed: attribute the stack items it
    /// created to the open group.
    private func attributeAddedItems() {
        let n = itemsAdded.value.withLock { v -> Int in
            defer { v = 0 }
            return v
        }
        guard n > 0, !undoGroups.isEmpty else { return }
        undoGroups[undoGroups.count - 1] += n
    }

    private static func makeOrigin(_ name: String) -> Origin {
        // yswift 0.2.1 keeps `Origin.init(String)` internal; `Origin` is
        // Codable over its byte payload, so decode it from JSON.
        let json = try! JSONSerialization.data(withJSONObject: ["origin": Array(name.utf8).map(Int.init)])
        return try! JSONDecoder().decode(Origin.self, from: json)
    }
}

/// Shared counter of yrs undo-stack items added (observer → replica).
final class ItemCounter: Sendable {
    let value = Mutex(0)
}

/// Opaque per-stack-item metadata required by yswift's generic undo
/// manager. Unused.
final class UndoMeta {}

/// Collects the editor edits yrs reports while a remote apply / undo is
/// running. The observer fires on yswift's transaction queue *while* the
/// main actor is blocked in `transactSync` (or inside the undo call), so
/// the lock is uncontended; it exists for the checker. Several
/// transactions (multi-item undo) concatenate: sequential edit lists
/// compose by concatenation.
final class DeltaCollector: Sendable {
    private struct State {
        var capturing = false
        var edits: [TextEdit] = []
    }
    private let state = Mutex(State())

    func begin() {
        state.withLock { $0 = State(capturing: true, edits: []) }
    }

    func end() -> [TextEdit] {
        state.withLock { s in
            let out = s.edits
            s = State()
            return out
        }
    }

    /// yswift hands inserted chunks over JSON-encoded (`"\"x\""`):
    /// decode the JSON string. Non-string embeds never occur in a
    /// markdown Y.Text; they would decode to an empty insert.
    static func decodeInsert(_ raw: String) -> String {
        guard raw.hasPrefix("\"") else { return raw }
        let data = Data(raw.utf8)
        if let s = try? JSONDecoder().decode(String.self, from: data) { return s }
        return raw
    }

    func record(_ changes: [YTextChange]) {
        let deltas: [TextDelta] = changes.map { change in
            switch change {
            case let .inserted(value, _): return .insert(Self.decodeInsert(value))
            case let .deleted(n): return .delete(Int(n))
            case let .retained(n, _): return .retain(Int(n))
            }
        }
        state.withLock { s in
            guard s.capturing else { return }
            s.edits += TextDelta.edits(from: deltas)
        }
    }
}

#else

/// visionOS: yswift ships no visionOS slice. The type exists so call
/// sites compile; `isSupported` is false and nothing constructs it —
/// `NoteSyncSession` is unavailable and server notes use the REST
/// 3-way `/diff {text, base_state}` path (`RemoteEditorState`).
public final class LumiCRDT {
    public static let isSupported = false
    public static let textName = "content"
    private init() {}
}

#endif
