import Foundation
import Observation

/// Glue between accounts, the book registry and the per-account feeds
/// (SPEC-LIVROS A3). One `FeedConnection` per signed-in account — never per
/// book. Owns cursors/heads, catch-up, reconcile-on-connect, and exposes
/// `status(for:)` for the UI.
@Observable
@MainActor
public final class BooksSyncEngine {
    public static let cursorsKey = "lumi.books.cursors.v1"
    public static let owedKey = "lumi.books.owed.v1"

    public private(set) var feedState: [AccountKey: AccountFeedState] = [:]
    public private(set) var catchUp: [String: CatchUpSnapshot] = [:]
    public private(set) var revoked: Set<String> = []
    public private(set) var remote: [String: RemoteVault] = [:]
    public private(set) var canEdit: [String: Bool] = [:]
    public private(set) var alternates: [String: [AccountKey]] = [:]
    public private(set) var lastSyncedAt: [String: Date] = [:]
    /// Last 5 errors per book (for the details popover).
    public private(set) var recentErrors: [String: [String]] = [:]
    /// Files in a book's folder whose note left, by book. Shown on this
    /// device and nowhere else: no log and no server gets a path.
    public var folderLeft: [String: [FolderLeft]] = [:]
    /// Files in a book's folder with properties that are not the server's.
    public var folderDiffers: [String: [FolderDiffers]] = [:]
    /// Files in a book's folder that the server did not take.
    public var folderHeld: [String: [FolderHeld]] = [:]
    /// Books whose folder waits because the server asked for time.
    public var folderPauses: [String: Date] = [:]
    /// Books whose folder another program keeps: why it is left alone here.
    public var folderKeeper: [String: String] = [:]
    /// Federation notices not yet acknowledged by the user.
    public var pendingNotices: [FederationNotice] = []
    /// "3 books added from lumi.work.com" banner.
    public var addedBanner: String?
    /// Editor phase for the book whose note is open (set by the host).
    public var openEditor: (bookID: String, snapshot: EditorSnapshot)?
    /// Notes per book with offline edits the server has not acknowledged
    /// (persisted replicas, set by the host). Counts as "pending" input.
    public var pendingReplicas: [String: Int] = [:]
    /// Access to a bound book ended (`vault.revoked`, missing from
    /// `hello`): the host wipes its offline replicas (LGPD).
    /// The second argument is the `vault.revoked` reason (nil: unknown,
    /// e.g. missing from `hello`); see `RevokeReason.offersExport`.
    @ObservationIgnored public var onAccessRevoked: ((Book, String?) -> Void)?
    /// `session.ended` for an account: the host wipes its replicas.
    @ObservationIgnored public var onSessionEnded: ((AccountKey) -> Void)?
    /// Called after a catch-up for a book; `nil` outcome = "refetch the
    /// list" (server without `/changes`).
    @ObservationIgnored public var onNotesChanged: ((String, CatchUpOutcome?) -> Void)?
    /// The notes this device knows of a book (listed, open, or with an
    /// offline replica), asked before a full list replaces them: one that
    /// the list leaves out is looked up before it counts as gone.
    @ObservationIgnored public var knownNotes: ((String) -> Set<String>)?
    /// What is known of when each note of a book with a text here was last
    /// there.
    @ObservationIgnored public var lastSeen: ((String) -> [String: NoteSeen])?
    /// Every `hello` (first connect and each reconnect): the host fetches
    /// the pending AI confirmations it may have missed (SPEC-AI §6.3).
    @ObservationIgnored public var onFeedHello: ((AccountKey) -> Void)?
    /// `ai.confirm` for this account's user.
    @ObservationIgnored public var onAIConfirm: ((AccountKey, AIConfirmEvent) -> Void)?
    /// `ai.changeset` on a book this account reads.
    @ObservationIgnored public var onAIChangeset: ((AccountKey, AIChangesetEvent) -> Void)?
    /// `vault.updated` with `ai_policy` in `fields`: the banner refreshes.
    @ObservationIgnored public var onAIPolicyChanged: ((Book) -> Void)?
    /// A bound book's settings changed (`vault.updated` with `settings`:
    /// templates, folder rules, task statuses, daily notes).
    @ObservationIgnored public var onSettingsChanged: ((Book) -> Void)?

