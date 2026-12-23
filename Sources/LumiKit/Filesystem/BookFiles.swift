import Foundation
import Synchronization

/// The files of a book by their paths in it, reached one folder at a time
/// and through no link: what a server, or a file that came with the book,
/// names must stay inside it. The folder found is the one written to, so a
/// link put in its place meanwhile changes nothing.
struct BookFiles: Sendable {
    /// May itself be a link: the person chose it.
    let root: URL
    /// Tests: what another program does to a file that `write` is changing,
    /// after each look at it.
    var meanwhile: (@Sendable (Moment) -> Void)?

    enum Moment { case swap, back }

    /// Tests: the time on the book's disk.
    var now: (@Sendable () -> Int?)?

    /// How long a temporary name is left alone after it last changed, in
    /// seconds.
    static let tempAge = 600

    enum Problem: Error, Equatable {
        case missing
        /// A link is on the way, or in its place.
        case linked
        /// Not a name for a file of the book, or a folder where a file was
        /// meant, or the other way round.
        case misplaced
        /// The file says something else than expected.
        case changed
        case failed
    }

    // MARK: Folders

    /// The folder of `path`, open, and the name in it. The caller closes it.
    private func folder(of path: String, make: mode_t? = nil, hidden: Bool = false) throws(Problem) -> (fd: Int32, name: String) {
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") && (hidden || !$0.hasPrefix(".")) }) else { throw .misplaced }
        let name = parts.removeLast(), flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        var fd = open(root.path, flags)
        guard fd >= 0 else { throw .failed }
        for p in parts {
            var next = openat(fd, p, flags | O_NOFOLLOW)
            if next < 0, errno == ENOENT, let make {
                mkdirat(fd, p, make)
                next = openat(fd, p, flags | O_NOFOLLOW)
            }
            if next < 0 {
                let kind = Self.kind(fd, p), code = errno
                close(fd)
                throw kind == S_IFLNK ? .linked : kind == nil ? (code == ENOENT ? .missing : .failed) : kind == S_IFDIR ? .failed : .misplaced
            }
            close(fd)
            fd = next
        }
        return (fd, name)
    }

    /// What an item is, not what it points at; nil, and `errno`: nothing, or
    /// not known.
    private static func kind(_ dir: Int32, _ name: String) -> mode_t? {
        var s = stat()
        return fstatat(dir, name, &s, AT_SYMLINK_NOFOLLOW) == 0 ? s.st_mode & S_IFMT : nil
    }

    // MARK: Files

    /// Whether anything has the name. Throws when a link has it, or is on
    /// the way.
    func exists(_ path: String) throws(Problem) -> Bool {
        let dir: (fd: Int32, name: String)
        do { dir = try folder(of: path) } catch .missing { return false }
        defer { close(dir.fd) }
        guard let k = Self.kind(dir.fd, dir.name) else {
            if errno == ENOENT { return false }
            throw .failed
        }
        if k == S_IFLNK { throw .linked }
        return true
    }

    /// What tells a file from the others on its disk, whatever its name is
    /// now: its number, and when it was made, since a number is used again
    /// once its file is deleted. nil on a disk that does not keep the time.
    /// A copy has another number.
    func mark(_ path: String) -> String? {
        guard let dir = try? folder(of: path) else { return nil }
        defer { close(dir.fd) }
        var s = stat()
        guard fstatat(dir.fd, dir.name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & S_IFMT == S_IFREG,
              s.st_birthtimespec.tv_sec > 0 else { return nil }
        return "\(s.st_ino)-\(s.st_birthtimespec.tv_sec)-\(s.st_birthtimespec.tv_nsec)"
    }

    func read(_ path: String, hidden: Bool = false) throws(Problem) -> Data {
        let dir = try folder(of: path, hidden: hidden)
        defer { close(dir.fd) }
        return try Self.read(dir.fd, dir.name)
    }

    private static func read(_ dir: Int32, _ name: String) throws(Problem) -> Data {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP { throw .linked }
            throw errno == ENOENT ? .missing : .failed
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw .misplaced }
        do { return try file.readToEnd() ?? Data() } catch { throw .failed }
    }

