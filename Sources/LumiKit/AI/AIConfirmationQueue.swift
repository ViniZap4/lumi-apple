import Foundation
import Observation

/// One agent write waiting for this person (SPEC-AI §6.3), from the feed
/// event `ai.confirm` or the pending list fetched at launch / reconnect.
public struct AIConfirmationRequest: Sendable, Equatable, Identifiable {
    public let id: String
    public let account: AccountKey
    public let vaultID: String
    public var tokenName: String
    public var runtime: String
    public var ops: [String]
    public var notes: [String]
    public var reasons: [String]
    public var addsRemoteURLs: Bool
    public let expiresAt: Date

    /// The server's TTL (120 s), used when an expiry is missing.
    public static let ttl: TimeInterval = 120

    public init(id: String, account: AccountKey, vaultID: String, tokenName: String, runtime: String = "mcp",
                ops: [String], notes: [String], reasons: [String], addsRemoteURLs: Bool = false, expiresAt: Date) {
        self.id = id
        self.account = account
        self.vaultID = vaultID.lowercased()
        self.tokenName = tokenName
        self.runtime = runtime
        self.ops = ops
        self.notes = notes
        self.reasons = reasons
        self.addsRemoteURLs = addsRemoteURLs
        self.expiresAt = expiresAt
    }

    public init(event e: AIConfirmEvent, account: AccountKey, receivedAt: Date = Date()) {
        self.init(id: e.confirmationID, account: account, vaultID: e.vaultID, tokenName: e.tokenName, runtime: e.runtime,
                  ops: e.ops, notes: e.notes, reasons: e.reasons, addsRemoteURLs: e.addsRemoteURLs,
                  expiresAt: e.expiresAt ?? receivedAt.addingTimeInterval(Self.ttl))
    }

    /// A row of `GET /api/ai/confirmations`. The row carries the token id,
    /// not its name: `tokenName` comes from the token list when known.
    public init(row c: AIConfirmation, account: AccountKey, tokenName: String?, now: Date = Date()) {
        self.init(id: c.id, account: account, vaultID: c.vaultID, tokenName: tokenName ?? "agente de IA", runtime: "",
                  ops: c.ops, notes: c.notes, reasons: c.reasons, addsRemoteURLs: c.addsRemoteURLs,
                  expiresAt: c.expiresAt ?? now.addingTimeInterval(Self.ttl))
    }

    /// Why a person has to look (pt-BR), one line per reason.
    public var reasonLabels: [String] { Self.labels(reasons: reasons, addsRemoteURLs: addsRemoteURLs) }

    /// pt-BR lines for confirmation reasons (also the panel's inline card).
    public static func labels(reasons: [String], addsRemoteURLs: Bool) -> [String] {
        var out: [String] = []
        for r in reasons {
            switch r {
            case "destructive": out.append("Apaga ou remove conteúdo.")
            case "tainted": out.append("A IA leu conteúdo de um livro compartilhado ou de fora (pode ter sido manipulada).")
            default: out.append(r)
            }
        }
        if addsRemoteURLs { out.append("Adiciona links para endereços fora do lumi.") }
        return out
    }
}

/// The queue behind the confirmation sheet. "Aprovar" is only ever an
/// explicit click: no key approves (Return, Enter and Space are swallowed;
/// Escape is "Recusar"), and the button arms only `armDelay` after the
/// request is first shown, so a click or keystroke already in flight
/// cannot land on it.
@Observable
@MainActor
public final class AIConfirmationQueue {
    /// Calls `POST /api/ai/confirmations/:id/approve|deny` with the
    /// account's session.
    public typealias Decide = @MainActor (AccountKey, String, Bool) async throws -> AIConfirmation

    public enum Outcome: Equatable, Sendable {
        case approved, denied
        /// Expired, already decided elsewhere, or gone (404).
        case gone
    }

    public enum Key: Sendable { case `return`, enter, space, escape }
    public enum KeyOutcome: Equatable, Sendable { case swallowed, deny, ignored }

    public private(set) var items: [AIConfirmationRequest] = []
    /// The id whose decision is in flight.
    public private(set) var busy: String?
    /// pt-BR message of the last failed decision (cleared on the next).
    public private(set) var lastError: String?
    public var armDelay: TimeInterval

    @ObservationIgnored public var onResolved: ((AIConfirmationRequest, Outcome) -> Void)?
    @ObservationIgnored private var shownAt: [String: Date] = [:]
    @ObservationIgnored private let decide: Decide

    public init(armDelay: TimeInterval = 0.8, decide: @escaping Decide) {
        self.armDelay = armDelay
        self.decide = decide
    }

