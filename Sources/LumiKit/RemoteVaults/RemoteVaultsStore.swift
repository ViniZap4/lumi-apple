import Foundation
import Observation

#if canImport(YSwift)
/// The live session type of the open note.
public typealias OpenNoteSession = NoteSyncSession
#else
/// visionOS: no local CRDT; server notes use the REST 3-way path.
public typealias OpenNoteSession = UnavailableNoteSession

/// Placeholder so `openSession` keeps one type on every platform. Never
/// instantiated.
@MainActor
public final class UnavailableNoteSession: CollaborativeDocument {
    public var phase: EditorSnapshot.Phase { .closed }
    public var reconnectStatus: ReconnectStatus? { nil }
    public var peers: [PeerPresence] { [] }
    public var vaultID: UUID { UUID() }
    public var noteID: String { "" }
    public var hasPendingLocalChanges: Bool { false }
    public var restoredFromReplica: Bool { false }
    public var hasSynced: Bool { false }
    public var emptyAtSync: Bool { false }
    public var termination: SessionTermination? { nil }
    public var mode: SyncMode { .read }
    public var connectionNotice: String? { nil }
    public var remoteNotice: RemoteUpdateNotice? { nil }
    public var isDestroyed: Bool { true }
    public var text: String { "" }
    public var isEditable: Bool { false }
    public var changeHandler: ((DocumentChange) -> Void)?
    public var onUnauthorized: (() -> Void)?
    public func applyLocal(_ edits: [TextEdit]) {}
    public func undo() -> Bool { false }
    public func redo() -> Bool { false }
    public func breakUndoGroup() {}
    public func initialiseFromFile(_ body: String) -> Bool { false }
    public func destroy() {}
    public func saveUnsent() -> Bool { true }
    private init() {}
}
#endif

/// Coordinates server-vault state for the UI. Holds the list of vaults the
/// signed-in user belongs to plus the members/roles of whichever vault the
/// user has selected. Network failures are surfaced as `lastError`; transient
/// loading state via `isLoading`.
///
/// The store doesn't subscribe to `AuthService`; the host calls `refresh()`
/// at the right moments (post-sign-in, manual refresh button) and `clear()`
/// on sign-out. Keeping the wiring imperative makes the lifecycle easy to
/// reason about.
@Observable
@MainActor
public final class RemoteVaultsStore {
    public private(set) var vaults: [RemoteVault] = []
    public internal(set) var selectedVaultID: UUID?
    public private(set) var members: [RemoteMember] = []
    public private(set) var roles: [RemoteRole] = []
    public private(set) var invites: [VaultInvite] = []
    public private(set) var auditEntries: [AuditEntry] = []
    /// True once we've loaded *less* than a full page — paginated views use
    /// this to decide whether to render a "Load more" button.
    public private(set) var auditHasMore: Bool = false
    public private(set) var notes: [RemoteNote] = []
    public private(set) var notesHasMore: Bool = false
    /// The restricted-folder rules the caller can see in the selected
    /// vault (SPEC-ENTERPRISE §8.9); [] without restricted folders.
    public private(set) var folderRules: [RestrictedFolderRule] = []
    /// The selected book is known to have restricted folders.
    private var hasFolderRules: Bool { !folderRules.isEmpty || notes.contains { $0.restricted == true || $0.folderLevel != nil } }
    /// Folded paths of the folders that draw a lock (§8, E5).
    public var lockedFolders: Set<String> { RestrictedFolders.locked(rules: folderRules, notes: notes) }

    /// Rename / move a folder of the selected vault (E5): the server's
    /// atomic `folders/rename` (notes and rules together) when it has the
    /// folder routes, else (`GET …/folders` 404/405/501: an older server)
    /// one `PATCH` per visible note under the folder.
    /// Then the list and the rules are read again.
    public func renameFolder(from: String, to: String) async throws(LumiAPIError) {
        guard let vaultID = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        if await client.hasFolderRoutes(vaultID: vaultID) {
            try await client.renameFolder(vaultID: vaultID, from: NoteTree.normalizePath(from), to: NoteTree.normalizePath(to))
            let all = try await everyNote(vaultID)
            guard selectedVaultID == vaultID else { return }
            notes = all
            saveListingCache()
        } else {
            for n in notes where n.vaultID == vaultID {
                guard let target = RestrictedFolders.movedPath(n.path, from: from, to: to) else { continue }
                _ = try await updateNoteMeta(noteID: n.id, path: target)
            }
        }
        await reloadFolderRules(vaultID: vaultID)
    }

    /// Re-read the folder rules of the selected vault (on open and after
    /// `vault.updated{fields:["folders"]}`).
    public func reloadFolderRules(vaultID: UUID? = nil) async {
        guard let id = vaultID ?? selectedVaultID else { return }
        let rules = await client.folderRules(vaultID: id)
        guard selectedVaultID == id else { return }
        if rules != folderRules { folderRules = rules }
    }
    /// The currently-open server note's CRDT snapshot (body text + base64
    /// state vector). Set by `loadOpenNote`; cleared by `closeOpenNote`.
    /// Slice 4d migrated the underlying transport from `GET .../content`
    /// to `GET .../snapshot` so the same round-trip seeds the editor *and*
    /// arms the clock for the eventual `applyDiff` save.
    public private(set) var openNoteSnapshot: RemoteNoteSnapshot?
    public private(set) var openNoteIsLoading: Bool = false
    /// Non-nil when the most recent `loadOpenNote` failed. Cleared on a
    /// successful subsequent load or on `closeOpenNote`.
    public private(set) var openNoteError: LumiAPIError?
    /// Generation of `loadOpenNote`: only the latest fetch lands.
    @ObservationIgnored private var openNoteLoadSeq = 0

    /// The live CRDT session of the open server note
    /// (CRDT-CLIENT-PROTOCOL §2): one replica per open note, kept for
    /// the whole time the note stays open — reconnects reuse it, refetches
    /// merge into it. Destroyed when the note closes or another opens.
    /// nil when no note is open or the platform has no local CRDT
    /// (visionOS → REST 3-way `/diff`, see `RemoteEditorState`).
    public private(set) var openSession: OpenNoteSession?

    #if canImport(YSwift)
    /// Live sessions shared by panes (SPEC-PARTE2 §3): the open note's
    /// session and every split pane's come from here, refcounted per
    /// vault + note, so two panes on one note share one replica.
    @ObservationIgnored private let sessionPool = SessionPool<String, NoteSyncSession>()
    #endif

    private static func poolKey(_ vaultID: UUID, _ noteID: String) -> String {
        vaultID.uuidString.lowercased() + "\u{0}" + noteID
    }

    /// "Reconnecting in Ns…" while the live socket waits out a backoff.
    public var reconnectStatus: ReconnectStatus? { openSession?.reconnectStatus }

    /// Peers on the open note (y-protocols awareness; excludes us).
    public var openNotePresence: [PeerPresence] { openSession?.peers ?? [] }

    public private(set) var isLoading: Bool = false
    public private(set) var lastError: LumiAPIError?

    // MARK: Offline

    /// Persisted per-note replicas + listing caches. nil disables offline
    /// support (tests, visionOS). Set by the host.
    @ObservationIgnored public var replicaStore: ReplicaStore?
    /// Account the current client signs in as (replica / cache scope).
    public private(set) var replicaAccount: AccountKey?
    /// The last listing fetch failed for lack of network; `notes` (and
    /// capabilities) come from the on-disk cache.
    public private(set) var isOffline = false
    /// When the cached listing in use was fetched (nil = live listing).
    public private(set) var staleListingDate: Date?
    /// Our own capabilities from the cached listing, used while offline.
    public private(set) var cachedCapabilities: [String]?
    /// Recovered offline texts of the current account (conflict copies
    /// waiting for upload, or export-only after access was lost).
    public private(set) var recoveredNotes: [RecoveredNote] = []
    /// Transient message for the host (toast): conflict copy saved, etc.
    public var offlineNotice: String?
    @ObservationIgnored private var flushingPending = false
    /// A replica took a new id during the flush: one more round.
    @ObservationIgnored private var flushAgain = false
    #if canImport(YSwift)
    /// The one that is sending a closed note's edits.
    @ObservationIgnored private var flushSession: NoteSyncSession?
    #endif
    /// Notes of a book that a folder rule left out and the server has not
    /// answered about: they are not in any list this store shows.
    @ObservationIgnored public var waitingNotes: ((UUID) -> Set<String>)?
    /// How far a book was read from the feed (its cursor).
    @ObservationIgnored public var bookSeq: ((UUID) -> Int64?)?

