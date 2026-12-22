import Foundation
import LumiKit
import LumiUI

/// Folder styles on the Mac (SPEC-CORES-TIPOS §7): tone + icon on folder
/// rows, crumbs and palette results; the `s` picker under the folder row
/// (keyboard-first, live preview); one settings write per apply. Local
/// books edit `.lumi/book.yaml` `explorer.folders` in place; bound books
/// `PATCH /api/vaults/:vault/settings {explorer: {folders}}`
/// (`vault.manage`). A local folder rename / delete rewrites its entries
/// (§7.4); the server does it for bound books.
extension AppState {
    /// The folder list every surface paints: the picker's draft while it
    /// is open (live preview), else the book's.
    var effectiveFolderStyles: [KindStyle.FolderEntry] {
        if let p = folderPick, !folderPickReadOnly { return p.list }
        return bookSettings.folderStyles
    }

    /// Icon and tone of a folder (`folderStyle`, §7.3).
    func folderStyle(_ path: String) -> (icon: LumiIcon, tone: String) {
        let s = KindStyle.folderStyle(path: path, folders: effectiveFolderStyles)
        return (LumiIcon(rawValue: s.icon) ?? .folder, s.tone)
    }

    /// The crumb icon of a folder segment: nil when unstyled (§7.5).
    func folderCrumb(_ path: String) -> KindIconStyle? {
        guard let s = FolderStyles.crumb(path, effectiveFolderStyles) else { return nil }
        return KindIconStyle(icon: LumiIcon(rawValue: s.icon) ?? .folder, tone: s.tone)
    }

    /// The crumbs of a folder path: each segment with its style.
    func folderCrumbs(_ dir: String) -> [FolderCrumbsView.Crumb] {
        let segs = dir.split(separator: "/").map(String.init)
        return segs.indices.map { i in
            let s = folderCrumb(segs[0...i].joined(separator: "/"))
            return FolderCrumbsView.Crumb(name: segs[i], icon: s?.icon, tone: s?.tone ?? "muted")
        }
    }

    /// Whether this person may write the open book's folder styles.
    var canStyleFolders: Bool {
        guard let book = openBook else { return false }
        return book.kind == .local || can("vault.manage")
    }

    // MARK: Picker

    /// `s` / "Estilo…" / "Estilo da pasta…": the picker on the cursor
    /// folder of the explorer.
    func openFolderStyle() {
        guard let cur = explorer.nav.current, cur.kind == .folder else {
            showToast(L("folderstyle.only_folders"))
            return
        }
        // The picker starts from the folder's style now: settings that were
        // not read have none to show. Ask again (a local book answers at once).
        if !bookSettingsRead { refreshBookSettings() }
        guard bookSettingsRead else {
            showToast(L("settings.folders.read_failed"), tone: .warning)
            return
        }
        folderPickReadOnly = !canStyleFolders
        folderPickSaving = false
        withMotion(.fast) { folderPick = FolderStylePick(path: cur.path, folders: bookSettings.folderStyles) }
    }

    /// The palette's "Estilo da pasta…": the explorer's folder under the
    /// cursor, else the open note's (or the explorer's) folder.
    func folderStyleFromPalette() {
        var target: String?
        if showFloatingExplorer, let cur = explorer.nav.current, cur.kind == .folder { target = cur.path }
        if target == nil {
            let dir = isNoteOpen ? openFolderPath : explorer.nav.dir
            if !dir.isEmpty { target = dir }
        }
        guard let target else {
            showToast(L("folderstyle.only_folders"))
            return
        }
        if !showFloatingExplorer { openFloatingExplorer() }
        explorer.nav.goTo(NoteTree.dirOf(target), select: NoteTree.folderKey(target))
        openFolderStyle()
    }

    func closeFolderPick() {
        withMotion(.fast) { folderPick = nil }
        folderPickReadOnly = false
    }

