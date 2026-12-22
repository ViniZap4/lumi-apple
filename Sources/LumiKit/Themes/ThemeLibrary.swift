import Foundation
import Observation

/// The person's own themes (docs/SPEC-THEMES.md §8): the folder shared with
/// the terminal, kept up to date while the app runs. A bad file is reported
/// in the lists and never stops anything.
@Observable
@MainActor
public final class ThemeLibrary {
    /// The app's. Empty until `start()`, so nothing else reads the folder.
    public static let shared = ThemeLibrary(folder: ThemeFolder(ConfigPaths.themes))

    public let folder: ThemeFolder
    private var items: [ThemeFolder.Item] = []

    @ObservationIgnored private var started = false
    @ObservationIgnored private var found: [ExactText: ThemeInfo?] = [:]
    @ObservationIgnored private var listed: [ThemeEntry]?
    @ObservationIgnored private var named: ThemeNames?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var waiting = false
    @ObservationIgnored private var events: FileEvents?
    @ObservationIgnored private var watched = ThemeFolder.Watched()
    @ObservationIgnored private let queue = DispatchQueue(label: "lumi.themes", qos: .utility)

    public init(folder: ThemeFolder) { self.folder = folder }

    /// The longest the first frame waits for the themes in use. The folder,
    /// or what its links lead to, may be on a slow disk: the frame is then
    /// drawn without them and they come with the rest.
    static let firstWait = DispatchTimeInterval.milliseconds(50)

    /// Reads the themes in use, so that the first frame has them. The other
    /// files are read after it, and the folder is followed from then on.
    /// Nothing here touches the disk on the main thread.
    public func start(using ids: Set<String> = []) { start(using: ids) { $0.read(using: $1) } }

    func start(using ids: Set<String>, first read: @escaping @Sendable (ThemeFolder, Set<String>) -> [ThemeFolder.Item]) {
        guard !started else { return }
        started = true
        if !ids.isEmpty {
            let first = First()
            DispatchQueue.global(qos: .userInteractive).async { [folder] in first.put(read(folder, ids)) }
            take(first.take(within: Self.firstWait))
        }
        refresh()
    }

    private func take(_ new: [ThemeFolder.Item]) {
        (found, listed, named) = ([:], nil, nil)
        items = new
    }

    private final class First: @unchecked Sendable {
        private let lock = NSLock(), done = DispatchSemaphore(value: 0)
        private var items: [ThemeFolder.Item] = []

        func put(_ l: [ThemeFolder.Item]) {
            lock.withLock { items = l }
            done.signal()
        }

        func take(within t: DispatchTimeInterval) -> [ThemeFolder.Item] {
            _ = done.wait(timeout: .now() + t)
            return lock.withLock { items }
        }
    }

    // MARK: Themes

    /// Every file, in byte order: themes and files with errors.
    public var entries: [ThemeEntry] {
        let items = items
        if let listed { return listed }
        let l = ThemeFiles.marked(items.map(\.entry))
        listed = l
        return l
    }

    /// The themes to choose from: the person's, then lumi's that no file
    /// stands in for.
    public var themes: [ThemeInfo] {
        let own = entries.filter { $0.shadowedBy == nil }.compactMap(\.theme)
        let ids = Set(own.map { ExactText($0.id) })
        return own + ThemeCatalog.all.filter { !ids.contains(ExactText($0.id)) }
    }

    /// The names of all of them, to tell apart two with the same one.
    public var names: ThemeNames {
        let own = entries.compactMap(\.theme)
        if let named { return named }
        let n = ThemeNames(ThemeCatalog.all + own)
        named = n
        return n
    }

    /// The theme `id` names: a file, then a built-in.
    public func theme(_ id: String) -> ThemeInfo? {
        let items = items, key = ExactText(id)
        if let hit = found[key] { return hit ?? ThemeCatalog.theme(id) }
        let own = items.last { ($0.kept?.id ?? $0.read.file?.id).map(ExactText.init) == key && $0.id != nil }?.entry.theme
        found[key] = .some(own)
        return own ?? ThemeCatalog.theme(id)
    }

