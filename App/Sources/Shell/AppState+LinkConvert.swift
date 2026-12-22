import Foundation
import LumiKit
import LumiUI

// MARK: - Converting links (CONTRACT links §3, `links.convert`)
//
// One note: planned on the note's live text and applied through its live
// path (editor → one `lumi:op` transaction, a local document, a server
// session's fan-out); a server note without a session goes to the
// executor. The whole book: local books plan over the files on disk and
// apply note by note ("Desfazer" restores them); server books ask the
// executor for a dry run (the preview), then run it as one changeset
// ("Desfazer" reverts it).

/// The preview the converter and the explorer move show before writing.
struct LinksPrompt: Identifiable {
    let id = UUID()
    var title: String
    var summary: String
    var skipped: [LinkSkip] = []
    /// A checkbox (note.move: "Atualizar N links em M notas").
    var toggle: String?
    var toggleOn = true
    var confirm: String
    var run: @MainActor (_ toggleOn: Bool) -> Void
}

extension AppState {
    /// A local book: texts carry their frontmatter (planner `inline`).
    var linkBookInline: Bool {
        if case .local = explorer.source { return true }
        return false
    }

    var linkPaths: [String] { linkNotes.map(LinkRouting.notePath) }

    /// The planner input: `loaded` texts plus a title stand-in for every
    /// other note (link labels read titles).
    func linkTexts(loaded: [String: String]) -> [String: (text: String, meta: JV?)] {
        var out: [String: (text: String, meta: JV?)] = [:]
        let inline = linkBookInline
        for n in linkNotes {
            let p = LinkRouting.notePath(n)
            guard loaded[p] == nil else { continue }
            let t = LinkOps.titleOnly(n.title, inline: inline)
            if !t.text.isEmpty || t.meta != nil { out[p] = t }
        }
        for (p, t) in loaded { out[p] = (t, nil) }
        return out
    }

    /// The editor showing `path` in edit mode, if any.
    func editingEditor(for path: String) -> VimController? {
        let leaves = [focusedLeaf] + noteLayout.leaves
        for l in leaves where panePath(l) == path {
            if let e = paneEditor(l), e.isEditable { return e }
        }
        return nil
    }

    /// The current text of note `path` on a path edits can be applied
    /// to (editor, local document or file, server session); nil when a
    /// server note has no live session.
    func liveNoteText(_ path: String) -> String? {
        if let e = editingEditor(for: path) { return e.buffer.text }
        switch explorer.source {
        case let .local(root):
            if let doc = localDocs.peek(path) { return doc.currentText }
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root) else { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        case let .remote(vault):
            guard let row = remoteVaultsStore.notes.first(where: { $0.path == path || $0.id == path }),
                  let s = remoteVaultsStore.pooledSession(vaultID: vault, noteID: row.id), s.hasSynced, s.isEditable else { return nil }
            return s.text
        case .none:
            return nil
        }
    }

    /// Apply sequential `edits` (planned on `before`) to note `path`
    /// through its live path; false when the text moved on or nothing
    /// live holds the note.
    @discardableResult
    func applyNoteEdits(_ path: String, _ edits: [TextEdit], before: String) -> Bool {
        if edits.isEmpty { return true }
        if let e = editingEditor(for: path) {
            guard e.buffer.text == before else { return false }
            e.applyOpEdits(edits)
            return true
        }
        switch explorer.source {
        case let .local(root):
            if let doc = localDocs.peek(path) {
                guard doc.currentText == before else { return false }
                doc.currentText = TextEdit.apply(edits, to: before)
                doc.save()
                if !doc.isUnsettled { return true }
                // Not written: the buffer goes back to what it was.
                doc.currentText = before
                return false
            }
            guard let url = try? LumiOpenURL.localNoteURL(path, in: root),
                  let cur = try? String(contentsOf: url, encoding: .utf8), cur == before else { return false }
            do {
                try Data(TextEdit.apply(edits, to: before).utf8).write(to: url, options: .atomic)
                return true
            } catch {
                return false
            }
        case let .remote(vault):
            guard let row = remoteVaultsStore.notes.first(where: { $0.path == path || $0.id == path }),
                  let s = remoteVaultsStore.pooledSession(vaultID: vault, noteID: row.id), s.isEditable, s.text == before
            else { return false }
            fanout(for: s).applyExternal(edits, asOp: true)
            return true
        case .none:
            return false
        }
    }

