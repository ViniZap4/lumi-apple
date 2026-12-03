import Foundation
import Observation

/// The panel's own approval for local books (no server to hold a
/// confirmation): same rules as the confirmation overlay (SPEC-AI §6.3,
/// §6.4) — "Aprovar" only by an explicit click, armed `armDelay` after it
/// is shown; Return / Enter / Space never approve; Escape denies;
/// cancelling the run denies.
@Observable
@MainActor
public final class AIInlineApproval {
    public private(set) var pending: AIApprovalWait?
    public var armDelay: TimeInterval
    @ObservationIgnored private var shownAt: Date?
    @ObservationIgnored private var continuation: CheckedContinuation<Bool, Never>?

    public init(armDelay: TimeInterval = 0.8) { self.armDelay = armDelay }

    /// Wait for a person. A second request while one is open is denied.
    public func ask(_ wait: AIApprovalWait, now: Date = Date()) async -> Bool {
        guard continuation == nil else { return false }
        pending = wait
        shownAt = now
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled { c.resume(returning: false); pending = nil; shownAt = nil; return }
                continuation = c
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolve(false) }
        }
    }

    public func canApprove(now: Date = Date()) -> Bool {
        guard pending != nil, let shownAt else { return false }
        return now.timeIntervalSince(shownAt) >= armDelay
    }

    /// The click.
    @discardableResult
    public func approve(now: Date = Date()) -> Bool {
        guard canApprove(now: now) else { return false }
        resolve(true)
        return true
    }

    public func deny() { resolve(false) }

    public func handleKey(_ key: AIConfirmationQueue.Key) -> AIConfirmationQueue.KeyOutcome {
        switch key {
        case .return, .enter, .space: return pending == nil ? .ignored : .swallowed
        case .escape:
            guard pending != nil else { return .ignored }
            deny()
            return .deny
        }
    }

    private func resolve(_ ok: Bool) {
        let c = continuation
        continuation = nil
        pending = nil
        shownAt = nil
        c?.resume(returning: ok)
    }
}