    /// The cached row for the currently-selected vault, if any. Derived so
    /// it stays consistent with `vaults` after a transfer-ownership or
    /// rename replaces the row in place.
    public var selectedVault: RemoteVault? {
        guard let selectedVaultID else { return nil }
        return vaults.first { $0.id == selectedVaultID }
    }

    /// The selected vault's owner as a member row (SPEC-V3 ownership).
    /// nil when no vault is selected, when the server predates
    /// `owner_user_id`, or when the owner isn't in the loaded member list.
    public var selectedVaultOwner: RemoteMember? {
        guard let ownerID = selectedVault?.ownerUserID else { return nil }
        return members.first { $0.userID == ownerID }
    }

    private let auditPageSize: Int = 50
    private let notesPageSize: Int = 100

    @ObservationIgnored private var client: LumiAPIClient
    /// The last question about notes that a list left out.
    @ObservationIgnored private(set) var goneTask: Task<Void, Never>?

    /// CRDT session phase of the open note (CRDT-CLIENT-PROTOCOL §2.1),
    /// fed into the book sync status (SPEC-LIVROS §4.2).
    public var openNotePhase: EditorSnapshot.Phase { openSession?.phase ?? .closed }

    /// Builds the connector for a new session. Test seam; production
    /// dials the account's server (ws-ticket first, `?token=` fallback).
    @ObservationIgnored public var makeConnector: (LumiAPIClient) -> any SyncConnector = { WebSocketConnector(client: $0) }

    public init(client: LumiAPIClient) {
        self.client = client
    }

    /// The account client this store talks through. Books bound to
    /// different accounts swap the client; state is cleared on change so
    /// nothing from one account leaks into another.
    public var apiClient: LumiAPIClient { client }

    public func setClient(_ newClient: LumiAPIClient, account: AccountKey? = nil) {
        if newClient !== client {
            clear()
            attachmentsStore = nil
            client = newClient
        }
        if account != replicaAccount {
            replicaAccount = account
            reloadRecovered()
        }
    }

    /// Capabilities of `username` in the selected vault: the live member
    /// row, else (offline) the cached one.
    public func capabilities(forUsername username: String) -> [String]? {
        if let me = members.first(where: { $0.username == username }) { return me.capabilities }
        return isOffline ? cachedCapabilities : nil
    }

    /// Attachments of the selected vault (files API with this account's
    /// token). One per vault; reset when the selection changes.
    @ObservationIgnored private var attachmentsStore: RemoteAttachments?

    public func attachments() async -> RemoteAttachments? {
        guard let vault = selectedVaultID, let base = await client.baseURL else { return nil }
        if let a = attachmentsStore, a.client.vaultID == vault { return a }
        let a = RemoteAttachments(client: AttachmentsClient(baseURL: base, token: await client.token, vaultID: vault))
        attachmentsStore = a
        return a
    }

    /// The notes this store knows of a book: listed, open, or with an
    /// offline replica of `account`.
    public func knownNotes(account: AccountKey?, vaultID: UUID) -> Set<String> {
        var out = Set(knownRows(vaultID).map(\.id))
        #if canImport(YSwift)
        for s in sessionPool.keys.compactMap({ sessionPool.peek($0) }) + [openSession].compactMap({ $0 }) where s.vaultID == vaultID {
            out.insert(s.noteID)
        }
        #endif
        if let store = replicaStore, let account = account ?? replicaAccount {
            for s in store.summaries() where s.key.account == account && s.key.vaultID == vaultID { out.insert(s.key.noteID) }
        }
        return out
    }

    /// What is known of when each note with a text here was last there.
    public func lastSeen(account: AccountKey?, vaultID: UUID) -> [String: NoteSeen] {
        var out: [String: NoteSeen] = [:]
        func add(_ id: String, _ seen: NoteSeen) { out[id] = out[id].map { $0.joined(seen) } ?? seen }
        if let store = replicaStore, let account = account ?? replicaAccount {
            for s in store.summaries() where s.key.account == account && s.key.vaultID == vaultID { add(s.key.noteID, NoteSeen(book: s.meta.seenSeq, own: s.meta.changeSeq)) }
        }
        #if canImport(YSwift)
        for s in sessionPool.keys.compactMap({ sessionPool.peek($0) }) + [openSession].compactMap({ $0 }) where s.vaultID == vaultID {
            add(s.noteID, s.seen)
        }
        #endif
        return out
    }

    /// The rows of a book as last listed.
    private func knownRows(_ vaultID: UUID) -> [RemoteNote] {
        let rows = selectedVaultID == vaultID ? notes.filter { $0.vaultID == vaultID } : []
        guard rows.isEmpty, let store = replicaStore, let account = replicaAccount else { return rows }
        let waiting = waitingNotes?(vaultID) ?? []
        return (store.loadListing(account: account, vaultID: vaultID)?.notes ?? []).filter { !waiting.contains($0.id) }
    }

    /// The whole list, read again: a row that the pages leave out stays
    /// until the server says it is gone.
    private func everyNote(_ vaultID: UUID) async throws(LumiAPIError) -> [RemoteNote] {
        let rows = knownRows(vaultID), account = replicaAccount
        let r = try await CatchUp.everyNote(client: client, vaultID: vaultID, pageSize: notesPageSize, known: Set(rows.map(\.id)))
        if let account, account == replicaAccount { giveBackListed(r.notes, vaultID, account) }
        return r.notes + rows.filter { r.unsure.contains($0.id) }
    }

    /// The server lists these: what was withheld for any of them is theirs
    /// again, whether or not somebody was still waiting for the answer.
    private func giveBackListed(_ listed: [RemoteNote], _ vaultID: UUID, _ account: AccountKey) {
        guard let store = replicaStore else { return }
        let waiting = waitingNotes?(vaultID) ?? []
        let ids = store.withheld(account: account, vaultID: vaultID, among: listed.map(\.id)).subtracting(waiting)
        let returned = ids.filter { store.giveBack(ReplicaKey(account: account, vaultID: vaultID, noteID: $0)) }
        guard !returned.isEmpty else { return }
        reloadRecovered()
        replicasMoved([.moved], account)
        reopen(returned, vaultID)
    }

    /// Merge a feed catch-up into the visible note list (only when that
    /// vault is the selected one). `nil` = server lacks `/changes`, refetch.
    public func applyCatchUp(_ outcome: CatchUpOutcome?, vaultID: UUID) async {
        // Changed / deleted attachments: cached bytes are stale whether or
        // not this vault is the selected one; open views refetch.
        if let files = outcome?.files, !files.isEmpty {
            if let a = attachmentsStore, a.client.vaultID == vaultID { await a.invalidateList() }
            AttachmentCache.shared.invalidate(vault: vaultID.uuidString.lowercased(), paths: files.map(\.path))
        }
        guard selectedVaultID == vaultID else { return }
        guard let outcome else {
            guard let all = try? await everyNote(vaultID) else { return }
            guard selectedVaultID == vaultID else { return }
            notes = all
            notesHasMore = false
            return
        }
        notes = CatchUp.apply(outcome, to: notes)
        saveListingCache()
    }

    /// Of the last `applyAccessChanges`: notes that had to close and are open
    /// still, or were not moved out of sight: the disk refused.
    @ObservationIgnored public private(set) var stillOpen: Set<String> = []
    /// ...and notes that are back, with something withheld that could not be
    /// moved to its place.
    @ObservationIgnored public private(set) var stillWithheld: Set<String> = []

