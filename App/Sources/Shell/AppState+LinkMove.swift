import Foundation
import LumiKit

// MARK: - Rename / move rewrites links (CONTRACT links §4, `note.move`)
//
// The explorer's `r` and drag-to-folder move the file AND every link
// that pointed at it (markdown paths recomputed, wikilinks that would
// now resolve elsewhere rewritten, embeds, canvas file nodes, the moved
// note's own relative links). A preview says "Atualizar N links em M
// notas" (on by default, a checkbox skips it). Server books run
// `note.move` on the executor (one changeset, "Desfazer" reverts move +
// rewrites); local books apply the same planner to the files.

extension AppState {
    /// Move / rename note `from` to book path `to`. `plain` is the old
    /// operation without rewriting (the checkbox off, a server without
    /// `note.move`, nothing links to the note).
    func moveNoteRewritingLinks(from: String, to: String, verb: String, then: (@MainActor () async -> Void)? = nil,
                                plain: @escaping @MainActor () async -> Void) {
        let from = NoteTree.normalizePath(from), to = NoteTree.normalizePath(to)
        guard from != to else { return }
        switch explorer.source {
        case let .local(root):
            flushLocalDocs()
            guard let plan = try? localMovePlan(root: root, from: from, to: to), plan.rewrittenLinks > 0 else {
                Task { await plain() }
                return
            }
            linksPrompt = movePrompt(verb: verb, from: from, to: to, links: plan.rewrittenLinks, notes: plan.rewrittenNotes) {
                [weak self] update in
                if update {
                    self?.applyLocalMove(root: root, from: from, to: to)
                    if let then { Task { await then() } }
                } else { Task { await plain() } }
            }
        case let .remote(vault):
            let call = OpCall(op: "note.move", args: .obj(["path": .str(GS(from)), "to": .str(GS(to))]))
            let executor = opsExecutor
            Task { @MainActor [weak self] in
                // The dry run is the preview; a server without note.move
                // (or any refusal) keeps the old PATCH.
                guard let dry = try? await executor.run(vaultID: vault, ops: [call], dryRun: true), dry.firstError == nil,
                      let r = dry.results.first?.result else {
                    await plain()
                    return
                }
                guard let self else { return }
                let rw = r["rewritten"]?.arr ?? []
                let links = rw.reduce(0) { $0 + Int($1["count"]?.n ?? 0) }
                guard links > 0 else {
                    self.runRemoteMove(vaultID: vault, call, from: from, to: to, then: then)
                    return
                }
                self.linksPrompt = self.movePrompt(verb: verb, from: from, to: to, links: links, notes: rw.count) {
                    [weak self] update in
                    if update { self?.runRemoteMove(vaultID: vault, call, from: from, to: to, then: then) } else { Task { await plain() } }
                }
            }
        case .none:
            break
        }
    }

    private func movePrompt(verb: String, from: String, to: String, links: Int, notes: Int,
                            run: @escaping @MainActor (Bool) -> Void) -> LinksPrompt {
        LinksPrompt(title: L("links.move.title", verb, NoteTree.stem(from)),
                    summary: "\(from) → \(to)",
                    toggle: L("links.move.toggle", Self.linkCount(links), Self.noteCount(notes)),
                    confirm: verb, run: run)
    }

    private func localMovePlan(root: URL, from: String, to: String) throws -> LinkPlan {
        let scan = LinkOps.scanLocalBook(root: root)
        var texts = scan.texts
        for p in texts.keys { if let live = liveNoteText(p) { texts[p] = live } }
        return try LinkOps.move(from, to: to, texts: texts.mapValues { ($0, nil) }, paths: scan.paths, inline: true)
    }

    /// Rewrite the links (the moved note's own at its old path), then move
    /// the file. "Desfazer" moves it back and restores the texts.
    private func applyLocalMove(root: URL, from: String, to: String) {
        flushLocalDocs()
        let plan: LinkPlan
        do { plan = try localMovePlan(root: root, from: from, to: to) } catch {
            showToast((error as? OpError)?.localizedMessage ?? L("links.move.failed"), tone: .warning)
            return
        }
        var done: [LinkPlan.NoteEdits] = []
        for n in plan.changed where applyNoteEdits(n.path, n.edits, before: n.before) { done.append(n) }
        flushLocalDocs()
        guard moveLocalFile(root: root, from: from, to: to) else {
            // The file stayed: put the texts back.
            undoLocalLinkEdits(done.map { var x = $0; x.moveTo = nil; return x })
            return
        }
        let links = done.reduce(0) { $0 + $1.edits.count }
        showToast(L("links.move.done_local", NoteTree.stem(to), NoteTree.dirOf(to).isEmpty ? "/" : NoteTree.dirOf(to) + "/", Self.linkCount(links)),
                  tone: .success, action: ShellToast.Action(title: L("shell.undo")) { [weak self] in
                      guard let self, self.moveLocalFile(root: root, from: to, to: from) else { return }
                      self.undoLocalLinkEdits(done.map { var x = $0; x.moveTo = nil; return x })
                  })
    }

    /// Move a local note file (folders created); the explorer follows.
    @discardableResult
    func moveLocalFile(root: URL, from: String, to: String) -> Bool {
        guard let src = try? LumiOpenURL.localNoteURL(from, in: root),
              let dst = try? LumiOpenURL.localNoteURL(to, in: root) else {
            showToast(L("links.move.invalid_path"), tone: .warning)
            return false
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: dst.path) else {
            showToast(L("links.move.exists", to), tone: .warning)
            return false
        }
        if selectedEntry?.relativePath == from { closePrimaryNoteForRemoval() }
        do {
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: src, to: dst)
        } catch {
            showToast(describe(error), tone: .error)
            return false
        }
        explorer.rescanLocal(reveal: to)
        pruneDeletedPanes()
        return true
    }

    /// `note.move` on the executor: one changeset, undone by "Desfazer".
    private func runRemoteMove(vaultID: UUID, _ call: OpCall, from: String, to: String,
                               then: (@MainActor () async -> Void)? = nil) {
        let executor = opsExecutor
        let store = remoteVaultsStore
        Task { @MainActor [weak self] in
            let r: OpsResponse
            do { r = try await executor.run(vaultID: vaultID, ops: [call]) } catch {
                self?.showToast(Self.opsTransportMessage(error), tone: .warning)
                return
            }
            guard let self else { return }
            if let e = r.firstError, !r.isPartial {
                self.showToast(e.localizedMessage, tone: .warning)
                return
            }
            await store.applyCatchUp(nil, vaultID: vaultID)
            self.explorer.updateRemote(notes: store.notes, loading: false)
            await then?()
            let rw = r.results.first?.result?["rewritten"]?.arr ?? []
            let links = rw.reduce(0) { $0 + Int($1["count"]?.n ?? 0) }
            let text = links > 0 ? L("links.move.moved_links", NoteTree.stem(to), Self.linkCount(links)) : L("links.move.moved", NoteTree.stem(to))
            if let cs = r.changesetID {
                self.showToast(text, tone: .success, action: ShellToast.Action(title: L("shell.undo")) { [weak self] in
                    self?.revertChangeset(cs, vaultID: vaultID, notes: [])
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(600))
                        await store.applyCatchUp(nil, vaultID: vaultID)
                        self?.explorer.updateRemote(notes: store.notes, loading: false)
                    }
                })
            } else {
                self.showToast(text, tone: .success)
            }
        }
    }
}