    /// The request on screen (the oldest one expiring first).
    public var current: AIConfirmationRequest? { items.first }
    /// Waiting behind `current`.
    public var queuedCount: Int { max(0, items.count - 1) }

    /// Add one request (idempotent; an expired one is ignored).
    public func ingest(_ r: AIConfirmationRequest, now: Date = Date()) {
        guard r.expiresAt > now else { return }
        if let i = items.firstIndex(where: { $0.id == r.id }) {
            // Keep the richer name (feed event) over the list's fallback.
            var merged = r
            if r.runtime.isEmpty { merged.tokenName = items[i].tokenName; merged.runtime = items[i].runtime }
            items[i] = merged
        } else {
            items.append(r)
        }
        sort()
    }

    /// The authoritative pending list for one account (launch, reconnect):
    /// requests of that account that are no longer pending were decided
    /// elsewhere (the web, the TUI) and leave the queue.
    public func replacePending(_ list: [AIConfirmationRequest], for account: AccountKey, now: Date = Date()) {
        let ids = Set(list.map(\.id))
        items.removeAll { $0.account == account && !ids.contains($0.id) && $0.id != busy }
        for r in list { ingest(r, now: now) }
        prune(now: now)
    }

    /// Drop expired requests (the server refuses them anyway).
    public func prune(now: Date = Date()) {
        let gone = items.filter { $0.expiresAt <= now && $0.id != busy }
        guard !gone.isEmpty else { return }
        items.removeAll { r in gone.contains { $0.id == r.id } }
        for r in gone {
            shownAt[r.id] = nil
            onResolved?(r, .gone)
        }
    }

    /// Drop every request of an account (sign-out, session ended).
    public func forget(account: AccountKey) {
        items.removeAll { $0.account == account }
    }

    public func secondsLeft(_ r: AIConfirmationRequest, now: Date = Date()) -> Int {
        max(0, Int(r.expiresAt.timeIntervalSince(now).rounded(.up)))
    }

    /// The sheet calls this when a request becomes visible; arming starts
    /// then (not when the event arrived in the background).
    public func markShown(_ id: String, now: Date = Date()) {
        if shownAt[id] == nil { shownAt[id] = now }
    }

    /// Whether "Aprovar" accepts a click right now.
    public func canApprove(_ id: String, now: Date = Date()) -> Bool {
        guard busy == nil, let r = current, r.id == id, r.expiresAt > now, let shown = shownAt[id] else { return false }
        return now.timeIntervalSince(shown) >= armDelay
    }

    /// Keys on the sheet. Nothing a keyboard sends approves.
    public func handleKey(_ key: Key) -> KeyOutcome {
        switch key {
        case .return, .enter, .space: return .swallowed
        case .escape: return current == nil ? .ignored : .deny
        }
    }

    /// "Aprovar" (an explicit click). Returns whether the server approved.
    @discardableResult
    public func approve(_ id: String, now: Date = Date()) async -> Bool {
        guard canApprove(id, now: now) else { return false }
        return await send(id, approve: true) == .approved
    }

    /// "Recusar".
    public func deny(_ id: String) async {
        guard busy == nil, items.contains(where: { $0.id == id }) else { return }
        _ = await send(id, approve: false)
    }

    private func send(_ id: String, approve: Bool) async -> Outcome? {
        guard let r = items.first(where: { $0.id == id }) else { return nil }
        busy = id
        lastError = nil
        defer { busy = nil }
        do {
            let row = try await decide(r.account, id, approve)
            let outcome: Outcome
            switch row.status {
            case "approved": outcome = .approved
            case "denied": outcome = .denied
            default: outcome = .gone
            }
            resolve(r, outcome)
            return outcome
        } catch let e as LumiAPIError {
            switch e {
            case .network:
                lastError = "Sem conexão com o servidor — tente de novo."
                return nil
            case .server(let status, let code, _) where status == 404 || status == 409 || code == "not_found":
                resolve(r, .gone)
                return .gone
            case .server(_, "confirmation_needs_app", _):
                lastError = "Este app não pode aprovar: entre de novo na conta."
                return nil
            default:
                lastError = "Não foi possível decidir agora."
                return nil
            }
        } catch {
            lastError = "Não foi possível decidir agora."
            return nil
        }
    }

    private func resolve(_ r: AIConfirmationRequest, _ outcome: Outcome) {
        items.removeAll { $0.id == r.id }
        shownAt[r.id] = nil
        onResolved?(r, outcome)
    }

    private func sort() {
        items.sort { $0.expiresAt == $1.expiresAt ? $0.id < $1.id : $0.expiresAt < $1.expiresAt }
    }
}