    /// Access-loss half of a catch-up (SPEC-ENTERPRISE §8.8, T24), for the
    /// account that owns the book. A `hidden` tombstone, or a note absent
    /// from the full list after a folder change, loses its live sessions
    /// (doc dropped, 4410 semantics) and its offline replica — pending
    /// edits included, with no conflict copy and nothing offered for
    /// export. A `rekeyed` tombstone moves a closed note's replica to the
    /// new id. Call before `applyCatchUp`. Returns the note ids dropped.
    @discardableResult
    public func applyAccessChanges(_ outcome: CatchUpOutcome?, account: AccountKey?, vaultID: UUID) -> Set<String> {
        (stillOpen, stillWithheld) = ([], [])
        guard let outcome else { return [] }
        let account = account ?? replicaAccount
        let unseen = outcome.waiting.union(outcome.closing)
        let (replaced, again) = dropReplaced(outcome, account: account, vaultID: vaultID)
        // What the disk has counts, not only what somebody remembers to be
        // owed: a note the server lists gets back what is withheld for it.
        var back = outcome.back
        if let store = replicaStore, let account {
            back.formUnion(store.withheld(account: account, vaultID: vaultID, among: (outcome.fullList ?? outcome.upserts).map(\.id)))
            back.subtract(unseen)
        }
        var lost = Set<String>(), went: [ReplicaStore.Move] = []
        var visible: Set<String>?
        if outcome.foldersChanged, let full = outcome.fullList { visible = Set(full.map(\.id)).union(outcome.unsure).union(outcome.waiting) }
        // An old id still held by a session goes with its new one: the list
        // no longer names it, and its unsent edits are not lost for that.
        for d in outcome.accessChanges.reversed() {
            if case let .rekeyed(newID) = d.goneReason, visible?.contains(newID) == true { visible?.insert(d.id) }
        }
        for d in outcome.accessChanges {
            switch d.goneReason {
            case .rekeyed(let newID):
                // An open session moves its own replica when the server
                // closes it (4404 → `/changes` → rekeyed).
                if let store = replicaStore, let account, pooledSession(vaultID: vaultID, noteID: d.id) == nil,
                   openSession.map({ $0.vaultID != vaultID || $0.noteID != d.id }) ?? true {
                    went.append(store.rekey(ReplicaKey(account: account, vaultID: vaultID, noteID: d.id), to: newID))
                }
            case .deleted, .listed, .restored, .unanswered:
                break
            case .hidden, .unknown:
                lost.insert(d.id)
            }
        }
        #if canImport(YSwift)
        if account == nil || account == replicaAccount {
            var sessions = sessionPool.keys.compactMap { sessionPool.peek($0) }
            if let open = openSession { sessions.append(open) }
            if let flushing = flushSession { sessions.append(flushing) }
            for s in sessions where s.vaultID == vaultID && outcome.lacking.union(outcome.withheld).contains(s.noteID) { s.serverLacksNote() }
            if outcome.restored {
                let there = Set((outcome.fullList ?? []).map(\.id))
                for s in sessions where s.vaultID == vaultID && there.contains(s.noteID) { s.wasSeen(atMost: outcome.newCursor) }
            }
            // `markSeen` leaves alone what a session holds.
            for s in sessions where s.vaultID == vaultID {
                guard let seq = outcome.noteSeqs[s.noteID],
                      ReplicaLineage.compareEpoch(replica: s.crdtEpoch, server: outcome.noteEpochs[s.noteID]) == .same else { continue }
                s.sawChange(seq)
            }
            for s in sessions where s.vaultID == vaultID && outcome.closing.contains(s.noteID) && !lost.contains(s.noteID) {
                if !s.withdraw() { stillOpen.insert(s.noteID) }
            }
            for s in sessions where s.vaultID == vaultID {
                if lost.contains(s.noteID) || (visible.map { !$0.contains(s.noteID) } ?? false) {
                    lost.insert(s.noteID)
                    s.loseAccess()
                }
            }
        }
        #endif
        if let store = replicaStore, let account {
            store.markUnsent(account: account, vaultID: vaultID, outcome.lacking.union(outcome.withheld))
            if outcome.restored { store.capSeen(account: account, vaultID: vaultID, Set((outcome.fullList ?? []).map(\.id)), at: outcome.newCursor) }
            store.markSeen(account: account, vaultID: vaultID, outcome.noteSeqs, epochs: outcome.noteEpochs)
            if let visible {
                for key in store.dropReplicas(account: account, vaultID: vaultID, keeping: visible) { lost.insert(key.noteID) }
            }
            if !lost.isEmpty { store.dropReplicas(account: account, vaultID: vaultID, noteIDs: lost) }
            // Not there, and nobody said why. Unsent edits ask on their own
            // (`noteGone`).
            let clean = store.summaries().filter { $0.key.account == account && $0.key.vaultID == vaultID && !$0.meta.dirty && outcome.gone.subtracting(lost).contains($0.key.noteID) }
            if !clean.isEmpty { goneTask = Task { [client] in await askWhyGone(clean, of: client, account: account, vaultID: vaultID, bookAt: outcome.newCursor, in: store) } }
            store.withhold(account: account, vaultID: vaultID, noteIDs: unseen.subtracting(lost), whole: outcome.withheld)
            // Closed, but its files are where every list finds them.
            stillOpen.formUnion(outcome.closing.subtracting(lost).filter { store.exists(ReplicaKey(account: account, vaultID: vaultID, noteID: $0)) })
            let returned = back.subtracting(lost).filter { store.giveBack(ReplicaKey(account: account, vaultID: vaultID, noteID: $0)) }
            stillWithheld = store.withheld(account: account, vaultID: vaultID, among: back.subtracting(lost))
            if !(outcome.waiting.isEmpty && outcome.closing.isEmpty && returned.isEmpty) { reloadRecovered() }
            replicasMoved(went, account)
            if !returned.isEmpty { replicasMoved([.moved], account) }
        }
        reopen(back.subtracting(stillWithheld).union(again).union(unexplained(vaultID).intersection((outcome.fullList ?? outcome.upserts).map(\.id))), vaultID)
        let left = lost.union(unseen)
        guard !left.isEmpty else { return lost.union(replaced) }
        for id in left { frontmatters[id] = nil }
        if selectedVaultID == vaultID {
            // An open one stays on screen until its time is over.
            if let open = openNoteSnapshot, lost.contains(open.id) || outcome.closing.contains(open.id) { openNoteSnapshot = nil }
            notes.removeAll { left.contains($0.id) }
            saveListingCache()
        } else if let store = replicaStore, let account, var listing = store.loadListing(account: account, vaultID: vaultID),
                  listing.notes.contains(where: { left.contains($0.id) }) {
            listing.notes.removeAll { left.contains($0.id) }
            store.saveListing(listing, account: account, vaultID: vaultID)
        }
        return lost.union(replaced)
    }