    // MARK: Following the folder

    /// Looks at the folder again, off the main thread; only files that
    /// changed are read.
    public func refresh() {
        guard started else { return }
        guard reading == nil else { again = true; return }
        let tell: @Sendable () -> Void = { [weak self] in Task { @MainActor in self?.changed() } }
        reading = Task { [folder, items, watched, queue, isFollowing = events != nil] in
            let look = await Task.detached(priority: .userInitiated) { () -> Look in
                // Followed first, so that nothing is written unseen between
                // the two. Links are followed here, off the main thread.
                let w = folder.watched(), isNew = w != watched || !isFollowing
                let events = isNew && !w.paths.isEmpty ? FileEvents(paths: w.paths, queue: queue) { if w.concerns($0) { tell() } } : nil
                return Look(items: folder.read(after: items), watched: w, isNew: isNew, events: events)
            }.value
            if look.items != self.items {
                take(look.items)
            }
            if look.isNew { (self.watched, events) = (look.watched, look.events) }
            reading = nil
            if again { again = false; refresh() }
        }
    }

    /// Waits until what was asked for has been read.
    func settle() async { while let t = reading { await t.value } }

    private struct Look: Sendable {
        var items: [ThemeFolder.Item]
        var watched: ThemeFolder.Watched
        /// Other places to follow than before, with their events.
        var isNew: Bool
        var events: FileEvents?
    }

    /// A burst of writes is one read, soon after its first.
    private func changed() {
        guard !waiting else { return }
        waiting = true
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            waiting = false
            refresh()
        }
    }

    // MARK: Adding

    public enum AddError: Error, Equatable { case full, tooLarge, failed }

    private func isTaken(_ id: String, _ named: Set<String>) -> Bool {
        ThemeFiles.isTaken(id, entries: entries, named: named) || folder.hasFile(id)
    }

    /// The ids the themes of `draft` would be saved under. `named`: those
    /// the theme settings name, which a new theme never gets.
    public func ids(for draft: ThemeDraft, named: Set<String>) -> [String] {
        var ids: [String] = []
        for t in draft.themes { ids.append(ThemeFiles.freeID(t.theme.id) { ids.contains($0) || isTaken($0, named) }) }
        return ids
    }

    /// Saves the themes of `draft`. It never takes the place of another
    /// theme and never puts one in use.
    public func add(_ draft: ThemeDraft, named: Set<String>) async throws(AddError) -> [ThemeInfo] {
        start()
        refresh()
        await settle()
        guard folder.list().count + draft.themes.count <= ThemeFiles.maxFiles else { throw .full }
        var named = named
        while true {
            let ids = ids(for: draft, named: named)
            do throws(WriteError) {
                try write(draft, ids)
                refresh()
                await settle()
                return ids.compactMap(theme)
            } catch {
                switch error {
                // The terminal, or another window, was quicker: every id is
                // chosen again, because the themes of a file name each other.
                case let .taken(id): named.insert(id)
                case let .add(e): throw e
                }
            }
        }
    }

    private enum WriteError: Error { case taken(String), add(AddError) }

    /// Writes the themes of a file together or not at all.
    private func write(_ draft: ThemeDraft, _ ids: [String]) throws(WriteError) {
        let renamed = Dictionary(zip(draft.themes.map(\.theme.id), ids), uniquingKeysWith: { $1 })
        var texts: [Data] = []
        do throws(AddError) {
            for (t, id) in zip(draft.themes, ids) { texts.append(try t.data(id: id, renamed: renamed)) }
        } catch { throw .add(error) }
        var saved: [(id: String, inode: ino_t)] = []
        for (data, id) in zip(texts, ids) {
            do throws(ThemeFolder.SaveError) {
                let inode = try folder.save(data, id: id)
                saved.append((id, inode))
            } catch {
                for s in saved { folder.remove(s.id, inode: s.inode) }
                throw error == .taken ? .taken(id) : .add(.failed)
            }
        }
    }
}
