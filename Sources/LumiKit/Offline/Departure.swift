import Foundation

/// A view with texts typed and never saved: they live only there.
@MainActor
public protocol HoldsTexts: AnyObject {
    var unsentScope: (account: AccountKey, vault: UUID)? { get }
    var held: [P2ViewModel.Held] { get }
    /// One of them could not be written anywhere: the view must stay open.
    var heldStuck: Bool { get set }
    /// This one is kept elsewhere now.
    func drop(_ h: P2ViewModel.Held)
}

extension P2ViewModel: HoldsTexts {}

/// Texts of an account the server does not have.
public struct UnsentCount: Equatable, Sendable {
    /// They go on their own once the account is signed in.
    public var going = 0
    /// Their author has to decide: copies to export, refused texts,
    /// drafts, lines never saved, notes that cannot be read.
    public var waiting = 0
    public var total: Int { going + waiting }
    /// Of those that go: edits of notes the server has not said yet whether
    /// the person can see. They are never exported.
    public var withheld = 0

    public init(going: Int = 0, waiting: Int = 0) { (self.going, self.waiting) = (going, waiting) }

    public init(notes: Int, ops: [UnsentOp], copies: [RecoveredNote], others: Int) {
        let go = ops.count { $0.refused == nil } + copies.count { $0.uploadable && $0.refused == nil }
        going = notes + go
        waiting = ops.count + copies.count - go + others
    }

    /// What erasing does to those that cannot be exported.
    public var withheldMessage: String? { withheld > 0 ? L("account.withheld.message", withheld) : nil }

    /// What becomes of them when they stay.
    public var message: String {
        [going > 0 ? L("sync.unsent.go_again", going) : nil, waiting > 0 ? L("sync.unsent.for_you", waiting) : nil]
            .compactMap(\.self).joined(separator: " ")
    }
}

/// An account leaves this device (or signs out): what happens to its unsent
/// texts, in the order that loses none. Everything that can fail comes
/// before anything is closed or erased, so an account that has to stay
/// finds its views as they were.
@MainActor
public struct Departure {
    public enum Outcome: Equatable {
        case gone
        /// So many texts are only in memory and could not be written.
        case stuck(Int)
        /// The session was over already: so many are still open in a
        /// project, and so many were in notes and drafts that had to close.
        case ended(open: Int, lost: Int)
        /// These cannot be read: go on without them?
        case unread([UnreadReplica])
        /// So many are of notes the server has not said yet whether the
        /// person can see: not in the export. Erase them all the same?
        case withheld(Int)
        case notExported(String)
    }

    let account: AccountKey
    let views: [any HoldsTexts]
    let unsent: UnsentCenter
    let drafts: NoteStateStore
    let replicas: ReplicaStore
    let materialize: ([Data]) -> String?
    /// Write the live notes and drafts to this device: how many could not.
    let saveLive: () -> Int
    /// End every live session and conversation of the account.
    let letGo: () -> Void

    public init(account: AccountKey, views: [any HoldsTexts], unsent: UnsentCenter, drafts: NoteStateStore, replicas: ReplicaStore,
                materialize: @escaping ([Data]) -> String? = ReplicaText.materialize, saveLive: @escaping () -> Int, letGo: @escaping () -> Void) {
        self.account = account
        self.views = views
        self.unsent = unsent
        self.drafts = drafts
        self.replicas = replicas
        self.materialize = materialize
        self.saveLive = saveLive
        self.letGo = letGo
    }

    /// Texts that live only in a view become recovered texts, or go with
    /// the access (`offer` false). Each leaves its view as it is saved, so
    /// a second try never copies it twice.
    public static func rescue(_ views: [any HoldsTexts], reason: RecoveredNote.Reason, offer: Bool = true,
                              save: (RecoveredNote) throws -> Void) -> UnsentLeaving {
        var out = UnsentLeaving()
        for v in views {
            guard let s = v.unsentScope else { continue }
            var failed = 0
            for h in v.held {
                if offer {
                    guard (try? save(RecoveredNote(h, account: s.account, vaultID: s.vault, reason: reason))) != nil else { failed += 1; continue }
                    out.offered += 1
                } else {
                    out.dropped += 1
                }
                v.drop(h)
            }
            out.kept += failed
            v.heldStuck = failed > 0
        }
        return out
    }

    /// Sign-out that keeps the texts. `ended`: the session is over already,
    /// so what the server has leaves even when a text is stuck, and a live
    /// note or draft that could not be written is lost.
    public func keep(ended: Bool = false) -> Outcome {
        let live = saveLive()
        guard live == 0 || ended else { return .stuck(live) }
        let open = Self.rescue(views, reason: .sessionEnded, save: replicas.saveRecovered).kept
        guard open == 0 || ended else { return .stuck(open) }
        letGo()
        drafts.keepDrafts(account: account)
        replicas.wipeSent(account: account)
        return open + live == 0 ? .gone : .ended(open: open, lost: live)
    }

    /// Every text is written by `write`, then all of the account leaves.
    /// Notes that cannot be read are asked about first; `withoutUnread`:
    /// they stay on this device. Texts that may not be exported are asked
    /// about too, and go only with `eraseWithheld`.
    public func export(reason: RecoveredNote.Reason, withoutUnread: Bool = false, eraseWithheld: Bool = false, write: ([RecoveredNote]) throws -> Void) -> Outcome {
        let stuck = saveLive()
        guard stuck == 0 else { return .stuck(stuck) }
        let c = unsent.copies(account: account, reason: reason, drafts: drafts, replicas: replicas, materialize: materialize)
        if !c.unread.isEmpty, !withoutUnread { return .unread(c.unread) }
        let withheld = replicas.withheldCount(account: account)
        if withheld > 0, !eraseWithheld { return .withheld(withheld) }
        let held = views.flatMap { v in v.unsentScope.map { s in v.held.map { RecoveredNote($0, account: s.account, vaultID: s.vault, reason: reason) } } ?? [] }
        let notes = c.notes + held
        if !notes.isEmpty {
            do { try write(notes) } catch { return .notExported(error.localizedDescription) }
        }
        erase(keeping: c.unread)
        return .gone
    }

    /// All of the account leaves this device.
    public func erase(keeping: [UnreadReplica] = []) {
        _ = Self.rescue(views, reason: .sessionEnded, offer: false) { _ in }
        letGo()
        unsent.leave(account: account, reason: .sessionEnded, offerExport: false, drafts: drafts, into: replicas)
        for n in replicas.recovered(account: account) { replicas.deleteRecovered(n.id) }
        replicas.wipe(account: account, keeping: keeping)
    }
}
