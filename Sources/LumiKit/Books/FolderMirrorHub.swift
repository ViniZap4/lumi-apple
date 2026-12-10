import Foundation

/// Runs `FolderMirror` passes for every bound book that has a local folder
/// (LUMI-254): one pass at a time per book (a trigger during a pass queues
/// exactly one more), the cache in `<Caches>/lumi/books/<id>.mirror.json`,
/// and a folder watcher per book so new files are sent on the next pass
/// (SPEC-LIVROS-SERVIDORES §3.3). The host decides what a book resolves to
/// (folder access, account client) and when to trigger (catch-up, launch).
@MainActor
public final class FolderMirrorHub {
    /// What one pass needs. `release` ends the folder's security scope.
    public struct Target: Sendable {
        public var root: URL
        public var api: any FolderMirrorAPI
        public var vaultID: String
        public var serverURL: String
        public var sendNew: Bool
        public var release: @Sendable () -> Void

        public init(root: URL, api: any FolderMirrorAPI, vaultID: String, serverURL: String, sendNew: Bool,
                    release: @escaping @Sendable () -> Void = {}) {
            self.root = root
            self.api = api
            self.vaultID = vaultID
            self.serverURL = serverURL
            self.sendNew = sendNew
            self.release = release
        }
    }

    public let cacheDir: URL
    private let resolve: (String) -> Target?
    private let watchDebounce: TimeInterval
    private var running: Set<String> = []
    private var again: Set<String> = []
    private var watchers: [String: BookFolderWatcher] = [:]
    public private(set) var lastResult: [String: Result<FolderMirrorStats, FolderMirrorError>] = [:]
    /// After every pass (main actor).
    public var onPass: ((String, Result<FolderMirrorStats, FolderMirrorError>) -> Void)?

    public init(cacheDir: URL = LinkJob.defaultCacheDir(), watchDebounce: TimeInterval = 2,
                resolve: @escaping (String) -> Target?) {
        self.cacheDir = cacheDir
        self.watchDebounce = watchDebounce
        self.resolve = resolve
    }

    public var watchedBooks: Set<String> { Set(watchers.keys) }
    public func isRunning(_ bookID: String) -> Bool { running.contains(bookID) }

    /// Mirror this book now (or right after the pass in flight).
    public func trigger(_ bookID: String) {
        if running.contains(bookID) {
            again.insert(bookID)
            return
        }
        guard let target = resolve(bookID) else {
            unwatch(bookID)
            return
        }
        watch(bookID, root: target.root)
        running.insert(bookID)
        let dir = cacheDir
        Task { [weak self] in
            let result = await Self.runPass(dir: dir, bookID: bookID, target: target)
            self?.finished(bookID, result)
        }
    }

    /// Keep exactly these books mirrored: stop the rest, pass the listed ones.
    public func sync(bookIDs: [String]) {
        let keep = Set(bookIDs)
        for id in watchers.keys where !keep.contains(id) { unwatch(id) }
        for id in bookIDs { trigger(id) }
    }

    public func stopAll() {
        for id in Array(watchers.keys) { unwatch(id) }
    }

    /// Wait until no pass is in flight (tests).
    public func idle() async {
        while !running.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    private func finished(_ bookID: String, _ result: Result<FolderMirrorStats, FolderMirrorError>) {
        running.remove(bookID)
        lastResult[bookID] = result
        onPass?(bookID, result)
        if again.remove(bookID) != nil { trigger(bookID) }
    }

    nonisolated private static func runPass(dir: URL, bookID: String, target: Target) async -> Result<FolderMirrorStats, FolderMirrorError> {
        defer { target.release() }
        let cache = FolderMirrorCache.load(dir: dir, bookID: bookID, vaultID: target.vaultID, serverURL: target.serverURL)
        let (out, result) = await FolderMirror.pass(root: target.root, api: target.api, cache: cache, sendNew: target.sendNew)
        // The cache as far as the pass got, even when it stopped.
        if out != cache { try? out.save(dir: dir, bookID: bookID) }
        return result
    }

    private func watch(_ bookID: String, root: URL) {
        let std = root.standardizedFileURL.resolvingSymlinksInPath()
        if let w = watchers[bookID], w.root == std { return }
        unwatch(bookID)
        let w = BookFolderWatcher(root: root, debounce: watchDebounce) { [weak self] _ in self?.trigger(bookID) }
        if w.start() { watchers[bookID] = w }
    }

    private func unwatch(_ bookID: String) {
        watchers.removeValue(forKey: bookID)?.stop()
    }
}