    /// What is kept here of notes that left and whose ids are listed again
    /// goes or moves, as the entries say, before anything of the new notes is
    /// taken in; the new ones stay listed. Only a listing of the kept text's
    /// own history gives it back. Returns the ids whose text went, and those
    /// whose open notes start over as the new one.
    private func dropReplaced(_ outcome: CatchUpOutcome, account: AccountKey?, vaultID: UUID) -> (dropped: Set<String>, again: Set<String>) {
        guard !outcome.replaced.isEmpty else { return ([], []) }
        var dropped = Set<String>(), again = Set<String>(), went: [ReplicaStore.Move] = []
        for r in outcome.replaced {
            let id = r.entry.id
            func isBack(_ epoch: String?) -> Bool { epoch.map { r.epochs.contains($0) } ?? false }
            var newID: String?
            if case let .rekeyed(to) = r.entry.goneReason { newID = to }
            #if canImport(YSwift)
            if account == nil || account == replicaAccount {
                var sessions = sessionPool.keys.compactMap { sessionPool.peek($0) }
                if let open = openSession { sessions.append(open) }
                if let flushing = flushSession { sessions.append(flushing) }
                for s in sessions where s.vaultID == vaultID && s.noteID == id && !s.isDestroyed && !isBack(s.crdtEpoch) {
                    again.insert(id)
                    if let newID { s.wasRekeyed(to: newID) } else {
                        s.loseAccess()
                        dropped.insert(id)
                    }
                }
            }
            #endif
            if let store = replicaStore, let account {
                let key = ReplicaKey(account: account, vaultID: vaultID, noteID: id)
                if !isBack(store.epoch(of: key)) {
                    if let newID { went.append(store.rekey(key, to: newID)) } else if !store.dropReplicas(account: account, vaultID: vaultID, noteIDs: [id]).isEmpty {
                        dropped.insert(id)
                    }
                }
            }
        }
        if let account { replicasMoved(went, account) }
        // The rows of the old notes, with their titles and places, go too.
        let ids = Set(outcome.replaced.map(\.entry.id)), rows = Dictionary((outcome.fullList ?? outcome.upserts).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for id in ids { frontmatters[id] = nil }
        if selectedVaultID == vaultID {
            if let open = openNoteSnapshot, again.contains(open.id) { openNoteSnapshot = nil }
            notes = notes.map { ids.contains($0.id) ? rows[$0.id] ?? $0 : $0 }
            saveListingCache()
        } else if let store = replicaStore, let account, var listing = store.loadListing(account: account, vaultID: vaultID) {
            listing.notes = listing.notes.map { ids.contains($0.id) ? rows[$0.id] ?? $0 : $0 }
            store.saveListing(listing, account: account, vaultID: vaultID)
        }
        return (dropped, again)
    }

    /// A sent text goes when the server says that its note was deleted or
    /// hidden. With no such word it may be the only copy, and stays.
    private func askWhyGone(_ clean: [ReplicaSummary], of client: LumiAPIClient, account: AccountKey, vaultID: UUID, bookAt: Int64, in store: ReplicaStore) async {
        let seen = Dictionary(clean.map { ($0.key.noteID, $0.meta.seenSeq) }, uniquingKeysWith: { a, _ in a })
        let why = await client.noteGoneReasons(vaultID: vaultID, seen, bookAt: bookAt)
        var went: [ReplicaStore.Move] = []
        for s in clean where !store.isHeld(s.key) && store.load(s.key)?.meta.dirty == false {
            switch why[s.key.noteID] {
            case .deleted, .hidden: store.delete(s.key)
            case let .rekeyed(newID): went.append(store.rekey(s.key, to: newID))
            default: break
            }
        }
        replicasMoved(went, account)
    }

    /// Open notes that closed with no reason.
    private func unexplained(_ vaultID: UUID) -> Set<String> {
        guard let s = openSession, s.vaultID == vaultID, s.termination == .unexplained else { return [] }
        return [s.noteID]
    }

    /// Notes that closed and are listed again: their panes join afresh.
    private func reopen(_ back: Set<String>, _ vaultID: UUID) {
        #if canImport(YSwift)
        for id in back {
            let key = Self.poolKey(vaultID, id)
            if let s = openSession, s.vaultID == vaultID, s.noteID == id, s.termination == .accessLost || s.termination == .unexplained || s.movedToNoteID != nil {
                let (user, mode) = (s.localUser, s.mode)
                destroyOpenSession()
                sessionPool.clear { $0 == key }
                openLiveSession(vaultID: vaultID, noteID: id, user: user, mode: mode)
            } else if sessionPool.refCount(key) > 0, sessionPool.peek(key) == nil {
                sessionPool.clear { $0 == key }
            }
        }
        #endif
    }

    /// Pull the vault list from the server. Replaces the current `vaults`
    /// snapshot on success.
    public func refresh() async {
        isLoading = true
        lastError = nil
        do {
            vaults = try await client.listVaults()
        } catch {
            lastError = error
        }
        isLoading = false
    }

    /// Select a vault by id and load its members + roles + invites + audit
    /// entries. Passing `nil` clears the selection and the cached arrays.
    public func selectVault(_ id: UUID?) async {
        guard let id else {
            selectedVaultID = nil
            members = []
            roles = []
            invites = []
            auditEntries = []
            auditHasMore = false
            notes = []
            notesHasMore = false
            folderRules = []
            openNoteSnapshot = nil
            openNoteError = nil
            destroyAllSessions()
            return
        }
        if selectedVaultID != id { folderRules = [] }
        selectedVaultID = id
        isLoading = true
        lastError = nil
        members = []
        roles = []
        invites = []
        auditEntries = []
        auditHasMore = false
        notes = []
        notesHasMore = false
        folderRules = []
        openNoteSnapshot = nil
        openNoteError = nil
        destroyAllSessions()
        // Sequential rather than `async let` — Swift 6 typed throws don't
        // propagate through `async let` bindings, and serializing a few short
        // requests is fine for the UI flow.
        do {
            members = try await client.listMembers(vaultID: id)
            roles = try await client.listRoles(vaultID: id)
            // Invite listing requires the `members.invite` capability; audit
            // listing requires `audit.read`. For members without either, the
            // server returns 403. Treat as "nothing visible to me" rather
            // than poisoning lastError.
            do {
                invites = try await client.listInvites(vaultID: id)
            } catch let error where isForbidden(error) {
                invites = []
                _ = error
            }
            do {
                let resp = try await client.listAuditEntries(vaultID: id, limit: auditPageSize, offset: 0)
                auditEntries = resp.entries
                auditHasMore = resp.entries.count >= auditPageSize
            } catch let error where isForbidden(error) {
                auditEntries = []
                auditHasMore = false
                _ = error
            }
            do {
                // Every page: the explorer builds the book's tree from this
                // list, so a first page alone hid whole folders (Projetos,
                // the root notes) once a book passed 100 notes (LUMI-255).
                let all = try await everyNote(id)
                notes = all
                notesHasMore = false
                // the locks of restricted folders (§8.9); never fails the book
                folderRules = await client.folderRules(vaultID: id)
            } catch let error where isForbidden(error) {
                notes = []
                notesHasMore = false
                _ = error
            }
            isOffline = false
            staleListingDate = nil
            cachedCapabilities = nil
            saveListingCache()
        } catch {
            if case .network = error, selectedVaultID == id, loadListingCache(vaultID: id) {
                isOffline = true
            } else {
                lastError = error
            }
        }
        isLoading = false
    }

    /// A cross-book pane's book (SPEC-PARTE2 §3.1): select `id` and load
    /// only what a pane needs — the vault row (mirror rule), the members
    /// (the read-only rule) and every page of notes. Offline, the cached
    /// listing. No roles, invites or audit. Returns the notes.
    @discardableResult
    public func loadForPane(vaultID id: UUID) async throws(LumiAPIError) -> [RemoteNote] {
        if selectedVaultID != id {
            destroyAllSessions()
            selectedVaultID = id
            members = []
            notes = []
            notesHasMore = false
        }
        do {
            if !vaults.contains(where: { $0.id == id }) { vaults = try await client.listVaults() }
            do {
                members = try await client.listMembers(vaultID: id)
            } catch let error where isForbidden(error) {
                _ = error
            }
            let all = try await everyNote(id)
            guard selectedVaultID == id else { return all }
            notes = all
            notesHasMore = false
            isOffline = false
            staleListingDate = nil
            cachedCapabilities = nil
            saveListingCache()
            return all
        } catch {
            if case .network = error, selectedVaultID == id, loadListingCache(vaultID: id) {
                isOffline = true
                return notes
            }
            throw error
        }
    }

    // MARK: - Offline listing cache

    /// Persist the visible listing + our capabilities for offline use.
    /// Only a fully online listing is cached.
    public func saveListingCache() {
        guard !isOffline, let store = replicaStore, let account = replicaAccount, let vault = selectedVaultID else { return }
        let caps = members.first { $0.username == account.username }?.capabilities
        store.saveListing(BookListingCache(notes: notes.filter { $0.vaultID == vault }, capabilities: caps),
                          account: account, vaultID: vault)
    }

    /// Use the cached listing (explorer works offline, marked stale).
    @discardableResult
    func loadListingCache(vaultID: UUID) -> Bool {
        guard let store = replicaStore, let account = replicaAccount,
              let cache = store.loadListing(account: account, vaultID: vaultID) else { return false }
        let waiting = waitingNotes?(vaultID) ?? []
        notes = cache.notes.filter { !waiting.contains($0.id) }
        notesHasMore = false
        cachedCapabilities = cache.capabilities
        staleListingDate = cache.fetchedAt
        return true
    }

    /// Fetch the REST snapshot of a server note: the read-only preview
    /// shown while the session connects (§2.2.3) and the source of the
    /// "Load file contents" body. Never builds or seeds a replica. When a
    /// live session for the same note exists, its full `state` is merged
    /// into that replica instead (pull-to-refresh, §5 / V8).
    ///
    /// Only the latest call lands: switching notes quickly (explorer,
    /// links, a split pane taking the note) used to let an older, slower
    /// fetch overwrite the newer note's snapshot — the reader showed the
    /// previous note and "Load file contents" offered its body.
    public func loadOpenNote(vaultID: UUID, noteID: String) async {
        openNoteLoadSeq &+= 1
        let seq = openNoteLoadSeq
        openNoteIsLoading = true
        openNoteError = nil
        do {
            let snapshot = try await client.getNoteSnapshot(vaultID: vaultID, noteID: noteID)
            guard seq == openNoteLoadSeq else { return }
            openNoteSnapshot = snapshot
            #if canImport(YSwift)
            if let session = openSession, session.vaultID == vaultID, session.noteID == noteID,
               let state = snapshot.stateData {
                session.mergeSnapshotState(state, crdtEpoch: snapshot.crdtEpoch)
            }
            #endif
        } catch {
            guard seq == openNoteLoadSeq else { return }
            openNoteSnapshot = nil
            openNoteError = error
        }
        openNoteIsLoading = false
    }

    /// Replace the cached snapshot in place.
    public func setOpenNoteSnapshot(_ snapshot: RemoteNoteSnapshot) {
        openNoteSnapshot = snapshot
    }

    /// Fold the result of a successful REST save into the caches. Safe to
    /// call after the note was closed.
    public func recordSavedSnapshot(_ snapshot: RemoteNoteSnapshot, vaultID: UUID) {
        guard selectedVaultID == vaultID else { return }
        if openNoteSnapshot?.id == snapshot.id {
            openNoteSnapshot = snapshot
        }
        bumpNoteUpdatedAt(noteID: snapshot.id, path: snapshot.path)
    }

    /// Clear the currently-open server note and destroy its session.
    public func closeOpenNote() {
        // A fetch still in flight belongs to the note being closed.
        openNoteLoadSeq &+= 1
        destroyOpenSession()
        openNoteSnapshot = nil
        openNoteError = nil
        openNoteIsLoading = false
    }

    // MARK: - Live session

    /// Open (or keep) the live session for a note. Switching notes
    /// destroys the previous session first — retargeting a replica is
    /// forbidden (§2.2.1, V16). No-op on platforms without a CRDT.
    public func openLiveSession(vaultID: UUID, noteID: String, user: AwarenessUser?, mode: SyncMode = .edit) {
        #if canImport(YSwift)
        if let s = openSession, s.vaultID == vaultID, s.noteID == noteID, s.mode == mode, !s.isDestroyed {
            if s.termination == nil { s.start() }
            return
        }
        destroyOpenSession()
        openSession = acquireSession(vaultID: vaultID, noteID: noteID, user: user, mode: mode)
        #endif
    }

    /// Take a reference on the shared live session of a note (a split
    /// pane, a board / canvas view), building and starting it when no
    /// pane holds one. Release it with `releaseSession`. nil where there
    /// is no local CRDT.
    public func acquireSession(vaultID: UUID, noteID: String, user: AwarenessUser?, mode: SyncMode = .edit) -> OpenNoteSession? {
        #if canImport(YSwift)
        var made = false
        let session = sessionPool.acquire(Self.poolKey(vaultID, noteID)) {
            made = true
            let session = makeSession(vaultID: vaultID, noteID: noteID, user: user, mode: mode)
            session.onReplicaConflict = { [weak self, weak session] conflict in
                guard let self, let session else { return }
                self.handleReplicaConflict(conflict, from: session, user: user)
            }
            return session
        }
        if made { session.start() }
        return session
        #else
        return nil
        #endif
    }

    /// Drop a pane's reference. The last one destroys the session — after
    /// a short grace when `defer` (a pane hand-off picks it up again).
    public func releaseSession(_ session: OpenNoteSession, defer deferred: Bool = false) {
        #if canImport(YSwift)
        sessionPool.release(Self.poolKey(session.vaultID, session.noteID), session: session, defer: deferred)
        #endif
    }

    /// Live notes of `account` with edits the server does not have, in any
    /// pane of this window; the last ones may not be on disk yet.
    public func unsentSessions(account: AccountKey, vaultID: UUID? = nil) -> Set<ReplicaKey> {
        Set(liveUnsent(account, vaultID).map { ReplicaKey(account: account, vaultID: $0.vaultID, noteID: $0.noteID) })
    }

    /// Write them to this device; how many could not be.
    public func saveUnsentSessions(account: AccountKey, vaultID: UUID? = nil) -> Int {
        liveUnsent(account, vaultID).count { !$0.saveUnsent() }
    }

    private func liveUnsent(_ account: AccountKey, _ vaultID: UUID?) -> [OpenNoteSession] {
        guard replicaAccount == account else { return [] }
        var live = openSession.map { [$0] } ?? []
        #if canImport(YSwift)
        live += sessionPool.keys.compactMap { sessionPool.peek($0) }
        #endif
        var seen = Set<ObjectIdentifier>()
        return live.filter { $0.hasPendingLocalChanges && (vaultID == nil || $0.vaultID == vaultID) && seen.insert(ObjectIdentifier($0)).inserted }
    }

    /// The shared session of a note, if a pane holds one.
    public func pooledSession(vaultID: UUID, noteID: String) -> OpenNoteSession? {
        #if canImport(YSwift)
        return sessionPool.peek(Self.poolKey(vaultID, noteID))
        #else
        return nil
        #endif
    }

    /// Destroy every live session (book switch, sign out, LGPD wipe).
    public func destroyAllSessions() {
        openSession = nil
        #if canImport(YSwift)
        sessionPool.clear()
        #endif
    }

    /// True when the open note has a persisted replica (editable offline).
    public func hasReplica(vaultID: UUID, noteID: String) -> Bool {
        guard let store = replicaStore, let account = replicaAccount else { return false }
        return store.exists(ReplicaKey(account: account, vaultID: vaultID, noteID: noteID))
    }

    #if canImport(YSwift)
    private func makeSession(vaultID: UUID, noteID: String, user: AwarenessUser?, mode: SyncMode = .edit) -> NoteSyncSession {
        var binding: ReplicaBinding?
        if mode == .edit, let store = replicaStore, let account = replicaAccount {
            let key = ReplicaKey(account: account, vaultID: vaultID, noteID: noteID)
            let row = notes.first { $0.id == noteID && $0.vaultID == vaultID }
            binding = ReplicaBinding(store: store, key: key, title: row?.title, path: row?.path)
            store.evict(protecting: [key])
        }
        let session = NoteSyncSession(vaultID: vaultID, noteID: noteID, connector: makeConnector(client),
                                      user: user, replica: binding, mode: mode)
        session.bookSeq = { [weak self] in self?.bookSeq?(vaultID) }
        if let account = binding?.key.account { session.onReplicaMoved = { [weak self] in self?.replicasMoved([$0], account) } }
        return session
    }

    /// A replica that could not be merged: keep pending text as a
    /// recoverable copy, drop the replica, and (lineage change) rejoin the
    /// server's doc fresh — never merge across lineages.
    private func handleReplicaConflict(_ conflict: ReplicaConflict, from session: NoteSyncSession, user: AwarenessUser?) {
        recordConflict(conflict)
        guard conflict.reason == .lineageChanged, openSession === session else { return }
        destroyOpenSession()
        openLiveSession(vaultID: conflict.vaultID, noteID: conflict.noteID, user: user)
    }

    private func recordConflict(_ conflict: ReplicaConflict) {
        guard conflict.hadPendingChanges, let store = replicaStore, let account = replicaAccount else { return }
        let key = ReplicaKey(account: account, vaultID: conflict.vaultID, noteID: conflict.noteID)
        let rec = RecoveredNote(key: key, title: conflict.title, path: conflict.path, text: conflict.text,
                                reason: conflict.recoveredReason, uploadable: true, epoch: conflict.crdtEpoch)
        try? store.saveRecovered(rec)
        reloadRecovered()
        offlineNotice = conflict.reason == .noteDeleted
            ? L("sync.conflict.deleted_kept", rec.conflictTitle)
            : L("sync.conflict.lineage_kept", rec.conflictTitle)
        Task { await uploadRecoveredNotes() }
    }
    #endif

    // MARK: - Recovered offline texts

    /// Unsent texts of an account were set aside: the host says so and
    /// counts them. They are in the list already.
    @ObservationIgnored public var onTextsSetAside: ((AccountKey) -> Void)?

    /// Replicas moved to their note's new id: the host counts them again.
    @ObservationIgnored public var onReplicasMoved: (() -> Void)?

    private func replicasMoved(_ went: [ReplicaStore.Move], _ account: AccountKey) {
        if went.contains(.moved) {
            onReplicasMoved?()
            // An edit that joined another replica has no session to send it.
            if flushingPending { flushAgain = true } else {
                Task { [weak self] in
                    await self?.flushPendingReplicas()
                    self?.onReplicasMoved?()
                }
            }
        }
        if went.contains(.aside) { textsSetAside(account) }
    }

    private func textsSetAside(_ account: AccountKey) {
        // those that read become recovered texts
        _ = replicaStore?.unread(account: account)
        reloadRecovered()
        onTextsSetAside?(account)
    }

    public func reloadRecovered() {
        guard let store = replicaStore, let account = replicaAccount else {
            recoveredNotes = []
            return
        }
        recoveredNotes = store.recovered(account: account)
    }

    /// Records being uploaded by any window's store: one upload each.
    private static var uploading: Set<UUID> = []

    /// The copy as another run may have left it: a run lists them once, and
    /// what it listed may have been refused, or be waiting for an answer.
    private static func sendable(_ id: UUID, in store: ReplicaStore) -> RecoveredNote? {
        store.recovered(id).flatMap { $0.uploadable && $0.refused == nil ? $0 : nil }
    }

    /// Upload uploadable conflict copies of the selected vault as new
    /// notes ("<title> (conflito offline)"). The account, its client and
    /// the book are read once: a book switch midway never sends a text
    /// through another account. An outage stops the run (the rest goes on
    /// the next listing); a copy the server refuses keeps its reason and
    /// is not sent again on its own. A copy goes where its note is, or was:
    /// the folder may be a restricted one. When that is not known it stays
    /// here, to export. A note with a new history may be somewhere else now,
    /// or gone, with its id given to another one, and the list here may be from
    /// before that: the server is asked. Only a row of the text's own history
    /// (`crdt_epoch`) says where its note is. A `.lineageChanged` copy is of
    /// the history before the server's, so in practice it never goes up by
    /// itself: it stays here, to export or discard.
    public func uploadRecoveredNotes() async {
        guard let store = replicaStore, let account = replicaAccount, let vault = selectedVaultID, !isOffline else { return }
        let client = client
        for id in store.recovered(account: account, vaultID: vault).map(\.id) {
            guard Self.uploading.insert(id).inserted else { continue }
            defer { Self.uploading.remove(id) }
            guard var rec = Self.sendable(id, in: store) else { continue }
            func isItsNote(_ n: RemoteNote) -> Bool { ReplicaLineage.compareEpoch(replica: rec.epoch, server: n.crdtEpoch) == .same }
            let isAsked = rec.reason == .lineageChanged
            var row = isAsked ? nil : notes.first { $0.vaultID == vault && $0.id == rec.noteID && isItsNote($0) }
            if isAsked {
                let answer = await CatchUp.ask(client: client, vaultID: vault, [rec.noteID])
                // No answer now: it waits for the next listing. Discarded
                // meanwhile: nothing to send.
                guard answer.unsure.isEmpty, let now = Self.sendable(id, in: store) else { continue }
                rec = now
                row = answer.found.first(where: isItsNote)
            }
            do {
                // A listed note with no path is `<id>.md` at the root.
                let listed = row.map { $0.path.isEmpty ? $0.id + ".md" : $0.path }
                guard let at = listed ?? (isAsked ? nil : rec.path), !at.isEmpty else {
                    rec.refused = L("sync.conflict.no_folder")
                    rec.mayHaveArrived = rec.mayBeThere ? true : nil
                    rec.sent = nil
                    try? store.saveRecovered(rec)
                    offlineNotice = L("sync.conflict.refused", rec.conflictTitle, L("sync.conflict.no_folder"))
                    continue
                }
                let created = try await client.createNote(vaultID: vault, folder: NoteTree.dirOf(NoteTree.normalizePath(at)),
                                                          title: rec.conflictTitle, body: rec.text,
                                                          kind: at.lowercased().hasSuffix(".canvas") ? "canvas" : nil,
                                                          hasRules: selectedVaultID == vault && hasFolderRules,
                                                          resuming: rec.sent, keep: { store.keep($0, of: id) })
                store.deleteRecovered(rec.id)
                // Its old row was only here.
                if rec.reason == .serverRestored, selectedVaultID == vault { notes.removeAll { $0.id == rec.noteID } }
                if selectedVaultID == vault, replicaAccount == account, !notes.contains(where: { $0.id == created.id }) {
                    notes.insert(created, at: 0)
                }
                offlineNotice = L("sync.conflict.saved_as", rec.conflictTitle)
            } catch {
                guard case let .refused(why) = WriteAnswer.of(error) else { return reloadRecovered() }
                // What is still written down got no clear answer.
                if var left = store.recovered(id) {
                    left.refused = why
                    left.mayHaveArrived = left.mayBeThere ? true : nil
                    left.sent = nil
                    try? store.saveRecovered(left)
                }
                offlineNotice = L("sync.conflict.refused", rec.conflictTitle, why)
            }
        }
        reloadRecovered()
    }

    /// Drop recovered records (after export or an explicit discard).
    public func deleteRecovered(_ ids: [UUID]) {
        guard let store = replicaStore else { return }
        for id in ids { store.deleteRecovered(id) }
        reloadRecovered()
    }

    /// Notes of the selected vault with unsent offline edits.
    public func pendingReplicaNoteIDs() -> Set<String> {
        guard let store = replicaStore, let account = replicaAccount, let vault = selectedVaultID else { return [] }
        return Set(store.pending(account: account, vaultID: vault).map(\.key.noteID))
    }

    /// Push the offline edits of closed notes: join each pending replica
    /// headless until the server acknowledged it (or `timeout`), one at a
    /// time. The open note syncs through its own session.
    public func flushPendingReplicas(timeout: Double = 15) async {
        #if canImport(YSwift)
        guard !flushingPending, !isOffline, let store = replicaStore, let account = replicaAccount,
              let vault = selectedVaultID else { return }
        flushingPending = true
        defer { flushingPending = false }
        repeat {
            flushAgain = false
            for summary in store.pending(account: account, vaultID: vault) {
                guard selectedVaultID == vault, replicaAccount == account, !isOffline else { return }
                if let open = openSession, open.noteID == summary.key.noteID, open.vaultID == vault { continue }
                if waitingNotes?(vault).contains(summary.key.noteID) == true || !store.exists(summary.key) { continue }
                if sessionPool.peek(Self.poolKey(vault, summary.key.noteID)) != nil { continue }
                let session = makeSession(vaultID: vault, noteID: summary.key.noteID, user: nil)
                session.onReplicaConflict = { [weak self] conflict in self?.recordConflict(conflict) }
                session.start()
                flushSession = session
                defer { flushSession = nil }
                let deadline = Date().addingTimeInterval(timeout)
                while Date() < deadline {
                    if session.termination != nil { break }
                    if session.phase == .live, !session.hasPendingLocalChanges { break }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                session.destroy()
            }
        } while flushAgain
        #endif
    }

    /// LGPD wipe of replicas + listing caches for an account (or one
    /// book). Pending texts become export-only recovered records, which
    /// are returned so the host can offer an export first.
    @discardableResult
    public func purgeReplicas(account: AccountKey, vaultID: UUID? = nil, reason: RecoveredNote.Reason,
                              offerExport: Bool = true) -> [RecoveredNote] {
        guard let store = replicaStore else { return [] }
        letGo(account: account, vaultID: vaultID)
        let recovered = store.purge(account: account, vaultID: vaultID, reason: reason, offer: offerExport,
                                    materialize: ReplicaText.materialize)
        reloadRecovered()
        return recovered
    }

    /// Destroy the live sessions of an account (or one of its books), so
    /// none of them writes a replica back after a wipe. Every window's
    /// store does it before the files go.
    public func letGo(account: AccountKey, vaultID: UUID?) {
        guard replicaAccount == account else { return }
        guard let vaultID else { return destroyAllSessions() }
        if openSession?.vaultID == vaultID { destroyOpenSession() }
        #if canImport(YSwift)
        let prefix = vaultID.uuidString.lowercased() + "\u{0}"
        sessionPool.clear { $0.hasPrefix(prefix) }
        #endif
    }

    /// The same for one note.
    public func letGo(account: AccountKey, vaultID: UUID, noteID: String) {
        guard replicaAccount == account else { return }
        if openSession?.vaultID == vaultID, openSession?.noteID == noteID { destroyOpenSession() }
        #if canImport(YSwift)
        let key = Self.poolKey(vaultID, noteID)
        sessionPool.clear { $0 == key }
        #endif
    }

    /// Let go of the open note's session: destroyed unless a split pane
    /// still holds it (then the pane keeps editing the same replica).
    public func destroyOpenSession() {
        guard let s = openSession else { return }
        openSession = nil
        #if canImport(YSwift)
        releaseSession(s)
        #else
        s.destroy()
        #endif
    }

    /// Bump the `updatedAt` of a cached note row to now. Used after a
    /// successful `applyDiff` — the server's response doesn't carry a
    /// full noteDTO (only the snapshot shape), so we synthesize the bump
    /// locally. Path is also accepted in case it ever changes (it
    /// shouldn't for body-only diffs, but the snapshot includes it for
    /// completeness). No-op when no row matches.
    public func bumpNoteUpdatedAt(noteID: String, path: String) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else { return }
        let existing = notes[idx]
        var row = RemoteNote(
            id: existing.id,
            vaultID: existing.vaultID,
            path: path,
            title: existing.title,
            createdAt: existing.createdAt,
            updatedAt: Date(),
            crdtEpoch: existing.crdtEpoch
        )
        row.restricted = existing.restricted
        row.folderLevel = existing.folderLevel
        notes[idx] = row
    }

    /// Merge an updated note row (e.g. the response of a successful PATCH)
    /// into the cached `notes` list. Replaces the existing row by id if
    /// present; no-op otherwise (the row may have been paginated off).
    /// Used by the editor flow after `LumiAPIClient.updateNote` returns so
    /// the list reflects the new `updated_at` / title without a full refetch.
    public func updateNoteRowFromPATCH(_ updated: RemoteNote) {
        if let idx = notes.firstIndex(where: { $0.id == updated.id }) {
            notes[idx] = updated
        }
    }

    /// `PATCH` a note's title and/or path (explorer rename / move) in the
    /// selected vault and merge the returned row into `notes`. A move can
    /// change the note id; the old row is replaced either way. Metadata
    /// only — the body (CRDT) is never touched.
    @discardableResult
    public func updateNoteMeta(noteID: String, title: String? = nil, path: String? = nil) async throws(LumiAPIError) -> RemoteNote {
        guard let vaultID = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        let updated = try await client.updateNote(vaultID: vaultID, noteID: noteID, title: title, path: path)
        if let idx = notes.firstIndex(where: { $0.id == noteID }) {
            notes[idx] = updated
            if updated.id != noteID { notes.removeAll { $0.id == updated.id && $0 != updated } }
        } else if !notes.contains(where: { $0.id == updated.id }) {
            notes.insert(updated, at: 0)
        }
        return updated
    }

    /// Body of a note (REST `/content`), e.g. to duplicate it.
    public func noteBody(noteID: String) async throws(LumiAPIError) -> String {
        guard let vaultID = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        let content = try await client.getNoteContent(vaultID: vaultID, noteID: noteID)
        recordFrontmatter(content)
        return content.body
    }

    /// `kanban-plugin` per note id, learned from `/content` (the CRDT body
    /// has no frontmatter; this is how server boards are recognised).
    public private(set) var kanbanFormats: [String: String] = [:]

    /// The frontmatter's `kanban-plugin: …` line for a note, when known.
    public func frontmatterHint(noteID: String) -> String? {
        kanbanFormats[noteID].flatMap { $0.isEmpty ? nil : "kanban-plugin: \($0)" }
    }

    /// Fetch `/content` once to learn the note's frontmatter flags.
    public func learnFrontmatter(noteID: String) async {
        guard kanbanFormats[noteID] == nil, let vaultID = selectedVaultID,
              let content = try? await client.getNoteContent(vaultID: vaultID, noteID: noteID) else { return }
        recordFrontmatter(content)
    }

    /// The parsed frontmatter per note id, learned from `/content` (a
    /// server board's `lumi-wip` lives here, not in the CRDT body).
    public private(set) var frontmatters: [String: AuditJSONValue] = [:]

    /// Fetch `/content` again for the note's current frontmatter.
    public func refreshFrontmatter(noteID: String) async {
        guard let vaultID = selectedVaultID,
              let content = try? await client.getNoteContent(vaultID: vaultID, noteID: noteID) else { return }
        recordFrontmatter(content)
    }

    /// Apply a `note.meta.set` patch to the cached frontmatter (optimistic;
    /// `refreshFrontmatter` brings the server's truth back).
    public func patchFrontmatter(noteID: String, set: [String: AuditJSONValue], unset: [String]) {
        var o: [String: AuditJSONValue] = [:]
        if case let .object(cur)? = frontmatters[noteID] { o = cur }
        for k in unset { o[k] = nil }
        for (k, v) in set { o[k] = v }
        frontmatters[noteID] = .object(o)
    }

    private func recordFrontmatter(_ content: RemoteNoteContent) {
        let v = content.kanbanPlugin ?? ""
        if kanbanFormats[content.id] != v { kanbanFormats[content.id] = v }
        if let fm = content.frontmatter, frontmatters[content.id] != fm { frontmatters[content.id] = fm }
        if publishFlags[content.id] != content.publish { publishFlags[content.id] = content.publish }
    }

    // MARK: - Federation (M2) / publish (M3)

    /// `publish: true` per note id, learned from `/content`.
    public private(set) var publishFlags: [String: Bool] = [:]

    /// Learn a note's publish flag (once).
    public func learnPublishFlag(noteID: String) async {
        guard publishFlags[noteID] == nil, let vaultID = selectedVaultID,
              let content = try? await client.getNoteContent(vaultID: vaultID, noteID: noteID) else { return }
        recordFrontmatter(content)
    }

    /// Flip the note's `publish` frontmatter flag (`PATCH {"publish"}`).
    public func setNotePublish(noteID: String, publish: Bool) async throws(LumiAPIError) {
        guard let vaultID = selectedVaultID else { throw LumiAPIError.network(message: L("errors.no_book_selected")) }
        try await client.setNotePublish(vaultID: vaultID, noteID: noteID, publish: publish)
        publishFlags[noteID] = publish
    }

    /// Federation links of the selected vault (members only).
    public func federations() async throws(LumiAPIError) -> [FederationLink] {
        guard let vaultID = selectedVaultID else { return [] }
        let links = try await client.listFederations(vaultID: vaultID)
        publishLinksVault = vaultID
        hasPublishMirror = links.contains { $0.isHome && $0.isMirror && $0.status == "active" && $0.publish?.allowed == true }
        return links
    }

    /// The selected vault feeds an active publish mirror (the per-note
    /// "Publicar" toggle shows only then). Learned by `federations()`.
    public private(set) var hasPublishMirror = false
    @ObservationIgnored private var publishLinksVault: UUID?

    /// Learn `hasPublishMirror` once per selected vault.
    public func learnPublishLinks() async {
        guard let id = selectedVaultID, publishLinksVault != id else { return }
        publishLinksVault = id
        hasPublishMirror = false
        _ = try? await federations()
    }

    /// A mirror invite for the selected vault (optionally publishing).
    public func createMirrorInvite(_ request: FederationInviteRequest) async throws(LumiAPIError) -> FederationInvite {
        guard let vaultID = selectedVaultID else { throw LumiAPIError.network(message: L("errors.no_book_selected")) }
        return try await client.createFederationInvite(vaultID: vaultID, request)
    }

    /// The selected vault is a read-only mirror on this server.
    public var selectedVaultIsMirror: Bool {
        guard let id = selectedVaultID else { return false }
        return vaults.first { $0.id == id }?.isMirror == true
    }

    /// Create a new note in the currently-selected vault and prepend it to
    /// the cached `notes` list. Returns the new row on success so the host
    /// can navigate to it (e.g. auto-open in edit mode). `folder`: where the
    /// note goes, in the one request that creates it.
    @discardableResult
    public func createNote(title: String, body: String = "", tags: [String] = [], kind: String? = nil,
                           frontmatter: [String: String]? = nil, folder: String = "", in vaultID: UUID? = nil) async throws(LumiAPIError) -> RemoteNote {
        guard let id = vaultID ?? selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        let created = try await client.createNote(
            vaultID: id,
            folder: folder,
            title: title,
            body: body,
            tags: tags,
            kind: kind,
            frontmatter: frontmatter,
            hasRules: selectedVaultID == id && hasFolderRules
        )
        // Another book's list meanwhile: the note is not in it.
        guard selectedVaultID == id else { return created }
        if !notes.contains(where: { $0.id == created.id }) {
            notes.insert(created, at: 0)
        }
        // A new board is a board from the first open (no /content round trip).
        if let f = frontmatter?["kanban-plugin"] { kanbanFormats[created.id] = f }
        return created
    }

    /// What came of `copyNote`.
    public enum NoteCopy: Equatable, Sendable {
        /// `unread`: the book's files could not be listed, and the text names some.
        case copied(RemoteNote, unread: Bool)
        /// The note is not of the book that is open; nothing was created.
        case otherBook
    }

    /// A copy of a note in `folder` of the same book. The book and the
    /// account are taken once: opening another meanwhile never puts the text
    /// there. Its relative links and images keep pointing at the same files.
    public func copyNote(_ noteID: String, of vaultID: UUID, title: String, into folder: String) async throws(LumiAPIError) -> NoteCopy {
        guard selectedVaultID == vaultID else { return .otherBook }
        let client = client, rows = notes, hasRules = hasFolderRules
        let source = try await client.getNoteContent(vaultID: vaultID, noteID: noteID)
        let from = source.path.isEmpty ? noteID + ".md" : source.path, isCanvas = NoteKind.isCanvasPath(from)
        var body = source.body, unread = false
        if !isCanvas, NoteTree.dirOf(from) != folder, body.contains("](") {
            var files: [String] = []
            if LinkOps.namesFiles(body) {
                if let base = await client.baseURL,
                   let list = try? await AttachmentsClient(baseURL: base, token: await client.token, vaultID: vaultID).list() {
                    files = list.map(\.path)
                } else { unread = true }
            }
            body = LinkOps.relinked(body, from: from, to: (folder.isEmpty ? "" : folder + "/") + "n.md",
                                    paths: rows.map { $0.path.isEmpty ? $0.id + ".md" : $0.path } + files)
        }
        guard selectedVaultID == vaultID else { return .otherBook }
        // A board's marker lives in the frontmatter and a canvas is its own
        // kind: the copy keeps both.
        let board = source.kanbanPlugin.flatMap { $0.isEmpty ? nil : $0 }
        let made = try await client.createNote(vaultID: vaultID, folder: folder, title: title, body: body,
                                               kind: isCanvas ? "canvas" : nil, frontmatter: board.map { ["kanban-plugin": $0] }, hasRules: hasRules)
        if selectedVaultID == vaultID {
            if !notes.contains(where: { $0.id == made.id }) { notes.insert(made, at: 0) }
            if let board { kanbanFormats[made.id] = board }
        }
        return .copied(made, unread: unread)
    }

    /// Delete a note in the currently-selected vault and drop it from the
    /// cache. If the deleted note was the currently-open one, clear the
    /// open-note state too so the caller's UI doesn't get stranded.
    public func deleteNote(noteID: String) async throws(LumiAPIError) {
        guard let vaultID = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        try await client.deleteNote(vaultID: vaultID, noteID: noteID)
        notes.removeAll { $0.id == noteID }
        if openNoteSnapshot?.id == noteID || openSession?.noteID == noteID {
            closeOpenNote()
        }
    }

    /// Append the next page of notes. Caller-driven via a "Load more" button
    /// on long vaults.
    public func loadMoreNotes() async {
        guard let id = selectedVaultID, notesHasMore else { return }
        do {
            let resp = try await client.listNotes(
                vaultID: id,
                limit: notesPageSize,
                offset: notes.count
            )
            notes.append(contentsOf: resp.notes)
            notesHasMore = resp.notes.count >= notesPageSize
            saveListingCache()
        } catch let error where isForbidden(error) {
            notesHasMore = false
        } catch {
            lastError = error
            notesHasMore = false
        }
    }

    /// Append the next page of audit entries. Caller-driven — typically a
    /// "Load more" button hooked up to this method.
    public func loadMoreAudit() async {
        guard let id = selectedVaultID, auditHasMore else { return }
        do {
            let resp = try await client.listAuditEntries(
                vaultID: id,
                limit: auditPageSize,
                offset: auditEntries.count
            )
            auditEntries.append(contentsOf: resp.entries)
            auditHasMore = resp.entries.count >= auditPageSize
        } catch let error where isForbidden(error) {
            auditHasMore = false
        } catch {
            lastError = error
            auditHasMore = false
        }
    }

    /// Refresh just the invites list for the selected vault. Used after
    /// creating or revoking an invite to keep the displayed list current.
    public func refreshInvites() async {
        guard let id = selectedVaultID else { return }
        do {
            invites = try await client.listInvites(vaultID: id)
        } catch let error where isForbidden(error) {
            invites = []
        } catch {
            lastError = error
        }
    }

    /// Create an invite for the selected vault and prepend it to `invites`.
    /// Returns the full response (with the optional shareable `url`) so the
    /// UI can show / copy the link immediately.
    @discardableResult
    public func createInvite(
        roleID: UUID,
        maxUses: Int,
        expiresAt: Date,
        emailHint: String?
    ) async throws(LumiAPIError) -> CreatedInvite {
        guard let id = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        let created = try await client.createInvite(
            vaultID: id,
            roleID: roleID,
            maxUses: maxUses,
            expiresAt: expiresAt,
            emailHint: emailHint
        )
        // Refresh the canonical list so newly-created rows include
        // server-assigned timestamps (created_at, vault_id, inviter_user_id).
        await refreshInvites()
        return created
    }

    /// Revoke an invite by token. Drops it from the local cache immediately
    /// on success so the UI updates without waiting for a list refresh.
    public func revokeInvite(token: String) async throws(LumiAPIError) {
        guard let id = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        try await client.revokeInvite(vaultID: id, token: token)
        await refreshInvites()
    }

    /// Change a member's role in the selected vault (`members.manage`) and
    /// reload the member list. `owner_protected` / `sole_admin` rethrow typed.
    public func changeMemberRole(userID: UUID, roleID: UUID) async throws(LumiAPIError) {
        guard let id = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        try await client.changeMemberRole(vaultID: id, userID: userID, roleID: roleID)
        await reloadMembers(id)
    }

    /// Remove a member from the selected vault (`members.manage`).
    public func removeMember(userID: UUID) async throws(LumiAPIError) {
        guard let id = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        try await client.removeMember(vaultID: id, userID: userID)
        await reloadMembers(id)
    }

    private func reloadMembers(_ id: UUID) async {
        if let fresh = try? await client.listMembers(vaultID: id), selectedVaultID == id { members = fresh }
    }

    /// Create a new vault server-side and prepend it to the local cache.
    /// Caller becomes Admin. Returns the created vault so the UI can select
    /// it without waiting for a full list refresh.
    @discardableResult
    public func createVault(name: String, slug: String? = nil) async throws(LumiAPIError) -> RemoteVault {
        let vault = try await client.createVault(name: name, slug: slug)
        // Server returns the canonical row; insert at the top so newest is
        // most visible. Avoid dupes if a refresh happens concurrently.
        if !vaults.contains(where: { $0.id == vault.id }) {
            vaults.insert(vault, at: 0)
        }
        return vault
    }

    /// Rename the given vault. Updates the cached row and (if it's the
    /// currently selected vault) keeps `selectedVaultID` intact.
    @discardableResult
    public func renameVault(vaultID: UUID, name: String) async throws(LumiAPIError) -> RemoteVault {
        let updated = try await client.renameVault(vaultID: vaultID, name: name)
        if let idx = vaults.firstIndex(where: { $0.id == vaultID }) {
            vaults[idx] = updated
        }
        return updated
    }

    /// Transfer ownership of the currently-selected vault to another member
    /// (owner-only server-side). Replaces the cached vault row with the
    /// returned DTO so `selectedVaultOwner` reflects the new owner
    /// immediately. Errors rethrow typed — an `owner_protected` /
    /// validation failure carries the server's readable message in the
    /// error's `detail` slot.
    @discardableResult
    public func transferOwnership(newOwnerUserID: UUID) async throws(LumiAPIError) -> RemoteVault {
        guard let id = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        let updated = try await client.transferOwnership(vaultID: id, newOwnerUserID: newOwnerUserID)
        if let idx = vaults.firstIndex(where: { $0.id == id }) {
            vaults[idx] = updated
        }
        return updated
    }

    /// Fork the currently-selected vault to another user on this server
    /// (SPEC-V3 share-a-copy; capability `vault.export`). Returns the
    /// fork's vault DTO — owned by the recipient, so it is deliberately
    /// NOT inserted into our `vaults` cache (we're not a member of it).
    /// Unknown recipients rethrow with `isRecipientNotFound == true`.
    @discardableResult
    public func sendCopy(recipientUsername: String) async throws(LumiAPIError) -> RemoteVault {
        guard let id = selectedVaultID else {
            throw LumiAPIError.network(message: L("errors.no_book_selected"))
        }
        return try await client.copyVault(vaultID: id, recipientUsername: recipientUsername)
    }

    /// Delete the given vault server-side. Drops it from the cache; clears
    /// the active selection if it was that vault.
    public func deleteVault(vaultID: UUID) async throws(LumiAPIError) {
        try await client.deleteVault(vaultID: vaultID)
        vaults.removeAll { $0.id == vaultID }
        if selectedVaultID == vaultID {
            selectedVaultID = nil
            members = []
            roles = []
            invites = []
            auditEntries = []
            auditHasMore = false
            notes = []
            notesHasMore = false
            openNoteSnapshot = nil
            destroyOpenSession()
        }
    }

    /// Wipe all state. Call on sign-out so the next sign-in starts clean.
    public func clear() {
        destroyAllSessions()
        isOffline = false
        staleListingDate = nil
        cachedCapabilities = nil
        vaults = []
        selectedVaultID = nil
        members = []
        roles = []
        invites = []
        auditEntries = []
        auditHasMore = false
        notes = []
        notesHasMore = false
        folderRules = []
        openNoteSnapshot = nil
        openNoteError = nil
        openNoteIsLoading = false
        lastError = nil
        isLoading = false
    }
}

private func isForbidden(_ error: LumiAPIError) -> Bool {
    if case let .server(status, _, _) = error, status == 403 { return true }
    return false
}

#if canImport(YSwift)
extension NoteSyncSession: PoolableSession {
    /// Never handed to another pane once it stopped for good.
    public var isPoolUsable: Bool { !isDestroyed && termination == nil }
}
#endif
