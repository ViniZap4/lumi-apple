import Foundation
import LumiKit
import os

/// LUMI-254: a bound book with a local folder (`path` in books.yaml, or a
/// security-scoped bookmark) gets its folder kept in step with the server,
/// like the TUI's mirror: server changes land in clean files, locally
/// modified notes are never overwritten, new local files go up through
/// `POST .../import` (`keep_both`, SPEC-LIVROS-SERVIDORES §3.3). The mirror
/// never writes books.yaml (its state lives in the cache dir), so the
/// registry's lost-update guard (LUMI-106) is not involved.
extension AppState {
    private static let mirrorLog = Logger(subsystem: "app.lumi.sync", category: "mirror")

    func startFolderMirrors() {
        guard isPrimaryWindow, folderMirrors == nil else { return }
        let hub = FolderMirrorHub(memoryDir: FolderMirrorCache.defaultMemoryDir()) { [weak self] bookID in self?.folderMirrorTarget(bookID) }
        hub.onPass = { [weak self] bookID, result in self?.folderMirrorPassed(bookID, result) }
        hub.onPause = { [weak self] bookID, until in self?.sync.folderPauses[bookID] = until }
        hub.onNotSent = { [weak self] bookID in self?.tellNotSent(bookID) }
        folderMirrors = hub
        // A list that was not read whole says nothing about who left.
        guard books.isWhole else { return }
        let bound = books.books.filter { $0.kind == .bound }
        let gone = accounts.isWhole ? bound.filter { b in b.accountKey.map { accounts.account($0) == nil } ?? false } : []
        hub.sweep(listed: Set(bound.map(\.id)), signedOut: Set(gone.map(\.id)))
    }

    /// The account signed out or was removed, or these books left: what the
    /// mirror wrote down about them goes.
    func forgetMirrors(_ ids: Set<String>) {
        guard let hub = (AppWindows.shared.primary ?? self).folderMirrors else { return }
        for id in ids { hub.forget(id, memory: !FolderMirrorHub.keepsMemory(books, id)) }
    }

    /// Mirror every bound book that has a folder; stop the others.
    func syncFolderMirrors() {
        guard let hub = folderMirrors else { return }
        let ids = books.books.filter { $0.kind == .bound && !$0.isKeptElsewhere && ($0.path != nil || books.bookmarks.bookmark(for: $0.id) != nil) }.map(\.id)
        hub.sync(bookIDs: ids)
    }

    /// The folder, account client and vault of a bound book; nil when it has
    /// no reachable folder or no signed-in account.
    func folderMirrorTarget(_ bookID: String) -> FolderMirrorHub.Target? {
        guard let book = books.book(bookID), book.kind == .bound, !book.isKeptElsewhere, let key = book.accountKey,
              accounts.state(key).isSignedIn, let client = accounts.client(for: key),
              let vault = book.vaultUUID, !sync.revoked.contains(bookID) else { return nil }
        var root: URL?
        var scoped = false
        if let data = books.bookmarks.bookmark(for: bookID), let resolved = try? Bookmark.decode(data) {
            scoped = resolved.url.startAccessingSecurityScopedResource()
            root = resolved.url
        } else if let path = book.path {
            root = URL(fileURLWithPath: expandHomeRelative(path), isDirectory: true)
        }
        var isDir: ObjCBool = false
        guard let url = root, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            if scoped { root?.stopAccessingSecurityScopedResource() }
            return nil
        }
        let scopedURL: URL? = scoped ? url : nil
        let release: @Sendable () -> Void = { scopedURL?.stopAccessingSecurityScopedResource() }
        return FolderMirrorHub.Target(root: url, api: LumiFolderMirrorAPI(client: client, vaultID: vault),
                                      vaultID: vault.uuidString.lowercased(), serverURL: key.serverURL,
                                      sendNew: sync.canEdit[bookID] ?? true, others: books.keptElsewhere, release: release)
    }

    /// The book's details list the files and why each is not synced. About
    /// deleted notes the person is asked once for each.
    private func listLeft(_ bookID: String, _ files: [FolderLeft]) {
        func deleted(_ f: [FolderLeft]) -> Set<String> { Set(f.filter { $0.reason == .deleted }.map(\.noteID)) }
        let before = deleted(sync.folderLeft[bookID] ?? []), now = deleted(files)
        // One line for a file, whatever found it twice.
        var seen = Set<String>()
        let once = files.filter { seen.insert($0.path).inserted }.sorted { $0.path < $1.path }
        sync.folderLeft[bookID] = once.isEmpty ? nil : once
        guard !now.isSubset(of: before) else { return }
        // Exactly what this counts, whatever the list says later.
        let asked = once.filter { $0.reason == .deleted }
        (AppWindows.shared.front ?? self).showToast(L("sync.mirror.ask", asked.count), tone: .warning,
                                                    action: .init(title: L("sync.mirror.send")) { [weak self] in self?.sendLeft(bookID, asked) })
    }

    /// These files, as the person saw them listed, as new notes. Never a
    /// hidden one (`FolderLeft.maySend`). They stay listed until a pass says
    /// that they went.
    func sendLeft(_ bookID: String, _ files: [FolderLeft]) {
        let going = files.filter(\.maySend)
        guard !going.isEmpty else { return }
        guard let hub = (AppWindows.shared.primary ?? self).folderMirrors else { return tellNotSent(bookID) }
        hub.sendAgain(bookID, files: going)
    }

    private func tellNotSent(_ bookID: String) {
        sync.logMirrorProblem(bookID, L("sync.mirror.not_sent"))
        (AppWindows.shared.front ?? self).showToast(L("sync.mirror.not_sent"), tone: .warning)
    }

    private func folderMirrorPassed(_ bookID: String, _ result: Result<FolderMirrorStats, FolderMirrorError>) {
        switch result {
        case let .success(st):
            sync.folderKeeper[bookID] = nil
            // Counts only: a path is the person's.
            func tell(_ key: String, _ n: Int) { if n > 0 { sync.logMirrorProblem(bookID, L(key, n)) } }
            tell("sync.mirror.refused", Set(st.refused).count)
            let old = Set(st.holding.filter(\.isOldCopy).map(\.path))
            tell("sync.mirror.held", Set(st.held).subtracting(old).count)
            tell("sync.mirror.holding_retired", old.count)
            tell("sync.mirror.dirty", Set(st.dirty).subtracting(st.asking.keys).count)
            tell("sync.mirror.unsynced", Set(st.unsynced).count)
            tell("sync.mirror.ageless", st.agelessTemps)
            listLeft(bookID, st.left)
            sync.folderDiffers[bookID] = st.differs.isEmpty ? nil : st.differs
            sync.folderHeld[bookID] = st.holding.isEmpty ? nil : st.holding
        case let .failure(.otherKeeper(found)):
            // Said once; the book's details keep it.
            let why = found.message
            guard sync.folderKeeper[bookID] != why else { return }
            sync.folderKeeper[bookID] = why
            (AppWindows.shared.front ?? self).showToast(why, tone: .warning)
        case .failure(.unauthorized):
            break // the feed already asks to sign in
        case let .failure(error):
            Self.mirrorLog.error("mirror \(bookID, privacy: .public): \(String(describing: error), privacy: .public)")
            sync.logMirrorProblem(bookID, "\(error)")
        }
    }
}