    static func linkCount(_ n: Int) -> String { L("links.count.links", n) }
    static func noteCount(_ n: Int) -> String { L("links.count.notes", n) }

    private func convertTitle(_ to: LinkFormat) -> String {
        to == .markdown ? L("links.convert.to_markdown") : L("links.convert.to_wiki")
    }

    // MARK: One note

    /// Palette "Converter wikilinks em links markdown (nota)", `:links convert`.
    func convertLinksInFocusedNote(to format: LinkFormat = .markdown) {
        guard let path = panePath(focusedLeaf) else {
            showToast(L("links.convert.open_note_first"), tone: .warning)
            return
        }
        guard path.lowercased().hasSuffix(".md") else {
            showToast(L("links.convert.markdown_only"), tone: .warning)
            return
        }
        guard canWritePane(path) else {
            showToast(L("panes.read_only_role"), tone: .warning)
            return
        }
        guard let text = liveNoteText(path) else {
            if case let .remote(vault) = explorer.source {
                remoteLinksConvert(vaultID: vault, note: path, to: format)
            } else {
                showToast(L("links.convert.cant_read"), tone: .warning)
            }
            return
        }
        let plan: LinkPlan
        do {
            plan = try LinkOps.convert(to: format, note: path, texts: linkTexts(loaded: [path: text]), paths: linkPaths,
                                       inline: linkBookInline)
        } catch {
            showToast((error as? OpError)?.localizedMessage ?? L("links.convert.cant_plan"), tone: .warning)
            return
        }
        guard plan.converted > 0 else {
            showToast(plan.skipped.isEmpty ? L("links.convert.none_note")
                      : L("links.convert.none_skipped", Self.linkCount(plan.skipped.count)), tone: .info)
            return
        }
        linksPrompt = LinksPrompt(
            title: convertTitle(format),
            summary: L("links.convert.summary_note", Self.linkCount(plan.converted))
                + (plan.skipped.isEmpty ? "" : " " + L("links.convert.stay", plan.skipped.count)),
            skipped: plan.skipped, confirm: L("links.convert.confirm")
        ) { [weak self] _ in self?.applyNoteConvert(path: path, to: format) }
    }

    /// Re-plan on the text as it is now and apply (one undo step).
    private func applyNoteConvert(path: String, to format: LinkFormat) {
        guard let text = liveNoteText(path),
              let plan = try? LinkOps.convert(to: format, note: path, texts: linkTexts(loaded: [path: text]), paths: linkPaths,
                                              inline: linkBookInline),
              let n = plan.changed.first else {
            showToast(L("links.convert.nothing"), tone: .info)
            return
        }
        if applyNoteEdits(path, n.edits, before: text) {
            showToast(L("links.convert.converted", Self.linkCount(plan.converted)), tone: .success)
        } else if case let .remote(vault) = explorer.source {
            remoteLinksConvert(vaultID: vault, note: path, to: format)
        } else {
            showToast(L("links.convert.changed"), tone: .warning)
        }
    }

    // MARK: The whole book

    /// Palette "… (livro todo)", `:links convert book`.
    func convertLinksInBook(to format: LinkFormat = .markdown) {
        switch explorer.source {
        case let .local(root):
            flushLocalDocs()
            let plan: LinkPlan
            do { plan = try localBookConvertPlan(root: root, to: format) } catch {
                showToast((error as? OpError)?.localizedMessage ?? L("links.convert.cant_plan"), tone: .warning)
                return
            }
            guard plan.converted > 0 else {
                showToast(L("links.convert.none_book"), tone: .info)
                return
            }
            linksPrompt = LinksPrompt(
                title: convertTitle(format) + L("links.convert.whole_book"),
                summary: L("links.convert.summary_book", Self.linkCount(plan.converted), Self.noteCount(plan.changed.count))
                    + (plan.skipped.isEmpty ? "" : " " + L("links.convert.stay", plan.skipped.count)),
                skipped: plan.skipped, confirm: L("links.convert.confirm_all")
            ) { [weak self] _ in self?.applyLocalBookConvert(root: root, to: format) }
        case let .remote(vault):
            guard can(NoteCapability.edit) else {
                showToast(L("panes.read_only_role"), tone: .warning)
                return
            }
            remoteLinksConvert(vaultID: vault, note: nil, to: format)
        case .none:
            showToast(L("links.convert.open_book_first"), tone: .warning)
        }
    }

