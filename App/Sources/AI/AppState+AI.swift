import Foundation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// The human control surface for agents (docs/SPEC-AI.md): confirmations
// arrive on the account feed (`ai.confirm`, plus the pending list on every
// `hello`), agent changesets offer "Desfazer alteração da IA" to the token
// owner, and shared books with AI on show a banner. The Mac's own in-app
// AI is not here.

extension AppState {
    func wireAI() {
        sync.onAIConfirm = { [weak self] key, event in
            guard let self else { return }
            self.aiConfirmations.ingest(AIConfirmationRequest(event: event, account: key))
            self.aiAttention()
        }
        sync.onFeedHello = { [weak self] key in
            AppWindows.shared.primary?.sendUnsent(key, fresh: true)
            Task { [weak self] in await self?.refreshPendingAIConfirmations(key) }
        }
        sync.onAIChangeset = { [weak self] key, event in
            self?.receiveAIChangeset(event, from: key)
        }
        installBookSettingsFeed()
        sync.onAIPolicyChanged = { [weak self] book in
            Task { [weak self] in await self?.refreshAIPolicy(book) }
        }
        aiConfirmations.onResolved = { [weak self] request, outcome in
            guard let self else { return }
            self.updateAIDockBadge()
            switch outcome {
            case .approved: self.showToast(L("ai.toast.approved", request.tokenName), tone: .success)
            case .denied: self.showToast(L("ai.toast.denied"), tone: .info)
            case .gone: self.showToast(L("ai.toast.gone"), tone: .info)
            }
        }
    }

    // MARK: Confirmations

    /// The authoritative pending list for an account (launch and every
    /// reconnect): catches requests missed while offline and drops those
    /// decided on another device.
    func refreshPendingAIConfirmations(_ key: AccountKey) async {
        guard accounts.state(key).isSignedIn, let client = accounts.client(for: key),
              let rows = try? await client.pendingAIConfirmations() else { return }
        var names: [String: String] = [:]
        if !rows.isEmpty, let tokens = try? await client.listAgentTokens() {
            for t in tokens { names[t.id.uuidString.lowercased()] = t.name }
        }
        let list = rows.filter { $0.status == "pending" }.map {
            AIConfirmationRequest(row: $0, account: key, tokenName: $0.tokenID.flatMap { names[$0] })
        }
        aiConfirmations.replacePending(list, for: key)
        if !aiConfirmations.items.isEmpty { aiAttention() } else { updateAIDockBadge() }
    }

    /// Bring the request to the person: the overlay shows it; in the
    /// background the Dock icon bounces until the app is active and shows
    /// the count. (The app posts no user notifications elsewhere.)
    func aiAttention() {
        updateAIDockBadge()
        startAITicker()
        #if canImport(AppKit)
        if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
        #endif
    }

    func updateAIDockBadge() {
        #if canImport(AppKit)
        let n = aiConfirmations.items.count
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        #endif
    }

    /// Prunes expired requests once a second while any is queued.
    private func startAITicker() {
        guard aiTicker == nil else { return }
        aiTicker = Task { @MainActor [weak self] in
            while let self, !self.aiConfirmations.items.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self.aiConfirmations.prune()
            }
            self?.aiTicker = nil
            self?.updateAIDockBadge()
        }
    }

    /// Book name for a vault id (any account).
    func aiBookName(_ vaultID: String) -> String {
        books.book(vaultID: vaultID)?.name ?? L("ai.toast.book_fallback")
    }

    /// Note title when the book is the open one; the id otherwise (the
    /// feed carries ids only).
    func aiNoteTitle(vaultID: String, noteID: String) -> String? {
        guard remoteVaultsStore.selectedVaultID?.uuidString.lowercased() == vaultID.lowercased(),
              let n = remoteVaultsStore.notes.first(where: { $0.id == noteID }), !n.title.isEmpty else { return nil }
        return n.title
    }

    // MARK: Changesets

    func receiveAIChangeset(_ e: AIChangesetEvent, from key: AccountKey) {
        guard let account = accounts.account(key), AIRules.offersUndo(e, myUserID: account.userID) else { return }
        // An accepted `ga` proposal already offered its own undo.
        guard inAppAI.ownChangesets.remove(e.changesetID) == nil else { return }
        let text = AIRules.changesetToast(e) { [weak self] id in self?.aiNoteTitle(vaultID: e.vaultID, noteID: id) }
        showToast(text, tone: .info, action: ShellToast.Action(title: L("ai.toast.undo_change")) { [weak self] in
            self?.revertAIChangeset(e, account: key)
        })
    }

    /// `POST /api/changesets/:id/revert` with the owner's session (the
    /// revert origin stays `ai:<runtime>:revert`, SPEC-OPS §10.5).
    func revertAIChangeset(_ e: AIChangesetEvent, account key: AccountKey) {
        revertAIChangeset(id: e.changesetID, account: key)
    }

    func revertAIChangeset(id: String, account key: AccountKey) {
        guard let client = accounts.client(for: key) else {
            showToast(L("ai.toast.sign_in_to_undo"), tone: .warning)
            return
        }
        let executor = OpsExecutorClient(client: client)
        Task { @MainActor [weak self] in
            do {
                let r = try await executor.revert(changesetID: id)
                guard let self else { return }
                if let err = r.firstError, !r.isPartial {
                    self.showToast(err.localizedMessage, tone: .warning)
                } else {
                    self.showToast(r.isPartial ? L("ai.toast.undone_partly") : L("ai.toast.undone"), tone: .info)
                }
            } catch {
                self?.showToast(Self.opsTransportMessage(error), tone: .warning)
            }
        }
    }

    // MARK: Book policy banner

    func refreshAIPolicy(_ book: Book) async {
        guard book.kind == .bound, let key = book.accountKey, accounts.state(key).isSignedIn,
              let client = accounts.client(for: key), let vault = book.vaultUUID else { return }
        do {
            aiPolicies[book.id] = try await client.aiPolicy(vaultID: vault)
        } catch {
            // A server without the AI layer (404) has no policy to show.
            if case .server(404, _, _) = error { aiPolicies[book.id] = nil }
        }
    }

    /// The member-visible notice for the open book (SPEC-AI §4.1).
    var aiBannerText: String? {
        guard let book = openBook, book.kind == .bound else { return nil }
        return AIRules.bannerText(aiPolicies[book.id])
    }
}
