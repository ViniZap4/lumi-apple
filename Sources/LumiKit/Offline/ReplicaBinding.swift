import Foundation

/// Persistence of one open note's replica (`NoteSyncSession`'s side of the
/// `ReplicaStore`). Incremental updates are buffered and appended to the
/// log after a short debounce; the log is compacted into a fresh snapshot
/// (`encodeStateAsUpdate`) when it grows, on the first sync and when the
/// session ends.
///
/// Rule (CRDT-CLIENT-PROTOCOL §5 / §11): nothing is persisted before the
/// first SyncStep2 of a fresh replica — a replica on disk always
/// originated from the server, so it is valid to restore and edit
/// offline, and is never rebuilt from text.
@MainActor
public final class ReplicaBinding {
    public let store: ReplicaStore
    public let key: ReplicaKey
    /// What was on disk when the binding was made (nil = fresh replica).
    public let restored: StoredReplica?
    public private(set) var meta: ReplicaMeta

    /// Debounce before buffered records hit the log.
    public var flushDelay: Double = 0.3
    /// Compact once the log passes this many bytes.
    public var compactThreshold = 256 << 10
    /// Supplies the full doc state for compaction (set by the session).
    public var stateProvider: (() -> Data)?

    private var buffer: [ReplicaLogRecord] = []
    private var flushTask: Task<Void, Never>?
    private var persisted: Bool
    private var closed = false { didSet { if closed { hold = nil } } }
    private var hold: ReplicaStore.Hold?

    public init(store: ReplicaStore, key: ReplicaKey, title: String? = nil, path: String? = nil) {
        self.store = store
        self.key = key
        let (hold, restored) = store.hold(key)
        self.hold = hold
        self.restored = restored
        var meta = restored?.meta ?? ReplicaMeta(key: key)
        if let title, !title.isEmpty { meta.title = title }
        if let path, !path.isEmpty { meta.path = path }
        meta.lastAccess = Date()
        self.meta = meta
        self.persisted = restored != nil
    }

    /// True once a snapshot exists on disk.
    public var isPersisted: Bool { persisted }

    // MARK: Recording

    public func recordLocal(_ update: Data) {
        guard persisted, !update.isEmpty else { return }
        meta.dirty = true
        enqueue(.local(update))
    }

    public func recordRemote(_ update: Data) {
        guard persisted, !update.isEmpty else { return }
        enqueue(.remote(update))
    }

    /// The note is there now, with the book read up to `seq`; also lower,
    /// after a server that went back.
    func saw(_ seq: Int64?) {
        guard let seq, seq != meta.seenSeq else { return }
        recordState(dirty: meta.dirty, knownServerSV: meta.knownServerSV, noteCreatedAt: nil, seenSeq: seq)
    }

    /// `/changes` listed the note with this `change_seq`; lower only after a
    /// server that went back.
    func sawChange(_ seq: Int64) {
        guard seq != meta.changeSeq else { return }
        recordState(dirty: meta.dirty, knownServerSV: meta.knownServerSV, noteCreatedAt: nil, changeSeq: seq)
    }

    public func recordState(dirty: Bool, knownServerSV: Data, noteCreatedAt: Date?, crdtEpoch: String? = nil, seenSeq: Int64? = nil, changeSeq: Int64? = nil) {
        let next = ReplicaState(dirty: dirty, knownServerSV: knownServerSV,
                                noteCreatedAt: noteCreatedAt ?? meta.noteCreatedAt,
                                crdtEpoch: crdtEpoch ?? meta.crdtEpoch, seenSeq: seenSeq ?? meta.seenSeq,
                                changeSeq: changeSeq ?? meta.changeSeq)
        let cur = ReplicaState(dirty: meta.dirty, knownServerSV: meta.knownServerSV,
                               noteCreatedAt: meta.noteCreatedAt, crdtEpoch: meta.crdtEpoch, seenSeq: meta.seenSeq,
                               changeSeq: meta.changeSeq)
        guard next != cur else { return }
        meta.dirty = next.dirty
        meta.knownServerSV = next.knownServerSV
        meta.noteCreatedAt = next.noteCreatedAt
        meta.crdtEpoch = next.crdtEpoch
        meta.seenSeq = next.seenSeq
        meta.changeSeq = next.changeSeq
        guard persisted else { return }
        enqueue(.state(next))
    }

    // MARK: Writing

    /// Write a compacted snapshot now (first sync, close, big log).
    /// False: it could not be written, so the edits are only in memory.
    @discardableResult
    public func checkpoint() -> Bool {
        guard !closed else { return false }
        guard let state = stateProvider?() else { return true }
        flushTask?.cancel()
        flushTask = nil
        buffer.removeAll()
        meta.lastAccess = Date()
        do {
            try store.save(meta, state: state)
            persisted = true
            return true
        } catch {
            // Disk full / protected data unavailable: keep running in
            // memory; the next checkpoint retries.
            return false
        }
    }

    /// Append buffered records; compact when the log grew too big.
    public func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard persisted, !buffer.isEmpty else { return }
        let records = buffer
        buffer.removeAll()
        do {
            let size = try store.append(key, records)
            if size > compactThreshold { checkpoint() }
        } catch {
            checkpoint()
        }
    }

    /// Final flush + compaction; the binding is inert afterwards.
    public func close() {
        guard !closed else { return }
        if persisted { checkpoint() }
        closed = true
    }

    /// Drop the replica from disk (lineage changed, note deleted, purge).
    /// `andAside`: with the access, so nothing of the note stays.
    public func discard(andAside: Bool = false) {
        flushTask?.cancel()
        flushTask = nil
        buffer.removeAll()
        store.delete(key, andAside: andAside)
        persisted = false
        closed = true
    }

    /// What was on disk does not decode: this binding starts over from the
    /// server's copy. `keeping`: an unsent edit may be in the old files, so
    /// they stay apart; if they cannot be moved, nothing is written here.
    func startOver(keeping: Bool) {
        if keeping, !store.setAside(key) {
            closed = true
            return
        }
        if !keeping { store.delete(key) }
        meta = ReplicaMeta(key: key, title: meta.title, path: meta.path)
        persisted = false
    }

    private func enqueue(_ r: ReplicaLogRecord) {
        guard !closed else { return }
        buffer.append(r)
        guard flushTask == nil else { return }
        let delay = flushDelay
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flushTask = nil
            self?.flush()
        }
    }
}