    /// Unsaved local edits reach the disk before a book-wide plan.
    func flushLocalDocs() {
        for p in linkPaths { if let d = localDocs.peek(p), d.isDirty { d.save() } }
    }

    private func localBookConvertPlan(root: URL, to format: LinkFormat) throws -> LinkPlan {
        let scan = LinkOps.scanLocalBook(root: root)
        var texts = scan.texts
        for p in texts.keys { if let live = liveNoteText(p) { texts[p] = live } }
        return try LinkOps.convert(to: format, note: nil, texts: texts.mapValues { ($0, nil) }, paths: scan.paths, inline: true)
    }

    private func applyLocalBookConvert(root: URL, to format: LinkFormat) {
        flushLocalDocs()
        guard let plan = try? localBookConvertPlan(root: root, to: format) else { return }
        var done: [LinkPlan.NoteEdits] = []
        var missed = 0
        for n in plan.changed {
            if applyNoteEdits(n.path, n.edits, before: n.before) { done.append(n) } else { missed += 1 }
        }
        let text = L("links.convert.converted_in", Self.linkCount(plan.converted), Self.noteCount(done.count))
            + (missed > 0 ? " " + L("links.convert.missed", missed) : "")
        let book = openBook?.name ?? root.lastPathComponent
        showToast(text, tone: .success, action: ShellToast.Action(title: L("shell.undo")) { [weak self] in
            self?.undoLocalLinkEdits(root: root, named: book, done)
        })
    }

    /// Undo a local book-wide rewrite: each note still holding what we
    /// wrote gets its inverse (minimal edits, like the forward ones).
    func undoLocalLinkEdits(root: URL, named name: String, _ notes: [LinkPlan.NoteEdits]) {
        do { try LocalBookMove.requireOpen(root, named: name, open: openLocalRoot) } catch { return showToast(describe(error), tone: .warning) }
        var restored = 0
        for n in notes {
            if let cur = liveNoteText(n.path), cur == n.after, applyNoteEdits(n.path, n.inverse, before: n.after) { restored += 1 }
        }
        showToast(restored == notes.count ? L("shell.undone") : L("shell.undone_partial"), tone: .info)
    }

    // MARK: Server books (executor)

    /// `links.convert` on the executor: a dry run for the preview, then
    /// one changeset ("Desfazer" reverts it).
    func remoteLinksConvert(vaultID: UUID, note: String?, to format: LinkFormat, targets: [String]? = nil) {
        let args = JV.emptyObj()
        args.set("to", .str(GS(format.rawValue)))
        args.set("scope", .str(note == nil ? "book" : "note"))
        if let note { args.set("note", .str(GS(note))) }
        if let targets { args.set("targets", .arr(targets.map { .obj(["text": .str(GS($0))]) })) }
        let call = OpCall(op: "links.convert", args: args)
        let executor = opsExecutor
        let title = convertTitle(format) + (note == nil ? L("links.convert.whole_book") : "")
        Task { @MainActor [weak self] in
            let dry: OpsResponse
            do { dry = try await executor.run(vaultID: vaultID, ops: [call], dryRun: true) } catch {
                self?.showToast(Self.opsTransportMessage(error), tone: .warning)
                return
            }
            guard let self else { return }
            if let e = dry.firstError {
                self.showToast(e.localizedMessage, tone: .warning)
                return
            }
            let r = dry.results.first?.result
            let converted = Int(r?["converted"]?.n ?? 0)
            let changed = Int(r?["notes_changed"]?.n ?? 0)
            let skipped = (r?["skipped"]?.arr ?? []).map {
                LinkSkip(note: $0["note"]?.s.str ?? "", line: Int($0["line"]?.n ?? 0), text: $0["text"]?.s.str ?? "",
                         reason: $0["reason"]?.s.str ?? "")
            }
            guard converted > 0 else {
                self.showToast(L("links.convert.none"), tone: .info)
                return
            }
            let done = L("links.convert.converted", Self.linkCount(converted))
            if targets != nil {
                self.runHeadlessOps(vaultID: vaultID, [call], done: done)
                return
            }
            self.linksPrompt = LinksPrompt(
                title: title,
                summary: L("links.convert.summary_book", Self.linkCount(converted), Self.noteCount(changed))
                    + (skipped.isEmpty ? "" : " " + L("links.convert.stay", skipped.count)),
                skipped: skipped, confirm: note == nil ? L("links.convert.confirm_all") : L("links.convert.confirm")
            ) { [weak self] _ in self?.runHeadlessOps(vaultID: vaultID, [call], done: done) }
        }
    }

