import Foundation
import Observation

/// One text the server does not have: a comment or issue in the queue, a
/// recovered copy, or a note edited offline.
public struct UnsentEntry: Identifiable, Equatable, Sendable {
    public enum Item: Equatable, Sendable {
        case op(UnsentOp)
        case copy(RecoveredNote)
        case note(ReplicaKey, title: String)
        /// A comment being written.
        case draft(NoteStateStore.Draft, AccountKey)
        /// An offline note that cannot be read.
        case unread(UnreadReplica)
    }

    public var item: Item
    /// Its book on this device (nil: the book left).
    public var bookID: String?
    public var bookName: String?
    /// The note it is about.
    public var path: String?
    /// A note that its server lost in a restore: sent as a new one only when
    /// the person says so.
    public var isLacking = false
    /// Its text is all that is kept here of a note: tags, dates and the
    /// other properties do not go with it. A canvas has none.
    public var losesProperties: Bool { if case .note = item { path?.lowercased().hasSuffix(".canvas") != true } else { false } }

    public var id: String {
        switch item {
        case let .op(op): "op." + op.id
        case let .copy(c): "copy." + c.id.uuidString.lowercased()
        case let .note(k, _): "note.\(k)"
        case let .draft(d, a): "draft.\(a)/\(d.vaultID.uuidString.lowercased())/\(d.id)"
        case let .unread(u): "unread." + u.id
        }
    }

    public var account: AccountKey {
        switch item {
        case let .op(op): op.account
        case let .copy(c): c.account
        case let .note(k, _): k.account
        case let .draft(_, a): a
        case let .unread(u): u.account
        }
    }

    public var canRetry: Bool { if case .op = item { true } else { false } }
    /// An edited note is discarded in the note, not from a list, unless its
    /// book left.
    public var canDiscard: Bool { if case .note = item { bookID == nil || isLacking } else { true } }
    public var canExport: Bool { if case .copy = item { true } else { false } }
    public var canOpen: Bool { if case .unread = item { false } else { bookID != nil } }
}

/// Every unsent text of this device, for the person at the screen: texts
/// only of accounts that are signed in, a count for the others (a Mac may
/// be shared).
public struct UnsentList: Equatable, Sendable {
    public struct Hidden: Equatable, Sendable, Identifiable {
        public var account: AccountKey
        public var count: Int
        public var id: String { "account." + account.description }
    }

    public var entries: [UnsentEntry] = []
    public var hidden: [Hidden] = []
    /// Comment drafts of local books, or of accounts not listed any more.
    public var otherDrafts = 0
    public var isEmpty: Bool { entries.isEmpty && hidden.isEmpty && otherDrafts == 0 }
    public init() {}

    public init(ops: [UnsentOp], copies: [RecoveredNote], notes: [ReplicaSummary], drafts: [(AccountKey, NoteStateStore.Draft)] = [], draftsOnDisk: Int = 0,
                unread: [UnreadReplica] = [], withheld: [AccountKey: Int] = [:], lacking: Set<ReplicaKey> = [], signedIn: Set<AccountKey>, books: [Book]) {
        func entry(_ item: UnsentEntry.Item, _ account: AccountKey, _ vault: UUID, _ path: String?) -> UnsentEntry {
            let b = books.first { $0.vaultID == vault.uuidString.lowercased() && $0.accountKey == account }
            return UnsentEntry(item: item, bookID: b?.id, bookName: b?.name, path: path)
        }
        // the ones that need a decision first, then the oldest
        let queue = ops.enumerated().sorted { ($0.element.refused == nil ? 1 : 0, $0.offset) < ($1.element.refused == nil ? 1 : 0, $1.offset) }.map(\.element)
        let dark = Set(unread.compactMap(\.replicaKey))
        let all = queue.map { entry(.op($0), $0.account, $0.vaultID, $0.path) }
            + copies.map { entry(.copy($0), $0.account, $0.vaultID, $0.path) }
            + unread.map { entry(.unread($0), $0.account, $0.vaultID, $0.path) }
            + notes.filter { !dark.contains($0.key) }.map { entry(.note($0.key, title: $0.meta.title ?? $0.meta.path ?? $0.key.noteID), $0.key.account, $0.key.vaultID, $0.meta.path) }
            + drafts.map { entry(.draft($0.1, $0.0), $0.0, $0.1.vaultID, $0.1.state.path) }
        otherDrafts = max(0, draftsOnDisk - drafts.count)
        entries = all.filter { signedIn.contains($0.account) }
        for i in entries.indices { if case let .note(k, _) = entries[i].item { entries[i].isLacking = entries[i].bookID != nil && lacking.contains(k) } }
        var counts = withheld.filter { $0.value > 0 && !signedIn.contains($0.key) }
        for e in all where !signedIn.contains(e.account) { counts[e.account, default: 0] += 1 }
        hidden = counts.map { Hidden(account: $0.key, count: $0.value) }
            .sorted { $0.id < $1.id }
    }
}

