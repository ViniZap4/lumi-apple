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
    /// rename sets it too, and it may be all that changes. `plain` only
    /// changes the path, on a server without `note.move`.
    func moveNoteRewritingLinks(from: String, to: String, verb: String, title: String? = nil, then: (@MainActor () async -> Void)? = nil,
                                plain: @escaping @MainActor () async -> Void) {
        let from = NoteTree.normalizePath(from), to = NoteTree.normalizePath(to)
        guard from != to || title != nil else { return }
        switch explorer.source {
        case let .local(root):
            let mover = localMover(root)
            let move = { @MainActor [weak self] (relink: LinkOps.Relink) -> Void in
                guard let self else { return }
                do { self.localMoved(root: root, try mover.moveNote(from, to: to, relink: relink, title: title), title: title) } catch {
                    self.showToast(self.describe(error), tone: .warning)
                }
            }
            do {
                try mover.check(from, to: to)
                let own = try mover.planNote(from, to: to, relink: .own)
                guard own.leftLinks > 0 else { return move(.all) }
                linksPrompt = movePrompt(verb: verb, from: from, to: to, links: own.leftLinks, notes: own.leftNotes) { move($0 ? .all : .own) }
            } catch { showToast(describe(error), tone: .warning) }
        case let .remote(vault):
            let executor = opsExecutor
            Task { @MainActor [weak self] in
                let probe: NoteMoveProbe?
                do {
                    probe = try await NoteMoveProbe.ask(from, to: to) { try await executor.run(vaultID: vault, ops: [$0], dryRun: true) }
                } catch {
                    self?.showToast((error as? OpError)?.localizedMessage ?? Self.opsTransportMessage(error), tone: .warning)
                    // A note that is not there: the list is an old one.
                    if (error as? OpError)?.code == "not_found", let self { await self.refreshRemoteListing(vault) }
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

    /// Moves in the local book at `root`, with the notes open in any window.
    private func localMover(_ root: URL) -> LocalBookMove {
        LocalBookMove(root: root, docs: { AppWindows.shared.all.flatMap { w in w.localDocs.keys.compactMap { w.localDocs.peek($0) } } },
                      willReload: { doc, text in
                          for w in AppWindows.shared.all {
                              for key in w.localDocs.keys where w.localDocs.peek(key) === doc {
                                  for e in w.editors(forDocKey: key) { e.applyExternalReload(text) }
                              }
                          }
                      },
                      didMove: { doc, from, to in
                          // Windows on one book share a pool: a key that is
                          // there under its new name is done.
                          for w in AppWindows.shared.all {
                              for key in w.localDocs.keys where w.localDocs.peek(key) === doc && CrossBookKey.moved(key, from: to, to: to) == nil {
                                  w.localDocs.rename(key, to: CrossBookKey.moved(key, from: from, to: to))
                              }
                          }
                      })
    }

    /// A note's file name for what a person typed, and the title that goes
    /// with it (a markdown note's).
    func localRename(_ path: String, to name: String) -> (to: String, title: String?) {
        let dir = NoteTree.dirOf(path).isEmpty ? "" : NoteTree.dirOf(path) + "/", lower = path.lowercased()
        if lower.hasSuffix(".canvas") { return (dir + FileOperations.canvasFileName(name), nil) }
        return lower.hasSuffix(".md") ? (dir + FileOperations.slugify(name) + ".md", name) : (dir + name, nil)
    }

    /// Rename or move a local folder. Everything in it goes along, and the
    /// links into and out of it follow; "Desfazer" puts all of it back.
    func moveLocalFolder(from: String, to: String) async {
        guard case let .local(root) = explorer.source, from != to else { return }
        do {
            localMoved(root: root, try await localMover(root).moveFolder(from, to: to) { explorer.source == .local(root: root) }, folder: true)
        } catch {
            showToast(describe(error), tone: .warning)
        }
    }

    /// What was done, what was not, and "Desfazer".
    private func localMoved(root: URL, _ m: LocalBookMove.Moved, title: String? = nil, folder: Bool = false) {
        localFilesMoved(root: root, from: m.from, to: m.to, folder: folder)
        let dir = NoteTree.dirOf(m.to).isEmpty ? "/" : NoteTree.dirOf(m.to) + "/"
        let name = folder ? NoteTree.baseName(m.to) : NoteTree.stem(m.to)
        var text: [String] = []
        if m.from != m.to {
            text.append(m.links > 0 ? L("links.move.done_local", name, dir, Self.linkCount(m.links)) : L("editor.toast.moved", name, dir))
        } else if m.retitled {
            text.append(L("links.move.retitled", title ?? ""))
        } else if m.missed.isEmpty {
            // Another way to write the same file name, in a note with no
            // title of its own.
            return showToast(L("links.move.same_name", NoteTree.baseName(m.to)), tone: .info)
        }
        if !m.missed.isEmpty { text.append(L("links.move.missed", LocalBookMove.list(m.missed))) }
        if !m.unread.isEmpty { text.append(L("links.move.unread", LocalBookMove.list(m.unread))) }
        let undoable = m.from != m.to || !m.notes.isEmpty, book = openBook?.name ?? root.lastPathComponent
        showToast(text.joined(separator: " "), tone: m.missed.isEmpty && m.unread.isEmpty ? .success : .warning, action: !undoable ? nil : ShellToast.Action(title: L("shell.undo")) { [weak self] in
            guard let self else { return }
            do {
                let left = try localMover(root).undo(m, open: openLocalRoot, named: book)
                localFilesMoved(root: root, from: m.to, to: m.from, folder: folder)
                showToast(left.isEmpty ? L("shell.undone") : L("links.move.not_restored", LocalBookMove.list(left)), tone: left.isEmpty ? .info : .warning)
            } catch { showToast(describe(error), tone: .warning) }
        })
    }

    /// The open local book's folder.
    var openLocalRoot: URL? { if case let .local(root) = explorer.source { root } else { nil } }

    /// The explorer, the panes and the folder's styles follow the files, in
    /// every window on the book. A note on screen stays on screen.
    private func localFilesMoved(root: URL, from: String, to: String, folder: Bool) {
        let book = openBook?.id
        for w in AppWindows.shared.all where from != to {
            let here = w.explorer.source == .local(root: root)
            guard here || book != nil else { continue }
            let before = w.noteLayout
            w.noteLayout.noteMoved(from: from, to: to, book: here ? nil : book)
            if w.noteLayout != before { w.persistLayout() }
        }
        for w in AppWindows.shared.all where w.explorer.source == .local(root: root) {
            if from != to, let open = w.selectedEntry?.relativePath, open == from || open.hasPrefix(from + "/") {
                w.followOpenNote(from: open, to: to + open.dropFirst(from.count), root: root)
            }
            w.explorer.rescanLocal(reveal: w === self ? to : nil)
            w.pruneDeletedPanes()
        }
        // The folder's styles follow it (SPEC-CORES-TIPOS §7.4).
        if folder { followFolderMove(root: root, from: from, to: to) }
    }

    /// The primary pane goes on with its note, at the path it has now.
    private func followOpenNote(from: String, to: String, root: URL) {
        guard let url = try? LumiOpenURL.localNoteURL(to, in: root) else { return closePrimaryNoteForRemoval() }
        bookMemory.forget(from, inBook: openBook?.id ?? "")
        bindPrimaryLocal(path: to, url: url)
        selectedNoteID = to
        selectedEntry = NoteEntry(url: url, relativePath: to, updatedAt: Date())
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
