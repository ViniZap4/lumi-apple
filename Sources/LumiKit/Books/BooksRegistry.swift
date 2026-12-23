import Foundation
import Observation

/// Apple side of the shared book registry (SPEC-LIVROS §2.3, item A2).
///
/// `books.yaml` is the canonical list (shared with the TUI); folder
/// bookmarks live in a `BookBookmarkStore`; the active book is per device in
/// `UserDefaults['lumi.activeBookID']`. Every mutation re-reads the file
/// first so a concurrent TUI write is merged instead of clobbered, then
/// writes atomically.
@Observable
@MainActor
public final class BooksRegistry {
    public static let activeBookKey = "lumi.activeBookID"
    public static let pendingSlugsKey = "lumi.books.pendingSlugs.v1"
    public static let dismissedVaultsKey = "lumi.books.dismissedVaults.v1"
    public static let noticesShownKey = "lumi.books.federationNoticeShown.v1"
    public static let onboardingKey = "lumi.onboarding.books.v1"

    public private(set) var books: [Book] = []
    /// Non-nil when the file can't be safely rewritten (newer `version`, or
    /// unparseable). Mutations are refused while set.
    public private(set) var readOnlyReason: String?
    /// The list came from a file read whole: a book that is not in it is
    /// gone. After a failed read it only means "unknown".
    public private(set) var isWhole = false
    public private(set) var activeBookID: String?

    @ObservationIgnored public let fileURL: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let bookmarks: BookBookmarkStore
    @ObservationIgnored private let now: () -> Date
    /// Preserved verbatim (TUI-only field).
    @ObservationIgnored private var tuiActive: String?
    /// The keys of the file this version does not know, as they are on disk.
    @ObservationIgnored private var fileExtra = ""
    @ObservationIgnored private var lastWrittenText: String?
    @ObservationIgnored private var watcher: DirectoryWatcher?

    public init(
        fileURL: URL = ConfigPaths.books,
        defaults: UserDefaults = .standard,
        bookmarks: BookBookmarkStore,
        now: @escaping () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.bookmarks = bookmarks
        self.now = now
        self.activeBookID = defaults.string(forKey: Self.activeBookKey)
    }

    // MARK: Read

    public var fileExists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// Re-read `books.yaml`. Cheap; call on app activation.
    public func reload() {
        isWhole = false
        guard let data = try? Data(contentsOf: fileURL), let text = String(data: data, encoding: .utf8) else {
            if !fileExists { books = []; tuiActive = nil; fileExtra = ""; readOnlyReason = nil } else { readOnlyReason = L("books.registry.unreadable", "UTF-8") }
            return
        }
        do {
            let doc = try BooksFile.decode(text)
            // lumi always writes the list. Without it the file is blank or
            // was cut short: it may still be recovered, and the other
            // programs would lose their books, so it stays as it is.
            guard doc.hasList else { readOnlyReason = L("books.registry.damaged"); return }
            isWhole = doc.unreadRows == 0
            books = doc.books
            tuiActive = doc.active
            fileExtra = doc.extra
            // Writing would drop the rows, or the keys, we could not read.
            let path = (fileURL.path as NSString).abbreviatingWithTildeInPath
            readOnlyReason = !isWhole ? L("books.registry.unread_rows", path, doc.unreadLine)
                : doc.unkeptLine > 0 ? L("books.registry.unkept", path, doc.unkeptLine) : nil
            lastWrittenText = text
        } catch .unsupportedVersion(let v) {
            readOnlyReason = L("books.registry.newer", v)
            if let lenient = try? BooksFile.decode(text.replacingOccurrences(of: "version: \(v)", with: "version: 1")), lenient.hasList {
                books = lenient.books
            }
        } catch {
            readOnlyReason = L("books.registry.unreadable", "\(error)")
        }
    }

    public func book(_ id: String) -> Book? { books.first { $0.id == id } }

    public func book(vaultID: String) -> Book? {
        books.first { $0.kind == .bound && $0.vaultID == vaultID }
    }

    /// Active book; falls back to the lowest `sort` when unset or stale.
    public var activeBook: Book? {
        if let id = activeBookID, let b = book(id) { return b }
        return books.min(by: Book.registryOrder)
    }

    public var switcherGroups: [BookSwitcherOrder.Group] { BookSwitcherOrder.groups(books) }

    /// Books reachable by ⌃⌘1–9, in switcher order.
    public var shortcutBooks: [Book] { Array(BookSwitcherOrder.flattened(books).prefix(9)) }

