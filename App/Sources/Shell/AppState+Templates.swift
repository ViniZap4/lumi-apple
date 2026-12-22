import Foundation
import LumiKit
import LumiUI

// Templates, folder rules and task → note (docs/SPEC-TEMPLATES.md §6.2):
//   "Nova nota a partir de modelo…" (`Space n t`) — the picker + a name,
//      then note.create {path, template} (the folder's rule still names
//      the file);
//   "Inserir modelo…" (`Space i t`) — template.insert at the caret,
//      planned on the editor's text, one `lumi:op` transaction (one undo),
//      the result's cursor placed;
//   "Transformar tarefa em nota" (`Space t n`) — task.promote for the
//      caret's task; agenda / Início / calendar "Transformar em nota"
//      (task.promote / card.promote); the card detail's "Promover a nota…"
//      (card.promote {template});
//   `Space t t` — task.toggle at the caret (live, one undo);
//   explorer `a`, `Space n n`, `Space n k` in a folder with a rule —
//      note.create, so the rule names, fills and shapes the note.
// Local books plan the multi-note ops here over the book's files (inline
// frontmatter) and write new files create-only; a rewritten note goes
// through its live path (an open editor: one lumi:op transaction). Server
// books send the ops to the executor.

/// An outcome whose failure is a pt-BR message for people.
enum TemplateResult<Value> {
    case success(Value)
    case failure(String)
}

extension TemplateResult: Sendable where Value: Sendable {}

/// Book settings sheet tabs.
enum BookSettingsTab: String, CaseIterable, Identifiable {
    case general, folders, people
    var id: String { rawValue }
    var label: String {
        switch self {
        case .general: return L("settings.book.tab.general")
        case .folders: return L("settings.book.tab.folders")
        case .people: return L("settings.book.tab.people")
        }
    }
}

/// The open template picker.
struct TemplatePickerRequest: Identifiable {
    enum Mode {
        /// "Nova nota a partir de modelo…" in `folder`.
        case new(folder: String)
        /// "Inserir modelo…" at the focused editor's caret.
        case insert
        /// A template for a promotion: nil = the folder's rule.
        case choose(title: String, subject: String, resolve: @MainActor (TemplateEntry?) -> Void)
    }

    let id = UUID()
    var mode: Mode

    var title: String {
        switch mode {
        case .new: return L("templates.mode.new")
        case .insert: return L("templates.mode.insert")
        case let .choose(title, _, _): return title
        }
    }

    var isNew: Bool { if case .new = mode { return true } else { return false } }
    var isInsert: Bool { if case .insert = mode { return true } else { return false } }
}

/// Example templates ("Criar modelos de exemplo"): Diário, Reunião,
/// Projeto, Issue (web parity).
struct ExampleTemplate {
    let name: String
    let tags: [String]
    let meta: [(String, String)]
    let text: String

    static let all: [ExampleTemplate] = [
        .init(name: "Diário", tags: ["diário"], meta: [],
              text: "# {{date:dddd, D [de] MMMM [de] YYYY}}\n\n## Tarefas\n\n- [ ] {{cursor}}\n\n## Notas\n"),
        .init(name: "Reunião", tags: ["reunião"], meta: [],
              text: "# {{title}}\n\n- Data: {{date:DD/MM/YYYY}} {{time}}\n- Participantes: {{cursor}}\n\n## Pauta\n\n## Decisões\n\n## Próximos passos\n\n- [ ] \n"),
        .init(name: "Projeto", tags: ["projeto"], meta: [("status", "ativo"), ("start", "{{date}}")],
              text: "# {{title}}\n\n## Objetivo\n\n{{cursor}}\n\n## Tarefas\n\n- [ ] \n\n## Referências\n"),
        .init(name: "Issue", tags: ["issue"], meta: [("status", "aberta")],
              text: "# {{title}}\n\nOrigem: {{source}}\n\n## Contexto\n\n{{task}}{{cursor}}\n\n## Passos\n\n- [ ] \n\n## Resultado\n"),
    ]

    var metaJV: JV {
        let o = JV.emptyObj()
        for (k, v) in meta { o.set(GS(k), .str(v)) }
        o.set("tags", .strs(tags.map { GS($0) }))
        return o
    }