    /// Puts `data` in the file that says `old`; nil: in a new one. All or
    /// nothing, and what it says is looked at again right before. `kept`:
    /// the path that a text got when its place was taken meanwhile.
    func write(_ data: Data, to path: String, over old: Data?, mode: mode_t = 0o644, folders: mode_t = 0o755, hidden: Bool = false,
               kept: (String) -> Void = { _ in }) throws(Problem) {
        let dir = try folder(of: path, make: old == nil ? folders : nil, hidden: hidden)
        defer { close(dir.fd) }
        let temp = Self.takeTemp(dir.name)
        defer { Self.dropTemp(temp) }
        let fd = openat(dir.fd, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw .failed }
        var done = false
        defer { if !done { unlinkat(dir.fd, temp, 0) } }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let wrote = (try? file.write(contentsOf: data)) != nil && fsync(fd) == 0
        if wrote, old != nil { Self.dress(fd, as: dir.name, in: dir.fd) }
        close(fd)
        guard wrote else { throw .failed }
        guard let old else {
            try Self.rename(dir.fd, temp, dir.fd, dir.name)
            done = true
            return
        }
        guard try Self.read(dir.fd, dir.name) == old else { throw .changed }
        meanwhile?(.swap)
        guard renameatx_np(dir.fd, temp, dir.fd, dir.name, UInt32(RENAME_SWAP)) == 0 else {
            guard Self.isUnsupported(errno) else { throw .failed }
            // This disk cannot swap two files: the look right above is all.
            done = renameat(dir.fd, temp, dir.fd, dir.name) == 0
            guard done else { throw .failed }
            return
        }
        // `temp` holds what was there at that very moment.
        if (try? Self.read(dir.fd, temp)) == old { return }
        meanwhile?(.back)
        let back = renameatx_np(dir.fd, temp, dir.fd, dir.name, UInt32(RENAME_SWAP)) == 0
        if !back || (try? Self.read(dir.fd, temp)) != data {
            // Somebody's text is in `temp`: never deleted.
            done = true
            if let name = Self.keep(dir.fd, temp, as: dir.name) { kept(Self.sibling(path, name)) }
        }
        throw Self.kind(dir.fd, dir.name) == S_IFLNK ? .linked : .changed
    }

    /// The disk has no such rename (exFAT, some network disks).
    static func isUnsupported(_ code: Int32) -> Bool { code == ENOTSUP || code == EOPNOTSUPP || code == EINVAL }

    /// Gives an item a name nothing has. exFAT and some network disks cannot
    /// refuse a taken name by themselves: there it is looked for first.
    private static func rename(_ a: Int32, _ from: String, _ b: Int32, _ to: String) throws(Problem) {
        if renameatx_np(a, from, b, to, UInt32(RENAME_EXCL)) == 0 { return }
        var code = errno
        if isUnsupported(code) {
            var s = stat()
            if fstatat(b, to, &s, AT_SYMLINK_NOFOLLOW) == 0 {
                code = EEXIST
            } else if errno != ENOENT {
                throw .failed
            } else if renameat(a, from, b, to) == 0 {
                return
            }
        }
        guard code == EEXIST else { throw .failed }
        throw kind(b, to) == S_IFLNK ? .linked : .changed
    }

    /// A text that lost its place gets a free name beside it, and this is it;
    /// nil: it is where it was.
    private static func keep(_ dir: Int32, _ temp: String, as name: String) -> String? {
        let s = name as NSString, ext = s.pathExtension
        for n in 2..<100 {
            let free = "\(s.deletingPathExtension) (\(n))" + (ext.isEmpty ? "" : "." + ext)
            if (try? rename(dir, temp, dir, free)) != nil { return free }
        }
        return nil
    }

