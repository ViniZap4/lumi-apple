import Foundation
import LumiKit

// MARK: - Rename / move rewrites links (CONTRACT links §4, `note.move`)
//
// The explorer's `r` and drag-to-folder move the file AND every link
// that pointed at it (markdown paths recomputed, wikilinks that would
// now resolve elsewhere rewritten, embeds, canvas file nodes). A preview
// says "Atualizar N links em M notas": it is about OTHER notes, and on by
// default. The moved note's own links and images are kept working with the
// box on or off (`relink`, SPEC-OPS §7.8). Server books run `note.move` on
// the executor (one changeset, "Desfazer" reverts move + rewrites); local
// books apply the same planner to the files.

extension AppState {
    /// Move / rename note `from` to book path `to`. `title`: a local
    /// rename sets it too. `plain` only changes the path: no link follows,
    /// so it is for a note with none, or a server without `note.move`.
    func moveNoteRewritingLinks(from: String, to: String, verb: String, title: String? = nil, then: (@MainActor () async -> Void)? = nil,
                                plain: @escaping @MainActor () async -> Void) {
        let from = NoteTree.normalizePath(from), to = NoteTree.normalizePath(to)
        guard from != to else { return }
        switch explorer.source {
        case let .local(root):
            flushLocalDocs()
            guard let own = try? localMovePlan(root: root, from: from, to: to, relink: .own), own.leftLinks + own.rewrittenLinks > 0 else {
                Task { await plain() }
                return
            }
            let move = { @MainActor [weak self] (relink: LinkOps.Relink) -> Void in
                self?.applyLocalMove(root: root, from: from, to: to, relink: relink, title: title)
                if let then { Task { await then() } }
            }
            guard own.leftLinks > 0 else { return move(.all) }
            linksPrompt = movePrompt(verb: verb, from: from, to: to, links: own.leftLinks, notes: own.leftNotes) { move($0 ? .all : .own) }
        case let .remote(vault):
            let executor = opsExecutor
            Task { @MainActor [weak self] in
                let probe: NoteMoveProbe?
                do {
                    probe = try await NoteMoveProbe.ask(from, to: to) { try await executor.run(vaultID: vault, ops: [$0], dryRun: true) }
                } catch {
                    self?.showToast(Self.opsTransportMessage(error), tone: .warning)
                    return
                }
                guard let probe else {
                    await plain()
                    return
                }
                guard let self else { return }
                let move = { @MainActor [weak self] (relink: LinkOps.Relink) -> Void in
                    self?.runRemoteMove(vaultID: vault, LinkOps.moveCall(from, to: to, relink: relink), from: from, to: to, then: then)
                }
                guard probe.links > 0 else { return move(.all) }
                self.linksPrompt = self.movePrompt(verb: verb, from: from, to: to, links: probe.links, notes: probe.notes) { [weak self] update in
                    if update { return move(.all) }
                    switch probe.leaving {
                    case .own: move(.own)
                    case .plain: Task { await plain() }
                    case .impossible:
                        self?.linksPrompt = LinksPrompt(title: L("links.move.title", verb, NoteTree.stem(from)), summary: L("links.move.own_unsupported"),
                                                        confirm: L("links.move.update_all")) { _ in move(.all) }
                    }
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

    private func localMovePlan(root: URL, from: String, to: String, relink: LinkOps.Relink) throws -> LinkPlan {
        let scan = LinkOps.scanLocalBook(root: root)
        var texts = scan.texts
        for p in texts.keys { if let live = liveNoteText(p) { texts[p] = live } }
        return try LinkOps.move(from, to: to, relink: relink, texts: texts.mapValues { ($0, nil) }, paths: scan.paths, inline: true)
    }

    /// Rewrite the links (the moved note's own at its old path), then move
    /// the file. "Desfazer" moves it back and restores the texts.
    private func applyLocalMove(root: URL, from: String, to: String, relink: LinkOps.Relink, title: String?) {
        flushLocalDocs()
        var plan: LinkPlan
        do { plan = try localMovePlan(root: root, from: from, to: to, relink: relink) } catch {
            showToast((error as? OpError)?.localizedMessage ?? L("links.move.failed"), tone: .warning)
            return
        }
        let count = plan.rewrittenLinks
        if let title, let i = plan.notes.firstIndex(where: { $0.moveTo != nil }) { plan.notes[i].retitle(title) }
        var done: [LinkPlan.NoteEdits] = []
        for n in plan.changed where applyNoteEdits(n.path, n.edits, before: n.before) { done.append(n) }
        flushLocalDocs()
        guard moveLocalFile(root: root, from: from, to: to) else {
            // The file stayed: put the texts back.
            undoLocalLinkEdits(done.map { var x = $0; x.moveTo = nil; return x }, quiet: true)
            return
        }
        let dir = NoteTree.dirOf(to).isEmpty ? "/" : NoteTree.dirOf(to) + "/"
        showToast(count > 0 ? L("links.move.done_local", NoteTree.stem(to), dir, Self.linkCount(count)) : L("editor.toast.moved", NoteTree.stem(to), dir),
                  tone: .success, action: ShellToast.Action(title: L("shell.undo")) { [weak self] in
                      guard let self, self.moveLocalFile(root: root, from: to, to: from) else { return }
                      self.undoLocalLinkEdits(done.map { var x = $0; x.moveTo = nil; return x })
                  })
    }

    /// Rename or move a local folder. Everything in it goes along, and the
    /// links into and out of it follow; "Desfazer" puts all of it back.
    func moveLocalFolder(from: String, to: String) async {
        guard case let .local(root) = explorer.source, from != to else { return }
        flushLocalDocs()
        // Text on disk is what the open notes hold now. One that changes
        // meanwhile fails its edit and is counted.
        let planned = await Task.detached(priority: .userInitiated) {
            let scan = LinkOps.scanLocalBook(root: root)
            return Result { try LinkOps.moveFolder(from, to: to, texts: scan.texts.mapValues { ($0, nil) }, paths: scan.paths) }
        }.value
        guard case .local(root) = explorer.source else { return }
        let plan: LinkPlan
        do { plan = try planned.get() } catch {
            let taken = (error as? OpError)?.code == "conflict"
            showToast(taken ? L("links.move.exists", to) : (error as? OpError)?.localizedMessage ?? L("links.move.failed"), tone: .warning)
            return
        }
        var done: [LinkPlan.NoteEdits] = []
        for var n in plan.changed where applyNoteEdits(n.path, n.edits, before: n.before) {
            n.moveTo = nil
            done.append(n)
        }
        flushLocalDocs()
        guard relocateFolder(root: root, from: from, to: to) else {
            undoLocalLinkEdits(done, quiet: true)
            return
        }
        let missed = plan.changed.count - done.count
        guard !plan.changed.isEmpty else { return }
        let links = done.reduce(0) { $0 + $1.edits.count }
        showToast(L("links.move.done_local", NoteTree.baseName(to), NoteTree.dirOf(to).isEmpty ? "/" : NoteTree.dirOf(to) + "/", Self.linkCount(links))
                    + (missed > 0 ? " " + L("links.convert.missed", missed) : ""),
                  tone: missed > 0 ? .warning : .success, action: ShellToast.Action(title: L("shell.undo")) { [weak self] in
                      guard let self, self.relocateFolder(root: root, from: to, to: from) else { return }
                      self.undoLocalLinkEdits(done)
                  })
    }

    /// The folder on disk; its styles, the explorer and the panes follow.
    private func relocateFolder(root: URL, from: String, to: String) -> Bool {
        // A note open in it would be saved where the folder was.
        if selectedEntry?.relativePath.hasPrefix(from + "/") == true { closePrimaryNoteForRemoval() }
        do {
            try FileOperations.moveFolder(at: root.appendingPathComponent(from), to: root.appendingPathComponent(to))
        } catch {
            showToast(describe(error), tone: .error)
            return false
        }
        // The folder's styles follow it (SPEC-CORES-TIPOS §7.4).
        followFolderMove(from: from, to: to)
        explorer.rescanLocal(reveal: to)
        pruneDeletedPanes()
        return true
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
