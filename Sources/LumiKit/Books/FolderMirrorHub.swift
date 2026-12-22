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
    /// Notes that left and the person chose to send again.
    private var agreed: [String: Set<String>] = [:]
    /// Books the server asked to be left alone about, until then.
    private var paused: [String: (server: String, task: Task<Void, Never>)] = [:]
    /// The server asked for time (`Retry-After`): until when, or nil once it
    /// is over (main actor).
    public var onPause: ((String, Date?) -> Void)?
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

    /// The book's folder rules changed: the next pass asks for the whole
    /// list. Written down until one has.
    public func foldersChanged(_ bookID: String) {
        guard let target = resolve(bookID) else { return }
        target.release()
        let url = Self.owedURL(cacheDir, bookID)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data(UUID().uuidString.utf8).write(to: url, options: .atomic)
        trigger(bookID)
    }

    /// The person agreed to send the files of these notes as new ones
    /// (`FolderLeft.maySend`).
    public func sendAgain(_ bookID: String, noteIDs: Set<String>) {
        agreed[bookID, default: []].formUnion(noteIDs)
        trigger(bookID)
    }

    nonisolated static func owedURL(_ dir: URL, _ bookID: String) -> URL { dir.appendingPathComponent(bookID + ".mirror.relist") }

    /// Mirror this book now (or right after the pass in flight).
    public func trigger(_ bookID: String) {
        if let p = paused[bookID] {
            // Another server never asked for it.
            guard let now = resolve(bookID) else { return }
            now.release()
            if now.serverURL == p.server { return }
            p.task.cancel()
            paused[bookID] = nil
            onPause?(bookID, nil)
        }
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
        let dir = cacheDir, send = agreed.removeValue(forKey: bookID) ?? []
        Task { [weak self] in
            let result = await Self.runPass(dir: dir, bookID: bookID, target: target, agreed: send)
            let pause = await target.api.pause()
            self?.finished(bookID, result, server: target.serverURL, pause: pause)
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
        for p in paused.values { p.task.cancel() }
        paused = [:]
    }

    /// Wait until no pass is in flight (tests).
    public func idle() async {
        while !running.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    private func finished(_ bookID: String, _ result: Result<FolderMirrorStats, FolderMirrorError>, server: String, pause: TimeInterval) {
        running.remove(bookID)
        lastResult[bookID] = result
        onPass?(bookID, result)
        if pause > 0 {
            let waited = again.remove(bookID) != nil
            let task = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((pause + 1) * 1e9))
                guard !Task.isCancelled, let self else { return }
                self.paused[bookID] = nil
                self.onPause?(bookID, nil)
                self.trigger(bookID)
            }
            paused[bookID] = (server: server, task: task)
            onPause?(bookID, Date().addingTimeInterval(pause + 1))
            // The book may have changed servers during the pass.
            if waited { trigger(bookID) }
            return
        }
        if again.remove(bookID) != nil { trigger(bookID) }
    }

    nonisolated private static func runPass(dir: URL, bookID: String, target: Target, agreed: Set<String>) async -> Result<FolderMirrorStats, FolderMirrorError> {
        defer { target.release() }
        let cache = FolderMirrorCache.load(dir: dir, bookID: bookID, vaultID: target.vaultID, serverURL: target.serverURL)
        var start = cache
        // Never one that was hidden, whatever was asked.
        for id in agreed {
            if let l = start.left?[id], l.reason == .deleted || l.reason == .unknown { start.left?[id] = nil }
        }
        let owed = try? Data(contentsOf: owedURL(dir, bookID))
        let (out, result) = await FolderMirror.pass(root: target.root, api: target.api, cache: start, sendNew: target.sendNew, relist: owed != nil)
        // The cache as far as the pass got, even when it stopped.
        var saved = true
        if out != cache {
            do { try out.save(dir: dir, bookID: bookID) } catch { saved = false }
        }
        // Not before the cache says what came of it, and not when the rules
        // changed again meanwhile.
        if saved, case .success = result, let owed, (try? Data(contentsOf: owedURL(dir, bookID))) == owed {
            try? FileManager.default.removeItem(at: owedURL(dir, bookID))
        }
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
