import Foundation

/// The person's themes on disk (docs/SPEC-THEMES.md §8.3). The files come
/// from anyone: a bounded read of regular files only, and a name written
/// here comes only from a checked id. Nothing is logged: a theme's name can
/// say something about the person.
public struct ThemeFolder: Sendable {
    public let url: URL
    public init(_ url: URL) { self.url = url }

    /// One file as last read. Its colours are worked out only when asked for.
    struct Item: Equatable, Sendable {
        var name: String
        var stamp: String
        var read: ThemeReader.Result
        /// The last version that was a theme, when the file no longer is one.
        var kept: ThemeInfo?

        /// The id its theme has; nil with no theme.
        var id: String? { entry.theme?.id }

        var entry: ThemeEntry {
            var e = ThemeFiles.entry(name, read)
            guard e.theme == nil, let kept else { return e }
            (e.theme, e.isStale) = (kept, true)
            e.replaces = ThemeCatalog.theme(kept.id)?.id == kept.id
            return e
        }
    }

    // MARK: Reading

    /// The theme files, in byte order, with what tells that one changed
    /// (links followed).
    func list() -> [(name: String, stamp: String)] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        var out: [(name: String, stamp: String)] = []
        // Folders are left out before the limit is counted.
        for name in all.filter({ ThemeFiles.stem($0) != nil }).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            if let stamp = mark(name) { out.append((name, stamp)) }
            if out.count == ThemeFiles.maxFiles { break }
        }
        return out
    }

    /// nil: a folder. "?": nothing there, or a broken link.
    private func mark(_ name: String) -> String? {
        var st = stat()
        guard stat(path(name), &st) == 0 else { return "?" }
        if st.st_mode & S_IFMT == S_IFDIR { return nil }
        return "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec):\(st.st_size):\(st.st_mode):\(st.st_ino)"
    }

    private func load(_ name: String, _ stamp: String) -> Item {
        let read = Self.read(path(name), limit: ThemeFile.maxBytes).map { ThemeReader.read($0, stem: ThemeFiles.stem(name) ?? name) }
            ?? ThemeReader.Result(errors: [ThemeDiag("unreadable")])
        return Item(name: name, stamp: stamp, read: read)
    }

    /// Reads what changed since `before`. A file that stops being a theme
    /// keeps its last good version (§8.2).
    func read(after before: [Item] = []) -> [Item] {
        let old = Dictionary(before.map { (ExactText($0.name), $0) }, uniquingKeysWith: { $1 })
        return list().map { name, stamp in
            let was = old[ExactText(name)]
            if let was, was.stamp == stamp { return was }
            var item = load(name, stamp)
            if let was, item.id == nil { item.kept = was.entry.theme }
            return item
        }
    }

    /// Only the files of the themes in use, for the first frame: the one lumi
    /// would save each under, else, for an id no built-in has, the last file
    /// that declares it.
    func read(using ids: Set<String>) -> [Item] {
        var out: [Item] = [], missing: [String] = []
        for id in ids {
            let named = [".yaml", ".yml"].lazy.compactMap { ext -> Item? in
                let name = Self.fileStem(id) + ext
                guard let stamp = mark(name), stamp != "?" else { return nil }
                let item = load(name, stamp)
                return item.id.map { ThemeFiles.same($0, id) } == true ? item : nil
            }.first
            if let named { out.append(named) } else if ThemeCatalog.theme(id) == nil { missing.append(id) }
        }
        if !missing.isEmpty {
            for (name, stamp) in list().reversed() {
                let item = load(name, stamp)
                guard let id = item.id, let i = missing.firstIndex(where: { ThemeFiles.same($0, id) }) else { continue }
                missing.remove(at: i)
                out.append(item)
                if missing.isEmpty { break }
            }
        }
        return out.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    /// A regular file's bytes, one more than `limit` at most, so that the
    /// reader can refuse it; nil otherwise. A pipe or a device never blocks.
    static func read(_ path: String, limit: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        return try? file.read(upToCount: limit + 1) ?? Data()
    }

    private func path(_ name: String) -> String { url.appendingPathComponent(name).path }

    /// What to watch: the folder that holds this one (it may not exist yet,
    /// or be replaced), this one, and the files its links lead to: those
    /// alone, not their folder, which may be the person's whole home.
    func watched() -> Watched {
        let parent = Self.real(url.deletingLastPathComponent().path)
        let own = Self.real(url.path)
        let targets = list().compactMap { Self.real(path($0.name)) }.filter { t in own.map { !t.hasPrefix($0 + "/") } ?? true }
        let all = Set([parent, own].compactMap(\.self) + targets)
        let paths = all.filter { f in !all.contains { $0 != f && f.hasPrefix($0 + "/") } }
        return Watched(paths: paths.sorted(), prefix: [own, parent.map { $0 + "/" + url.lastPathComponent }].compactMap(\.self), files: Set(targets))
    }

    struct Watched: Equatable, Sendable {
        var paths: [String] = []
        var prefix: [String] = []
        var files: Set<String> = []

        func concerns(_ written: [String]) -> Bool {
            written.contains { p in files.contains(p) || prefix.contains { p == $0 || p.hasPrefix($0 + "/") } }
        }
    }

    private static func real(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    // MARK: Adding

    enum SaveError: Error, Equatable { case taken, failed }

    /// The file an id is saved in. An older file's id is any text (§7), so
    /// only its slug gets here.
    static func fileStem(_ id: String) -> String {
        let s = ThemeFile.isID(id) ? id : ThemeFile.slug(id)
        if s.isEmpty { return "theme" }
        let isDevice = ["con", "prn", "aux", "nul"].contains(s)
            || s.count == 4 && (s.hasPrefix("com") || s.hasPrefix("lpt")) && s.last!.isNumber
        return isDevice ? s + "-theme" : s
    }

    /// Whether a file, even a broken link, has the name `id` would be saved under.
    func hasFile(_ id: String) -> Bool {
        var st = stat()
        return lstat(path(Self.fileStem(id) + ".yaml"), &st) == 0
    }

    /// Takes back a file `save` just wrote: only that one, not another that
    /// took its name since.
    func remove(_ id: String, inode: ino_t) {
        let file = path(Self.fileStem(id) + ".yaml")
        var st = stat()
        if lstat(file, &st) == 0, st.st_ino == inode { unlink(file) }
    }

    /// Writes a new file, never over another: a temporary one, then a rename
    /// that fails when the name was taken meanwhile. Returns the new file's
    /// inode, for `remove`.
    @discardableResult
    func save(_ data: Data, id: String) throws(SaveError) -> ino_t {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch { throw .failed }
        let temp = path(".\(UUID().uuidString).tmp")
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .failed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let wrote = (try? file.write(contentsOf: data)) != nil && fsync(fd) == 0
        var st = stat()
        let known = fstat(fd, &st) == 0
        close(fd)
        guard wrote, known else { unlink(temp); throw .failed }
        let dest = path(Self.fileStem(id) + ".yaml")
        let placed = Self.place(temp, at: dest)
        guard placed.code == 0 else {
            unlink(temp)
            throw placed.code == EEXIST ? .taken : .failed
        }
        // Such a disk may number a file by its place.
        var now = stat()
        return placed.looked && lstat(dest, &now) == 0 ? now.st_ino : st.st_ino
    }

    /// Gives a file a name nothing has: `code` is 0, or `errno`. On a disk
    /// that cannot refuse a taken name by itself it is `looked` for first.
    static func place(_ temp: String, at dest: String,
                      exclusive: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) == 0 ? 0 : errno }) -> (code: Int32, looked: Bool) {
        let code = exclusive(temp, dest)
        guard BookFiles.isUnsupported(code) else { return (code, false) }
        var s = stat()
        if lstat(dest, &s) == 0 { return (EEXIST, true) }
        guard errno == ENOENT else { return (errno, true) }
        return (rename(temp, dest) == 0 ? 0 : errno, true)
    }
}
