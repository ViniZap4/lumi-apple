import Foundation
import LumiKit

// Headless lumi-ops/1 calls (SPEC-OPS §11, §12). A live session plans
// locally (`OpsLive`, one `lumi:op` transaction, undone by `u` / ⌘Z);
// when a server note has NO live session (the reader's task toggle
// before the socket joined, a pane reader of a note that is not open),
// the op goes to the executor `POST /api/vaults/:vault/ops` and its
// changeset is offered for undo: a "Desfazer" toast reverts it.

extension AppState {
    /// The executor client of the open account.
    var opsExecutor: OpsExecutorClient { OpsExecutorClient(client: remoteVaultsStore.apiClient) }

    /// Run `ops` on the executor (one ULID idempotency key for the whole
    /// user action, retried on network errors with the same key) and
    /// offer the changeset for undo. `done` labels the success toast.
    func runHeadlessOps(vaultID: UUID, _ ops: [OpCall], done: String) {
        let notes = Set(ops.compactMap(\.note))
        let executor = opsExecutor
        let key = ULID.make()
        Task { @MainActor [weak self] in
            let response: OpsResponse
            do {
                response = try await executor.run(vaultID: vaultID, ops: ops, idempotencyKey: key)
            } catch {
                self?.showToast(Self.opsTransportMessage(error), tone: .warning)
                return
            }
            guard let self else { return }
            if let e = response.firstError, !response.isPartial {
                self.showToast(e.localizedMessage, tone: .warning)
                return
            }
            let text = response.isPartial ? L("shell.ops.partial", done) : done
            if let cs = response.changesetID {
                self.showToast(text, tone: .success, action: ShellToast.Action(title: L("shell.undo")) { [weak self] in
                    self?.revertChangeset(cs, vaultID: vaultID, notes: notes)
                })
            } else {
                self.showToast(text, tone: .success)
            }
            await self.reloadOpenSnapshot(vaultID: vaultID, notes: notes)
        }
    }

    /// The reader of a note without a live session shows the REST
    /// snapshot: fetch it again after a headless write.
    private func reloadOpenSnapshot(vaultID: UUID, notes: Set<String>) async {
        guard let id = remoteVaultsStore.openNoteSnapshot?.id ?? selectedRemoteNoteID, notes.contains(id) else { return }
        await remoteVaultsStore.loadOpenNote(vaultID: vaultID, noteID: id)
    }

    /// Undo a headless write (`POST /api/changesets/:id/revert`).
    func revertChangeset(_ id: String, vaultID: UUID, notes: Set<String>) {
        let executor = opsExecutor
        Task { @MainActor [weak self] in
            do {
                let r = try await executor.revert(changesetID: id)
                guard let self else { return }
                if let e = r.firstError, !r.isPartial {
                    self.showToast(e.localizedMessage, tone: .warning)
                } else {
                    self.showToast(r.isPartial ? L("shell.undone_partial") : L("shell.undone"), tone: .info)
                    await self.reloadOpenSnapshot(vaultID: vaultID, notes: notes)
                }
            } catch {
                self?.showToast(Self.opsTransportMessage(error), tone: .warning)
            }
        }
    }

    /// Toggle the reader's task `index` of a server note with no live
    /// session: address the task by content in the text the reader shows
    /// (SPEC-OPS §5.2) and send `task.toggle` to the executor. A task
    /// that moved answers `stale_address`; nothing is guessed.
    func headlessToggleTask(vaultID: UUID, noteID: String, text: String, epoch: String?, index: Int,
                            change: TaskStatusChange = .cycle) {
        let markers = MarkdownTasks.markers(in: text)
        guard markers.indices.contains(index) else { return }
        guard let addr = OpsLive.taskAddress(text, markerOffset: markers[index]) else {
            showToast(L("panes.not_connected"), tone: .warning)
            return
        }
        let req = change.op("task", addr, board: false)
        let call = OpCall(op: req.name, note: noteID, epoch: epoch, args: req.args)
        runHeadlessOps(vaultID: vaultID, [call], done: L("shell.ops.task_updated"))
    }

    /// A server note's frontmatter change from a live view (a board's
    /// WIP limit): `note.meta.set` on the executor (per-key
    /// last-writer-wins, outside the CRDT; SPEC-OPS §4.3). The cached
    /// frontmatter changes at once and is re-read from the server after
    /// the write (or its failure, which also toasts the reason).
    func writeServerNoteMeta(noteID: String, _ patch: MetaPatch) {
        guard case let .remote(vaultID) = explorer.source, !patch.isEmpty else { return }
        let store = remoteVaultsStore
        store.patchFrontmatter(noteID: noteID,
                               set: Dictionary(patch.sets.obj.map { ($0.k.str, AuditJSONValue(jv: $0.v)) }, uniquingKeysWith: { _, b in b }),
                               unset: patch.unset.map(\.str))
        let call = OpCall(op: "note.meta.set", note: noteID, args: patch.jv)
        let executor = opsExecutor
        let key = ULID.make()
        Task { @MainActor [weak self] in
            do {
                let r = try await executor.run(vaultID: vaultID, ops: [call], idempotencyKey: key)
                if let e = r.firstError { self?.showToast(e.localizedMessage, tone: .warning) }
            } catch {
                self?.showToast(Self.opsTransportMessage(error), tone: .warning)
            }
            await store.refreshFrontmatter(noteID: noteID)
        }
    }

    static func opsTransportMessage(_ error: any Error) -> String {
        switch error as? LumiAPIError {
        case .unauthorized: return L("shell.ops.session_expired")
        case .network: return OpError(code: "offline").localizedMessage
        default: return OpError(code: "internal").localizedMessage
        }
    }
}
