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
        // Settings that were not read cannot be styled: a write replaces
        // the whole list. Ask again (a local book answers at once).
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
            writeFolderStyles(pick.list, path: pick.path, cleared: FolderStyles.own(pick.list, pick.path) == nil)
        case .clear:
            folderPick = pick
            writeFolderStyles(pick.cleared, path: pick.path, cleared: true)
        }
        return true
    }

    /// One settings write; the picker closes on success.
    func writeFolderStyles(_ list: [KindStyle.FolderEntry], path: String, cleared: Bool) {
        let name = NoteTree.baseName(path)
        switch explorer.source {
        case let .local(root):
            do {
                try FolderStyles.saveLocal(root: root, list)
                applyBookSettings(try BookDateSettings.read(root: root), for: openBook?.id)
                closeFolderPick()
                showToast(L(cleared ? "folderstyle.cleared" : "folderstyle.saved", name), tone: .success)
            } catch {
                closeFolderPick()
                showToast(L("folderstyle.save_error", Self.styleError(error)), tone: .error)
            }
        case let .remote(vault):
            guard requireOnline(L("folderstyle.action")) else { return }
            folderPickSaving = true
            let bookID = openBook?.id
            Task { [weak self] in
                guard let self else { return }
                do {
                    let saved = try await self.remoteVaultsStore.apiClient.patchBookSettings(vaultID: vault, FolderStyles.patchBody(list))
                    guard self.openBook?.id == bookID else { return }
                    var s = saved
                    // An older server echoes settings without `explorer`.
                    if s.folderStyles.isEmpty, !list.isEmpty { s.folderStyles = list }
                    self.applyBookSettings(s, for: bookID)
                    self.folderPickSaving = false
                    self.closeFolderPick()
                    self.showToast(L(cleared ? "folderstyle.cleared" : "folderstyle.saved", name), tone: .success)
                } catch let DatesAPIError.status(code, message) {
                    self.folderPickSaving = false
                    if code == 403 {
                        self.folderPickReadOnly = true
                        self.showToast(L("folderstyle.denied"), tone: .warning)
                    } else {
                        self.closeFolderPick()
                        self.showToast(L("folderstyle.save_error", message), tone: .error)
                    }
                } catch {
                    self.folderPickSaving = false
                    self.closeFolderPick()
                    self.showToast(L("folderstyle.save_error", self.describe(error)), tone: .error)
                }
            }
        case .none:
            closeFolderPick()
        }
    }

    private static func styleError(_ e: Error) -> String {
        (e as? BookSettingsFileError)?.errorDescription ?? String(describing: e)
    }

    /// Remove one entry (Configurações do livro → Pastas → Remover).
    func removeFolderStyle(_ path: String) async -> String? {
        switch explorer.source {
        case let .local(root):
            do {
                try FolderStyles.removeLocal(root: root, path: path)
                applyBookSettings(try BookDateSettings.read(root: root), for: openBook?.id)
                return nil
            } catch { return L("folderstyle.save_error", Self.styleError(error)) }
        case let .remote(vault):
            // The PATCH replaces the whole list: only a list that was read
            // for this book may be sent back.
            guard bookSettingsRead else { return L("settings.folders.read_failed") }
            let bookID = openBook?.id
            let list = bookSettings.folderStyles.filter { $0.path != path }
            do {
                var s = try await remoteVaultsStore.apiClient.patchBookSettings(vaultID: vault, FolderStyles.patchBody(list))
                if s.folderStyles.isEmpty, !list.isEmpty { s.folderStyles = list }
                applyBookSettings(s, for: bookID)
                return nil
            } catch let DatesAPIError.status(code, message) {
                return code == 403 ? L("folderstyle.denied") : L("folderstyle.save_error", message)
            } catch { return L("folderstyle.save_error", describe(error)) }
        case .none:
            return nil
        }
    }

    /// A local folder was renamed (`to`) or deleted (`to == nil`): its
    /// entries follow (§7.4). Best effort: the move already happened.
    func followFolderMove(from: String, to: String?) {
        guard case let .local(root) = explorer.source else { return }
        if FolderStyles.followLocal(root: root, from: from, to: to) {
            if let s = try? BookDateSettings.read(root: root) { applyBookSettings(s, for: openBook?.id) }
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
