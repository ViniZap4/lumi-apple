import Foundation
import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Attachments (batch 2026-12-02 #18, ATTACHMENTS.md)
//
// Reading: the open book's attachment source — files on disk for a local
// book, the files API with this account's token (ETag cache, memory only)
// for a server book. Writing: paste / drop into the editor uploads to
// `attachments/<name>` and inserts `![name](<path to it>)` as one
// ranged insert.

/// Local file lists, cached briefly per folder (a walk per image would be
/// wasteful); the open book's and a cross-book pane's folder side by side.
private final class LocalFileList: @unchecked Sendable {
    static let shared = LocalFileList()
    private let lock = NSLock()
    private var lists: [URL: (files: [String], at: Date)] = [:]

    func files(_ root: URL, fresh: Bool = false) -> [String] {
        lock.lock()
        if !fresh, let c = lists[root], Date().timeIntervalSince(c.at) < 10 { defer { lock.unlock() }; return c.files }
        lock.unlock()
        let l = LocalAttachments.files(in: root)
        lock.lock(); lists[root] = (l, Date()); lock.unlock()
        return l
    }

    func reset() { lock.lock(); lists = [:]; lock.unlock() }
}

@MainActor
private final class FollowedBy {
    var accounts: [String: AccountKey] = [:]
}

extension AppState {
    /// Install the open book's attachment source (once; it reads the
    /// current book at call time).
    func installAttachmentSource() {
        AttachmentCenter.shared.source = makeAttachmentSource()
        FaviconCenter.shared.source = makeFaviconSource()
    }

    /// Re-point the source at the book now open (local root changes).
    func attachmentBookChanged() {
        LocalFileList.shared.reset()
        AttachmentCenter.shared.source = makeAttachmentSource()
        FaviconCenter.shared.source = makeFaviconSource()
    }

    /// Favicons before external links (batch 1203): only a server book
    /// asks, only its own server (`GET /api/favicons/:host` with this
    /// account's token), and only at the moment a link is followed: the
    /// server contacts the site. What is drawn is what this device kept. A
    /// local-only book has no source: every link shows the generic globe.
    private func makeFaviconSource() -> FaviconSource? {
        guard case .remote = explorer.source else { return nil }
        // Who followed the link, as `isFollowed` read it (it always comes
        // first): another account by then asks for nothing.
        let followedBy = FollowedBy()
        return FaviconSource(isFollowed: { [weak self] host in
            guard let account = self?.remoteVaultsStore.replicaAccount, FollowedHosts.shared.contains(host, account: account) else { return false }
            followedBy.accounts[host] = account
            return true
        }, kept: { host in
            followedBy.accounts[host].flatMap { FollowedHosts.shared.icon(host, account: $0) }
        }) { [weak self] host in
            guard let self, let account = await followedBy.accounts[host] else { return nil }
            return await Self.siteIcon(host, of: account, in: self.remoteVaultsStore)
        }
    }

    /// `host`'s icon from the server of `store`, while it is `account`'s;
    /// kept on this device. Only when a link to it is followed.
    private static func siteIcon(_ host: String, of account: AccountKey, in store: RemoteVaultsStore) async -> Data? {
        guard store.replicaAccount == account, let a = await store.attachments(), store.replicaAccount == account else { return nil }
        guard let icon = await FaviconStore.shared.followed(host: host, server: a.client.baseURL, token: a.client.token) else { return nil }
        FollowedHosts.shared.keep(icon, for: host, account: account)
        return icon
    }

    /// The person followed a link in pane `leaf`: from now on its site may
    /// show its icon to the account of that pane's book. A local book, or a
    /// loose file, has no account and keeps none; with the setting off
    /// nothing is kept or asked.
    func siteFollowed(_ url: URL, from leaf: PaneLeafID?) {
        guard preferences.showLinkFavicons, case let .remote(_, store)? = paneSource(leaf), let account = store.replicaAccount,
              let host = FaviconHost.of(url) else { return }
        FollowedHosts.shared.followed(url, account: account)
        guard isCrossBook(leaf) else { return FaviconCenter.shared.hostFollowed(host) }
        // Another book's pane draws the globe: its server only gets the icon
        // ready for when that book is open.
        Task { _ = await Self.siteIcon(host, of: account, in: store) }
    }

    private func makeAttachmentSource() -> AttachmentSource {
        let root: URL? = { if case let .local(r) = explorer.source { return r }; return nil }()
        return AttachmentSource(root: root, foreignRoot: { [weak self] book in
            self?.foreignSource(book)?.localRoot
        }) { [weak self] written, notePath in
            guard let self else { return .missing(written) }
            // A cross-book pane's note (SPEC-PARTE2 §3.1): its own book's
            // folder or account, never the open book's.
            if let notePath, let k = CrossBookKey.parse(notePath) {
                let source = await MainActor.run { self.foreignSource(k.book) }
                return await Self.loadAttachment(written, notePath: k.path, from: source)
            }
            let source = await MainActor.run { self.paneSource(nil) }
            return await Self.loadAttachment(written, notePath: notePath, from: source)
        }
    }

    /// Load `written` (in the note at `notePath`) from a book: the file
    /// on disk for a folder, the files API (that account's token, ETag
    /// cache) for a server book.
    nonisolated static func loadAttachment(_ written: String, notePath: String?, from source: PaneNoteSource?) async -> AttachmentLoad {
        switch source {
        case let .local(root)?:
            return await Task.detached(priority: .userInitiated) { () -> AttachmentLoad in
                var path = AttachmentRef.resolve(written, notePath: notePath, files: LocalFileList.shared.files(root))
                if path == nil { path = AttachmentRef.resolve(written, notePath: notePath, files: LocalFileList.shared.files(root, fresh: true)) }
                guard let path else { return .missing(written) }
                return .file(root.appendingPathComponent(path))
            }.value
        case let .remote(_, store)?:
            guard let a = await store.attachments() else { return .failed(L("shell.attach.no_connection")) }
            switch await a.load(written, notePath: notePath) {
            case let .data(d, path, _): return .data(d, ext: (path as NSString).pathExtension)
            case let .missing(n): return .missing(n)
            case let .failed(m): return .failed(m)
            }
        case nil:
            return .missing(written)
        }
    }

    /// Book paths of the attachments of pane `leaf`'s book (the canvas
    /// "Imagem" picker; nil = the open book): files on disk, or the files
    /// API listing.
    func attachmentPaths(for leaf: PaneLeafID? = nil) async -> [String] {
        guard let book = projectBook(for: leaf) else { return [] }
        switch book.source {
        case let .local(root):
            return await Task.detached(priority: .userInitiated) { LocalFileList.shared.files(root, fresh: true) }.value
        case .remote:
            guard let a = await book.store.attachments(),
                  let list = try? await a.client.list() else { return [] }
            return list.map(\.path)
        case .none:
            return []
        }
    }

    // MARK: Upload

    /// Upload `data` named `name` into the open book's `attachments/`.
    func uploadAttachment(name: String, data: Data) async throws(AttachmentError) -> String {
        try await uploadAttachment(name: name, data: data, book: openProjectBook)
    }

    /// Upload `data` named `name` into `book`'s `attachments/` (deduped
    /// " 2", " 3"…): a cross-book pane uploads into its own book — its
    /// folder, or its account's files API under that book's role.
    /// Returns the book path, or throws with the pt-BR reason.
    func uploadAttachment(name: String, data: Data, book: ProjectBook) async throws(AttachmentError) -> String {
        switch book.source {
        case let .local(root):
            let path = try LocalAttachments.write(name: name, data: data, root: root)
            LocalFileList.shared.reset()
            return path
        case .remote:
            guard !book.store.selectedVaultIsMirror else { throw .forbidden("mirror_read_only") }
            guard can(NoteCapability.create, inBook: book.id) else { throw .forbidden("capability_missing") }
            guard let a = await book.store.attachments() else { throw .network(L("shell.attach.no_account")) }
            let path = try await a.client.upload(name: name, data: data)
            await a.invalidateList()
            return path
        case .none:
            throw .invalidPath
        }
    }

    /// The upload hook of pane `leaf`'s editor (its own book; nil when
    /// that book cannot be reached now — paste / drop then stay native).
    func attachmentUploader(for leaf: PaneLeafID?) -> EditorAttachmentUploader? {
        guard isCrossBook(leaf) else { return editorAttachmentUploader }
        guard let book = projectBook(for: leaf) else { return nil }
        return EditorAttachmentUploader { [weak self] name, data in
            guard let self else { return nil }
            do throws(AttachmentError) {
                return try await self.uploadAttachment(name: name, data: data, book: book)
            } catch {
                self.showToast(L("shell.attach.upload_failed", name, error.message), tone: .warning)
                return nil
            }
        }
    }

    /// The editor's upload hook: progress is the editor's placeholder;
    /// failures toast the reason.
    var editorAttachmentUploader: EditorAttachmentUploader {
        EditorAttachmentUploader { [weak self] name, data in
            guard let self else { return nil }
            do throws(AttachmentError) {
                return try await self.uploadAttachment(name: name, data: data)
            } catch {
                self.showToast(L("shell.attach.upload_failed", name, error.message), tone: .warning)
                return nil
            }
        }
    }
}
