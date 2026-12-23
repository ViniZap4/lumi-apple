import Foundation
import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

// Opening windows, the floating panel's AppState glue and loose files
// (SPEC-NAVEGACAO §4, §5, §7).

extension AppState {
    // MARK: Windows

    /// `⌘⇧N` / `⌃w N` / "Nova janela": a calm window. From a book it opens
    /// that book's calm home, never a copy of this window.
    func openNewWindow() {
        if let book = openBook { AppWindows.shared.openWindow(.book(book.id)) } else { AppWindows.shared.openWindow(.calm) }
    }

    /// `⌃w T`: the focused pane's note in a new window (a copy: the source
    /// pane stays).
    func openNoteInNewWindow() {
        guard let path = panePath(focusedLeaf), let book = paneBookID(focusedLeaf) ?? openBook?.id else {
            showToast(L("panes.toast.open_note_first"), tone: .warning)
            return
        }
        AppWindows.shared.openWindow(.note(book: book, path: path))
    }

    func openBookInNewWindow(_ id: String) { AppWindows.shared.openWindow(.book(id)) }

    // MARK: Panel

    /// The v2 project view of the focused pane, if any.
    var focusedP2Model: P2ViewModel? { p2Models[focusedLeaf] }

    /// `⌃w P`: open / close the panel on the card or issue under the cursor.
    func togglePanelFromKey() {
        guard let m = focusedP2Model else {
            showToast(L("nav.panel.nothing"), tone: .info)
            return
        }
        m.panelDock = panelDockPreference
        m.togglePanel()
    }

    /// `⌃w L` / `⌃w H`: dock right / left, only while a panel is open.
    func dockPanel(_ side: PanelDock) {
        guard let m = p2Models.values.first(where: \.panelOpen) else { return }
        m.setDock(side)
    }

    /// "Painel lateral" (`panel.dock`): per device.
    var panelDockPreference: PanelDock {
        get { PanelDock.parse(UserDefaults.standard.string(forKey: "lumi.panel.dock")) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lumi.panel.dock") }
    }
}

// MARK: - Loose files and folders (SPEC-NAVEGACAO §7)

extension AppState {
    private var localBookRoots: [(id: String, root: String)] {
        books.books.compactMap { b in
            guard b.kind == .local, let p = b.path else { return nil }
            return (b.id, (p as NSString).expandingTildeInPath)
        }
    }

    /// `⌘O` "Abrir arquivo…", Finder "Abrir com", the Dock icon: a file
    /// opens as a loose file in a bookless window; a folder as an
    /// ephemeral local-only book. A path inside a registered book opens in
    /// that book. Nothing is registered, written or listed.
    func openFromFinder(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            showToast(LooseFile.Refusal.missing.description, tone: .warning)
            return
        }
        // This window starts calm unless it is the first one.
        if isDir.boolValue { openLooseFolder(url) } else { openLooseFile(url) }
    }

    func openLooseFile(_ url: URL) {
        let info: LooseFile.Info
        do { info = try LooseFile.vet(url) } catch {
            showToast(error.description, tone: .warning)
            return
        }
        if let m = LooseFile.bookMatch(for: info.url, books: localBookRoots), let book = books.book(m.book) {
            Task { @MainActor in
                await selectBook(book, markOpened: false, explore: false)
                _ = openNote(atPath: m.relative, edit: false)
            }
            return
        }
        let folder = info.folder
        let bookID = LooseFile.folderBookID(folder)
        if ephemeralBook?.id != bookID {
            let book = Book(id: bookID, name: folder.lastPathComponent, kind: .local, path: folder.path, sort: 0, addedAt: Date())
            hideInicio()
            if editor.isDirty { editor.save() }
            resetLocalDocs()
            fanouts = [:]
            fanoutViews = [:]
            if showFloatingExplorer { showFloatingExplorer = false }
            ephemeralBook = book
            noteLayout = PaneTree()
            paneHistory = [:]
            guard let session = VaultSession.open(book: book, bookmark: nil) else { return }
            setSession(session)
            selectedRemoteVaultID = nil
            selectedVaultID = bookID
            explorer.openLoose(root: session.rootURL)
        }
        looseFile = info
        if let data = try? Data(contentsOf: info.url), let decoded = LooseFile.decode(data) { looseFormat = decoded.format }
        _ = openNote(atPath: info.name, edit: false)
        showToast(info.readOnly ? L("nav.file.read_only") : L("nav.file.loose_chip") + " · " + folder.path, tone: .info)
    }

    func openLooseFolder(_ url: URL) {
        let real = url.standardizedFileURL.resolvingSymlinksInPath()
        if let m = LooseFile.bookMatch(for: real, books: localBookRoots), m.relative.isEmpty, let book = books.book(m.book) {
            Task { await selectBook(book, markOpened: false) }
            return
        }
        let book = Book(id: LooseFile.folderBookID(real), name: real.lastPathComponent, kind: .local, path: real.path, sort: 0,
                        addedAt: Date())
        ephemeralBook = book
        looseFile = nil
        Task { @MainActor in await selectBook(book, markOpened: false, explore: true) }
    }

    /// "Adicionar a um livro…" / "Adicionar aos livros": the one explicit
    /// registration (the folder becomes an ordinary local book).
    func registerLooseAsBook() {
        guard let book = ephemeralBook, let path = book.path else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let bookmark = try? Bookmark.encode(url: url) else { return }
        guard let added = books.addLocal(name: book.name, path: path, bookmark: bookmark) else {
            registryRefused()
            return
        }
        ephemeralBook = nil
        looseFile = nil
        Task { await selectBook(added) }
    }

    /// `⌘O` "Abrir arquivo…": the system panel, files and folders.
    func chooseFileToOpen() {
        #if canImport(AppKit)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("nav.file.open")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFromFinder(url)
        #endif
    }

    /// `lumi://open?file=` / `dir=`: always asks first, before reading anything.
    func confirmLooseURL(_ request: LumiOpenURL.Request) {
        #if canImport(AppKit)
        let (path, isDir): (String, Bool)
        switch request {
        case let .file(p): (path, isDir) = (p, false)
        case let .dir(p): (path, isDir) = (p, true)
        default: return
        }
        let alert = NSAlert()
        alert.messageText = L(isDir ? "nav.file.confirm_dir" : "nav.file.confirm_file")
        alert.informativeText = path
        alert.addButton(withTitle: L("nav.file.open"))
        alert.addButton(withTitle: L("nav.file.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        openFromFinder(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        #endif
    }
}
