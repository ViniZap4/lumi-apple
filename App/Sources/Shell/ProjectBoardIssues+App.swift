import SwiftUI
import LumiKit
import LumiUI

// Projects v2b on the Mac (parity with the web, owner 2026-12-03):
//   - project board cards show the ISSUE NOTE's fields as chips (inline
//     tokens on legacy cards win), refreshed when the issues change;
//   - the issue panel on a project card (click / `md`): issue.set per
//     field (Desfazer), the issue's body; ⏎ / O open the note here, o
//     beside;
//   - "Converter cartões em issues": one batch of card.promote (one
//     changeset, Desfazer);
//   - undo for every project write: the executor's changeset on server
//     books, a local changeset (before / after texts, created files) on
//     local books.

/// A local book's project write, kept for L("projects.toast.undo") / `u`.
struct LocalProjectChangeset {
    /// The book written (nil: the open book; else a cross-book pane's).
    var book: String? = nil
    var creates: [LocalOpPlan.Create]
    var rewrites: [(path: String, before: String, after: String)]
}

extension AppState {
    // MARK: Undo

    /// Keep a local write for undo; its token.
    func recordLocalChangeset(_ plan: LocalOpPlan, book: ProjectBook? = nil) -> String? {
        guard !plan.creates.isEmpty || !plan.rewrites.isEmpty else { return nil }
        let id = "local:" + ULID.make()
        localChangesets[id] = LocalProjectChangeset(book: book?.id, creates: plan.creates,
                                                    rewrites: plan.rewrites.map { ($0.path, $0.before, $0.after) })
        // A long session keeps the last 100 writes.
        if localChangesets.count > 100, let oldest = localChangesets.keys.sorted().first { localChangesets[oldest] = nil }
        return id
    }

    /// Revert a project write: a server changeset (`POST
    /// /api/changesets/:id/revert`) or a local changeset (texts back,
    /// created notes removed when untouched).
    func revertProjectWrite(_ token: String, source: ExplorerModel.Source) async throws {
        try await revertProjectWrite(token, book: ProjectBook(id: nil, source: source, store: remoteVaultsStore))
    }

    /// The same in `book` (a cross-book pane's project: its own folder or
    /// account).
    func revertProjectWrite(_ token: String, book: ProjectBook) async throws {
        if token.hasPrefix("local:") {
            guard case let .local(root) = book.source, let cs = localChangesets[token], cs.book == book.id else {
                throw ProjectError(L("projects.msg.nothing_to_undo"))
            }
            localChangesets[token] = nil
            for rw in cs.rewrites.reversed() {
                guard let cur = liveNoteText(rw.path, in: book), NoteHeader.same(cur, rw.after) else {
                    throw ProjectError(L("projects.error.changed_no_undo", rw.path), code: "conflict")
                }
            }
            for rw in cs.rewrites.reversed() {
                let edits = TextDiff.edit(from: rw.after, to: rw.before).map { [$0] } ?? []
                _ = applyNoteEdits(rw.path, edits, before: rw.after, in: book)
            }
            var removed = false
            for c in cs.creates {
                guard let url = try? LumiOpenURL.localNoteURL(c.path, in: root),
                      let cur = liveNoteText(c.path, in: book), NoteHeader.same(cur, c.text) else { continue }
                try? FileManager.default.removeItem(at: url)
                removed = true
            }
            if removed { localNotesAdded(in: book) }
            return
        }
        guard case let .remote(vaultID) = book.source else { throw ProjectError(L("projects.msg.nothing_to_undo")) }
        let opsExecutor = executor(for: book)
        do {
            let r = try await opsExecutor.revert(changesetID: token)
            if let e = r.firstError, !r.isPartial { throw ProjectError(e) }
        } catch let e as ProjectError {
            throw e
        } catch {
            throw ProjectError(Self.opsTransportMessage(error), code: "transport")
        }
        await refreshListing(of: book, vaultID: vaultID)
    }