    @ObservationIgnored public let accounts: AccountsStore
    @ObservationIgnored public let registry: BooksRegistry
    @ObservationIgnored private let feedSession: URLSession
    @ObservationIgnored private let feedConfig: FeedConnection.Config
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var feeds: [AccountKey: FeedConnection] = [:]
    @ObservationIgnored private var feedTasks: [AccountKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var changesUnsupported: Set<AccountKey> = []
    @ObservationIgnored private var cursors: [String: Int64]

    /// What a book still has to ask the server, on disk before the cursor
    /// moves past the reason for it. Ids only.
    struct Owed: Codable, Equatable {
        /// The folder rules changed and the list was not read since.
        var list = false
        /// Notes that a list left out, with no answer about each; true: after
        /// a folder rule, so out of sight until there is one.
        var notes: [String: Bool] = [:]
        /// Notes that a server restored from a backup does not have. Not asked
        /// about: they stay until it lists them, or the person decides.
        var lacking: Set<String>?
        /// The server went back to a backup, and what it lacks was not read
        /// since: its head may be past the cursor again by then.
        var behind: Bool?
        /// The head it went back to.
        var wentTo: Int64?
        /// Of what it lacks, what may have been hidden from this account: out
        /// of sight until the server lists it, and never offered.
        var withheld: Set<String>?
        /// Of those, the ones to ask about again, by when they were seen.
        var undecided: [String: NoteSeen]?
        var isEmpty: Bool { !list && notes.isEmpty && (lacking ?? []).isEmpty && (withheld ?? []).isEmpty && behind != true }
        var toAsk: Set<String> { Set(notes.keys).subtracting(lacking ?? []) }
        var hasQuestions: Bool { list || !toAsk.isEmpty || undecided?.isEmpty == false }
        var hidden: Set<String> { Set(notes.filter(\.value).keys).union(withheld ?? []) }

        /// These wait no more.
        mutating func release(_ ids: Set<String>) {
            withheld?.subtract(ids)
            for id in ids { undecided?[id] = nil }
            if withheld?.isEmpty == true { withheld = nil }
            if undecided?.isEmpty == true { undecided = nil }
        }
    }
    @ObservationIgnored private(set) var owed: [String: Owed]
    /// Folder changes heard of per book: a list read during one is stale.
    @ObservationIgnored private var ruleChanges: [String: Int] = [:]
    @ObservationIgnored private var settling: Set<String> = []
    @ObservationIgnored private var settleAgain: Set<String> = []
    @ObservationIgnored private var retries: [String: (times: Int, task: Task<Void, Never>)] = [:]
    /// Notes the host was told to close already.
    @ObservationIgnored private var closed: [String: Set<String>] = [:]
    /// How long notes are asked about before open ones close.
    @ObservationIgnored var askSeconds: Double = 5
    /// Before asking again: 30 s, doubling up to 15 min.
    @ObservationIgnored var retryDelay: (Int) -> Double = { min(900, 30 * pow(2, Double(min($0, 10)))) }
    /// The folder rules of a book changed (its folder mirror asks too).
    @ObservationIgnored public var onFoldersChanged: ((String) -> Void)?

    public init(accounts: AccountsStore, registry: BooksRegistry, defaults: UserDefaults = .standard,
                feedSession: URLSession = .shared, feedConfig: FeedConnection.Config = .init()) {
        self.accounts = accounts
        self.registry = registry
        self.defaults = defaults
        self.feedSession = feedSession
        self.feedConfig = feedConfig
        let raw = defaults.dictionary(forKey: Self.cursorsKey) as? [String: NSNumber] ?? [:]
        self.cursors = raw.mapValues(\.int64Value)
        self.owed = defaults.data(forKey: Self.owedKey).flatMap { try? JSONDecoder().decode([String: Owed].self, from: $0) } ?? [:]
    }

    // MARK: Status

    public func cursor(_ bookID: String) -> Int64 { cursors[bookID] ?? 0 }

    public func status(for book: Book) -> BookSyncStatus {
        let key = book.accountKey
        let snapshot = BookStatusBook(
            kind: book.kind,
            hasAccount: key.flatMap { accounts.account($0) } != nil,
            hasToken: key.map { accounts.state($0).isSignedIn } ?? false,
            hasVaultID: book.vaultID != nil,
            revoked: revoked.contains(book.id),
            canEdit: canEdit[book.id] ?? true
        )
        var cu = catchUp[book.id] ?? CatchUpSnapshot()
        cu.cursor = cursor(book.id)
        var editor = openEditor?.bookID == book.id ? openEditor!.snapshot : EditorSnapshot()
        if (pendingReplicas[book.id] ?? 0) > 0 { editor.pending = true }
        let status = bookStatus(book: snapshot, accountFeed: key.flatMap { feedState[$0] }, catchUp: cu,
                                editor: editor, restHealth: key.flatMap { accounts.restHealth[$0] })
        return status
    }

    // MARK: Lifecycle

    /// Start/stop feeds to match the signed-in accounts, then reconcile.
    public func syncAccounts() async {
        let live = Set(accounts.accounts.map(\.key).filter { accounts.state($0).isSignedIn })
        for key in feeds.keys where !live.contains(key) { await stopFeed(key) }
        for key in live where feeds[key] == nil { startFeed(key) }
        await refreshListings()
    }

    public func stopAll() async {
        for key in Array(feeds.keys) { await stopFeed(key) }
    }

    /// "Tentar agora".
    public func retryNow(_ book: Book) async {
        if let key = book.accountKey, let feed = feeds[key] { await feed.retryNow() }
        if let key = book.accountKey, feeds[key] == nil, accounts.state(key).isSignedIn { startFeed(key) }
        await refreshListings()
        if var cu = catchUp[book.id], case .failed = cu.phase { cu.phase = .idle; catchUp[book.id] = cu }
        await runCatchUp(book.id)
    }

    /// "Trocar servidor": rebind, reset the per-server cursor, drop list
    /// caches. Local Y.Docs are kept (CRDT §10 S5).
    public func switchServer(_ bookID: String, to key: AccountKey) async {
        guard registry.switchServer(bookID, to: key) else { return }
        setCursor(bookID, 0)
        oweNothing(bookID)
        (folderLeft[bookID], folderPauses[bookID]) = (nil, nil)
        (folderDiffers[bookID], folderHeld[bookID]) = (nil, nil)
        folderKeeper[bookID] = nil
        catchUp[bookID] = nil
        revoked.remove(bookID)
        remote[bookID] = nil
        await refreshListings()
        await runCatchUp(bookID)
    }

    public func forgetBook(_ bookID: String) {
        revoked.remove(bookID)
        catchUp[bookID] = nil
        remote[bookID] = nil
        oweNothing(bookID)
        (folderLeft[bookID], folderPauses[bookID]) = (nil, nil)
        (folderDiffers[bookID], folderHeld[bookID]) = (nil, nil)
        folderKeeper[bookID] = nil
        setCursor(bookID, nil)
    }

    // MARK: Listings + reconcile (§2.4)

    public func refreshListings() async {
        let keys = accounts.accounts.filter { accounts.state($0.key).isSignedIn }
        var listings: [AccountListing] = []
        for acc in keys {
            guard let client = accounts.client(for: acc.key) else { continue }
            if let vaults = try? await client.listVaults() {
                listings.append(AccountListing(key: acc.key, accountAddedAt: acc.addedAt, vaults: vaults))
            }
        }
        guard !listings.isEmpty else { return }
        let result = BookReconciler.reconcile(
            books: registry.books, listings: listings, pendingSlugs: registry.pendingSlugs,
            dismissedVaultIDs: registry.dismissedVaultIDs, now: Date())
        let fresh = registry.apply(result)
        pendingNotices.append(contentsOf: fresh)
        if !result.added.isEmpty {
            let byServer = Dictionary(grouping: result.added.compactMap { registry.book($0)?.serverURL }, by: { $0 })
            addedBanner = byServer.map { "\($0.value.count) book\($0.value.count == 1 ? "" : "s") added from \(ServerURL.displayHost($0.key))" }
                .sorted().joined(separator: " · ")
        }
        for (id, vault) in result.remote {
            remote[id] = vault
            if let ce = vault.canEdit { canEdit[id] = ce }
            if let head = vault.head { setHead(id, head) }
        }
        alternates = result.alternates
        for id in result.revoked { markRevoked(id, reason: "removed") }
        for id in result.remote.keys { revoked.remove(id) }
        for b in registry.books where b.kind == .bound {
            await runCatchUpIfBehind(b.id)
            settleSoon(b.id)
        }
    }

    // MARK: Feed handling

    private func startFeed(_ key: AccountKey) {
        guard let base = URL(string: key.serverURL) else { return }
        let accounts = self.accounts
        let feed = FeedConnection(baseURL: base, session: feedSession, config: feedConfig,
                                  tokenProvider: { await accounts.token(for: key) })
        feeds[key] = feed
        feedState[key] = .connecting
        feedTasks[key] = Task { [weak self] in
            await feed.start()
            for await output in feed.outputs {
                guard let self else { return }
                await self.handle(output, from: key)
            }
        }
    }

    private func stopFeed(_ key: AccountKey) async {
        feedTasks[key]?.cancel()
        feedTasks[key] = nil
        if let feed = feeds.removeValue(forKey: key) { await feed.stop() }
        feedState[key] = nil
    }

    /// Book bound to `vaultID` *through this account*. Events for a vault
    /// that the book syncs via another server (an alternate) are ignored.
    private func boundBook(_ vaultID: String, via key: AccountKey) -> Book? {
        guard let b = registry.book(vaultID: vaultID), b.accountKey == key else { return nil }
        return b
    }

    func handle(_ output: FeedConnection.Output, from key: AccountKey) async {
        switch output {
        case .state(let s):
            feedState[key] = s
            if s == .authDead { accounts.markNeedsSignIn(key, reason: L("sync.reason.session_ended")) }
        case .problem(let message):
            for b in registry.books where b.accountKey == key { logError(b.id, message) }
        case .event(let event):
            await handle(event, from: key)
        }
    }

    private func handle(_ event: FeedEvent, from key: AccountKey) async {
        switch event {
        case .hello(let hello):
            let listed = Set(hello.vaults.map(\.vaultID))
            let unknown = hello.vaults.contains { registry.book(vaultID: $0.vaultID) == nil }
            for v in hello.vaults {
                guard let b = boundBook(v.vaultID, via: key) else { continue }
                canEdit[b.id] = v.canEdit
                revoked.remove(b.id)
                setHead(b.id, v.seq)
            }
            for b in registry.books where b.accountKey == key {
                if let vid = b.vaultID, !listed.contains(vid) {
                    markRevoked(b.id, reason: "removed")
                    oweNothing(b.id)
                    // Deleted or access lost: unknown, keep the export offer.
                    onAccessRevoked?(b, nil)
                }
            }
            onFeedHello?(key)
            if unknown { await refreshListings() }
            for b in registry.books where b.accountKey == key {
                await runCatchUpIfBehind(b.id)
                settleSoon(b.id)
            }
        case .vaultHead(let vid, let seq):
            guard let b = boundBook(vid, via: key) else { return }
            setHead(b.id, seq)
            await runCatchUpIfBehind(b.id)
        case .vaultAccess(let vid, _, let ce):
            if let b = boundBook(vid, via: key) {
                canEdit[b.id] = ce
                revoked.remove(b.id)
                settleSoon(b.id)
                // The access chip follows (`access`, `via`; SPEC-ENTERPRISE §5.5).
                if let uuid = b.vaultUUID, let client = accounts.client(for: key),
                   let detail = try? await client.vaultDetail(id: uuid) {
                    remote[b.id] = detail
                    if let ce = detail.canEdit { canEdit[b.id] = ce }
                }
            } else if registry.book(vaultID: vid) == nil {
                await refreshListings()
            }
        case .vaultUpdated(let vid, let fields):
            if fields.contains("ai_policy"), let b = boundBook(vid, via: key) { onAIPolicyChanged?(b) }
            if fields.contains("settings"), let b = boundBook(vid, via: key) { onSettingsChanged?(b) }
            if fields.contains("folders"), let b = boundBook(vid, via: key) { foldersChanged(b.id); settleSoon(b.id) }
            guard let b = boundBook(vid, via: key), let uuid = b.vaultUUID,
                  let client = accounts.client(for: key) else { return }
            if let detail = try? await client.vaultDetail(id: uuid) {
                remote[b.id] = detail
                registry.updateCachedName(b.id, to: detail.name)
                if let ce = detail.canEdit { canEdit[b.id] = ce }
            }
        case .vaultRevoked(let vid, let reason):
            guard let b = boundBook(vid, via: key) else { return }
            markRevoked(b.id, reason: reason)
            oweNothing(b.id)
            onAccessRevoked?(b, reason)
        case .sessionEnded:
            // Our own sign-out may be answered here before its request is:
            // what was promised to stay must stay.
            guard !accounts.isLeaving(key) else { return }
            accounts.markNeedsSignIn(key, reason: L("sync.reason.session_ended"))
            onSessionEnded?(key)
        case .aiConfirm(let ev):
            onAIConfirm?(key, ev)
        case .aiChangeset(let ev):
            onAIChangeset?(key, ev)
        case .reconnect, .unknown:
            break
        }
    }

    // MARK: Catch-up

    /// A folder rule (or an ACL row, or a group change that affects one)
    /// changed (SPEC-ENTERPRISE §8.8): the book is listed again, and what the
    /// list leaves out goes from every replica, cached body and index entry
    /// (`CatchUpOutcome.foldersChanged`). Owed, on disk, until it is done.
    public func resyncAfterFolderChange(_ bookID: String) async {
        foldersChanged(bookID)
        await settle(bookID)
    }

    /// The feed goes on while the questions wait for their answers.
    private func settleSoon(_ bookID: String) {
        guard owed[bookID] != nil else { return }
        Task { await settle(bookID) }
    }

    private func foldersChanged(_ bookID: String) {
        guard let book = registry.book(bookID), book.kind == .bound else { return }
        ruleChanges[bookID, default: 0] += 1
        owe(bookID) { $0.list = true }
        onFoldersChanged?(bookID)
    }

    /// Before any server answers: what was out of sight when the app closed
    /// is out of sight now, in every place. `withheld`: what the disk has
    /// texts for; one that nobody remembers to ask about is asked about. Why
    /// it was put away is not known any more, so a 404 is no reason to erase it.
    public func hideWaiting(withheld: Set<ReplicaKey> = []) {
        for key in withheld {
            guard let book = registry.book(vaultID: key.vaultID.uuidString.lowercased()), book.accountKey == key.account,
                  owed[book.id]?.notes[key.noteID] == nil, owed[book.id]?.withheld?.contains(key.noteID) != true else { continue }
            owe(book.id) {
                $0.withheld = ($0.withheld ?? []).union([key.noteID])
                $0.undecided = ($0.undecided ?? [:]).merging([key.noteID: NoteSeen()]) { a, _ in a }
            }
        }
        for (id, o) in owed where !o.hidden.isEmpty {
            var out = CatchUpOutcome(newCursor: cursor(id))
            (out.waiting, out.withheld) = (o.hidden, o.withheld ?? [])
            closed[id] = o.hidden
            onNotesChanged?(id, out)
        }
    }

    /// Notes of a book that are out of sight until the server answers.
    public func waitingNotes(_ bookID: String) -> Set<String> { owed[bookID]?.hidden ?? [] }

    /// Of what the host was told: these are open still, and what is withheld
    /// for those did not move. Both are asked about again.
    public func notDone(_ bookID: String, open: Set<String>, withheld: Set<String>) {
        closed[bookID]?.subtract(open)
        // Not asked about any more: its next round is only to close it.
        let held = open.intersection(owed[bookID]?.withheld ?? [])
        if !held.isEmpty {
            owe(bookID) { o in for id in held where o.undecided?[id] == nil { o.undecided = (o.undecided ?? [:]).merging([id: NoteSeen()]) { a, _ in a } } }
            if retries[bookID] == nil, !settling.contains(bookID) { askLater(bookID) }
        }
        guard !withheld.isEmpty, registry.book(bookID) != nil else { return }
        // Listed, so in sight: only its text is still to come.
        owe(bookID) { o in for id in withheld where o.notes[id] == nil { o.notes[id] = false } }
        if retries[bookID] == nil, !settling.contains(bookID) { askLater(bookID) }
    }

    /// Asks the server what a book owes, one round at a time.
    func settle(_ bookID: String) async {
        guard owed[bookID] != nil else { return }
        guard settling.insert(bookID).inserted else { settleAgain.insert(bookID); return }
        retries[bookID]?.task.cancel()
        var over = false
        repeat {
            settleAgain.remove(bookID)
            over = await settleOnce(bookID)
        } while settleAgain.contains(bookID)
        settling.remove(bookID)
        if over { retries[bookID] = nil } else { askLater(bookID) }
    }

    /// True: nothing is owed, or nobody can be asked (then `hello` asks).
    private func settleOnce(_ bookID: String) async -> Bool {
        guard owed[bookID] != nil, let book = registry.book(bookID), let key = book.accountKey, let vault = book.vaultUUID,
              accounts.state(key).isSignedIn, !revoked.contains(bookID), let client = accounts.client(for: key) else { return true }
        // Whether the answers are still about this book, bound the same way.
        func isSame() -> Bool { owed[bookID] != nil && isBound(bookID, key, vault) }
        guard await client.pause() == 0 else { return false }
        if owed[bookID]?.list == true {
            let change = ruleChanges[bookID]
            // Before the list: a note made meanwhile is not missing from it.
            let known = (knownNotes?(bookID) ?? []).union((owed[bookID]?.notes ?? [:]).keys)
            let list: CatchUp.Listed
            do {
                list = try await CatchUp.listed(client: client, vaultID: vault)
            } catch {
                logError(bookID, "folders resync: \(error)")
                return false
            }
            let head = list.head
            guard isSame() else { return true }
            // Restored from a backup: that comes first, since what is not
            // there says nothing about the rules.
            if head > 0, head < cursor(bookID) {
                await runCatchUp(bookID)
                return false
            }
            let listed = Set(list.notes.map(\.id)), lacking = (owed[bookID]?.lacking ?? []).subtracting(listed)
            let kept = owed[bookID]?.withheld ?? [], held = kept.subtracting(listed)
            let missing = known.subtracting(listed).subtracting(lacking).subtracting(held)
            var out = CatchUpOutcome(fullList: list.notes, newCursor: head, foldersChanged: true)
            let was = owed[bookID]?.notes ?? [:], before = Set(was.keys)
            out.back = before.union(kept).intersection(listed)
            // Made since the list was asked for: it says nothing about them.
            out.unsure = (knownNotes?(bookID) ?? []).subtracting(known).subtracting(listed).union(lacking)
            // One page is one answer; between two, a live note can fall.
            if list.single { out.accessChanges = Self.hidden(before.intersection(missing)) } else { out.waiting = missing }
            out.waiting.formUnion(held)
            out.withheld = held
            owe(bookID) {
                $0.notes = (list.single ? [:] : Dictionary(uniqueKeysWithValues: missing.map { ($0, true) }))
                    .merging(was.filter { lacking.contains($0.key) }) { a, _ in a }
                $0.lacking = lacking.isEmpty ? nil : lacking
                $0.release(listed)
                if change == self.ruleChanges[bookID] { $0.list = false }
            }
            closed[bookID]?.formIntersection(out.waiting)
            setCursor(bookID, head)
            var cu = catchUp[bookID] ?? CatchUpSnapshot()
            if cu.head.map({ $0 < head }) ?? true { cu.head = head }
            catchUp[bookID] = cu
            onNotesChanged?(bookID, out)
            await runCatchUpIfBehind(bookID)
        }
        if owed[bookID]?.undecided?.isEmpty == false {
            await settleUndecided(bookID, client: client, vault: vault)
            guard isSame() else { return true }
        }
        guard let ids = owed[bookID]?.toAsk, !ids.isEmpty else { return owed[bookID]?.hasQuestions != true }
        let a = await CatchUp.ask(client: client, vaultID: vault, ids, seconds: askSeconds)
        guard isSame(), let left = owed[bookID]?.notes else { return true }
        var out = CatchUpOutcome(newCursor: cursor(bookID))
        // The feed may have said more about some of them meanwhile.
        out.upserts = a.found.filter { left[$0.id] != nil }
        out.back = Set(out.upserts.map(\.id))
        // Meanwhile the server may have turned out to be a restored one.
        let gone = a.gone.intersection(left.keys).subtracting(owed[bookID]?.lacking ?? [])
        (out.gone, out.accessChanges) = (gone, Self.hidden(gone.filter { left[$0] == true }))
        let still = left.filter { !out.back.contains($0.key) && !gone.contains($0.key) }
        out.closing = Set(still.filter(\.value).keys).subtracting(closed[bookID] ?? [])
        closed[bookID, default: []].formUnion(out.closing)
        closed[bookID]?.formIntersection(Set(still.keys).union(owed[bookID]?.withheld ?? []))
        owe(bookID) { $0.notes = still }
        if !(out.back.isEmpty && out.gone.isEmpty && out.closing.isEmpty) { onNotesChanged?(bookID, out) }
        return owed[bookID]?.hasQuestions != true
    }

    /// Asks again about what a restored server lacks, when the changes could
    /// not be read, and closes what could not be closed.
    private func settleUndecided(_ bookID: String, client: LumiAPIClient, vault: UUID) async {
        guard let was = owed[bookID], let ids = was.undecided, let key = registry.book(bookID)?.accountKey else { return }
        let a = await CatchUp.ask(client: client, vaultID: vault, Set(ids.keys), seconds: askSeconds)
        // No head that is known: nothing is above it.
        let lost = await CatchUp.sort(a.gone, client: client, vaultID: vault, to: was.wentTo ?? .max, seen: ids)
        // The feed may have said more, or another restore came, meanwhile.
        guard isBound(bookID, key, vault), owed[bookID]?.wentTo == was.wentTo else { return }
        let left = Set((owed[bookID]?.undecided ?? [:]).keys)
        var out = CatchUpOutcome(newCursor: cursor(bookID))
        out.upserts = a.found.filter { left.contains($0.id) }
        out.lacking = lost.offered.intersection(left)
        out.gone = lost.deleted.intersection(left)
        out.accessChanges = lost.entries.filter { left.contains($0.id) }
        out.back = Set(out.upserts.map(\.id)).union(out.lacking).union(out.gone)
        let over = out.back.union(out.accessChanges.map(\.id))
        owe(bookID) { o in
            o.release(over)
            for id in lost.withheld { o.undecided?[id] = nil }
            if o.undecided?.isEmpty == true { o.undecided = nil }
            if !out.lacking.isEmpty { o.lacking = (o.lacking ?? []).union(out.lacking) }
        }
        out.closing = (owed[bookID]?.withheld ?? []).subtracting(closed[bookID] ?? [])
        out.withheld = out.closing
        closed[bookID, default: []].formUnion(out.closing)
        closed[bookID]?.subtract(over)
        if !(over.isEmpty && out.closing.isEmpty) { onNotesChanged?(bookID, out) }
    }

    private func askLater(_ bookID: String) {
        guard owed[bookID]?.hasQuestions == true else { retries[bookID] = nil; return }
        let times = retries[bookID]?.times ?? 0, client = registry.book(bookID)?.accountKey.flatMap { accounts.client(for: $0) }
        let delay = retryDelay(times)
        let task = Task { [weak self] in
            let pause = await client?.pause() ?? 0
            try? await Task.sleep(for: .seconds(max(delay, pause)))
            guard !Task.isCancelled, let self else { return }
            // On its own: `settle` cancels the wait it replaces.
            self.settleSoon(bookID)
        }
        retries[bookID] = (times: times + 1, task: task)
    }

    /// What a catch-up says about the notes that are waited for, and the new
    /// ones to wait for; written down before the cursor moves.
    private func weigh(_ outcome: inout CatchUpOutcome, _ bookID: String) {
        var notes = owed[bookID]?.notes ?? [:]
        // The same note under another id: what is kept for it goes along.
        for d in outcome.accessChanges {
            if case let .rekeyed(new) = d.goneReason, let was = notes.removeValue(forKey: d.id) { notes[new] = was }
        }
        let listed = Set((outcome.fullList ?? outcome.upserts).map(\.id))
        // What a restored server lacks is not missing from a later list.
        let kept = owed[bookID]?.withheld ?? []
        // What a folder rule had put out of sight stays so after a restore.
        let shut = outcome.lacking.filter { notes[$0] == true || kept.contains($0) }
        outcome.lacking.subtract(shut)
        // Named by an entry: it is that entry that counts from here on.
        let told = Set(outcome.accessChanges.map(\.id))
        var held = kept.union(outcome.withheld).union(shut).subtracting(listed).subtracting(told)
        for d in outcome.accessChanges where kept.contains(d.id) {
            if case let .rekeyed(new) = d.goneReason, !listed.contains(new) { held.insert(new) }
        }
        let lacking = (owed[bookID]?.lacking ?? []).union(outcome.lacking).subtracting(listed).subtracting(outcome.deleted)
            .subtracting(outcome.gone).subtracting(told).subtracting(held)
        // Out of sight already, for whatever reason: not to be offered later.
        let decided = kept.union(notes.filter(\.value).keys)
        for id in held { notes[id] = nil }
        var undecided = (owed[bookID]?.undecided ?? [:]).filter { held.contains($0.key) }
        if !outcome.undecided.isEmpty {
            let seen = lastSeen?(bookID) ?? [:]
            for id in outcome.undecided where held.contains(id) && !decided.contains(id) { undecided[id] = seen[id] ?? NoteSeen() }
        }
        outcome.gone.subtract(lacking)
        if outcome.fullList != nil { outcome.unsure.formUnion(lacking.union(held)) }
        outcome.gone.subtract(held)
        outcome.withheld = held
        if outcome.fullList != nil || held != kept { outcome.waiting.formUnion(held) }
        outcome.closing.formUnion(held.subtracting(closed[bookID] ?? []))
        closed[bookID, default: []].formUnion(held)
        closed[bookID]?.subtract(kept.subtracting(held))
        outcome.back = Set(notes.keys).union(kept).intersection(listed)
        var gone = outcome.gone.union(outcome.deleted).subtracting(held)
        // The whole list in one page names every note there is.
        if outcome.fullList != nil { gone.formUnion(Set(notes.keys).subtracting(outcome.unsure)) }
        gone.subtract(listed)
        outcome.accessChanges += Self.hidden(gone.filter { notes[$0] == true })
        for id in listed.union(gone) { notes[id] = nil }
        for id in outcome.unsure.subtracting(lacking).subtracting(held) where notes[id] == nil { notes[id] = false }
        guard notes != owed[bookID]?.notes ?? [:] || lacking != owed[bookID]?.lacking ?? [] || held != kept
            || undecided != owed[bookID]?.undecided ?? [:] else { return }
        owe(bookID) {
            ($0.notes, $0.lacking) = (notes, lacking.isEmpty ? nil : lacking)
            ($0.withheld, $0.undecided) = (held.isEmpty ? nil : held, undecided.isEmpty ? nil : undecided)
        }
        if retries[bookID] == nil, !settling.contains(bookID) { askLater(bookID) }
    }

    /// Notes of a book that its server lost in a restore.
    public func lackingNotes(_ bookID: String) -> Set<String> { owed[bookID]?.lacking ?? [] }

    /// The person sent one of them as a new note, or discarded it.
    public func decided(_ bookID: String, note id: String) {
        guard owed[bookID]?.lacking?.contains(id) == true else { return }
        owe(bookID) { o in
            o.lacking?.remove(id)
            if o.lacking?.isEmpty == true { o.lacking = nil }
        }
    }

    public enum Standing: Sendable, Equatable { case lacks, isThere, withheld, noAnswer }

    /// Asked right before it is sent as a new note: someone else may have
    /// put it back, or hidden it since it was offered. Only `lacks` lets it
    /// be sent.
    public func standing(_ bookID: String, note id: String) async -> Standing {
        guard let book = registry.book(bookID), let key = book.accountKey, let vault = book.vaultUUID,
              isBound(bookID, key, vault), let client = accounts.client(for: key) else { return .noAnswer }
        let a = await CatchUp.ask(client: client, vaultID: vault, [id], seconds: askSeconds)
        guard isBound(bookID, key, vault) else { return .noAnswer }
        if let found = a.found.first {
            decided(bookID, note: id)
            onNotesChanged?(bookID, CatchUpOutcome(upserts: [found], newCursor: cursor(bookID)))
            return .isThere
        }
        guard a.gone.contains(id) else { return .noAnswer }
        let all = await CatchUp.entries(client: client, vaultID: vault, of: [id])
        guard let all, isBound(bookID, key, vault), !all.live.contains(id) else { return .noAnswer }
        guard owed[bookID]?.lacking?.contains(id) == true else { return .withheld }
        if all.isWhole, all.of[id]?.contains(where: { $0.goneReason != .deleted }) != true { return .lacks }
        decided(bookID, note: id)
        owe(bookID) { $0.withheld = ($0.withheld ?? []).union([id]) }
        closed[bookID, default: []].insert(id)
        var out = CatchUpOutcome(newCursor: cursor(bookID))
        (out.withheld, out.waiting, out.closing) = ([id], [id], [id])
        onNotesChanged?(bookID, out)
        return .withheld
    }

    /// Notes that a folder rule took away, as the server would say it.
    private static func hidden(_ ids: Set<String>) -> [VaultChangesResponse.Deleted] {
        ids.sorted().map { .init(id: $0, seq: 0, reason: "hidden") }
    }

    private func owe(_ bookID: String, _ change: (inout Owed) -> Void) {
        var o = owed[bookID] ?? Owed()
        change(&o)
        owed[bookID] = o.isEmpty ? nil : o
        if o.isEmpty { closed[bookID] = nil }
        defaults.set(try? JSONEncoder().encode(owed), forKey: Self.owedKey)
    }

    /// Whether a book is still this account's, and the account signed in:
    /// after a sign-out nothing an answer says may be written again.
    private func isBound(_ bookID: String, _ key: AccountKey, _ vault: UUID) -> Bool {
        guard let book = registry.book(bookID), !revoked.contains(bookID) else { return false }
        return book.accountKey == key && book.vaultUUID == vault && accounts.state(key).isSignedIn && !accounts.isLeaving(key)
    }

    private func oweNothing(_ bookID: String) {
        retries.removeValue(forKey: bookID)?.task.cancel()
        guard owed[bookID] != nil else { return }
        owe(bookID) { $0 = Owed() }
    }

    private func runCatchUpIfBehind(_ bookID: String) async {
        // Behind the cursor: a restored server, or an old `hello`. `/changes`
        // tells which.
        guard let cu = catchUp[bookID], let head = cu.head, head != cursor(bookID) || owed[bookID]?.behind == true else {
            markSyncedIfCurrent(bookID)
            return
        }
        await runCatchUp(bookID)
    }

    public func runCatchUp(_ bookID: String) async {
        guard let book = registry.book(bookID), let key = book.accountKey, let vault = book.vaultUUID,
              accounts.state(key).isSignedIn, let client = accounts.client(for: key) else { return }
        var cu = catchUp[bookID] ?? CatchUpSnapshot()
        if cu.phase == .running { return }
        if changesUnsupported.contains(key) {
            // Degraded server: no `/changes`. Accept the head and let the
            // host refetch the visible list.
            if let head = cu.head { setCursor(bookID, head) }
            onNotesChanged?(bookID, nil)
            markSyncedIfCurrent(bookID)
            return
        }
        let priorFailures: Int
        if case let .failed(n, _) = cu.phase { priorFailures = n } else { priorFailures = 0 }
        cu.phase = .running
        catchUp[bookID] = cu
        do {
            var outcome = try await CatchUp.run(client: client, vaultID: vault, cursor: cursor(bookID), isBehind: owed[bookID]?.behind == true,
                                                onBehind: { self.wentBack(bookID, to: $0) }, seen: { self.lastSeen?(bookID) ?? [:] }) {
                (self.knownNotes?(bookID) ?? []).union((self.owed[bookID]?.notes ?? [:]).keys)
            }
            guard isBound(bookID, key, vault) else { return stopCatchUp(bookID) }
            weigh(&outcome, bookID)
            setCursor(bookID, outcome.newCursor)
            if outcome.restored { owe(bookID) { $0.behind = nil } }
            var done = catchUp[bookID] ?? cu
            done.phase = .idle
            if done.head.map({ $0 < outcome.newCursor }) ?? true { done.head = outcome.newCursor }
            // The head from before the restore; one heard meanwhile stays.
            if outcome.restored, done.head == cu.head { done.head = outcome.newCursor }
            catchUp[bookID] = done
            onNotesChanged?(bookID, outcome)
            markSyncedIfCurrent(bookID)
            if let head = done.head, head > outcome.newCursor { await runCatchUp(bookID) }
        } catch let error where error.isEndpointMissing {
            guard isBound(bookID, key, vault) else { return stopCatchUp(bookID) }
            changesUnsupported.insert(key)
            var done = catchUp[bookID] ?? cu
            done.phase = .idle
            catchUp[bookID] = done
            if let head = done.head { setCursor(bookID, head) }
            onNotesChanged?(bookID, nil)
            markSyncedIfCurrent(bookID)
        } catch {
            var failed = catchUp[bookID] ?? cu
            if error.isNonTransient {
                failed.phase = .failed(count: priorFailures + 1, reason: "\(error)")
            } else {
                failed.phase = .idle
            }
            catchUp[bookID] = failed
            logError(bookID, "catch-up: \(error)")
        }
    }

    /// Written down before anything else is asked. A head that is past the
    /// cursor again is not the one it went back to; with notes of an earlier
    /// restore still undecided, the higher head counts for all.
    private func wentBack(_ bookID: String, to head: Int64) -> Int64 {
        let was = owed[bookID]?.wentTo
        var to = head
        if head >= cursor(bookID), let was { to = was } else if owed[bookID]?.undecided?.isEmpty == false, let was { to = max(was, head) }
        owe(bookID) { ($0.behind, $0.wentTo) = (true, to) }
        return to
    }

    // MARK: Helpers

    /// The account or the book left while the server answered.
    private func stopCatchUp(_ bookID: String) {
        guard var cu = catchUp[bookID], cu.phase == .running else { return }
        cu.phase = .idle
        catchUp[bookID] = cu
    }

    private func setHead(_ bookID: String, _ head: Int64) {
        var cu = catchUp[bookID] ?? CatchUpSnapshot()
        cu.head = head
        catchUp[bookID] = cu
    }

    private func setCursor(_ bookID: String, _ value: Int64?) {
        cursors[bookID] = value
        defaults.set(cursors.mapValues { NSNumber(value: $0) }, forKey: Self.cursorsKey)
    }

    /// What it owes stays until its texts go (`onAccessRevoked`): the book
    /// may be listed again before that.
    private func markRevoked(_ bookID: String, reason: String) {
        if !revoked.contains(bookID) { logError(bookID, "access revoked (\(reason))") }
        revoked.insert(bookID)
    }

    private func markSyncedIfCurrent(_ bookID: String) {
        guard let b = registry.book(bookID), status(for: b) == .upToDate || status(for: b) == .readOnly else { return }
        lastSyncedAt[bookID] = Date()
    }

    /// A folder mirror problem (LUMI-254), shown with the book's errors.
    public func logMirrorProblem(_ bookID: String, _ message: String) {
        // Said again on every pass: once in the list is enough.
        recentErrors[bookID]?.removeAll { $0.hasSuffix(" mirror: " + message) }
        logError(bookID, "mirror: " + message)
    }

    private func logError(_ bookID: String, _ message: String) {
        var list = recentErrors[bookID] ?? []
        list.append("\(Date().formatted(date: .omitted, time: .standard)) \(message)")
        recentErrors[bookID] = Array(list.suffix(5))
    }
}