    /// The whole file of a local book.
    var file: String {
        var y = "---\n"
        for (k, v) in meta.sorted(by: { $0.0 < $1.0 }) { y += "\(k): \"\(v)\"\n" }
        y += "tags:\n" + tags.map { "  - \($0)\n" }.joined() + "---\n\n"
        return y + text
    }
}

extension AppState {
    // MARK: Entry points

    /// The focused pane's markdown editor (Edit mode), if any.
    var focusedTemplateEditor: (path: String, editor: VimController)? {
        let leaf = focusedLeaf
        guard let path = panePath(leaf), let editor = paneEditor(leaf), editor.isEditable else { return nil }
        let p = remoteNotePath(path)
        guard p.lowercased().hasSuffix(".md") else { return nil }
        return (path, editor)
    }

    /// The book path of a pane path (server panes may hold the note id).
    func remoteNotePath(_ path: String) -> String {
        guard case .remote = explorer.source,
              let row = remoteVaultsStore.notes.first(where: { $0.id == path || $0.path == path }) else { return path }
        return row.path.isEmpty ? path : row.path
    }

    /// The server note id of a pane path, if known.
    func remoteNoteID(_ path: String) -> String? {
        remoteVaultsStore.notes.first(where: { $0.id == path || $0.path == path })?.id
    }

    private var templateBookReady: Bool {
        guard openBook != nil else {
            showToast(L("templates.open_book_first_toast"), tone: .warning)
            return false
        }
        if case .remote = explorer.source, !requireOnline(L("templates.online.use")) { return false }
        return true
    }

    /// `Space n t` / palette "Nova nota a partir de modelo…": the open
    /// note's folder, else the explorer's.
    func beginNewFromTemplate(folder: String? = nil) {
        guard templateBookReady else { return }
        guard can("note.create") else {
            showToast(L("templates.no_create"), tone: .warning)
            return
        }
        refreshBookSettings()
        let folder = folder ?? (isNoteOpen ? NoteTree.dirOf(remoteNotePath(panePath(focusedLeaf) ?? "")) : explorer.nav.dir)
        openTemplatePicker(.init(mode: .new(folder: folder)))
    }

    /// `Space i t` / palette "Inserir modelo…" (the editor only).
    func beginInsertTemplate() {
        guard templateBookReady else { return }
        guard focusedTemplateEditor != nil else {
            showToast(L("templates.open_editor"), tone: .warning)
            return
        }
        openTemplatePicker(.init(mode: .insert))
    }

    func openTemplatePicker(_ request: TemplatePickerRequest) {
        if showPalette { showPalette = false }
        withMotion(.standard) { templatePicker = request }
    }

    /// Esc / a click outside; the editor that asked gets the keyboard back.
    func closeTemplatePicker() {
        guard templatePicker != nil else { return }
        withMotion(.fast) { templatePicker = nil }
        if let e = paneEditor(focusedLeaf) {
            DispatchQueue.main.async { e.focusTextView() }
        }
    }

    // MARK: The picker's data

    /// `template.list`: the planner over a local book's files, the
    /// executor for a server book.
    func loadTemplateList() async -> TemplateResult<TemplateList> {
        let settings = bookSettings
        let book = openBook?.name ?? ""
        switch explorer.source {
        case let .local(root):
            flushLocalDocs()
            let r = await Task.detached(priority: .userInitiated) { () -> TemplateResult<TemplateList> in
                let scan = LinkOps.scanLocalBook(root: root)
                let ctx = TemplateContext.make(settings: settings, book: book, frontmatter: "inline")
                do {
                    return .success(try LocalTemplateOps.list(texts: scan.texts, paths: scan.paths, ctx: ctx))
                } catch let e as OpError {
                    return .failure(Self.templateOpMessage(e))
                } catch {
                    return .failure(L("templates.list_failed"))
                }
            }.value
            return r
        case let .remote(vaultID):
            do {
                let r = try await opsExecutor.run(vaultID: vaultID, ops: [OpCall(op: "template.list")])
                if let e = r.firstError { return .failure(Self.templateOpMessage(e)) }
                return .success(TemplateList.from(result: r.results.first?.result))
            } catch {
                return .failure(Self.opsTransportMessage(error))
            }
        case .none:
            return .failure(L("templates.open_book_first"))
        }
    }