    /// Keys while the picker is open (it is modal inside the explorer).
    func handleFolderPickKey(_ k: KeyStroke) -> Bool {
        guard var pick = folderPick else { return false }
        if k.command || k.control { return true }
        let key: String
        switch k.special {
        case .escape?: key = "esc"
        case .enter?: key = "enter"
        case .left?: key = "left"
        case .right?: key = "right"
        case .up?: key = "up"
        case .down?: key = "down"
        case .tab?: key = "tab"
        case nil: key = k.chars ?? ""
        default: return true
        }
        guard !folderPickSaving else { return true }
        let out = pick.key(key, readOnly: folderPickReadOnly)
        switch out {
        case .handled:
            withMotion(.fast) { folderPick = pick }
        case .ignored:
            break
        case .cancel:
            closeFolderPick()
        case .apply:
            folderPick = pick
            writeFolderStyle(pick.edit, path: pick.path, cleared: FolderStyles.own(pick.list, pick.path) == nil)
        case .clear:
            folderPick = pick
            writeFolderStyle(.clear(path: pick.path), path: pick.path, cleared: true)
        }
        return true
    }

    /// One entry written over the list as it is now (the file, or a fresh
    /// read of the server); the picker closes on success.
    func writeFolderStyle(_ edit: FolderStyleEdit, path: String, cleared: Bool) {
        let name = NoteTree.baseName(path)
        guard let place = bookSettingsPlace else { return closeFolderPick() }
        if case .remote = place { guard requireOnline(L("folderstyle.action")) else { return } }
        folderPickSaving = true
        let bookID = openBook?.id
        Task { [weak self] in
            let done: Result<BookDateSettings, Error>
            do { done = .success(try await FolderStyles.apply(edit, in: place)) } catch { done = .failure(error) }
            guard let self else { return }
            self.folderPickSaving = false
            // The answer of a book that is no longer open says nothing here.
            guard self.openBook?.id == bookID else { return }
            switch done {
            case let .success(s):
                self.applyBookSettings(s, for: bookID)
                self.closeFolderPick()
                self.showToast(L(cleared ? "folderstyle.cleared" : "folderstyle.saved", name), tone: .success)
            case .failure(DatesAPIError.status(403, _)):
                self.folderPickReadOnly = true
                self.showToast(L("folderstyle.denied"), tone: .warning)
            case let .failure(error):
                self.closeFolderPick()
                self.showToast(L("folderstyle.save_error", self.styleError(error)), tone: .error)
            }
        }
    }

    private func styleError(_ e: Error) -> String {
        if case let DatesAPIError.status(_, message) = e { return message }
        return (e as? BookSettingsFileError)?.errorDescription ?? (e as? FolderStyleError)?.description ?? describe(e)
    }

    /// Remove one entry (Configurações do livro → Pastas → Remover).
    func removeFolderStyle(_ path: String) async -> String? {
        guard let place = bookSettingsPlace else { return nil }
        let bookID = openBook?.id
        do {
            applyBookSettings(try await FolderStyles.apply(.clear(path: path), in: place), for: bookID)
            return nil
        } catch DatesAPIError.status(403, _) {
            return L("folderstyle.denied")
        } catch {
            return L("folderstyle.save_error", styleError(error))
        }
    }

    /// A local folder was renamed (`to`) or deleted (`to == nil`): its
    /// entries follow (§7.4). The move already happened: a style that could
    /// not follow says so.
    func followFolderMove(from: String, to: String?) {
        guard case let .local(root) = explorer.source else { return }
        let bookID = openBook?.id
        // A move right after another starts from the names that one left.
        let before = folderFollow
        folderFollow = Task { [weak self] in
            await before?.value
            // Another program may hold the file: never wait on the main thread.
            let done = await Task.detached {
                Result { try FolderStyles.followLocal(root: root, from: from, to: to) ? try BookDateSettings.read(root: root) : nil }
            }.value
            guard let self else { return }
            switch done {
            case let .success(s):
                if let s, self.openBook?.id == bookID { self.applyBookSettings(s, for: bookID) }
            case let .failure(error):
                self.showToast(L("folderstyle.not_followed", NoteTree.baseName(from), self.styleError(error)), tone: .warning)
            }
        }
    }

    // MARK: Kind index from the note list (§3.1)