    public var nextSort: Int { (books.map(\.sort).max() ?? 0) + 10 }

    // MARK: Migration

    /// Import VaultRecord rows + `vaults.yaml` into a fresh `books.yaml`.
    /// No-op when the file already exists. Returns true when it wrote.
    @discardableResult
    public func importIfNeeded(
        records: [LegacyVaultSnapshot],
        vaultsYAML: URL = ConfigPaths.vaults,
        readVaultID: (String) -> String? = BooksMigration.serverVaultID(inFolder:)
    ) -> Bool {
        guard !fileExists else { reload(); return false }
        return withFileLock { importLocked(records: records, vaultsYAML: vaultsYAML, readVaultID: readVaultID) }
    }

    private func importLocked(records: [LegacyVaultSnapshot], vaultsYAML: URL,
                              readVaultID: (String) -> String?) -> Bool {
        guard !fileExists else { reload(); return false }
        let legacy = FileManager.default.fileExists(atPath: vaultsYAML.path)
            ? VaultRegistry(fileURL: vaultsYAML).entries() : []
        let result = BooksMigration.migrate(records: records, vaultsYAML: legacy, readVaultID: readVaultID, now: now())
        for (id, data) in result.bookmarks { bookmarks.setBookmark(data, for: id) }
        var pending = pendingSlugs
        pending.merge(result.pendingSlugs) { _, new in new }
        pendingSlugs = pending
        books = result.document.books
        guard write() else { return false }
        if activeBookID == nil, let first = books.first { setActiveID(first.id) }
        return true
    }

    // MARK: Mutations

    /// Re-read, mutate, write. Returns false (and changes nothing) when the
    /// registry is read-only or the write fails. The keys this version does
    /// not know, and the rows another program keeps, stay as they are on disk
    /// whatever `body` does.
    @discardableResult
    public func mutate(_ body: (inout [Book]) -> Void) -> Bool {
        withFileLock {
            reload()
            guard readOnlyReason == nil else { return false }
            var copy = books
            body(&copy)
            let previous = books
            let onDisk = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for i in copy.indices {
                let old = onDisk[copy[i].id]
                copy[i].extra = old?.extra ?? ""
                copy[i].keeper = old?.keeper
                copy[i].disclosure?.extra = old?.disclosure?.extra ?? ""
            }
            let theirs = previous.filter(\.isKeptElsewhere)
            if !theirs.isEmpty {
                let ids = Set(theirs.map(\.id))
                copy.removeAll { ids.contains($0.id) }
                copy += theirs
            }
            books = copy.sorted(by: Book.registryOrder)
            if write() { return true }
            books = previous
            return false
        }
    }