    nonisolated static func templateOpMessage(_ e: OpError) -> String {
        if e.code == "unknown_op" { return L("templates.unknown_op") }
        return e.localizedMessage
    }

    /// The picker's choice. Nil = done (the picker closes); a message
    /// stays in the picker.
    func pickTemplate(_ request: TemplatePickerRequest, _ entry: TemplateEntry?, name: String, folder: String) async -> String? {
        switch request.mode {
        case let .choose(_, _, resolve):
            templatePicker = nil
            resolve(entry)
            return nil
        case .insert:
            guard let entry else { return L("templates.pick_one") }
            if let err = await insertTemplate(entry) { return err }
            closeTemplatePicker()
            return nil
        case .new:
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty else { return L("templates.type_name") }
            let f = folder.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let args = JV.obj(["path": .str(f.isEmpty ? n : f + "/" + n)])
            if let entry { args.set("template", .str(entry.path)) }
            switch await performTemplateOp("note.create", args: args) {
            case let .failure(msg):
                return msg
            case let .success(c):
                withMotion(.fast) { templatePicker = nil }
                guard let c else { return nil }
                openCreated(c)
                showToast(L("templates.toast.created", c.path) + c.appliedSuffix, tone: .success)
                return nil
            }
        }
    }

    /// "Criar modelos de exemplo" in an empty templates folder.
    func createExampleTemplates(folder: String, existing: Set<String>) async -> String? {
        var n = 0
        for t in ExampleTemplate.all {
            let path = folder + "/" + t.name + ".md"
            if existing.contains(path) { continue }
            switch explorer.source {
            case let .local(root):
                do {
                    let url = try LumiOpenURL.localNoteURL(path, in: root)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(t.file.utf8).write(to: url, options: .withoutOverwriting)
                } catch {
                    continue
                }
            case let .remote(vaultID):
                let args = JV.obj(["path": .str(path), "text": .str(t.text), "meta": t.metaJV, "rules": .bool(false)])
                do {
                    let r = try await opsExecutor.run(vaultID: vaultID, ops: [OpCall(op: "note.create", args: args)])
                    if let e = r.firstError { return Self.templateOpMessage(e) }
                } catch {
                    return Self.opsTransportMessage(error)
                }
            case .none:
                return L("templates.open_book_first")
            }
            n += 1
        }
        switch explorer.source {
        case .local: explorer.rescanLocal()
        case let .remote(vaultID): await refreshRemoteListing(vaultID)
        case .none: break
        }
        return n == 0 ? L("templates.examples_exist") : nil
    }

    // MARK: Insert (live, one transaction)

