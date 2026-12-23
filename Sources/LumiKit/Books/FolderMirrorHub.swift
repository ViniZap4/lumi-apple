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
        /// Folders of the list that other programs keep.
        public var others: [MirrorKeeper.Row]
        public var release: @Sendable () -> Void

        public init(root: URL, api: any FolderMirrorAPI, vaultID: String, serverURL: String, sendNew: Bool,
                    others: [MirrorKeeper.Row] = [], release: @escaping @Sendable () -> Void = {}) {
            self.root = root
            self.api = api
            self.vaultID = vaultID
            self.serverURL = serverURL
            self.sendNew = sendNew
            self.others = others
            self.release = release
        }
    }

    public let cacheDir: URL
    /// Where what may not be sent back is written down.
    public let memoryDir: URL
    private let resolve: (String) -> Target?
    private let watchDebounce: TimeInterval
    private var running: Set<String> = []
    private var again: Set<String> = []
    /// Forgotten while a pass was running, which would write them again;
    /// whether the memory goes too.
    private var forgotten: [String: Bool] = [:]
    /// What the person agreed to send, for the very next pass and no other.
    private var agreed: [String: Set<FolderLeft>] = [:]
    /// Not all of it was sent, and nothing will be by itself (main actor).
    public var onNotSent: ((String) -> Void)?
    /// A pass for temporary names that were too young.
    private var later: [String: Task<Void, Never>] = [:]
    var laterDelay = TimeInterval(BookFiles.tempAge + 10)
    /// Books the server asked to be left alone about, until then.
    private var paused: [String: (server: String, task: Task<Void, Never>)] = [:]
    /// The server asked for time (`Retry-After`): until when, or nil once it
    /// is over (main actor).
    public var onPause: ((String, Date?) -> Void)?
    private var watchers: [String: BookFolderWatcher] = [:]
    public private(set) var lastResult: [String: Result<FolderMirrorStats, FolderMirrorError>] = [:]
    /// After every pass (main actor).
    public var onPass: ((String, Result<FolderMirrorStats, FolderMirrorError>) -> Void)?

    /// `memoryDir`: `cacheDir` when nil.
    public init(cacheDir: URL = LinkJob.defaultCacheDir(), memoryDir: URL? = nil, watchDebounce: TimeInterval = 2,
                resolve: @escaping (String) -> Target?) {
        self.cacheDir = cacheDir
        self.memoryDir = memoryDir ?? cacheDir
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

    /// The person agreed to send these files as new notes, as they were
    /// listed (`FolderLeft.maySend`). It holds for one pass.
    public func sendAgain(_ bookID: String, files: [FolderLeft]) {
        agreed[bookID, default: []].formUnion(files)
        trigger(bookID)
        dropUnused(bookID)
    }

    /// With no pass coming now, what was agreed is over.
    private func dropUnused(_ bookID: String) {
        guard !running.contains(bookID), agreed.removeValue(forKey: bookID) != nil else { return }
        onNotSent?(bookID)
    }

    nonisolated static func owedURL(_ dir: URL, _ bookID: String) -> URL { dir.appendingPathComponent(bookID + ".mirror.relist") }

    /// The account signed out, or the book left: its records leave this
    /// device. `memory`: the folder is not the book's any more, so what may
    /// not be sent to it goes as well. After a sign-out that stays, or
    /// signing in again would send a hidden note's file as a new one.
    public func forget(_ bookID: String, memory: Bool) {
        unwatch(bookID)
        again.remove(bookID)
        agreed[bookID] = nil
        lastResult[bookID] = nil
        if let p = paused.removeValue(forKey: bookID) {
            p.task.cancel()
            onPause?(bookID, nil)
        }
        if running.contains(bookID) {
            forgotten[bookID] = memory || forgotten[bookID] == true
        } else {
            FolderMirrorCache.erase(dir: cacheDir, memory: memoryDir, bookID: bookID, withMemory: memory)
        }
    }

    /// What may not be sent to a book stays for as long as the book is bound
    /// to its server, whoever is signed in and whether or not the account is
    /// listed: added again, it would send a hidden note's file as a new one.
    /// A list that was not read whole says nothing about who left.
    public static func keepsMemory(_ books: BooksRegistry, _ bookID: String) -> Bool {
        !books.isWhole || books.book(bookID)?.kind == .bound
    }

    /// Records of books that left while the app was closed, and of accounts
    /// that did (`signedOut`, by book). Call before the first pass, with a
    /// book list that was read whole.
    public func sweep(listed: Set<String>, signedOut: Set<String> = []) {
        for id in signedOut.intersection(listed) { forget(id, memory: false) }
        for dir in Set([cacheDir, memoryDir]) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                guard let end = [".mirror.json", ".memory.json"].first(where: name.hasSuffix) else { continue }
                let id = String(name.dropLast(end.count))
                if !id.isEmpty, !listed.contains(id) { forget(id, memory: true) }
            }
        }
    }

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
        let dir = cacheDir, memory = memoryDir, send = agreed.removeValue(forKey: bookID) ?? []
        Task { [weak self] in
            let result = await Self.runPass(dir: dir, memory: memory, bookID: bookID, target: target, agreed: send)
            let pause = await target.api.pause()
            self?.finished(bookID, result, agreed: send, server: target.serverURL, pause: pause)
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
        for t in later.values { t.cancel() }
        (paused, later, agreed) = ([:], [:], [:])
    }

    /// Wait until no pass is in flight (tests).
    public func idle() async {
        while !running.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    private func finished(_ bookID: String, _ result: Result<FolderMirrorStats, FolderMirrorError>, agreed sent: Set<FolderLeft>, server: String, pause: TimeInterval) {
        running.remove(bookID)
        if let all = forgotten.removeValue(forKey: bookID) {
            FolderMirrorCache.erase(dir: cacheDir, memory: memoryDir, bookID: bookID, withMemory: all)
            if again.remove(bookID) != nil { trigger(bookID) }
            return
        }
        lastResult[bookID] = result
        onPass?(bookID, result)
        if !sent.isEmpty {
            let left = (try? result.get()).map { Set($0.left.map(\.path)) }
            if left.map({ l in sent.contains { l.contains($0.path) } }) ?? true { onNotSent?(bookID) }
        }
        if case let .success(st) = result, st.hasYoungTemps, later[bookID] == nil {
            let delay = laterDelay
            later[bookID] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                self.later[bookID] = nil
                self.trigger(bookID)
            }
        }
        defer { dropUnused(bookID) }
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

    nonisolated private static func runPass(dir: URL, memory: URL, bookID: String, target: Target, agreed: Set<FolderLeft>) async -> Result<FolderMirrorStats, FolderMirrorError> {
        defer { target.release() }
        if let found = MirrorKeeper.other(target.root, rows: target.others, deep: false) { return .failure(.otherKeeper(found)) }
        let cache = FolderMirrorCache.load(dir: dir, memory: memory, bookID: bookID, vaultID: target.vaultID, serverURL: target.serverURL)
        let owed = try? Data(contentsOf: owedURL(dir, bookID))
        let (out, result) = await FolderMirror.pass(root: target.root, api: target.api, cache: cache, sendNew: target.sendNew, relist: owed != nil, agreed: agreed) {
            try $0.save(dir: dir, memory: memory, bookID: bookID)
        }
        // The cache as far as the pass got, even when it stopped.
        var saved = true
        if out != cache {
            do { try out.save(dir: dir, memory: memory, bookID: bookID) } catch { saved = false }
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
        later.removeValue(forKey: bookID)?.cancel()
    }
}