    private static func sibling(_ path: String, _ name: String) -> String {
        path.lastIndex(of: "/").map { String(path[...$0]) + name } ?? name
    }

    // MARK: Temporary names

    /// Those in use now: any other is from an app that stopped halfway.
    private static let temps = Mutex<Set<String>>([])

    /// `.lumi-<name>.<8 hex>.tmp`, so that what is left behind says whose it
    /// is.
    private static func takeTemp(_ name: String) -> String {
        let mark = String(UUID().uuidString.prefix(8)).lowercased()
        let temp = ".lumi-" + short(name) + "." + mark + ".tmp"
        temps.withLock { _ = $0.insert(temp) }
        return temp
    }

    /// A name of up to 200 bytes, so that the temporary one fits on any disk.
    static func short(_ name: String) -> String {
        guard name.utf8.count > 200 else { return name }
        let s = name as NSString
        let ext = s.pathExtension.isEmpty || s.pathExtension.utf8.count > 20 ? "" : "." + s.pathExtension
        var out = "", bytes = ext.utf8.count
        for c in name {
            let n = String(c).utf8.count
            if bytes + n > 200 { break }
            bytes += n
            out.append(c)
        }
        return out + ext
    }

    /// The place a leftover of the file at `path` says.
    static func shortPath(_ path: String) -> String { sibling(path, short((path as NSString).lastPathComponent)) }

    private static func dropTemp(_ temp: String) { temps.withLock { _ = $0.remove(temp) } }

    /// The name a temporary one was made for; nil: it is none, or in use.
    static func place(ofTemp temp: String) -> String? {
        guard temp.hasPrefix(".lumi-"), temp.hasSuffix(".tmp"), !temps.withLock({ $0.contains(temp) }) else { return nil }
        let inner = temp.dropFirst(6).dropLast(4)
        guard inner.count > 9, inner.dropLast(8).last == ".", inner.suffix(8).allSatisfy(\.isHexDigit) else { return nil }
        let name = String(inner.dropLast(9))
        return name.hasPrefix(".") ? nil : name
    }

    /// A text that a write or a delete left under its temporary name, and
    /// the place it was for. A young one may be in use on another device that
    /// has the same folder: looked at, never touched. Neither is one whose age
    /// makes no sense, or cannot be known.
    struct Leftover: Equatable {
        enum Age { case young, old, unknown }
        var temp: String, place: String, age: Age
    }

    func leftovers() -> [Leftover] {
        var found: [(temp: String, place: String, changed: Int)] = []
        func go(_ dir: URL, _ prefix: String) {
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
            for u in items {
                let name = u.lastPathComponent
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if v?.isSymbolicLink == true { continue }
                if v?.isDirectory == true {
                    if !name.hasPrefix(".") { go(u, prefix + name + "/") }
                } else if let place = Self.place(ofTemp: name) {
                    var s = stat()
                    guard lstat(u.path, &s) == 0 else { continue }
                    found.append((prefix + name, prefix + place, s.st_ctimespec.tv_sec))
                }
            }
        }
        go(root, "")
        let probes = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?.filter(Self.isProbe) ?? []
        guard !found.isEmpty || !probes.isEmpty else { return [] }
        let now = self.now.map { $0() } ?? diskTime()
        if let now { for p in probes { dropProbe(p, now: now) } }
        return found.sorted { $0.temp < $1.temp }.map { f in
            let age = now.map { $0 - f.changed } ?? -1
            return Leftover(temp: f.temp, place: f.place, age: age < 0 ? .unknown : age < Self.tempAge ? .young : .old)
        }
    }

    /// `.lumi-<8 hex>.tmp`: what `diskTime` makes, and says no place.
    private static func isProbe(_ name: String) -> Bool {
        let hex = name.dropFirst(6).dropLast(4)
        return name.hasPrefix(".lumi-") && name.hasSuffix(".tmp") && name.utf8.count == 18 && hex.allSatisfy(\.isHexDigit)
    }