    /// `template.insert` at the focused editor's caret: the template read
    /// into ctx.template, planned on the editor's text and applied as ONE
    /// `lumi:op` transaction; frontmatter keys (the editor holds only the
    /// body) go through `note.meta.set`; the caret lands on the result's cursor.
    func insertTemplate(_ entry: TemplateEntry) async -> String? {
        guard let first = focusedTemplateEditor else { return L("templates.open_editor") }
        guard entry.kind == "markdown" else { return L("templates.markdown_only") }
        let inline = explorer.isLocal
        var tplText = ""
        var tplMeta: JV?
        switch explorer.source {
        case let .local(root):
            if let t = liveNoteText(entry.path) {
                tplText = t
            } else if let url = try? LumiOpenURL.localNoteURL(entry.path, in: root),
                      let t = try? String(contentsOf: url, encoding: .utf8) {
                tplText = t
            } else {
                return L("templates.not_found", entry.path)
            }
        case .remote:
            guard let id = remoteNoteID(entry.path) else { return L("templates.not_found", entry.path) }
            do {
                tplText = try await remoteVaultsStore.noteBody(noteID: id)
            } catch {
                return Self.opsTransportMessage(error)
            }
            tplMeta = remoteVaultsStore.frontmatters[id]?.jv
        case .none:
            return L("templates.open_book_first")
        }
        // The editor may have changed while the template loaded.
        guard let target = focusedTemplateEditor, target.editor === first.editor else {
            return L("templates.editor_changed")
        }
        let editor = target.editor
        let text = editor.buffer.text
        let caret = editor.cursorUTF16Offset
        let path = remoteNotePath(target.path)
        let noteID = inline ? nil : remoteNoteID(target.path)
        let meta: JV? = inline ? liveNoteText(target.path).flatMap { Ops.readFrontmatter(GS($0)) } : noteID.flatMap { remoteVaultsStore.frontmatters[$0]?.jv }
        let ctx = TemplateContext.make(settings: bookSettings, book: openBook?.name ?? "", kind: "markdown",
                                       frontmatter: "external", meta: meta, path: path)
        ctx.template = LocalTemplateOps.readTemplate(entry, text: tplText, meta: tplMeta)
        let args = JV.obj(["template": .str(entry.path), "at": .obj(["cursor": .int(caret)])])
        let out: OpOutput
        do {
            out = try Ops.run("template.insert", GS(text), args, ctx)
        } catch let e as OpError {
            return Self.templateOpMessage(e)
        } catch {
            return L("templates.insert_failed")
        }
        editor.applyOpEdits(out.edits.reversed().map(\.textEdit))
        if let m = out.meta, !m.isEmpty {
            if inline { writeLocalNoteMeta(target.path, m, in: openProjectBook) } else if let noteID { writeServerNoteMeta(noteID: noteID, m) }
        }
        if let c = out.result?["cursor"], c.isNum { editor.revealUTF16Offset(Int(c.n)) }
        showToast(L("templates.toast.inserted", entry.name), tone: .success)
        return nil
    }

    // MARK: Task under the caret

    /// `Space t t`: toggle the caret's task (task.toggle, one undo).
    func toggleTaskAtCaret() {
        let leaf = focusedLeaf
        guard let editor = paneEditor(leaf), editor.isEditable else {
            showToast(L("templates.open_editor_task"), tone: .warning)
            return
        }
        let text = editor.buffer.text
        guard let addr = TaskAtCaret.address(in: text, caret: editor.cursorUTF16Offset) else {
            showToast(L("templates.no_task_line"), tone: .info)
            return
        }
        // Stamps follow the text's own YAML (local files); server bodies
        // carry none (as the reader's toggle).
        let ctx = OpsLive.context(kind: "markdown", frontmatter: "inline", meta: Ops.readFrontmatter(GS(text)))
        do {
            let r = try OpsLive.plan([OpRequest("task.toggle", .obj(["task": addr]))], text: text, ctx: ctx)
            if r.changed { editor.applyOpEdits(r.sequential) }
        } catch let e as OpError {
            showToast(e.localizedMessage, tone: .warning)
        } catch {}
    }

    /// `Space t n` / palette "Transformar tarefa em nota".
    func promoteTaskAtCaret() {
        guard templateBookReady else { return }
        guard let target = focusedTemplateEditor else {
            showToast(L("templates.open_editor_cursor"), tone: .warning)
            return
        }
        let text = target.editor.buffer.text
        let path = remoteNotePath(target.path)
        if Self.opKind(path, text: liveNoteText(target.path) ?? text) == "board" {
            showToast(L("templates.board_promote"), tone: .info)
            return
        }
        // The plan reads the whole note: a local one's header comes first.
        let whole = liveNoteText(target.path) ?? text
        guard let addr = TaskAtCaret.address(in: whole, caret: target.editor.cursorUTF16Offset + whole.utf16.count - text.utf16.count) else {
            showToast(L("templates.cursor_on_task"), tone: .info)
            return
        }
        guard can("note.create") else {
            showToast(L("templates.no_create"), tone: .warning)
            return
        }
        let args = JV.obj(["note": .str(path), "task": addr])
        Task { @MainActor [weak self] in await self?.promote("task.promote", args: args, book: nil) }
    }

    // MARK: Agenda / Início / calendar, kanban cards