    // MARK: Frontmatter references as paths (SPEC-PROJECTS-V2 §3.4)

    /// Book settings "Converter referências em caminhos": `links.convert
    /// {part: frontmatter}`; a dry run for the preview, then the apply.
    func convertRefsInBook() {
        switch explorer.source {
        case let .local(root):
            flushLocalDocs()
            let scan = LinkOps.scanLocalBook(root: root)
            var texts = scan.texts.filter { $0.key.hasSuffix(".md") }
            for p in texts.keys { if let live = liveNoteText(p) { texts[p] = live } }
            let ctx = OpsLive.context(kind: "markdown", frontmatter: "inline")
            let plan: (preview: QVRefPaths.Preview, texts: [String: String])
            do { plan = try QVRefPaths.convert(notes: texts, dryRun: true, ctx: ctx) } catch {
                showToast((error as? OpError)?.localizedMessage ?? L("links.convert.cant_plan"), tone: .warning)
                return
            }
            guard plan.preview.converted > 0 || !plan.preview.changes.isEmpty else {
                showToast(L("settings.book.refs.none"), tone: .info)
                return
            }
            let p = plan.preview
            let skipped = p.skipped.map { LinkSkip(note: $0.note, line: 0, text: $0.key + ": " + $0.value, reason: $0.reason) }
            linksPrompt = LinksPrompt(
                title: L("settings.book.refs.title"),
                summary: L("settings.book.refs.summary", max(p.converted, p.changes.count), Self.noteCount(p.notesChanged))
                    + (skipped.isEmpty ? "" : " " + L("links.convert.stay", skipped.count)),
                skipped: skipped, confirm: L("links.convert.confirm_all")
            ) { [weak self] _ in self?.applyLocalRefConvert(root: root) }
        case let .remote(vault):
            guard can(NoteCapability.edit) else {
                showToast(L("panes.read_only_role"), tone: .warning)
                return
            }
            let args = JV.obj(pairs: [("to", .str("markdown")), ("scope", .str("book")), ("part", .str("frontmatter"))])
            let call = OpCall(op: "links.convert", args: args)
            let executor = opsExecutor
            Task { @MainActor [weak self] in
                let dry: OpsResponse
                do { dry = try await executor.run(vaultID: vault, ops: [call], dryRun: true) } catch {
                    self?.showToast(Self.opsTransportMessage(error), tone: .warning)
                    return
                }
                guard let self else { return }
                if let e = dry.firstError { self.showToast(e.localizedMessage, tone: .warning); return }
                let r = dry.results.first?.result
                let converted = Int(r?["converted"]?.n ?? 0), changed = Int(r?["notes_changed"]?.n ?? 0)
                let skipped = (r?["skipped"]?.arr ?? []).map {
                    LinkSkip(note: $0["note"]?.s.str ?? "", line: Int($0["line"]?.n ?? 0), text: $0["text"]?.s.str ?? "",
                             reason: $0["reason"]?.s.str ?? "")
                }
                guard converted > 0 else { self.showToast(L("settings.book.refs.none"), tone: .info); return }
                self.linksPrompt = LinksPrompt(
                    title: L("settings.book.refs.title"),
                    summary: L("settings.book.refs.summary", converted, Self.noteCount(changed))
                        + (skipped.isEmpty ? "" : " " + L("links.convert.stay", skipped.count)),
                    skipped: skipped, confirm: L("links.convert.confirm_all")
                ) { [weak self] _ in self?.runHeadlessOps(vaultID: vault, [call], done: L("settings.book.refs.done", converted)) }
            }
        case .none:
            showToast(L("links.convert.open_book_first"), tone: .warning)
        }
    }