    /// Bound books: the note list's `meta` feeds the kind index (one
    /// pass per list change; renders stay one lookup). A list without
    /// `meta` (an older server) leaves the learned sources (LUMI-273):
    /// the projects index, fetched frontmatter, opened bodies.
    func learnRemoteMeta(_ notes: [RemoteNote]) {
        guard !explorer.isLocal else { return }
        let book = bookSettings.kindBook
        var changed = false
        var server = Set<String>()
        for n in notes {
            guard let meta = n.meta else { continue }
            server.insert(n.path)
            if applyKindMeta(n.path, KindStyle.kindOf(path: n.path, meta: meta, book: book)) { changed = true }
        }
        serverKindPaths = server
        if changed { linkKindsLearned() }
        learnRemoteFrontmatters()
        probeProjectKinds(notes)
    }

    /// Store one kind result in the index; true when it changed.
    @discardableResult
    func applyKindMeta(_ path: String, _ r: KindStyle.Result) -> Bool {
        var changed = false
        if r.kind == "board", noteKindCache[path] != .kanban { noteKindCache[path] = .kanban; changed = true }
        let icon = r.lumiIcon
        if icon == .note || icon == .board {
            if noteIconCache[path] != nil { noteIconCache[path] = nil; changed = true }
            if noteToneCache[path] != nil { noteToneCache[path] = nil }
            return changed
        }
        let tone: String? = r.tone == icon.tone ? nil : r.tone
        if noteIconCache[path] != icon { noteIconCache[path] = icon; changed = true }
        if noteToneCache[path] != tone { noteToneCache[path] = tone; changed = true }
        return changed
    }

    /// Learned metas (projects index, frontmatter, bodies) by path: they
    /// fill the index where the note list sent no `meta` (the list wins).
    func learnKindMetas(_ metas: [String: KindStyle.Meta]) {
        guard !metas.isEmpty else { return }
        let book = bookSettings.kindBook
        var changed = false
        for (path, meta) in metas where !serverKindPaths.contains(path) {
            if applyKindMeta(path, KindStyle.kindOf(path: path, meta: meta, book: book)) { changed = true }
        }
        if changed { linkKindsLearned() }
    }

    /// Frontmatter the store fetched with `/content` (previews, panels,
    /// boards, issue headers) and the board flags: by note path.
    func learnRemoteFrontmatters() {
        guard !explorer.isLocal else { return }
        let store = remoteVaultsStore
        guard !store.frontmatters.isEmpty || !store.kanbanFormats.isEmpty else { return }
        var metas: [String: KindStyle.Meta] = [:]
        for n in store.notes {
            let fm = store.frontmatters[n.id]
            let kp = store.kanbanFormats[n.id]
            guard fm != nil || (kp?.isEmpty == false), let m = KindLearning.meta(frontmatter: fm, kanbanPlugin: kp) else { continue }
            metas[n.path] = m
        }
        learnKindMetas(metas)
    }

    /// A bound book whose list carries no `meta`: one background read of
    /// the projects index (`project.list` + the first `issue.list` page,
    /// both reads) per book, so projects, the overview and issues get
    /// their icons before anyone opens the project view.
    func probeProjectKinds(_ notes: [RemoteNote]) {
        guard case let .remote(vaultID) = explorer.source, !notes.isEmpty,
              notes.allSatisfy({ $0.meta == nil }), !kindProbedVaults.contains(vaultID) else { return }
        kindProbedVaults.insert(vaultID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let plist = try? await self.runProjectExecutor(vaultID: vaultID, OpCall(op: "project.list", args: .emptyObj()))
            let rows = try? await self.runProjectExecutor(vaultID: vaultID, OpCall(op: "issue.list", args: .obj([
                "query": .str("status:all"), "limit": .int(200),
            ])))
            guard case .remote(vaultID) = self.explorer.source else { return }
            let projects = plist?["projects"]?.isArr == true ? plist!["projects"]!.arr : []
            let issues = rows?["rows"]?.isArr == true ? rows!["rows"]!.arr : []
            guard !projects.isEmpty || !issues.isEmpty else { return }
            let book = P2Loader.synthesize(rows: issues, projects: projects, config: P2Config(), today: PMDate.today(), me: "")
            self.learnKindMetas(KindLearning.metas(book: book))
        }
    }
}
