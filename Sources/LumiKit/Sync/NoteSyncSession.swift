import Foundation
import Observation

#if canImport(YSwift)

/// One live CRDT session for one open server note
/// (CRDT-CLIENT-PROTOCOL §2). Owns the note's only replica for as long
/// as the note is open: reconnects reuse it (§5), refetches merge into
/// it (V8), and it is dropped only by `destroy()`.
///
/// State machine (§2.1): `connecting → syncing → live`, `live ↔
/// offline` on socket drops (still editable), terminal on fatal closes.
/// The editor is read-only until the first SyncStep2.
///
/// Main-actor isolated: local edits from the editor and remote frames
/// from the socket are applied on one serial executor, so the editor
/// buffer and the replica never interleave (§3.2).
///
/// **Offline replica** (§5 "if it persisted its doc locally… it MAY
/// restore that doc"; §11 Apple): with a `ReplicaBinding` the doc is
/// persisted after the first SyncStep2 and restored on the next open,
/// which starts editable in `offline` before any network. On connect the
/// session runs the lineage guard (`ReplicaLineage`) before sending
/// anything: the server's `crdt_epoch` (note lookup before dialing, then
/// the ws-ticket of each connection) decides when both sides know one;
/// otherwise `created_at` + the server SyncStep1's state-vector dominance.
/// A replica from another lineage is never merged (`.lineageChanged` +
/// `ReplicaConflict`, socket closed with client-side 4409). The epoch is
/// also checked on every reconnect of a live session, so an in-memory
/// doc is never merged into a note recreated while we were offline.
///
/// **Pending** (`hasPendingLocalChanges`): set by every local update,
/// persisted with the replica, cleared by an acknowledged round-trip —
/// after sending updates the session sends a SyncStep1 *probe*; the
/// server handles frames in order and persists each update before
/// reading the next frame, so the probe's SyncStep2 reply proves every
/// update sent before it reached the server.
@Observable
@MainActor
public final class NoteSyncSession: CollaborativeDocument, RemoteCursorSource, PresencePublishing {
    public let vaultID: UUID
    public let noteID: String

    public private(set) var phase: EditorSnapshot.Phase = .closed
    /// True once the first SyncStep2 arrived. Never flips back.
    public private(set) var hasSynced = false
    /// Y.Text was empty right after the first sync (§2.2.5 legacy note).
    public private(set) var emptyAtSync = false
    public private(set) var peers: [PeerPresence] = []
    public private(set) var reconnectStatus: ReconnectStatus?
    public private(set) var termination: SessionTermination?
    /// Local edits the server has not acknowledged yet (SPEC-LIVROS
    /// "Pendente"). Survives relaunch through the replica. §5: the doc is
    /// the queue — this is only the flag.
    public private(set) var hasPendingLocalChanges = false
    /// The session started from a persisted replica (editable offline
    /// before any server contact).
    public private(set) var restoredFromReplica = false
    /// Set when the persisted replica could not be merged (lineage
    /// changed, note deleted while edits were pending).
    public private(set) var replicaConflict: ReplicaConflict?
    /// Bumped on every text change (local or remote). Read-only views
    /// observe this through `text`.
    public private(set) var revision = 0
    /// Last transport-level problem worth surfacing ("cannot reach live
    /// editing"), nil when healthy.
    public private(set) var connectionNotice: String?
    /// A calm one-off notice about a remote update (CRDT protocol §15.3):
    /// a surrogate pair repaired, or an update quarantined. The host
    /// shows it as a toast; `serial` changes on every notice.
    public private(set) var remoteNotice: RemoteUpdateNotice?
    /// Set when the note answered 404 because it now lives under another
    /// id (`/changes` `reason: "rekeyed"`, SPEC-ENTERPRISE §8.8): the
    /// replica moved there and the host may reopen it.
    public private(set) var movedToNoteID: String?
    /// Its edits are on disk under that id.
    @ObservationIgnored private var savedAsMoved = false

    @ObservationIgnored public var changeHandler: ((DocumentChange) -> Void)?
    /// Called once when the session concludes the token is dead.
    @ObservationIgnored public var onUnauthorized: (() -> Void)?
    /// Called once when the replica could not be merged. The host saves
    /// the text as a recoverable copy and, for `.lineageChanged`,
    /// replaces this session with a fresh one.
    @ObservationIgnored public var onReplicaConflict: ((ReplicaConflict) -> Void)?
    /// The note has another id and its unsent edits could not go with it.
    @ObservationIgnored var onReplicaMoved: ((ReplicaStore.Move) -> Void)?