    private func applyLocalRefConvert(root: URL) {
        flushLocalDocs()
        let scan = LinkOps.scanLocalBook(root: root)
        var texts = scan.texts.filter { $0.key.hasSuffix(".md") }
        for p in texts.keys { if let live = liveNoteText(p) { texts[p] = live } }
        let ctx = OpsLive.context(kind: "markdown", frontmatter: "inline")
        guard let plan = try? QVRefPaths.convert(notes: texts, dryRun: false, ctx: ctx) else { return }
        var done: [LinkPlan.NoteEdits] = []
        for (path, after) in plan.texts.sorted(by: { $0.key < $1.key }) {
            guard let before = texts[path], before != after else { continue }
            let edits = TextDiff.edit(from: before, to: after).map { [$0] } ?? []
            let inverse = TextDiff.edit(from: after, to: before).map { [$0] } ?? []
            if applyNoteEdits(path, edits, before: before) {
                done.append(LinkPlan.NoteEdits(path: path, moveTo: nil, edits: edits, inverse: inverse, before: before, after: after))
            }
        }
        let book = openBook?.name ?? root.lastPathComponent
        showToast(L("settings.book.refs.done", max(plan.preview.converted, done.count)), tone: .success,
                  action: ShellToast.Action(title: L("shell.undo")) { [weak self] in self?.undoLocalLinkEdits(root: root, named: book, done) })
    }

    // MARK: One link (hover card)

    /// The hover card's "converter em link markdown" for a wikilink
    /// written in an editable note; nil hides the action.
    func hoverConvertAction(_ source: HoverLinkSource) -> (() -> Void)? {
        guard source.path.lowercased().hasSuffix(".md"), canWritePane(source.path),
              LinkRouting.findNoteByWiki(linkNotes, source.target, from: source.path) != nil else { return nil }
        return { [weak self] in
            self?.closeHoverCard(restoreFocus: true)
            self?.convertSingleLink(source)
        }
    }

    /// Every `[[target…]]` of the note becomes the markdown link to the
    /// note the resolver picked (ambiguous ones too: the card named it).
    func convertSingleLink(_ source: HoverLinkSource) {
        guard let picked = LinkRouting.findNoteByWiki(linkNotes, source.target, from: source.path) else {
            showToast(L("links.convert.no_note_named"), tone: .warning)
            return
        }
        let to = LinkRouting.notePath(picked)
        let title = LinkWriter.title(path: to, title: picked.title)
        if let text = liveNoteText(source.path) {
            let edits = LinkOps.convertPicked(in: text, target: source.target, to: to, title: title, from: source.path)
            guard !edits.isEmpty else {
                showToast(L("links.convert.link_not_found"), tone: .warning)
                return
            }
            if applyNoteEdits(source.path, edits, before: text) {
                showToast(edits.count == 1 ? L("links.convert.one_converted") : L("links.convert.converted", Self.linkCount(edits.count)), tone: .success)
                return
            }
        }
        // A server note without a session: the executor (it skips an
        // ambiguous name — open the note to convert that one).
        if case let .remote(vault) = explorer.source {
            let leaf = ([focusedLeaf] + noteLayout.leaves).first { panePath($0) == source.path }
            let sources = LinkOps.wikiSources(in: paneText(leaf), target: source.target)
            remoteLinksConvert(vaultID: vault, note: source.path, to: .markdown,
                               targets: sources.isEmpty ? ["[[" + source.target + "]]"] : sources)
        } else {
            showToast(L("links.convert.changed"), tone: .warning)
        }
    }

    // MARK: Commands

    /// `:links convert [book] [wiki]`.
    func performLinksCommand(_ arg: String) {
        let words = arg.lowercased().split(separator: " ").map(String.init)
        guard words.first == "convert" || words.first == "converter" else {
            showToast(":links convert [book] [wiki]", tone: .info)
            return
        }
        let format: LinkFormat = words.contains("wiki") ? .wiki : .markdown
        if words.contains("book") || words.contains("livro") {
            convertLinksInBook(to: format)
        } else {
            convertLinksInFocusedNote(to: format)
        }
    }
}