    /// One that an app which stopped halfway left: old, and with nothing in it.
    private func dropProbe(_ name: String, now: Int) {
        guard let dir = try? folder(of: name, hidden: true) else { return }
        defer { close(dir.fd) }
        var s = stat()
        guard fstatat(dir.fd, dir.name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size == 0,
              now - s.st_ctimespec.tv_sec >= Self.tempAge else { return }
        unlinkat(dir.fd, dir.name, 0)
    }

    /// The time where the files are, which on a shared disk is not this
    /// device's: a file made there says it, and goes at once.
    private func diskTime() -> Int? {
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        // With no place in it: never taken for somebody's text.
        let name = ".lumi-" + UUID().uuidString.prefix(8).lowercased() + ".tmp"
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd); unlinkat(dir, name, 0) }
        var s = stat()
        return fstat(fd, &s) == 0 ? s.st_ctimespec.tv_sec : nil
    }

    /// Only for one whose text is somewhere else too.
    func discard(_ l: Leftover) {
        guard let dir = try? folder(of: l.temp, hidden: true) else { return }
        defer { close(dir.fd) }
        unlinkat(dir.fd, dir.name, 0)
    }

    /// Back in its place, or beside it when that is taken: the path it got.
    func restore(_ l: Leftover) -> String? {
        guard let dir = try? folder(of: l.temp, hidden: true) else { return nil }
        defer { close(dir.fd) }
        let name = (l.place as NSString).lastPathComponent
        if (try? Self.rename(dir.fd, dir.name, dir.fd, name)) != nil { return l.place }
        return Self.keep(dir.fd, dir.name, as: name).map { Self.sibling(l.place, $0) }
    }

    /// The new file gets the old one's permissions and marks (Finder tags).
    private static func dress(_ fd: Int32, as name: String, in dir: Int32) {
        let was = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard was >= 0 else { return }
        defer { close(was) }
        var s = stat()
        if fstat(was, &s) == 0 { fchmod(fd, s.st_mode & 0o7777) }
        fcopyfile(was, fd, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
    }

    /// Moves the file that says `data`, never over another item.
    func move(_ from: String, to: String, saying data: Data) throws(Problem) {
        let a = try folder(of: from)
        defer { close(a.fd) }
        let b = try folder(of: to, make: 0o755)
        defer { close(b.fd) }
        guard try Self.read(a.fd, a.name) == data else { throw .changed }
        do throws(Problem) { try Self.rename(a.fd, a.name, b.fd, b.name) } catch { throw error == .linked ? .linked : .failed }
        // Saved between the look and the move: the save moved too. Back.
        guard (try? Self.read(b.fd, b.name)) == data else {
            try? Self.rename(b.fd, b.name, a.fd, a.name)
            throw .changed
        }
    }

    /// Deletes the file that says `data`. It loses its name first: a save
    /// made at that moment is seen, and gets the name back, or the one that
    /// `kept` is told.
    func remove(_ path: String, saying data: Data, kept: (String) -> Void = { _ in }) throws(Problem) {
        let dir = try folder(of: path)
        defer { close(dir.fd) }
        guard try Self.read(dir.fd, dir.name) == data else { throw .changed }
        let temp = Self.takeTemp(dir.name)
        defer { Self.dropTemp(temp) }
        guard renameat(dir.fd, dir.name, dir.fd, temp) == 0 else { throw .failed }
        func back() {
            if (try? Self.rename(dir.fd, temp, dir.fd, dir.name)) != nil { return }
            if let name = Self.keep(dir.fd, temp, as: dir.name) { kept(Self.sibling(path, name)) }
        }
        guard (try? Self.read(dir.fd, temp)) == data else { back(); throw .changed }
        guard unlinkat(dir.fd, temp, 0) == 0 else { back(); throw .failed }
    }
}