    @ObservationIgnored private var crdt: LumiCRDT
    /// `.read` (M2): a Viewer / mirror-book socket. Never editable, never
    /// sends an update (the server closes with 4403 `read_only`).
    public let mode: SyncMode
    /// A read session's doc was reset (1012 `mirror_rebuild`): the next
    /// SyncStep2 refills it and the editor resyncs.
    @ObservationIgnored private var rebuildPending = false
    @ObservationIgnored public let replica: ReplicaBinding?
    /// False while a restored replica's lineage is unproven.
    @ObservationIgnored private var lineageVerified = true
    @ObservationIgnored private var stampChecked = false
    @ObservationIgnored private var knownServerSV = StateVector()
    @ObservationIgnored private var noteCreatedAt: Date?
    /// Server lineage (`crdt_epoch`) this replica belongs to; nil until
    /// learnt (pre-epoch server / replica persisted before the upgrade).
    @ObservationIgnored public private(set) var crdtEpoch: String?
    /// Epoch of the current connection's ticket, adopted once the
    /// lineage is verified.
    @ObservationIgnored private var pendingEpoch: String?
    /// The current/last connection authenticated with a ws-ticket.
    @ObservationIgnored private var lastUsedTicket = false
    /// One re-mint after a 4401 on a ticket connection (stale ticket).
    @ObservationIgnored private var ticketRetried = false
    @ObservationIgnored private var localSeq = 0
    @ObservationIgnored private var ackedSeq = 0
    /// Outstanding SyncStep1 probes on the current socket, in send order.
    @ObservationIgnored private var probes: [(seq: Int, sv: StateVector, at: Date)] = []
    /// When the current socket opened, until the server's first SyncStep1.
    @ObservationIgnored private var joiningSince: Date?
    /// A probe with no answer for this long means that the line is dead,
    /// whatever the socket says. Twice as long after each time, up to 64
    /// times (16 min): the answer waits behind a SyncStep2 of up to 64 MiB,
    /// maybe on a slow line.
    @ObservationIgnored var probeTimeout: TimeInterval = 15
    @ObservationIgnored private var unansweredDrops = 0
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    /// Debounce between a local edit and its acknowledgement probe.
    @ObservationIgnored public var probeDelay: Double = 0.3
    @ObservationIgnored private let connector: any SyncConnector
    @ObservationIgnored private var awareness: AwarenessState
    @ObservationIgnored private var transport: (any SyncTransport)?
    @ObservationIgnored private var transportOpen = false
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var failedOpens = 0
    @ObservationIgnored private var destroyed = false
    @ObservationIgnored private var textCache: String?
    /// Consecutive never-opened attempts before probing auth (§5).
    @ObservationIgnored public var probeAfterFailures = 2
    /// Test seam: the reconnect delay for an attempt.
    @ObservationIgnored public var backoff: @Sendable (Int) -> Double = { SyncBackoff.delay(attempt: $0) }
    /// Delay after a 1008 policy close (per-user socket cap): 30–60 s.
    @ObservationIgnored public var policyBackoff: @Sendable (Int) -> Double = { _ in Double.random(in: 30...60) }
    @ObservationIgnored private var policyDrops = 0
    /// Delay after the server refused what was sent (1011, 1009) or could
    /// not say why a note is gone.
    @ObservationIgnored public var slowBackoff: @Sendable (Int) -> Double = { SyncBackoff.slow(attempt: $0) }
    /// Refusals since a connection last stayed open for `settleDelay` with
    /// nothing left unanswered.
    @ObservationIgnored private var refusedDrops = 0
    @ObservationIgnored private var isSettled = false
    /// Open for this long, a connection counts as good.
    @ObservationIgnored var settleDelay: Double = 10
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored public var tickInterval: Double = 3
    /// Remote carets (awareness `cursor`), resolved against the replica.
    @ObservationIgnored private let cursorFeed = RemoteCursorBroadcaster()
    @ObservationIgnored private var cursorStates: [PeerCursorState] = []
    @ObservationIgnored private var cursorResolveScheduled = false
    @ObservationIgnored let localUser: AwarenessUser?
    /// This account's `user.self` in this note.
    @ObservationIgnored private let selfMark: String?
    @ObservationIgnored private var wantedPresence: LocalPresence?
    @ObservationIgnored private var sentPresence: LocalPresence?
    @ObservationIgnored private var sentPresenceRevision = -1
    @ObservationIgnored private var lastPresenceAt = Date.distantPast
    @ObservationIgnored private var presenceScheduled = false

    public init(
        vaultID: UUID,
        noteID: String,
        connector: any SyncConnector,
        user: AwarenessUser?,
        awarenessClientID: UInt64 = AwarenessState.randomClientID(),
        replica: ReplicaBinding? = nil,
        mode: SyncMode = .edit
    ) {
        self.mode = mode
        self.vaultID = vaultID
        self.noteID = noteID
        self.connector = connector
        self.crdt = LumiCRDT()
        // Read sessions keep no offline replica (nothing to send, and a
        // mirror rebuild must be able to drop the doc).
        self.replica = mode == .read ? nil : replica
        self.awareness = AwarenessState(clientID: awarenessClientID)
        // Read sessions publish no presence (CRDT protocol §2.3).
        self.localUser = mode == .read ? nil : user
        // The server writes ids in lower case.
        self.selfMark = user?.selfMark(vaultID: vaultID.uuidString.lowercased(), noteID: noteID)
        if let user = localUser {
            _ = awareness.setLocal(user.stateJSON(selfMark: selfMark))
        }
        if let replica = self.replica {
            let crdt = self.crdt
            replica.stateProvider = { crdt.encodeStateAsUpdate() }
            if let stored = replica.restored { restore(stored) }
        }
    }

    /// Load a persisted replica into the (fresh) doc. It originated from
    /// the server, so it is a valid replica: editable at once, offline.
    private func restore(_ stored: StoredReplica) {
        do {
            for u in stored.updates { try crdt.applyRemote(update: u) }
        } catch {
            // Half a state is no state: start over from the server's.
            let fresh = LumiCRDT()
            crdt = fresh
            replica?.stateProvider = { fresh.encodeStateAsUpdate() }
            // An unsent edit may be in there.
            replica?.startOver(keeping: stored.meta.dirty)
            return
        }
        hasSynced = true
        restoredFromReplica = true
        lineageVerified = false
        knownServerSV = (try? StateVector(decoding: stored.meta.knownServerSV)) ?? StateVector()
        noteCreatedAt = stored.meta.noteCreatedAt
        crdtEpoch = ReplicaLineage.normalized(stored.meta.crdtEpoch)
        hasPendingLocalChanges = stored.meta.dirty
        // A pending flag from disk counts as one unacknowledged edit.
        localSeq = stored.meta.dirty ? 1 : 0
        phase = .offline
    }

