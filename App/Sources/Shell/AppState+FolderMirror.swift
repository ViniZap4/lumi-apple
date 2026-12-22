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
        let hub = FolderMirrorHub { [weak self] bookID in self?.folderMirrorTarget(bookID) }
        hub.onPass = { [weak self] bookID, result in self?.folderMirrorPassed(bookID, result) }
        folderMirrors = hub
    }

    /// Mirror every bound book that has a folder; stop the others.
    func syncFolderMirrors() {
        guard let hub = folderMirrors else { return }
        let ids = books.books.filter { $0.kind == .bound && ($0.path != nil || books.bookmarks.bookmark(for: $0.id) != nil) }.map(\.id)
        hub.sync(bookIDs: ids)
    }

    /// The folder, account client and vault of a bound book; nil when it has
    /// no reachable folder or no signed-in account.
    func folderMirrorTarget(_ bookID: String) -> FolderMirrorHub.Target? {
        guard let book = books.book(bookID), book.kind == .bound, let key = book.accountKey,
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
                                      sendNew: sync.canEdit[bookID] ?? true, release: release)
    }

    private func folderMirrorPassed(_ bookID: String, _ result: Result<FolderMirrorStats, FolderMirrorError>) {
        switch result {
        case let .success(st):
            if !st.refused.isEmpty { sync.logMirrorProblem(bookID, "\(st.refused.count) note(s) refused by the server, or not reachable here (a linked folder, a file that cannot be written)") }
            if !st.held.isEmpty { sync.logMirrorProblem(bookID, "\(st.held.count) new file(s) not sent (conflict or refused)") }
        case .failure(.unauthorized):
            break // the feed already asks to sign in
        case let .failure(error):
            Self.mirrorLog.error("mirror \(bookID, privacy: .public): \(String(describing: error), privacy: .public)")
            sync.logMirrorProblem(bookID, "\(error)")
        }
    }
}