/// The list's cursor and keys. Discarding asks once more.
@MainActor
@Observable
public final class UnsentListModel {
    public struct Actions {
        public var retry: (UnsentOp) -> Void
        public var discard: (UnsentEntry) -> Void
        public var export: (RecoveredNote) -> Void
        public var open: (UnsentEntry) -> Void
        /// Erase everything of an account that is not signed in, or write
        /// its texts to Documents and keep them here.
        public var erase: (AccountKey) -> Void
        public var exportAll: (AccountKey) -> Void
        public var close: () -> Void
        /// A note that the server lost goes as a new one.
        public var sendNew: (UnsentEntry) -> Void

        public init(retry: @escaping (UnsentOp) -> Void, discard: @escaping (UnsentEntry) -> Void, export: @escaping (RecoveredNote) -> Void,
                    open: @escaping (UnsentEntry) -> Void, erase: @escaping (AccountKey) -> Void, exportAll: @escaping (AccountKey) -> Void, close: @escaping () -> Void,
                    sendNew: @escaping (UnsentEntry) -> Void = { _ in }) {
            (self.retry, self.discard, self.export, self.open, self.erase, self.exportAll, self.close) = (retry, discard, export, open, erase, exportAll, close)
            self.sendNew = sendNew
        }
    }

    public private(set) var list = UnsentList()
    public var selection: String?
    /// The row whose question waits for `y` or a click.
    public private(set) var confirming: String?
    /// The question is about exporting (else about discarding).
    public private(set) var exporting = false
    /// The question is about sending a note as a new one.
    public private(set) var sending = false
    @ObservationIgnored public let actions: Actions

    public init(actions: Actions) { self.actions = actions }

    public var ids: [String] { list.entries.map(\.id) + list.hidden.map(\.id) }
    public var current: UnsentEntry? { list.entries.first { $0.id == selection } }

    public func show(_ new: UnsentList) {
        let old = ids, at = old.firstIndex { $0 == selection } ?? 0
        list = new
        if let s = selection, ids.contains(s) {} else { selection = ids.isEmpty ? nil : ids[min(at, ids.count - 1)] }
        if let c = confirming, !ids.contains(c) { confirming = nil }
    }

    /// `j` `k` `g` `G` move, `r` sends again, `d` discards and `e` exports
    /// (a whole account asks first), `s` sends as a new note, `y` answers, Enter opens, `q` / Esc
    /// close. A held key only moves. False: not a key of the list.
    public func key(_ k: String, held: Bool = false) -> Bool {
        let all = ids, at = all.firstIndex { $0 == selection } ?? 0
        if held, !["j", "k", "Down", "Up"].contains(k) { return true }
        if let c = confirming {
            switch k {
            case "y":
                confirming = nil
                if c == selection { answer(c) }
                return true
            // the key that asked never answers
            case sending ? "s" : exporting ? "e" : "d": return true
            case "n", "Escape", "q":
                confirming = nil
                return true
            default: confirming = nil
            }
        }
        func go(_ i: Int) { if !all.isEmpty { selection = all[max(0, min(all.count - 1, i))] } }
        switch k {
        case "j", "Down": go(at + 1)
        case "k", "Up": go(at - 1)
        case "g": go(0)
        case "G": go(all.count - 1)
        case "r": if case let .op(op)? = current?.item { actions.retry(op) }
        case "s": askSendNew(selection)
        case "d": askDiscard(selection)
        case "e": if case let .copy(c)? = current?.item { actions.export(c) } else { askExport(selection) }
        case "Enter": if let e = current, e.canOpen { actions.open(e) }
        case "q", "Escape": actions.close()
        default: return false
        }
        return true
    }

    public func askDiscard(_ id: String?) {
        guard let id, list.entries.first(where: { $0.id == id })?.canDiscard ?? true else { return }
        ask(id)
    }

    /// One note at a time: nothing the server lost goes back unasked.
    public func askSendNew(_ id: String?) {
        guard let id, list.entries.first(where: { $0.id == id })?.isLacking == true else { return }
        ask(id, sending: true)
    }