    // MARK: - Lifecycle

    /// Start connecting. Idempotent.
    public func start() {
        guard !destroyed, connectTask == nil, transport == nil, termination == nil else { return }
        phase = hasSynced ? .offline : .connecting
        // Compact once on open: restored replicas get a fresh LRU stamp.
        if restoredFromReplica { replica?.checkpoint() }
        attempt += 1
        connectTask = Task { [weak self] in await self?.connect() }
        startTicking()
    }

    /// Tear down: announce leaving, close the socket, drop the replica
    /// (provider first, then the doc — §2.2.1). Not restartable.
    public func destroy() {
        guard !destroyed else { return }
        destroyed = true
        if transportOpen, let transport {
            transport.send(YProtocol.encodeAwareness(awareness.setLocal(nil)))
        }
        connectTask?.cancel()
        connectTask = nil
        tickTask?.cancel()
        tickTask = nil
        probeTask?.cancel()
        probeTask = nil
        settleTask?.cancel()
        settleTask = nil
        if replicaConflict == nil { replica?.close() }
        transport?.close()
        transport = nil
        transportOpen = false
        changeHandler = nil
        phase = .closed
        reconnectStatus = nil
        peers = []
        cursorStates = []
        cursorFeed.send(.empty)
    }

    public var isDestroyed: Bool { destroyed }

    /// Write unsent edits to this device now. False: they are only here.
    public func saveUnsent() -> Bool {
        guard hasPendingLocalChanges, !destroyed, replicaConflict == nil, !savedAsMoved else { return true }
        return replica?.checkpoint() ?? true
    }

    // MARK: - RemoteCursorSource

    public var currentRemoteCursors: RemoteCursorUpdate {
        RemoteCursorUpdate(cursors: cursorFeed.last.cursors, moved: [])
    }

    public func observeRemoteCursors(_ handler: @escaping @MainActor (RemoteCursorUpdate) -> Void) -> RemoteCursorObservation {
        cursorFeed.observe(handler)
    }

    // MARK: - CollaborativeDocument

    public var text: String {
        _ = revision
        if let textCache { return textCache }
        let t = crdt.text
        textCache = t
        return t
    }

    public var isEditable: Bool {
        mode == .edit && hasSynced && !destroyed && termination != .forbidden && termination != .notFound
            && termination != .lineageChanged && termination != .accessLost
            && termination != .unexplained
    }

    public func applyLocal(_ edits: [TextEdit]) {
        applyLocal(edits, origin: .editor)
    }

    /// A planned op (SPEC-OPS §11): one `lumi:op` transaction.
    public func applyOp(_ edits: [TextEdit]) {
        applyLocal(edits, origin: .op)
    }

    /// An accepted AI proposal: one `ai:mac` transaction.
    public func applyAI(_ edits: [TextEdit]) {
        applyLocal(edits, origin: .ai)
    }

    private func applyLocal(_ edits: [TextEdit], origin: LumiCRDT.LocalOrigin) {
        guard isEditable else { return }
        let result = crdt.applyLocal(edits, origin: origin)
        if !result.applied {
            changed()
            changeHandler?(.resync(crdt.text))
        }
        guard !result.update.isEmpty else { return }
        changed()
        noteLocalUpdate(result.update)
        shiftCursors(through: edits)
    }

    /// Bookkeeping for every update this replica authored.
    private func noteLocalUpdate(_ update: Data) {
        localSeq += 1
        hasPendingLocalChanges = true
        replica?.recordLocal(update)
        persistState()
        sendSyncUpdate(update)
        scheduleProbe()
    }

    @discardableResult
    public func undo() -> Bool {
        guard isEditable, let change = crdt.undo() else { return false }
        deliverUndo(change)
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard isEditable, let change = crdt.redo() else { return false }
        deliverUndo(change)
        return true
    }

    public func breakUndoGroup() {
        crdt.breakUndoGroup()
    }

    private func deliverUndo(_ change: ReplicaChange) {
        if !change.edits.isEmpty {
            changed()
            changeHandler?(.undo(change.edits))
        }
        if !change.update.isEmpty { noteLocalUpdate(change.update) }
        shiftCursors(through: change.edits)
    }

    // MARK: - Explicit actions

    /// Legacy uninitialised note (§2.2.5): "Load file contents". Only
    /// when live and the replica is empty.
    @discardableResult
    public func initialiseFromFile(_ body: String) -> Bool {
        guard mode == .edit, hasSynced, phase == .live, crdt.length == 0,
              let update = crdt.initialiseFromFile(body)
        else { return false }
        emptyAtSync = false
        changed()
        changeHandler?(.remote([TextEdit(location: 0, length: 0, replacement: body)]))
        noteLocalUpdate(update)
        return true
    }

    /// Pull-to-refresh (§5): merge the REST snapshot's full `state` into
    /// the kept replica. Never replaces the doc (V8).
    public func mergeSnapshotState(_ state: Data, crdtEpoch serverEpoch: String? = nil) {
        // A restored replica merges nothing until the lineage guard
        // passed on the socket: the REST state may be another lineage.
        guard !destroyed, hasSynced, lineageVerified, !state.isEmpty else { return }
        // A snapshot of another lineage is never merged (the socket's
        // epoch check reports the conflict).
        guard ReplicaLineage.compareEpoch(replica: crdtEpoch, server: serverEpoch) != .changed else { return }
        applyRemoteUpdate(state)
    }