    /// "Transformar em nota" on an agenda, Início or calendar item: a
    /// task through task.promote, a card through card.promote (folder
    /// rules pick the folder and template).
    func promoteAgendaEntry(_ e: AgendaEntry) {
        guard let addr = e.item.addr, e.item.kind == "task" || e.item.kind == "card" else {
            showToast(L("templates.only_tasks_cards"), tone: .info)
            return
        }
        guard let book = books.book(e.bookID) else { return }
        let args: JV = e.item.kind == "task"
            ? .obj(["note": .str(e.item.note), "task": addr])
            : .obj(["board": .str(e.item.note), "card": addr])
        let op = e.item.kind == "task" ? "task.promote" : "card.promote"
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.promote(op, args: args, book: book)
            if self.dates.isOpen { self.reloadAgenda(soon: true) }
            if self.inicioVisible {
                let cache = self.inicio.cache
                await cache.invalidate(book.id)
                self.loadInicioToday(soon: true)
            }
            self.reminders.replanSoon()
        }
    }

    /// The card detail's "Promover a nota…": pick a template ("Padrão da
    /// pasta" first), then card.promote on the board the card is in.
    /// The book path of the open board whose text is `boardText`.
    private func boardPath(text boardText: String) -> String? {
        let leaves = [focusedLeaf] + noteLayout.leaves
        for l in leaves {
            if let p = panePath(l), let t = liveNoteText(p), t == boardText || NoteHeader.split(t).body == boardText { return remoteNotePath(p) }
        }
        return panePath(focusedLeaf).map(remoteNotePath)
    }

    /// The card panel's "Nova nota de apoio" (SPEC-QUADRO-VIVO §11): a
    /// note beside the board through `note.create` (folder rules apply);
    /// the card then links it.
    func createLinkedNote(_ req: LinkedNoteRequest, done: @escaping @MainActor (String?) -> Void) {
        guard templateBookReady, let board = boardPath(text: req.boardText) else { done(nil); return }
        guard can("note.create") else {
            showToast(L("templates.no_create"), tone: .warning)
            done(nil)
            return
        }
        let name = req.title.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = NoteTree.dirOf(board)
        let rel = NoteTree.normalizePath((dir.isEmpty ? "" : dir + "/") + name + ".md")
        Task { @MainActor [weak self] in
            guard let self else { done(nil); return }
            switch await self.performTemplateOp("note.create", args: .obj(["path": .str(GS(rel))])) {
            case let .failure(msg):
                self.showToast(msg, tone: .warning)
                done(nil)
            case let .success(c):
                let path = c?.path ?? rel
                self.showToast(L("board.cardpanel.created", path), tone: .success)
                done(path)
            }
        }
    }

    func promoteCardFromBoard(_ req: CardPromoteRequest) {
        guard templateBookReady else { return }
        guard let board = boardPath(text: req.boardText) else { return }
        guard can("note.create") else {
            showToast(L("templates.no_create"), tone: .warning)
            return
        }
        openTemplatePicker(.init(mode: .choose(title: L("templates.promote_title"), subject: req.title) { [weak self] t in
            let args = JV.obj(["board": .str(board), "card": req.card])
            if let t { args.set("template", .str(t.path)) }
            Task { @MainActor [weak self] in await self?.promote("card.promote", args: args, book: nil) }
        }))
    }

    /// Run a promotion and toast "Virou nota: …" with "Abrir".
    private func promote(_ op: String, args: JV, book: Book?) async {
        switch await performTemplateOp(op, args: args, book: book) {
        case let .failure(msg):
            showToast(msg, tone: .warning)
        case let .success(c):
            guard let c else { return }
            showToast(L("templates.toast.promoted", c.path) + c.appliedSuffix, tone: .success,
                      action: ShellToast.Action(title: L("templates.open")) { [weak self] in self?.openPromoted(c, book: book) })
        }
    }

    private func openPromoted(_ c: TemplateCreated, book: Book?) {
        if let book, book.id != openBook?.id {
            Task { @MainActor [weak self] in
                await self?.selectBook(book, explore: false)
                if self?.openNote(atPath: c.path, edit: true) == false {
                    self?.showToast(L("templates.note_not_found", c.path), tone: .warning)
                }
            }
            return
        }
        hideInicioIfShown()
        openCreated(c)
    }

    private func hideInicioIfShown() {
        if inicio.shown { hideInicio() }
        if dates.isOpen { closeDates() }
    }

    // MARK: Folder rules on the explorer's creates

    /// Explorer `a` / `Space n n` / `Space n k` with a name in a folder
    /// whose rule names, fills or shapes notes: note.create (the rule
    /// applies, §6.1). False when no rule shapes that folder (the caller
    /// creates the note as before).
    func createByRule(rel: String, board: Bool) async -> Bool {
        let dir = NoteTree.dirOf(rel)
        guard TemplateRules.shapingRule(bookSettings, dir: dir) != nil else { return false }
        let args = JV.obj(["path": .str(rel)])
        if board {
            args.set("kind", .str("board"))
        } else if rel.lowercased().hasSuffix(".canvas") {
            args.set("kind", .str("canvas"))
        }
        switch await performTemplateOp("note.create", args: args) {
        case let .failure(msg):
            showToast(msg, tone: .warning)
        case let .success(c):
            guard let c else { return true }
            openCreated(c)
            showToast(L("templates.toast.created", c.path) + c.appliedSuffix, tone: .success)
        }
        return true
    }

    // MARK: Running the ops

    /// Run multi-note op `op` on `book` (nil = the open book): a local
    /// book plans here and writes (new files create-only, rewrites
    /// through the live path); a server book calls the executor. The
    /// error is a pt-BR message.
    func performTemplateOp(_ op: String, args: JV, book: Book? = nil) async -> TemplateResult<TemplateCreated?> {
        let linkStyle = preferences.linkFormat
        if book == nil || book?.id == openBook?.id {
            guard let open = openBook else { return .failure(L("templates.open_book_first")) }
            switch explorer.source {
            case let .local(root):
                return await localTemplateOp(op, args: args, root: root, bookName: open.name, live: true, settings: bookSettings)
            case let .remote(vaultID):
                guard requireOnline(L("templates.online.create_notes")) else { return .failure(L("templates.offline_retry")) }
                let r = await remoteTemplateOp(op, args: args, vaultID: vaultID, client: remoteVaultsStore.apiClient, linkStyle: linkStyle)
                if case .success = r { await refreshRemoteListing(vaultID) }
                return r
            case .none:
                return .failure(L("templates.open_book_first"))
            }
        }
        guard let book else { return .failure(L("templates.open_book_first")) }
        if let vault = book.vaultUUID, let key = book.accountKey, let client = accounts.client(for: key) {
            return await remoteTemplateOp(op, args: args, vaultID: vault, client: client, linkStyle: linkStyle)
        }
        if let root = inicioLocalRoot(book) {
            return await localTemplateOp(op, args: args, root: root, bookName: book.name, live: false,
                                         settings: BookDateSettings.load(root: root))
        }
        return .failure(L("templates.book_unavailable", book.name))
    }

    private func remoteTemplateOp(_ op: String, args: JV, vaultID: UUID, client: LumiAPIClient,
                                  linkStyle: LinkFormat) async -> TemplateResult<TemplateCreated?> {
        do {
            let r = try await OpsExecutorClient(client: client).run(vaultID: vaultID, ops: [OpCall(op: op, args: args)],
                                                                    idempotencyKey: ULID.make(), linkStyle: linkStyle)
            if let e = r.firstError { return .failure(Self.templateOpMessage(e)) }
            let res = r.results.first
            return .success(TemplateCreated.from(result: res?.result, steps: res?.steps))
        } catch {
            return .failure(Self.opsTransportMessage(error))
        }
    }

    private func localTemplateOp(_ op: String, args: JV, root: URL, bookName: String, live: Bool,
                                 settings: BookDateSettings) async -> TemplateResult<TemplateCreated?> {
        switch await runLocalMultiOp(op, args: args, root: root, bookName: bookName, live: live, settings: settings) {
        case let .failure(m): return .failure(m)
        case let .success(r): return .success(TemplateCreated.from(result: r))
        }
    }

    /// Plan multi-note op `op` over a local book and write it (new files
    /// create-only; rewrites through the live path when `live`). The
    /// op's result, or a pt-BR message.
    /// `book`: a cross-book pane's book (its live buffers, its folder);
    /// nil = the open book.
    func runLocalMultiOp(_ op: String, args: JV, root: URL, bookName: String, live: Bool,
                         settings: BookDateSettings, book: ProjectBook? = nil,
                         onApplied: ((LocalOpPlan) -> Void)? = nil) async -> TemplateResult<JV?> {
        let target = book ?? openProjectBook
        let liveTexts: [String: String] = live ? self.liveTexts(in: target) : [:]
        let linkStyle = preferences.linkFormat
        let texts = liveTexts
        let planned = await Task.detached(priority: .userInitiated) { () -> TemplateResult<LocalOpPlan> in
            var scan = LinkOps.scanLocalBook(root: root)
            for (p, t) in texts { scan.texts[p] = t }
            let ctx = TemplateContext.make(settings: settings, book: bookName, frontmatter: "inline", linkStyle: linkStyle)
            do {
                return .success(try LocalTemplateOps.plan(op, args: args, texts: scan.texts, paths: scan.paths, ctx: ctx))
            } catch let e as OpError {
                return .failure(Self.templateOpMessage(e))
            } catch {
                return .failure(L("templates.plan_failed"))
            }
        }.value
        let plan: LocalOpPlan
        switch planned {
        case let .failure(m): return .failure(m)
        case let .success(p): plan = p
        }
        // Every rewrite must still match its note before anything is written.
        func current(_ path: String) -> String? {
            if live { return liveNoteText(path, in: target) }
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return nil }
            return try? NoteFile.text(at: url)
        }
        for rw in plan.rewrites where current(rw.path).map({ NoteHeader.same($0, rw.before) }) != true {
            return .failure(L("templates.changed_retry_path", rw.path))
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
                return .failure(FileManager.default.fileExists(atPath: (try? LumiOpenURL.localNoteURL(c.path, in: root).path) ?? "")
                    ? L("templates.exists", c.path) : L("templates.create_failed", c.path))
            }
        }
        for rw in plan.rewrites {
            if live {
                if !applyNoteEdits(rw.path, rw.edits, before: rw.before, in: target) { return .failure(L("templates.changed_retry_path", rw.path)) }
            } else if let url = try? LumiOpenURL.localNoteURL(rw.path, in: root) {
                guard let now = current(rw.path), let new = NoteHeader.applying(rw.edits, before: rw.before, to: now),
                      NoteFile.replace(now, with: new, at: url) else { return .failure(L("templates.write_failed", rw.path)) }
            }
        }
        if live, !plan.creates.isEmpty { localNotesAdded(in: target, reveal: plan.creates.first?.path) }
        onApplied?(plan)
        return .success(plan.result)
    }

    /// A server book's listing after an executor create (the first page,
    /// newest first; the feed catches up the rest).
    func refreshRemoteListing(_ vaultID: UUID) async {
        await remoteVaultsStore.applyCatchUp(nil, vaultID: vaultID)
        explorer.updateRemote(notes: remoteVaultsStore.notes, loading: false)
    }

    // MARK: Opening what was created

    /// Open a created note (markdown in the editor) and put the caret on
    /// the result's cursor once the editor holds the text.
    func openCreated(_ c: TemplateCreated) {
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        let markdown = c.kind == nil || c.kind == "markdown"
        if case .remote = explorer.source { explorer.nav.reveal(noteID: c.noteID ?? c.path) }
        let ref = c.noteID ?? c.path
        guard openNote(atPath: ref, edit: markdown) || openNote(atPath: c.path, edit: markdown) else {
            showToast(L("templates.created_not_listed", c.path), tone: .info)
            return
        }
        if markdown, let cursor = c.cursor { placeCaret([ref, c.path], at: cursor) }
    }

    private func placeCaret(_ refs: [String], at offset: Int, attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            for r in refs {
                if let e = self.editingEditor(for: r), (e.buffer.text as NSString).length >= offset, !e.buffer.text.isEmpty {
                    e.revealUTF16Offset(offset)
                    return
                }
            }
            if attempt < 20 { self.placeCaret(refs, at: offset, attempt: attempt + 1) }
        }
    }

    // MARK: Book settings

    func openBookSettings(_ tab: BookSettingsTab) {
        guard openBook != nil else {
            showToast(L("templates.open_book_first_toast"), tone: .warning)
            return
        }
        bookSettingsTab = tab
        showBookSettings = true
    }
}