    private func ask(_ id: String, exporting: Bool = false, sending: Bool = false) {
        selection = id
        (self.exporting, self.sending) = (exporting, sending)
        confirming = id
    }

    /// Every text of an account that is not signed in.
    public func askExport(_ id: String?) {
        guard let id, list.hidden.contains(where: { $0.id == id }) else { return }
        ask(id, exporting: true)
    }

    public func confirm(_ yes: Bool) {
        guard let c = confirming else { return }
        confirming = nil
        if yes { answer(c) }
    }

    private func answer(_ id: String) {
        if sending {
            if let e = list.entries.first(where: { $0.id == id }), e.isLacking { actions.sendNew(e) }
            return
        }
        if exporting {
            if let h = list.hidden.first(where: { $0.id == id }) { actions.exportAll(h.account) }
            return
        }
        if let e = list.entries.first(where: { $0.id == id }) { actions.discard(e) }
        if let h = list.hidden.first(where: { $0.id == id }) { actions.erase(h.account) }
    }
}

/// Offline texts that can no longer be synced: export or discard.
public struct RecoveryPrompt: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var notes: [RecoveredNote]
    /// What ended.
    public var why: String
    /// Their account is not signed in: someone else may be at the screen,
    /// so there is a count and the way to the list, no title and nothing
    /// to erase.
    public var isHidden: Bool
    public init(notes: [RecoveredNote], why: String, isHidden: Bool = false) { (self.notes, self.why, self.isHidden) = (notes, why, isHidden) }

    public var message: String {
        var out = [why, L("sync.purge.stranded", notes.count)]
        if isHidden { return (out + [L("sync.recovery.in_list")]).joined(separator: " ") }
        if notes.contains(where: \.mayBeThere) { out.append(L("sync.recovery.some_may_have_arrived")) }
        return (out + [notes.map(\.conflictTitle).prefix(5).joined(separator: ", ")]).joined(separator: " ")
    }
}

/// Prompts one after another: two accounts (or books) that leave together
/// each get their own. A text is asked about once in a session.
public struct RecoveryQueue: Equatable, Sendable {
    public private(set) var current: RecoveryPrompt?
    private var later: [RecoveryPrompt] = []
    /// Texts whose author said "Depois": the list has them.
    public private(set) var putOff: Set<UUID> = []
    public init() {}

    /// Every text asked about, or about to be.
    public var asked: Set<UUID> { putOff.union(((current.map { [$0] } ?? []) + later).flatMap { $0.notes.map(\.id) }) }

    /// `besides`: asked about in another window.
    public mutating func offer(_ p: RecoveryPrompt, besides: Set<UUID> = []) {
        var p = p
        let known = asked.union(besides)
        p.notes.removeAll { known.contains($0.id) }
        guard !p.notes.isEmpty else { return }
        if current == nil { current = p } else { later.append(p) }
    }

    /// The current one was answered: what is still there was put off.
    /// Texts gone meanwhile are not asked about again.
    public mutating func next(exists: (UUID) -> Bool) {
        putOff.formUnion((current?.notes ?? []).map(\.id).filter(exists))
        current = nil
        while current == nil, !later.isEmpty {
            var p = later.removeFirst()
            p.notes.removeAll { !exists($0.id) }
            if !p.notes.isEmpty { current = p }
        }
    }
}

/// Books that left the list while their texts did not (the app quit in
/// between): nothing else would offer or remove them.
public enum LeftBehind {
    public struct Place: Hashable, Sendable {
        public var account: AccountKey
        public var vaultID: UUID
        public init(account: AccountKey, vaultID: UUID) { (self.account, self.vaultID) = (account, vaultID) }
    }

    public static func places(replicas: [ReplicaKey], ops: [UnsentOp], drafts: [(AccountKey, NoteStateStore.Draft)], books: [Book]) -> [Place] {
        let all = Set(replicas.map { Place(account: $0.account, vaultID: $0.vaultID) } + ops.map { Place(account: $0.account, vaultID: $0.vaultID) }
            + drafts.map { Place(account: $0.0, vaultID: $0.1.vaultID) })
        // a book that passed to another account still has its row
        let listed = Set(books.compactMap(\.vaultID))
        return all.filter { !listed.contains($0.vaultID.uuidString.lowercased()) }
            .sorted { ($0.account.description, $0.vaultID.uuidString) < ($1.account.description, $1.vaultID.uuidString) }
    }
}