    // MARK: - Connection

    private func connect() async {
        // Lineage stamp before any frame of a persisted replica is sent.
        if replica != nil, !stampChecked {
            switch await connector.noteLineage(vaultID: vaultID, noteID: noteID) {
            case .note(let stamp, let epoch):
                guard !destroyed, !Task.isCancelled else { return }
                var mismatch = false
                switch ReplicaLineage.compareEpoch(replica: crdtEpoch, server: epoch) {
                case .changed:
                    mismatch = true
                case .same:
                    // Epoch decides alone: no state-vector check needed.
                    lineageVerified = true
                case .unknown:
                    if !lineageVerified, let mine = noteCreatedAt, let stamp,
                       !ReplicaLineage.sameStamp(mine, stamp) {
                        mismatch = true
                    }
                }
                if mismatch {
                    connectTask = nil
                    replicaMismatch(.lineageChanged)
                    return
                }
                if let stamp { noteCreatedAt = stamp }
                stampChecked = true
                persistState()
            case .notFound:
                guard !destroyed, !Task.isCancelled else { return }
                connectTask = nil
                await noteGone()
                return
            case .unauthorized:
                guard !destroyed, !Task.isCancelled else { return }
                connectTask = nil
                terminate(.unauthorized)
                return
            case .forbidden:
                guard !destroyed, !Task.isCancelled else { return }
                connectTask = nil
                terminate(.forbidden)
                return
            case .unavailable:
                guard !destroyed, !Task.isCancelled else { return }
                connectTask = nil
                await handleDrop(code: nil, opened: false)
                return
            case .unsupported:
                stampChecked = true
            }
        }
        let transport: any SyncTransport
        do {
            transport = try await connector.connect(vaultID: vaultID, noteID: noteID, mode: mode)
        } catch {
            guard !destroyed, !Task.isCancelled else { return }
            connectTask = nil
            switch error {
            case .unauthorized: terminate(.unauthorized)
            case .forbidden: terminate(.forbidden)
            case .notConfigured: terminate(.notConfigured)
            case .notFound: await noteGone()
            case .transient: await handleDrop(code: nil, opened: false)
            }
            return
        }
        guard !destroyed, !Task.isCancelled else {
            transport.close()
            return
        }
        lastUsedTicket = transport.usedTicket
        // The ticket names the lineage of the doc this socket joins.
        let ticketEpoch = ReplicaLineage.normalized(transport.crdtEpoch)
        switch ReplicaLineage.compareEpoch(replica: crdtEpoch, server: ticketEpoch) {
        case .changed:
            connectTask = nil
            transport.close(code: ReplicaLineage.closeLineageChanged, reason: "lineage changed")
            replicaMismatch(.lineageChanged)
            return
        case .same:
            lineageVerified = true
        case .unknown:
            break
        }
        pendingEpoch = ticketEpoch
        if lineageVerified { adoptPendingEpoch() }
        self.transport = transport
        var opened = false
        var closeCode: Int?
        for await event in transport.events {
            guard !destroyed, self.transport === transport else { break }
            switch event {
            case .opened:
                opened = true
                didOpen(transport)
            case .message(let frame):
                if !opened {
                    opened = true
                    didOpen(transport)
                }
                handleFrame(frame, from: transport)
            case .closed(let code, _):
                closeCode = code
            }
        }
        guard !destroyed, self.transport === transport else { return }
        self.transport = nil
        transportOpen = false
        probes.removeAll()
        connectTask = nil
        await handleDrop(code: closeCode, opened: opened)
    }