    /// Exclusive `flock` on the sibling `books.yaml.lock` (same scheme as
    /// `accounts.yaml.lock`), so the re-read and the write are one critical
    /// section against any other locking writer. Bounded wait; proceeds
    /// unlocked rather than hanging the main thread.
    private func withFileLock<T>(_ body: () -> T) -> T {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let lockPath = fileURL.path + ".lock"
        let fd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(5)
        var locked = false
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { locked = true; break }
            guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else { break }
            usleep(2_000)
        }
        defer { if locked { flock(fd, LOCK_UN) } }
        return body()
    }

    /// Folders of the list that another program keeps (§2.3.1).
    public var keptElsewhere: [MirrorKeeper.Row] {
        books.compactMap { b in
            guard b.isKeptElsewhere, let path = b.path else { return nil }
            return MirrorKeeper.Row(keeper: b.keeper ?? "", path: path)
        }
    }

    /// Why this row is not changed here, when another program keeps it.
    public func keptElsewhereReason(_ id: String) -> String? {
        guard let b = book(id), b.isKeptElsewhere else { return nil }
        return L("books.keeper.row", MirrorKeeper.name(b.keeper ?? ""))
    }

    private func isOthers(_ id: String) -> Bool { book(id)?.isKeptElsewhere == true }

    // MARK: Watch

    /// Reload when the TUI (or anything else) rewrites `books.yaml`.
    public func startWatching() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let w = DirectoryWatcher(url: dir) { [weak self] in
            Task { @MainActor in self?.reloadIfChanged() }
        }
        w.start()
        watcher = w
    }

    public func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    /// Reload only when the on-disk text differs from what we last read or
    /// wrote (directory events also fire for our own writes and the lock).
    public func reloadIfChanged() {
        guard let data = try? Data(contentsOf: fileURL), let text = String(data: data, encoding: .utf8),
              text != lastWrittenText else { return }
        reload()
    }

    @discardableResult
    public func addLocal(name: String, path: String?, bookmark: Data?) -> Book? {
        let book = Book(id: UUID().uuidString.lowercased(), name: name, kind: .local,
                        path: path.map(encodeHomeRelative), sort: nextSort, addedAt: now())
        guard mutate({ $0.append(book) }) else { return nil }
        if let bookmark { bookmarks.setBookmark(bookmark, for: book.id) }
        return book
    }

    @discardableResult
    public func addBound(name: String, account: AccountKey, vaultID: UUID, path: String? = nil) -> Book? {
        let vid = vaultID.uuidString.lowercased()
        if let existing = book(vaultID: vid) { return existing }
        let book = Book(id: vid, name: name, kind: .bound, serverURL: account.serverURL, account: account.username,
                        vaultID: vid, path: path.map(encodeHomeRelative), sort: nextSort, addedAt: now())
        var dismissed = dismissedVaultIDs
        dismissed.remove(vid)
        dismissedVaultIDs = dismissed
        return mutate({ $0.append(book) }) ? book : nil
    }

    /// Local rename. Bound books are renamed on the server (PATCH, needs
    /// `vault.manage`) and the cache updated via `updateCachedName`.
    @discardableResult
    public func rename(_ id: String, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isOthers(id) else { return false }
        return mutate { books in
            if let i = books.firstIndex(where: { $0.id == id }) { books[i].name = trimmed }
        }
    }

    public func updateCachedName(_ id: String, to name: String) {
        guard let b = book(id), b.name != name, !name.isEmpty else { return }
        rename(id, to: name)
    }

    /// "Remover da lista": drops the row (and bookmark). Never touches the
    /// server. A bound book's vault is remembered as dismissed so the next
    /// listing doesn't re-add it.
    @discardableResult
    public func remove(_ id: String) -> Bool {
        guard !isOthers(id) else { return false }
        let vid = book(id)?.vaultID
        guard mutate({ $0.removeAll { $0.id == id } }), book(id) == nil else { return false }
        bookmarks.removeBookmark(for: id)
        if let vid {
            var dismissed = dismissedVaultIDs
            dismissed.insert(vid)
            dismissedVaultIDs = dismissed
        }
        var pending = pendingSlugs
        pending[id] = nil
        pendingSlugs = pending
        if activeBookID == id { setActiveID(nil) }
        return true
    }

    /// "Desligar": with a folder the book becomes local (server intact);
    /// without one it is removed from the list.
    @discardableResult
    public func unlink(_ id: String) -> Bool {
        guard let b = book(id), b.kind == .bound, !b.isKeptElsewhere else { return false }
        if b.path == nil && bookmarks.bookmark(for: id) == nil { return remove(id) }
        let ok = mutate { books in
            guard let i = books.firstIndex(where: { $0.id == id }) else { return }
            books[i].kind = .local
            books[i].serverURL = nil
            books[i].account = nil
            books[i].vaultID = nil
        }
        return ok && !isOthers(id)
    }

    /// Persist a new order (ids in desired order); sorts become 10, 20, …
    @discardableResult
    public func reorder(_ ids: [String]) -> Bool {
        mutate { books in
            var position: [String: Int] = [:]
            for (i, id) in ids.enumerated() { position[id] = (i + 1) * 10 }
            var tail = (ids.count + 1) * 10
            for i in books.indices.sorted(by: { Book.registryOrder(books[$0], books[$1]) }) {
                if let p = position[books[i].id] {
                    books[i].sort = p
                } else {
                    books[i].sort = tail
                    tail += 10
                }
            }
        }
    }

    /// "Trocar servidor": rebinding resets the per-server cursor (the
    /// caller's feed store drops it) but keeps any local Y.Docs.
    @discardableResult
    public func switchServer(_ id: String, to account: AccountKey) -> Bool {
        guard !isOthers(id) else { return false }
        let ok = mutate { books in
            guard let i = books.firstIndex(where: { $0.id == id }), books[i].kind == .bound else { return }
            books[i].serverURL = account.serverURL
            books[i].account = account.username
        }
        return ok && !isOthers(id)
    }

    /// "Religar": attach a server vault id to an incomplete bound book.
    @discardableResult
    public func relink(_ id: String, to account: AccountKey, vaultID: UUID) -> Bool {
        let vid = vaultID.uuidString.lowercased()
        guard !isOthers(id), book(vaultID: vid) == nil || book(vaultID: vid)?.id == id else { return false }
        let ok = mutate { books in
            guard let i = books.firstIndex(where: { $0.id == id }) else { return }
            books[i].kind = .bound
            books[i].serverURL = account.serverURL
            books[i].account = account.username
            books[i].vaultID = vid
        }
        if ok, !isOthers(id) {
            var pending = pendingSlugs
            pending[id] = nil
            pendingSlugs = pending
        }
        return ok && !isOthers(id)
    }

    /// "Ligar a um servidor" (SPEC-LIVROS-SERVIDORES §2.2 step 6): the local
    /// folder becomes the bound copy of `vaultID` and the accepted disclosure
    /// (§3.4, counts only) is recorded. Refused when another list entry
    /// already holds that vault.
    @discardableResult
    public func bindLinked(_ id: String, account: AccountKey, vaultID: UUID, name: String,
                           disclosure: BookDisclosure?) -> Bool {
        let vid = vaultID.uuidString.lowercased()
        guard !isOthers(id), book(vaultID: vid) == nil || book(vaultID: vid)?.id == id else { return false }
        let ok = mutate { books in
            guard let i = books.firstIndex(where: { $0.id == id }) else { return }
            books[i].kind = .bound
            books[i].serverURL = account.serverURL
            books[i].account = account.username
            books[i].vaultID = vid
            if !name.isEmpty { books[i].name = name }
            if let disclosure { books[i].disclosure = disclosure }
        }
        if ok, !isOthers(id) {
            var dismissed = dismissedVaultIDs
            dismissed.remove(vid)
            dismissedVaultIDs = dismissed
        }
        return ok && !isOthers(id)
    }

    public func setActive(_ id: String) {
        setActiveID(id)
        mutate { books in
            if let i = books.firstIndex(where: { $0.id == id }) { books[i].lastOpenedAt = now() }
        }
    }

    private func setActiveID(_ id: String?) {
        activeBookID = id
        if let id { defaults.set(id, forKey: Self.activeBookKey) } else { defaults.removeObject(forKey: Self.activeBookKey) }
    }

    /// Apply a reconcile pass (new books, resolved slugs, cached names).
    /// Returns the result's notices that haven't been shown yet.
    @discardableResult
    public func apply(_ result: ReconcileResult) -> [FederationNotice] {
        if result.books != books {
            let target = result.books
            let targetIDs = Set(target.map(\.id))
            let dropped = Set(books.map(\.id)).subtracting(targetIDs)
            mutate { fresh in
                // Merge onto the freshly re-read list: rows produced by the
                // reconcile win, rows the TUI added meanwhile stay, rows the
                // reconcile collapsed (duplicates) go.
                var merged = fresh.filter { !targetIDs.contains($0.id) && !dropped.contains($0.id) }
                merged.append(contentsOf: target)
                fresh = merged
            }
        }
        if !result.resolvedSlugs.isEmpty {
            var pending = pendingSlugs
            for id in result.resolvedSlugs { pending[id] = nil }
            pendingSlugs = pending
        }
        var shown = Set(defaults.stringArray(forKey: Self.noticesShownKey) ?? [])
        let fresh = result.notices.filter { !shown.contains($0.bookID) }
        for n in fresh { shown.insert(n.bookID) }
        defaults.set(shown.sorted(), forKey: Self.noticesShownKey)
        return fresh
    }

    // MARK: Side state

    public var pendingSlugs: [String: String] {
        get { (defaults.dictionary(forKey: Self.pendingSlugsKey) as? [String: String]) ?? [:] }
        set { defaults.set(newValue, forKey: Self.pendingSlugsKey) }
    }

    public var dismissedVaultIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.dismissedVaultsKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.dismissedVaultsKey) }
    }

    public var onboardingShown: Bool {
        get { defaults.bool(forKey: Self.onboardingKey) }
        set { defaults.set(newValue, forKey: Self.onboardingKey) }
    }

    // MARK: Write

    @discardableResult
    private func write() -> Bool {
        var doc = BooksDocument(version: BooksFile.currentVersion, active: tuiActive, books: books)
        doc.extra = fileExtra
        let text = BooksFile.encode(doc)
        if text == lastWrittenText && fileExists { return true }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(text.utf8).write(to: fileURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            lastWrittenText = text
            return true
        } catch {
            return false
        }
    }
}
