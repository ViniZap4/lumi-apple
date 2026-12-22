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
    /// The full list was fetched because the book's folder rules changed
    /// (`vault.updated{fields:["folders"]}`): every replica, cached body
    /// and index entry absent from `fullList` must go (§8.8).
    public var foldersChanged = false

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

/// `GET /api/vaults/:vault/changes?after=cursor` until `more == false`
/// (SPEC-LIVROS §3.5). On `410`: read the head *first* (vault detail),
/// then list every note, and set the cursor to that head — changes that
/// land meanwhile come back on the next pass, and reapplying is idempotent.
public enum CatchUp {
    public static func run(client: LumiAPIClient, vaultID: UUID, cursor: Int64, pageLimit: Int = 500,
                           known: @MainActor @Sendable () -> Set<String> = { [] }) async throws(LumiAPIError) -> CatchUpOutcome {
        var outcome = CatchUpOutcome(newCursor: cursor)
        var after = cursor
        do {
            while true {
                let page = try await client.vaultChanges(vaultID: vaultID, after: after, limit: pageLimit)
                outcome.upserts.append(contentsOf: page.notes)
                outcome.deleted.append(contentsOf: page.deleted.map(\.id))
                outcome.accessChanges.append(contentsOf: page.deleted.filter { $0.goneReason != .deleted })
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
            return try await fullResync(client: client, vaultID: vaultID, known: known())
        }
    }

    public static func fullResync(client: LumiAPIClient, vaultID: UUID, known: Set<String> = []) async throws(LumiAPIError) -> CatchUpOutcome {
        let head = try await client.vaultDetail(id: vaultID).head ?? 0
        let all = try await everyNote(client: client, vaultID: vaultID, known: known)
        var out = CatchUpOutcome(fullList: all.notes, newCursor: head)
        out.unsure = all.unsure
        out.gone = all.gone
        return out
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
