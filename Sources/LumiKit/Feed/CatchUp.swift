import Foundation

/// Result of bringing one book's note list up to `head`.
public struct CatchUpOutcome: Sendable, Equatable {
    /// Notes created/changed since the cursor (incremental mode).
    public var upserts: [RemoteNote] = []
    /// Note ids deleted since the cursor (tombstones).
    public var deleted: [String] = []
    /// Full list after a `410 resync_required` (replaces the cache).
    public var fullList: [RemoteNote]?
    /// Attachment paths changed or deleted since the cursor: cached
    /// blobs for them are stale.
    public var files: [VaultChangesResponse.FileChange] = []
    /// Notes known here that the full list leaves out and the server gave
    /// no clear answer about: they stay as they are.
    public var unsure: Set<String> = []
    /// Notes the server said are not there, each asked for by itself: the
    /// offline replicas with nothing unsent go (a session asks why about the
    /// others). After a folder rule they are `hidden` in `accessChanges`.
    public var gone: Set<String> = []
    /// Out of the list after a folder rule, with no answer about each yet:
    /// out of sight at once (list, search, recents). What was not sent is
    /// kept apart, unlisted, until there is one.
    public var waiting: Set<String> = []
    /// Of those, the ones whose time is over: open ones close too.
    public var closing: Set<String> = []
    /// Listed again: what was kept apart goes back to its place.
    public var back: Set<String> = []
    public var newCursor: Int64
    /// Tombstones whose reason is not a plain deletion (`hidden`,
    /// `rekeyed`, SPEC-ENTERPRISE §8.8): their offline replicas are
    /// dropped (or moved) without a conflict copy.
    public var accessChanges: [VaultChangesResponse.Deleted] = []
    /// `hidden` and `rekeyed` entries whose id is listed again: another note
    /// may have it now, so they are about what is kept here of the old one and
    /// not about the listed row (CRDT-CLIENT-PROTOCOL §12.5).
    public var replaced: [Replaced] = []
    public struct Replaced: Sendable, Equatable {
        public var entry: VaultChangesResponse.Deleted
        /// The histories the id was listed with. One of these is a note that
        /// was given back; with none known, nothing says that it was.
        public var epochs: Set<String> = []
    }
    /// The `crdt_epoch` of what is in `noteSeqs`: a number is of one history.
    public var noteEpochs: [String: String] = [:]
    /// The full list was fetched because the book's folder rules changed
    /// (`vault.updated{fields:["folders"]}`): every replica, cached body
    /// and index entry absent from `fullList` must go (§8.8).
    public var foldersChanged = false
    /// The server is behind this device's cursor: it went back to a backup.
    /// `newCursor` is lower then, and nothing goes for being absent.
    public var restored = false
    /// Of a server that went back: known here and not there. They stay, and
    /// are sent as new ones only when the person says so.
    public var lacking: Set<String> = []
    /// Of those, the ones that may have been hidden from this account, or
    /// deleted, before the backup or since: out of sight, kept whole (sent
    /// text too) and never offered.
    public var withheld: Set<String> = []
    /// Of `withheld`, the ones to ask about again: the reading failed.
    public var undecided: Set<String> = []
    /// The `change_seq` of what is listed, from servers that send it.
    public var noteSeqs: [String: Int64] = [:]

    public init(upserts: [RemoteNote] = [], deleted: [String] = [], fullList: [RemoteNote]? = nil,
                files: [VaultChangesResponse.FileChange] = [], newCursor: Int64,
                accessChanges: [VaultChangesResponse.Deleted] = [], foldersChanged: Bool = false) {
        self.upserts = upserts
        self.deleted = deleted
        self.fullList = fullList
        self.files = files
        self.newCursor = newCursor
        self.accessChanges = accessChanges
        self.foldersChanged = foldersChanged
    }
}

/// When a note was last known to be there. `book`: how far its book was read
/// then, so an entry that is not newer says nothing about it. `own`: its own
/// last `change_seq`; only that tells whether a backup is from before it.
public struct NoteSeen: Codable, Sendable, Equatable {
    public var book: Int64?
    public var own: Int64?

    public init(book: Int64? = nil, own: Int64? = nil) { (self.book, self.own) = (book, own) }

    public func joined(_ o: NoteSeen) -> NoteSeen {
        NoteSeen(book: [book, o.book].compactMap { $0 }.max(), own: [own, o.own].compactMap { $0 }.max())
    }
}