    /// A success toast with L("projects.toast.undo") when the write left a token.
    /// `book`: the book written (a cross-book pane's; nil = the open book).
    func offerProjectUndo(_ text: String, token: String?, book: ProjectBook? = nil, after: @escaping @MainActor () -> Void = {}) {
        guard let token else {
            showToast(text, tone: .success)
            return
        }
        let book = book ?? openProjectBook
        showToast(text, tone: .success, action: ShellToast.Action(title: L("projects.toast.undo")) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.revertProjectWrite(token, book: book)
                    self.showToast(L("projects.toast.undone"), tone: .info)
                } catch {
                    self.showToast(ProjectError.message(error, fallback: L("projects.error.undo")), tone: .warning)
                }
                self.projectIssuesChanged()
                for m in self.projectPanes.values { await m.changed() }
                after()
            }
        })
    }

    // MARK: A batch on a local book

    /// Plan every call over the book's texts in order (each sees the
    /// previous one's result), then write once: one local changeset.
    func runLocalProjectBatch(_ calls: [ProjectVerbCall], root: URL, book target: ProjectBook? = nil) async throws -> (results: [JV?], token: String?) {
        let target = target ?? openProjectBook
        let liveTexts = self.liveTexts(in: target)
        let settings = self.settings(of: target), book = self.name(of: target), linkStyle = preferences.linkFormat
        let planned = await Task.detached(priority: .userInitiated) { () -> Result<(LocalOpPlan, [JV?]), ProjectError> in
            var scan = LinkOps.scanLocalBook(root: root)
            for (p, t) in liveTexts { scan.texts[p] = t }
            var texts = scan.texts
            let original = texts
            var paths = Set(scan.paths)
            var created: [String: String] = [:]
            var results: [JV?] = []
            do {
                for c in calls {
                    if let note = c.note {
                        guard let text = texts[note] else { throw ProjectError(L("projects.error.note_not_found", note), code: "not_found") }
                        let ctx = TemplateContext.make(settings: settings, book: book, kind: Ops.kindOfPath(GS(note), GS(text)).str,
                                                       frontmatter: "inline", meta: Ops.readFrontmatter(GS(text)), path: note, linkStyle: linkStyle)
                        let out = try Ops.run(c.op, GS(text), c.args, ctx)
                        var after = try OpsEdits.applyWire(text, out.edits)
                        if let m = out.meta, !m.isEmpty {
                            let mc = OpCtx(kind: "markdown", frontmatter: "inline", meta: Ops.readFrontmatter(GS(after)), today: ctx.today, seed: ctx.seed)
                            after = try OpsEdits.applyWire(after, try Ops.run("note.meta.set", GS(after), m.jv, mc).edits)
                        }
                        texts[note] = after
                        if created[note] != nil { created[note] = after }
                        results.append(out.result)
                    } else {
                        let ctx = TemplateContext.make(settings: settings, book: book, frontmatter: "inline", linkStyle: linkStyle)
                        let plan = try LocalTemplateOps.plan(c.op, args: c.args, texts: texts, paths: Array(paths), ctx: ctx)
                        for cr in plan.creates {
                            if texts[cr.path] != nil { throw ProjectError(L("projects.error.exists", cr.path), code: "conflict") }
                            texts[cr.path] = cr.text
                            created[cr.path] = cr.text
                            paths.insert(cr.path)
                        }
                        for rw in plan.rewrites {
                            texts[rw.path] = rw.after
                            if created[rw.path] != nil { created[rw.path] = rw.after }
                        }
                        results.append(plan.result)
                    }
                }
            } catch let e as OpError {
                return .failure(ProjectError(e))
            } catch let e as ProjectError {
                return .failure(e)
            } catch {
                return .failure(ProjectError(L("projects.error.plan_op")))
            }
            var plan = LocalOpPlan()
            for p in created.keys.sorted() { plan.creates.append(.init(path: p, text: created[p]!)) }
            for (p, before) in original where created[p] == nil {
                guard let after = texts[p], after != before else { continue }
                plan.rewrites.append(.init(path: p, before: before, after: after,
                                           edits: TextDiff.edit(from: before, to: after).map { [$0] } ?? [], inverse: []))
            }
            return .success((plan, results))
        }.value
        let plan: LocalOpPlan, results: [JV?]
        switch planned {
        case let .failure(e): throw e
        case let .success(v): (plan, results) = v
        }
        for rw in plan.rewrites where liveNoteText(rw.path, in: target).map({ NoteHeader.same($0, rw.before) }) != true {
            throw ProjectError(L("projects.error.changed_retry", rw.path), code: "conflict")
        }
        var written: [URL] = []
        for c in plan.creates {
            do {
                let url = try LumiOpenURL.localNoteURL(c.path, in: root)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(c.text.utf8).write(to: url, options: .withoutOverwriting)
                written.append(url)
            } catch {
                for u in written { try? FileManager.default.removeItem(at: u) }
                throw ProjectError(L("projects.error.create_path", c.path))
            }
        }
        for rw in plan.rewrites where !applyNoteEdits(rw.path, rw.edits, before: rw.before, in: target) {
            throw ProjectError(L("projects.error.changed_retry", rw.path), code: "conflict")
        }
        if !plan.creates.isEmpty { localNotesAdded(in: target) }
        // Projects v2: raise `issues.seq` so a deleted newest key never comes back.
        if !plan.creates.isEmpty, settings.projects2.isModel2 {
            let seq = results.compactMap { r -> Int? in
                guard let k = r?["key"], k.isStr else { return nil }
                return Int(k.s.str.split(separator: "-").last ?? "")
            }.max()
            if let seq {
                do { try await Task.detached { try P2Local.bumpSeq(root: root, to: seq) }.value } catch { showToast(L("projects.error.seq_not_saved"), tone: .warning) }
            }
        }
        return (results, recordLocalChangeset(plan, book: target))
    }

    // MARK: The issues behind a project's boards

    /// The project's issues by path (the chips of its boards).
    func projectIssues(_ project: String) -> [String: PMIssue] { projectIssueIndex[project] ?? [:] }

    /// Re-read a project's issues (`issue.list`, one request); boards
    /// redraw their chips when something changed. `key`: the project's
    /// path, or a `CrossBookKey` for a cross-book pane's board (its own
    /// book's executor or folder).
    func loadProjectIssues(_ key: String, soon: Bool = false) {
        projectIssueLoads[key]?.cancel()
        let parsed = CrossBookKey.parse(key)
        let project = parsed?.path ?? key
        guard let book = projectBook(id: parsed?.book) else { return }
        let backend = AppProjectBackend(app: self, book: book)
        projectIssueLoads[key] = Task { @MainActor [weak self] in
            if soon { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            let r = try? await backend.runMulti("issue.list", args: .obj(["project": .str(GS(ProjectPaths.dir(of: project)))]))
            guard let self, !Task.isCancelled, let r else { return }
            let dict = Dictionary(PMIssue.list(from: r).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            if self.projectIssueIndex[key] != dict {
                self.projectIssueIndex[key] = dict
                self.projectIssueRevision += 1
            }
        }
    }

    /// After a write: re-read the issues of the projects on screen (or of
    /// the project holding `path`).
    func projectIssuesChanged(_ path: String? = nil) {
        if let path, let p = projectFolderPath(for: path) {
            loadProjectIssues(p, soon: true)
            return
        }
        for p in projectIssueIndex.keys { loadProjectIssues(p, soon: true) }
    }

    /// What changes when a server note of the project changes (its
    /// listing's `updated_at`): the boards re-read their issues.
    func projectChangeSignal(_ key: String) -> String {
        let parsed = CrossBookKey.parse(key)
        guard let book = projectBook(id: parsed?.book), case .remote = book.source else { return "" }
        let dir = ProjectPaths.dir(of: parsed?.path ?? key)
        let prefix = dir.isEmpty ? "" : dir + "/"
        let latest = book.store.notes.lazy.filter { $0.path.hasPrefix(prefix) }.compactMap(\.updatedAt).max()
        return latest.map { String($0.timeIntervalSince1970) } ?? ""
    }

    /// "Converter cartões em issues": one card.promote per card in ONE
    /// request (one changeset, Desfazer).
    func promoteBoardCards(_ calls: [JV], board: String, leaf: PaneLeafID? = nil) {
        guard let book = projectBook(for: leaf) else { return }
        let backend = AppProjectBackend(app: self, book: book)
        let n = calls.count
        Task { @MainActor [weak self] in
            do {
                _ = try await backend.batch(calls.map { ProjectVerbCall(op: "card.promote", args: $0) })
                guard let self else { return }
                self.offerProjectUndo(L("projects.toast.cards_promoted", n), token: backend.undoToken(), book: book)
                if book.isForeign {
                    if let p = self.projectOfBoard(board, leaf: leaf) { self.loadProjectIssues(self.projectIssueKey(p, leaf: leaf), soon: true) }
                } else {
                    self.projectIssuesChanged(board)
                }
                for m in self.projectPanes.values { await m.changed() }
            } catch {
                self?.showToast(ProjectError.message(error, fallback: L("projects.error.promote_cards")), tone: .warning)
            }
        }
    }
}

// MARK: - The issue panel of a project card

/// The card detail of a PROJECT board (projects v2 §2): the card is an
/// issue note, so the panel edits the issue — its properties through
/// `issue.set` (one op per field, Desfazer) — and shows its body. Keys
/// (routed by the board model): j/k field, e / ↩ edit, ↩ commits, Esc
/// cancels / closes, o beside, O / ⇧↩ open the note here (its header
/// morphs in).
struct IssueCardPanel: View {
    let model: KanbanBoardModel
    let vm: KanbanBoardModel.CardVM
    let leaf: PaneLeafID

    @Environment(AppState.self) private var appState
    @State private var fields: [IssueField] = []
    @State private var title = ""
    @State private var body_: MarkdownDocument?
    /// The issue note's body text (wikilink detection for its links).
    @State private var bodyText = ""
    @State private var cursor = 0
    @State private var editTick = 0

    private var path: String { vm.issue?.path ?? "" }
    private var key: String? { vm.issue.flatMap(ProjectBoardIssues.key) }

    var body: some View {
        IssuePanelView(issueKey: key,
                       lane: model.lanes.indices.contains(vm.card.lane) ? model.lanes[vm.card.lane].lane.title : "",
                       title: title.isEmpty ? (vm.issue?.title ?? vm.meta.title) : title, path: path, fields: fields, body: body_,
                       cursor: cursor, editTick: editTick, readOnly: !appState.can("note.edit", inBook: appState.paneBookID(leaf)),
                       onCommit: { field, raw in
                           Task { @MainActor in
                               if await appState.setIssueField(path, field: field, raw: raw, in: appState.projectBook(for: leaf)) {
                                   load()
                                   // A cross-book board's chips follow (the open book's do already).
                                   if appState.isCrossBook(leaf), let p = appState.projectOfBoard(model.project?.boardPath ?? "", leaf: leaf) {
                                       appState.loadProjectIssues(appState.projectIssueKey(p, leaf: leaf), soon: true)
                                   }
                               }
                           }
                       },
                       onOpen: { if model.project?.openIssue(vm.card.text) == true { model.closeIssuePanel() } },
                       onSplit: { _ = model.project?.openIssueSplit?(vm.card.text) },
                       onClose: { model.closeIssuePanel() })
        // the issue's links resolve from the issue note, not the board (§11)
        .markdownLinks(from: path, text: bodyText)
        .onAppear(perform: registerKeys)
        .onChange(of: vm.id) { _, _ in registerKeys() }
        .task(id: "\(path)#\(appState.projectIssueRevision)") {
            if let book = appState.projectBook(for: leaf), case .remote = book.source, let id = appState.noteID(path, in: book) {
                await book.store.refreshFrontmatter(noteID: id)
            }
            load()
            if let b = await appState.structuredNoteBody(path, leaf: leaf) {
                // The title line is the panel's own title.
                bodyText = b
                let text = b.replacingOccurrences(of: #"^\s*#\s[^\n]*\n+"#, with: "", options: .regularExpression)
                body_ = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : MarkdownParser.parse(text)
            }
        }
    }

    private func load() {
        guard let fm = appState.issueFrontmatter(path, in: appState.projectBook(for: leaf)) else { return }
        appState.withMotion(.fast) { fields = IssueField.from(fm) }
        title = fm.pmString("title") ?? vm.issue?.title ?? ""
    }

    private func registerKeys() {
        let n = IssueField.order.count
        model.issuePanelKeys = { k in
            guard !k.ctrl, !k.meta else { return false }
            switch k.key {
            case "j", "ArrowDown": cursor = min(n - 1, cursor + 1)
            case "k", "ArrowUp": cursor = max(0, cursor - 1)
            case "Tab": cursor = k.shift ? (cursor - 1 + n) % n : (cursor + 1) % n
            case "g": cursor = 0
            case "G": cursor = n - 1
            case "e", "Enter": editTick += 1
            default: return false
            }
            return true
        }
    }
}