    private func didOpen(_ transport: any SyncTransport) {
        transportOpen = true
        failedOpens = 0
        joiningSince = Date()
        // The wait starts over only for a connection that is good: a server
        // that accepts and closes would be dialled ten times a second.
        settleTask?.cancel()
        let delay = settleDelay
        settleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.destroyed, self.transport === transport else { return }
            self.isSettled = true
            self.connectionIsGood()
            self.forgetRefusals()
        }
        reconnectStatus = nil
        // The same frame may be refused again in a moment: said until not.
        connectionNotice = refusedDrops > 1 ? L("sync.notice.refused") : nil
        if !hasSynced { phase = .syncing }
        // Our Step1 waits for the server's (always the first frame on
        // join): a restored replica must pass the lineage guard before
        // the server learns anything about it. Awareness is ephemeral and
        // carries no document state.
        if awareness.localJSON != nil {
            transport.send(YProtocol.encodeAwareness(awareness.localUpdate()))
        }
        transport.send(YProtocol.encodeQueryAwareness())
    }

    private func forgetRefusals() {
        guard isSettled, probes.isEmpty, refusedDrops > 0 else { return }
        if refusedDrops > 1 { connectionNotice = nil }
        refusedDrops = 0
    }

    private func connectionIsGood() {
        attempt = 0
        policyDrops = 0
    }

    private func handleDrop(code: Int?, opened: Bool, slowly: Bool = false) async {
        guard !destroyed else { return }
        settleTask?.cancel()
        settleTask = nil
        isSettled = false
        joiningSince = nil
        awareness.clearRemotes()
        peers = []
        cursorStates = []
        cursorFeed.send(.empty)
        switch code {
        case 4401:
            // A ticket connection may just have presented a stale ticket
            // (lineage changed between mint and redeem): re-mint once. A
            // dead session then fails at the ticket endpoint (401).
            if lastUsedTicket && !ticketRetried {
                ticketRetried = true
            } else {
                terminate(.unauthorized)
                return
            }
        // Read sockets: 4403 `read_only` is terminal (never a reconnect
        // loop); edit sockets: no note.edit.
        case 4403: terminate(.forbidden); return
        case 1012 where mode == .read:
            // 1012 `mirror_rebuild`: the mirror rebuilt a diverged note
            // (same epoch). Never merge the old doc into it: join empty
            // again and resync the view on the next SyncStep2.
            resetForRebuild()
        case 4404: await noteGone(); return
        // 4410 `access_lost` (SPEC-ENTERPRISE §8.8): terminal, no copy.
        case Self.closeAccessLost: loseAccess(); return
        case 1008:
            // Policy close: the server's per-user socket cap. Not final —
            // another window / device closing frees a slot. Retry slowly
            // (30–60 s) and say why instead of a silently dead view.
            policyDrops += 1
            phase = hasSynced ? .offline : .connecting
            connectionNotice = L("sync.notice.too_many")
            let delay = policyBackoff(policyDrops)
            reconnectStatus = ReconnectStatus(attempt: attempt + 1, delaySeconds: delay, scheduledAt: Date())
            connectTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                guard let self, !Task.isCancelled, !self.destroyed else { return }
                await self.connect()
            }
            return
        default: break
        }
        phase = hasSynced ? .offline : .connecting
        if !opened {
            failedOpens += 1
            if failedOpens >= probeAfterFailures {
                failedOpens = 0
                switch await connector.probeAuth() {
                case .unauthorized:
                    terminate(.unauthorized)
                    return
                case .ok:
                    connectionNotice = L("sync.notice.unreachable")
                case .unknown:
                    break
                }
                guard !destroyed else { return }
            }
        }
        attempt += 1
        // 1011: it could not take a frame; 1009: the frame was too big. The
        // same one goes again on the next join.
        let isRefusal = code == 1011 || code == 1009
        if isRefusal {
            refusedDrops += 1
            if refusedDrops > 1 { connectionNotice = L("sync.notice.refused") }
        }
        let delay = isRefusal ? slowBackoff(refusedDrops) : slowly ? slowBackoff(attempt) : backoff(attempt)
        reconnectStatus = ReconnectStatus(attempt: attempt, delaySeconds: delay, scheduledAt: Date())
        connectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.destroyed else { return }
            await self.connect()
        }
    }

    private func resetForRebuild() {
        let shown = text
        crdt = LumiCRDT()
        knownServerSV = StateVector()
        probes.removeAll()
        rebuildPending = true
        // Keep showing the old text until the rebuilt doc arrives.
        textCache = shown
    }

    /// Server close code: the note is no longer visible to this user
    /// (SPEC-ENTERPRISE §8.8, CRDT-CLIENT-PROTOCOL §5 amendment).
    public static let closeAccessLost = 4410

    /// How far the note's book was read (its cursor), set by the store.
    @ObservationIgnored var bookSeq: (() -> Int64?)?

    /// 4404 / lineage probe 404: the note is gone. What is here goes only for
    /// a reason that is newer than what was seen of the note: when the
    /// `/changes` tombstone says it was really deleted, pending edits become
    /// a recoverable copy (T24); a note hidden by a folder rule leaves
    /// nothing behind, and a rekeyed one keeps its replica under the new id.
    /// With no such reason it stays where it is, sent or not: after a restore
    /// it may be the only copy. No answer at all is asked for again.
    private func noteGone() async {
        let seen = replica?.meta.seenSeq, bookAt = bookSeq?()
        guard hasPendingLocalChanges || (hasSynced && replica != nil) else {
            replica?.discard()
            terminate(.notFound)
            return
        }
        let reason = await connector.noteGoneReason(vaultID: vaultID, noteID: noteID, newerThan: seen, bookAt: bookAt)
        guard !destroyed, termination == nil else { return }
        if reason == .listed {
            // It is there for the list: asked again, as after a dropped line.
            await handleDrop(code: nil, opened: false)
            return
        }
        if reason == .unanswered {
            await handleDrop(code: nil, opened: false, slowly: true)
            return
        }
        if reason == .restored { serverLacksNote() }
        switch reason {
        case .deleted:
            // Drop the files before telling the host, which may open a
            // new session for the same key right away.
            replica?.discard()
            if hasPendingLocalChanges { reportConflict(.noteDeleted) }
            terminate(.notFound)
        case .rekeyed(let newID):
            moveReplica(to: newID)
            terminate(.notFound)
        case .hidden:
            loseAccess()
        case .unknown, .unanswered, .listed, .restored:
            replica?.checkpoint()
            terminate(.unexplained)
        }
    }

    var seen: NoteSeen { NoteSeen(book: replica?.meta.seenSeq, own: replica?.meta.changeSeq) }

    /// `/changes` listed the note with this `change_seq`.
    func sawChange(_ seq: Int64) { replica?.sawChange(max(seen.own ?? 0, seq)) }

    /// The numbers of a server that went back start over from its head.
    func wasSeen(atMost head: Int64) {
        if let book = seen.book, book > head { replica?.saw(head) }
        if let own = seen.own, own > head { replica?.sawChange(head) }
    }

    /// The server lost the note in a restore: what is here counts as not
    /// sent, so nothing that clears away copies of its text takes it.
    func serverLacksNote() {
        guard !destroyed, termination == nil, hasSynced, mode == .edit, replica != nil, !hasPendingLocalChanges else { return }
        localSeq += 1
        hasPendingLocalChanges = true
        persistState()
    }

    /// The note is no longer visible to this user (4410, a `hidden`
    /// tombstone, or a folder change that removed it from the book's
    /// list): drop the doc and its offline replica, make no conflict
    /// copy, offer nothing for export, never reconnect. Idempotent.
    public func loseAccess() {
        guard !destroyed, termination != .accessLost else { return }
        // Edits typed a moment ago may be in memory only.
        if hasPendingLocalChanges, let replica { replica.store.noteUnsentRemoved(replica.key) }
        replica?.discard(andAside: true)
        forgetDoc()
    }

    /// Nobody can say yet whether this user may still see the note: it
    /// closes as in `loseAccess`, but what was not sent is on disk first,
    /// for `ReplicaStore.withhold`. False: it could not be written, so the
    /// note stays open.
    @discardableResult
    func withdraw() -> Bool {
        guard !destroyed, termination != .accessLost else { return true }
        guard saveUnsent() else { return false }
        if replicaConflict == nil, !savedAsMoved { replica?.close() }
        forgetDoc()
        return true
    }

    private func forgetDoc() {
        // A reconnect scheduled by an earlier drop must not dial again.
        connectTask?.cancel()
        hasPendingLocalChanges = false
        localSeq = 0
        ackedSeq = 0
        probes.removeAll()
        probeTask?.cancel()
        probeTask = nil
        crdt = LumiCRDT()
        knownServerSV = StateVector()
        awareness.clearRemotes()
        peers = []
        cursorStates = []
        cursorFeed.send(.empty)
        changed()
        changeHandler?(.resync(""))
        terminate(.accessLost)
    }

    /// `/changes` says that this note has another id, and its old one is
    /// another note's now: as when the server closes it.
    func wasRekeyed(to newID: String) {
        guard !destroyed, termination == nil, hasSynced, replica != nil else { return }
        connectTask?.cancel()
        moveReplica(to: newID)
        terminate(.notFound)
    }

    /// Rekeyed note: persist the current doc (pending edits included)
    /// under the new id and drop the old key. Same server lineage rules
    /// apply when it is opened there (the epoch check still runs).
    private func moveReplica(to newID: String) {
        guard let replica else { return }
        var meta = replica.meta
        meta.dirty = hasPendingLocalChanges
        meta.lastAccess = Date()
        replica.close()
        let went = replica.store.move(meta, state: crdt.encodeStateAsUpdate(), from: replica.key, to: newID)
        savedAsMoved = went != .stuck
        movedToNoteID = newID
        onReplicaMoved?(went)
    }

    /// The persisted replica belongs to another lineage: never merge.
    /// `isAhead`: its text may be nowhere else, sent before or not.
    private func replicaMismatch(_ reason: ReplicaConflict.Reason, isAhead: Bool = false) {
        transport?.close(code: ReplicaLineage.closeLineageChanged, reason: "lineage changed")
        transport = nil
        transportOpen = false
        probes.removeAll()
        replica?.discard()
        terminate(.lineageChanged)
        reportConflict(reason, isAhead: isAhead)
    }

    private func reportConflict(_ reason: ReplicaConflict.Reason, isAhead: Bool = false) {
        guard replicaConflict == nil else { return }
        let conflict = ReplicaConflict(
            reason: reason, vaultID: vaultID, noteID: noteID, text: crdt.text,
            hadPendingChanges: hasPendingLocalChanges || isAhead,
            title: replica?.meta.title, path: replica?.meta.path, crdtEpoch: crdtEpoch)
        replicaConflict = conflict
        onReplicaConflict?(conflict)
    }

    private func terminate(_ reason: SessionTermination) {
        termination = reason
        settleTask?.cancel()
        settleTask = nil
        joiningSince = nil
        transport?.close()
        transport = nil
        transportOpen = false
        connectTask = nil
        reconnectStatus = nil
        phase = hasSynced && reason != .notFound && reason != .lineageChanged && reason != .accessLost && reason != .unexplained
            ? .offline : .closed
        if reason == .unauthorized { onUnauthorized?() }
    }

    // MARK: - Frames

    private func handleFrame(_ frame: Data, from transport: any SyncTransport) {
        guard let msg = try? YProtocol.decode(frame) else { return }
        switch msg.type {
        case YProtocol.messageSync:
            switch msg.syncSub {
            case YProtocol.syncStep1:
                let serverSV = try? StateVector(decoding: msg.body)
                ticketRetried = false
                joiningSince = nil
                if !lineageVerified {
                    guard let serverSV else {
                        transport.close() // malformed: retry the join
                        return
                    }
                    guard ReplicaLineage.sameLineage(serverSV: serverSV, acknowledged: knownServerSV) else {
                        // No epoch says whether it is another history.
                        let mine = (try? StateVector(decoding: crdt.stateVector())) ?? knownServerSV
                        replicaMismatch(.lineageChanged, isAhead: ReplicaLineage.isAhead(mine, of: serverSV))
                        return
                    }
                    lineageVerified = true
                    adoptPendingEpoch()
                }
                if let serverSV {
                    knownServerSV = knownServerSV.merged(with: serverSV)
                    persistState()
                }
                // Server asks what we have that it lacks — including
                // every offline edit (V11). Empty doc → `[0,0]`.
                // A read socket never sends document state.
                if mode == .edit, let diff = try? crdt.encodeDiff(againstStateVector: msg.body) {
                    transport.send(YProtocol.encodeSyncStep2(update: diff))
                }
                // Then our Step1: the server's Step2 reply both fills us
                // in and acknowledges the Step2 we just sent.
                sendProbe()
            case YProtocol.syncStep2:
                guard lineageVerified else { return }
                applyRemoteUpdate(msg.body)
                if rebuildPending {
                    // The mirror rebuilt this note: show its doc as is.
                    rebuildPending = false
                    textCache = nil
                    changed()
                    changeHandler?(.resync(crdt.text))
                }
                acknowledgeProbe()
                if !hasSynced {
                    hasSynced = true
                    emptyAtSync = crdt.length == 0
                    // First sync: the replica now originates from the
                    // server and may be persisted.
                    replica?.checkpoint()
                }
                phase = .live
                // A caret reported before the first sync goes out now.
                if sentPresence == nil { schedulePresenceFlush() }
            case YProtocol.syncUpdate:
                guard lineageVerified else { return }
                applyRemoteUpdate(msg.body)
            default:
                break
            }
        case YProtocol.messageAwareness:
            let (changed, reply) = awareness.apply(msg.body)
            if let reply { transport.send(YProtocol.encodeAwareness(reply)) }
            if changed { awarenessChanged() }
        case YProtocol.messageQueryAwareness:
            transport.send(YProtocol.encodeAwareness(awareness.fullUpdate()))
        case YProtocol.messageAuth:
            if msg.syncSub == YProtocol.authPermissionDenied { terminate(.forbidden) }
        default:
            break
        }
    }

    private func applyRemoteUpdate(_ update: Data) {
        let repairedBefore = crdt.repairedSurrogatePairs
        let edits: [TextEdit]
        do {
            edits = try crdt.applyRemote(update: update)
        } catch LumiCRDT.RemoteUpdateError.quarantined {
            // Never handed to yrs, never persisted; the next SyncStep2
            // (reconnect / probe) offers it again.
            noteRemote(.quarantined)
            return
        } catch {
            return
        }
        if crdt.repairedSurrogatePairs > repairedBefore { noteRemote(.splitPairRepaired) }
        // Refilling a rebuilt doc: the editor resyncs once on Step2.
        if rebuildPending { return }
        if hasSynced { replica?.recordRemote(update) }
        guard !edits.isEmpty else { return }
        // A peer filled the legacy-empty doc (their "Load file
        // contents"): recovery no longer applies. Leaving the flag set
        // would keep structured views on the REST preview and offer a
        // second initialise — a duplicated body if it ever raced.
        if emptyAtSync, crdt.length > 0 { emptyAtSync = false }
        changed()
        changeHandler?(.remote(edits))
        if !cursorStates.isEmpty { scheduleCursorResolve() }
    }

    private func noteRemote(_ kind: RemoteUpdateNotice.Kind) {
        remoteNotice = RemoteUpdateNotice(kind: kind, serial: (remoteNotice?.serial ?? 0) + 1)
    }

    // MARK: - Acknowledgement probes

    private func scheduleProbe() {
        guard transportOpen, lineageVerified, probeTask == nil else { return }
        let delay = probeDelay
        probeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.probeTask = nil
            self.sendProbe()
        }
    }

    /// SyncStep1 whose Step2 reply acknowledges everything sent before it.
    private func sendProbe() {
        guard transportOpen, let transport, lineageVerified else { return }
        let sv = crdt.stateVector()
        probes.append((localSeq, (try? StateVector(decoding: sv)) ?? StateVector(), Date()))
        transport.send(YProtocol.encodeSyncStep1(stateVector: sv))
    }

    private func acknowledgeProbe() {
        guard !probes.isEmpty else { return }
        let probe = probes.removeFirst()
        unansweredDrops = 0
        connectionIsGood()
        forgetRefusals()
        ackedSeq = max(ackedSeq, probe.seq)
        knownServerSV = knownServerSV.merged(with: probe.sv)
        hasPendingLocalChanges = localSeq > ackedSeq
        replica?.saw(bookSeq?())
        persistState()
    }

    /// Record the current connection's epoch once the lineage is proven
    /// (fresh sessions at once; restored pre-epoch replicas after the
    /// fallback check), so later checks are exact.
    private func adoptPendingEpoch() {
        guard crdtEpoch == nil, let e = pendingEpoch else { return }
        crdtEpoch = e
        persistState()
    }

    private func persistState() {
        replica?.recordState(dirty: hasPendingLocalChanges, knownServerSV: knownServerSV.encoded(),
                             noteCreatedAt: noteCreatedAt, crdtEpoch: crdtEpoch)
    }

    private func sendSyncUpdate(_ update: Data) {
        guard transportOpen, let transport else { return }
        transport.send(YProtocol.encodeSyncUpdate(update: update))
    }

    private func changed() {
        textCache = nil
        revision &+= 1
    }

    // MARK: - Awareness ticking

    private func startTicking() {
        guard tickTask == nil else { return }
        let interval = tickInterval
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let self, !self.destroyed else { return }
                self.tick(now: Date())
            }
        }
    }

    /// Renew our awareness state and expire silent peers. Internal for
    /// tests.
    func tick(now: Date) {
        if transportOpen, let transport, let since = probes.first?.at ?? joiningSince,
           now.timeIntervalSince(since) > probeTimeout * pow(2, Double(min(unansweredDrops, 6))) {
            unansweredDrops += 1
            // The connection's loop sees the end, and dials again.
            transport.close()
            return
        }
        let (renewal, changed) = awareness.tick(now: now)
        if let renewal, transportOpen, let transport {
            transport.send(YProtocol.encodeAwareness(renewal))
        }
        if changed { awarenessChanged() }
    }

    // MARK: - Remote cursors

    private func awarenessChanged() {
        let p = awareness.peers
        if p != peers { peers = p }
        // A peer may have just arrived: it needs our caret.
        if wantedPresence != sentPresence || revision != sentPresenceRevision { schedulePresenceFlush() }
        let states = awareness.peerCursors
        guard states != cursorStates else { return }
        cursorStates = states
        scheduleCursorResolve()
    }

    /// Coalesce resolutions (one state read per main-actor turn).
    private func scheduleCursorResolve() {
        guard !cursorResolveScheduled else { return }
        cursorResolveScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.cursorResolveScheduled = false
            self.resolveCursors()
        }
    }

    /// Resolve every peer's relative positions against the replica.
    /// Internal for tests.
    func resolveCursors() {
        guard !destroyed else { return }
        guard hasSynced, !cursorStates.isEmpty else {
            cursorFeed.send(RemoteCursorUpdate(cursors: [], moved: []))
            return
        }
        var positions: [YRelativePosition] = []
        for s in cursorStates { positions += [s.anchor, s.head] }
        let resolved = crdt.resolve(positions)
        let length = crdt.length
        let previous = Dictionary(cursorFeed.last.cursors.map { ($0.clientID, $0) }, uniquingKeysWith: { a, _ in a })
        var cursors: [RemoteCursor] = []
        var moved = Set<UInt64>()
        for (i, s) in cursorStates.enumerated() {
            let id = s.peer.clientID
            let prev = previous[id]
            // An unresolvable position (deleted character, update not
            // received yet) keeps its last place.
            guard let a = resolved[2 * i] ?? prev?.anchor, let h = resolved[2 * i + 1] ?? prev?.head else { continue }
            let c = RemoteCursor(clientID: id, name: s.peer.name, color: s.peer.color, colorLight: s.colorLight,
                                 anchor: min(max(0, a), length), head: min(max(0, h), length), mode: s.mode,
                                 isOwn: selfMark != nil && s.peer.selfMark == selfMark)
            if prev?.anchor != c.anchor || prev?.head != c.head || prev?.mode != c.mode { moved.insert(id) }
            cursors.append(c)
        }
        cursorFeed.send(RemoteCursorUpdate(cursors: cursors, moved: moved))
    }

    /// The local user edited: shift carets without animation (and
    /// without cloning the doc — this is the typing path).
    private func shiftCursors(through edits: [TextEdit]) {
        let last = cursorFeed.last
        guard !last.cursors.isEmpty, !edits.isEmpty else { return }
        let sticks = Dictionary(cursorStates.map { ($0.peer.clientID, ($0.anchor.sticksLeft, $0.head.sticksLeft)) },
                                uniquingKeysWith: { a, _ in a })
        cursorFeed.send(RemoteCursorUpdate(cursors: RemoteCursorMath.map(last.cursors, through: edits, sticksLeft: sticks),
                                           moved: []))
    }

    /// The awareness clientID this session announces (tests / debugging).
    public var awarenessClientID: UInt64 { awareness.clientID }
    /// The local awareness state as sent (tests).
    var awarenessLocalJSONForTests: String? { awareness.localJSON }

    // MARK: - Local presence (caret + mode, CRDT protocol §4.5)

    /// Mode / caret changes reach awareness at most this often; the
    /// latest value always lands.
    nonisolated static let presenceThrottle: TimeInterval = 0.1

    private struct LocalPresence: Equatable {
        var anchor: Int
        var head: Int
        var mode: PeerMode
    }

    /// The local editor's selection and mode. Cheap and safe on the
    /// typing path: it only records the wish. The relative positions
    /// are computed later on the main run loop (trailing, at most every
    /// `presenceThrottle`), and not at all while no peer is present —
    /// a peer arriving gets the latest caret then.
    public func publishPresence(anchor: Int, head: Int, mode: PeerMode) {
        guard localUser != nil, !destroyed else { return }
        wantedPresence = LocalPresence(anchor: anchor, head: head, mode: mode)
        schedulePresenceFlush()
    }

    private var hasPresencePeers: Bool { !awareness.remoteStates.isEmpty }

    private func schedulePresenceFlush() {
        guard !presenceScheduled, hasPresencePeers, wantedPresence != nil else { return }
        presenceScheduled = true
        let wait = max(0, lastPresenceAt.addingTimeInterval(Self.presenceThrottle).timeIntervalSinceNow)
        Task { @MainActor [weak self] in
            // Always after the current event (the keystroke) finishes.
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) } else { await Task.yield() }
            guard let self else { return }
            self.presenceScheduled = false
            self.flushPresence()
        }
    }

    /// Send the wanted presence now (tests call it directly).
    func flushPresence(now: Date = Date()) {
        guard let user = localUser, !destroyed, hasSynced, hasPresencePeers, let want = wantedPresence else { return }
        guard want != sentPresence || revision != sentPresenceRevision else { return }
        let rel = crdt.relativePositions(at: [want.anchor, want.head])
        guard let a = rel[0], let h = rel[1] else { return }
        sentPresence = want
        sentPresenceRevision = revision
        lastPresenceAt = now
        let update = awareness.setLocal(user.stateJSON(selfMark: selfMark, cursor: (a, h), mode: want.mode), now: now)
        if transportOpen, let transport { transport.send(YProtocol.encodeAwareness(update)) }
    }
}

#endif