/// `GET /api/vaults/:vault/changes?after=cursor` until `more == false`
/// (SPEC-LIVROS §3.5). On `410`: read the head *first* (vault detail),
/// then list every note, and set the cursor to that head — changes that
/// land meanwhile come back on the next pass, and reapplying is idempotent.
public enum CatchUp {
    /// `onBehind`: the server went back to a backup, told before anything
    /// else is asked, so that a pass that fails after it is not the last to
    /// know, and returns the head it went back to; `isBehind`: an earlier one
    /// was told. `seen`: when each note was last there.
    public static func run(client: LumiAPIClient, vaultID: UUID, cursor: Int64, pageLimit: Int = 500,
                           isBehind: Bool = false, onBehind: @MainActor @Sendable (Int64) -> Int64 = { $0 },
                           seen: @MainActor @Sendable () -> [String: NoteSeen] = { [:] },
                           known: @MainActor @Sendable () -> Set<String> = { [] }) async throws(LumiAPIError) -> CatchUpOutcome {
        var outcome = CatchUpOutcome(newCursor: cursor)
        var after = cursor
        do {
            while true {
                let page = try await client.vaultChanges(vaultID: vaultID, after: after, limit: pageLimit)
                if after == cursor, page.head < cursor || isBehind {
                    let to = await onBehind(page.head)
                    return try await wentBack(client: client, vaultID: vaultID, head: page.head, to: to, known: known(), seen: seen())
                }
                // The pages come in order: what a later one says of a note
                // takes the place of what an earlier one did.
                let left = page.left, live = page.live
                let gone = Set(left.map(\.id)), there = Set(live.map(\.id))
                outcome.upserts.removeAll { gone.contains($0.id) }
                outcome.deleted.removeAll { there.contains($0) }
                let over = outcome.accessChanges.filter { there.contains($0.id) }
                    + page.deleted.filter { $0.goneReason != .deleted && !left.contains($0) }
                outcome.replaced += over.map { CatchUpOutcome.Replaced(entry: $0) }
                for n in page.notes {
                    guard let epoch = n.crdtEpoch else { continue }
                    for i in outcome.replaced.indices where outcome.replaced[i].entry.id == n.id { outcome.replaced[i].epochs.insert(epoch) }
                }
                outcome.accessChanges.removeAll { there.contains($0.id) }
                outcome.upserts.append(contentsOf: live)
                outcome.deleted.append(contentsOf: left.map(\.id))
                outcome.accessChanges.append(contentsOf: left.filter { $0.goneReason != .deleted })
                for n in live { (outcome.noteSeqs[n.id], outcome.noteEpochs[n.id]) = (page.noteSeqs[n.id], n.crdtEpoch) }
                outcome.files.append(contentsOf: page.files)
                let next = page.nextCursor(after: after)
                // A `more` page that does not move the cursor would loop.
                if page.more, next <= after { after = max(after, page.head); outcome.newCursor = after; break }
                after = next
                outcome.newCursor = after
                if !page.more { break }
            }
            return outcome
        } catch let error where error.isResyncRequired {
            var all = try await fullResync(client: client, vaultID: vaultID, known: known(), cursor: cursor, isBehind: isBehind, onBehind: onBehind, seen: seen)
            // Entries that were read before the 410, of ids that are listed.
            if !all.restored {
                let rows = Dictionary((all.fullList ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                all.replaced = (outcome.replaced.map(\.entry) + outcome.accessChanges).compactMap { e in
                    rows[e.id].map { CatchUpOutcome.Replaced(entry: e, epochs: $0.crdtEpoch.map { [$0] } ?? []) }
                }
            }
            return all
        }
    }

    public static func fullResync(client: LumiAPIClient, vaultID: UUID, known: Set<String> = [], cursor: Int64 = 0,
                                  isBehind: Bool = false, onBehind: @MainActor @Sendable (Int64) -> Int64 = { $0 },
                                  seen: @MainActor @Sendable () -> [String: NoteSeen] = { [:] }) async throws(LumiAPIError) -> CatchUpOutcome {
        let told = try await client.vaultDetail(id: vaultID).head, head = told ?? 0
        if let told, told < cursor || isBehind {
            let to = await onBehind(told)
            return try await wentBack(client: client, vaultID: vaultID, head: told, to: to, known: known, seen: seen())
        }
        let all = try await everyNote(client: client, vaultID: vaultID, known: known)
        var out = CatchUpOutcome(fullList: all.notes, newCursor: head)
        out.unsure = all.unsure
        out.gone = all.gone
        return out
    }

    /// The server has less than this device saw: it was restored from a
    /// backup. The book is listed again and the cursor goes down to `head`,
    /// read before the list. For a note that is not there, its absence is no
    /// reason to erase; `/changes` says which may be offered (`sort`). `to`:
    /// the head it went back to, when it has grown since.
    static func wentBack(client: LumiAPIClient, vaultID: UUID, head: Int64, to: Int64, known: Set<String>, seen: [String: NoteSeen]) async throws(LumiAPIError) -> CatchUpOutcome {
        let list = try await pages(client: client, vaultID: vaultID)
        let missing = known.subtracting(list.notes.map(\.id))
        let found = list.single ? [] : await ask(client: client, vaultID: vaultID, missing).found
        var out = CatchUpOutcome(fullList: list.notes + found, newCursor: head)
        out.restored = true
        await sort(missing.subtracting(found.map(\.id)), client: client, vaultID: vaultID, to: to, seen: seen).tell(&out)
        return out
    }

    /// The notes that a restored server does not have, by what may be done.
    struct Lost: Sendable, Equatable {
        /// Only here: offered to be sent as new ones.
        var offered: Set<String> = []
        var withheld: Set<String> = []
        var undecided: Set<String> = []
        /// Deleted after they were seen: as in any other pass.
        var deleted: Set<String> = []
        /// Hidden, or under another id, after they were seen.
        var entries: [VaultChangesResponse.Deleted] = []

        func tell(_ out: inout CatchUpOutcome) {
            out.lacking = offered
            out.withheld = withheld.union(undecided)
            out.undecided = undecided
            out.unsure.formUnion(offered.union(out.withheld))
            out.gone.formUnion(deleted)
            out.accessChanges += entries
        }
    }

    /// Of notes that a server which went back to head `to` does not have,
    /// only one that changed after that head, and that no entry says was hidden or
    /// moved, is offered: the backup has the reasons of before it, and a
    /// reason since is in `/changes` (CRDT protocol §12.6). A reading that
    /// fails decides nothing.
    static func sort(_ missing: Set<String>, client: LumiAPIClient, vaultID: UUID, to: Int64, seen: [String: NoteSeen]) async -> Lost {
        guard !missing.isEmpty else { return Lost() }
        guard let all = await entries(client: client, vaultID: vaultID, of: missing) else { return Lost(undecided: missing) }
        var out = Lost()
        for id in missing {
            let s = seen[id]?.book, own = seen[id]?.own, mine = all.of[id] ?? []
            // What was seen counts from the lower head on.
            let new = s.map { s in mine.filter { $0.seq > min(s, to) } } ?? []
            let isShut = mine.contains { $0.goneReason != .deleted }
            if all.live.contains(id) {
                out.undecided.insert(id)
            } else if let e = new.last, e.goneReason != .deleted {
                out.entries.append(e)
            } else if isShut {
                out.withheld.insert(id)
            } else if !new.isEmpty {
                out.deleted.insert(id)
            } else if let own, own > to, all.isWhole {
                out.offered.insert(id)
            } else {
                out.withheld.insert(id)
            }
        }
        return out
    }

    /// All that `/changes` says of these notes, from the start, oldest first;
    /// nil: it could not be read to the end. A server that threw old entries
    /// away does not say so from 0, but it does from 1: not `isWhole`.
    static func entries(client: LumiAPIClient, vaultID: UUID, of ids: Set<String>) async -> (of: [String: [VaultChangesResponse.Deleted]], live: Set<String>, isWhole: Bool)? {
        var of: [String: [VaultChangesResponse.Deleted]] = [:], live = Set<String>(), after: Int64 = 0, isWhole = true
        do {
            do { _ = try await client.vaultChanges(vaultID: vaultID, after: 1, limit: 1) } catch {
                guard error.isResyncRequired else { return nil }
                isWhole = false
            }
            while true {
                let page = try await client.vaultChanges(vaultID: vaultID, after: after, limit: 1000)
                for d in page.deleted where ids.contains(d.id) { of[d.id, default: []].append(d) }
                live.formUnion(page.live.map(\.id))
                live.subtract(page.left.map(\.id))
                let next = page.nextCursor(after: after)
                if !page.more { break }
                guard next > after else { return nil }
                after = next
            }
        } catch { return nil }
        return (of.mapValues { $0.sorted { $0.seq < $1.seq } }, live.intersection(ids), isWhole)
    }

    /// Every page of a book's list. The pages are separate answers: a note
    /// can fall between two of them (equal dates, a delete meanwhile). So
    /// one in `known` that no page names is asked for by itself: listed when
    /// it is there, `gone` when the server says so, `unsure` on any other
    /// answer or none.
    public static func everyNote(client: LumiAPIClient, vaultID: UUID, pageSize: Int = 200,
                                 known: Set<String>) async throws(LumiAPIError) -> (notes: [RemoteNote], gone: Set<String>, unsure: Set<String>) {
        let list = try await pages(client: client, vaultID: vaultID, pageSize: pageSize)
        // One page is one answer.
        guard !list.single else { return (list.notes, [], []) }
        let a = await ask(client: client, vaultID: vaultID, known.subtracting(list.notes.map(\.id)))
        return (list.notes + a.found, a.gone, a.unsure)
    }

    /// The pages alone; `single`: there was only one.
    static func pages(client: LumiAPIClient, vaultID: UUID, pageSize: Int = 200) async throws(LumiAPIError) -> (notes: [RemoteNote], single: Bool) {
        var all: [RemoteNote] = [], ids = Set<String>(), offset = 0
        while true {
            let page = try await client.listNotes(vaultID: vaultID, limit: pageSize, offset: offset)
            let had = all.count
            for n in page.notes where ids.insert(n.id).inserted { all.append(n) }
            offset += page.notes.count
            // A full page with nothing new would go on for ever.
            if page.notes.count < pageSize || all.count == had { return (all, offset < pageSize) }
        }
    }

    /// A book's list with the head it is at least as new as.
    struct Listed: Sendable {
        var head: Int64
        var notes: [RemoteNote]
        var single: Bool
    }

    static func listed(client: LumiAPIClient, vaultID: UUID) async throws(LumiAPIError) -> Listed {
        let head = try await client.vaultDetail(id: vaultID).head ?? 0
        let list = try await pages(client: client, vaultID: vaultID)
        return Listed(head: head, notes: list.notes, single: list.single)
    }

    /// What a round of single questions came to.
    struct Answers: Sendable {
        var found: [RemoteNote] = []
        var gone: Set<String> = []
        var unsure: Set<String> = []
    }

    static let asksAtOnce = 6
    static let asksPerRound = 200

    /// Asks for each note by itself, for `seconds` in all. Every answer that
    /// came counts, whatever happens to the others; only the server's own
    /// `not_found` means a note is not there.
    static func ask(client: LumiAPIClient, vaultID: UUID, _ ids: Set<String>, seconds: Double = 5) async -> Answers {
        guard !ids.isEmpty else { return Answers() }
        return await withTaskGroup(of: Event.self) { group in
            // In no order, so that those with no answer do not keep the same
            // others waiting every time.
            var waiting: [String] = Array(ids.shuffled().prefix(asksPerRound))
            var open = 0, failed = 0
            var out = Answers()
            out.unsure = ids
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return Event.late
            }
            while true {
                while open < asksAtOnce, let id = waiting.popLast() {
                    open += 1
                    group.addTask { await CatchUp.askOne(client: client, vaultID: vaultID, id) }
                }
                guard open > 0, let event = await group.next() else { break }
                guard case let .answer(id, answer) = event else { break }
                open -= 1
                switch answer {
                case let .there(note):
                    failed = 0
                    out.found.append(note)
                    out.unsure.remove(id)
                case .gone:
                    failed = 0
                    out.gone.insert(id)
                    out.unsure.remove(id)
                case .noSession: waiting = []
                case .unwell: failed += 1
                case .other: break
                }
                // The server is not well, or asked for time: the rest later.
                if failed >= 3 { waiting = [] }
                if !waiting.isEmpty, await client.pause() > 0 { waiting = [] }
            }
            group.cancelAll()
            return out
        }
    }

    private enum Answer: Sendable { case there(RemoteNote), gone, noSession, unwell, other }
    private enum Event: Sendable { case answer(String, Answer), late }

    private static func askOne(client: LumiAPIClient, vaultID: UUID, _ id: String) async -> Event {
        do {
            return .answer(id, .there(try await client.getNote(vaultID: vaultID, noteID: id)))
        } catch {
            return .answer(id, meaning(error))
        }
    }

    private static func meaning(_ error: LumiAPIError) -> Answer {
        switch error {
        case .unauthorized, .accountLocked: return .noSession
        case .network, .invalidResponse: return .unwell
        case let .server(status, code, _):
            if status == 404, code == "not_found" { return .gone }
            return status == 429 || status >= 500 ? .unwell : .other
        default: return .other
        }
    }

    /// Merge an outcome into a cached list (idempotent).
    public static func apply(_ outcome: CatchUpOutcome, to notes: [RemoteNote]) -> [RemoteNote] {
        if let full = outcome.fullList { return full + notes.filter { outcome.unsure.contains($0.id) && !outcome.waiting.contains($0.id) } }
        var byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        var order = notes.map(\.id)
        for n in outcome.upserts {
            if byID[n.id] == nil { order.append(n.id) }
            byID[n.id] = n
        }
        let gone = Set(outcome.deleted).union(outcome.gone).union(outcome.waiting)
        return order.filter { !gone.contains($0) }.compactMap { byID[$0] }
    }
}
