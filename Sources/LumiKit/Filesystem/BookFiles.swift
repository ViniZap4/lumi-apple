import Foundation

/// The files of a book by their paths in it, reached one folder at a time
/// and through no link: what a server, or a file that came with the book,
/// names must stay inside it. The folder found is the one written to, so a
/// link put in its place meanwhile changes nothing.
struct BookFiles: Sendable {
    /// May itself be a link: the person chose it.
    let root: URL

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

    func read(_ path: String) throws(Problem) -> Data {
        let dir = try folder(of: path)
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
    /// nothing, and what it says is looked at again right before.
    func write(_ data: Data, to path: String, over old: Data?, mode: mode_t = 0o644, folders: mode_t = 0o755, hidden: Bool = false) throws(Problem) {
        let dir = try folder(of: path, make: old == nil ? folders : nil, hidden: hidden)
        defer { close(dir.fd) }
        let temp = ".lumi-\(UUID().uuidString).tmp"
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
        guard renameatx_np(dir.fd, temp, dir.fd, dir.name, UInt32(RENAME_SWAP)) == 0 else {
            guard Self.isUnsupported(errno) else { throw .failed }
            // This disk cannot swap two files: the look right above is all.
            done = renameat(dir.fd, temp, dir.fd, dir.name) == 0
            guard done else { throw .failed }
            return
        }
        // `temp` holds what was there at that very moment.
        if (try? Self.read(dir.fd, temp)) == old { return }
        let back = renameatx_np(dir.fd, temp, dir.fd, dir.name, UInt32(RENAME_SWAP)) == 0
        if !back || (try? Self.read(dir.fd, temp)) != data {
            // Somebody's text is in `temp`: never deleted.
            done = true
            Self.keep(dir.fd, temp, as: dir.name)
        }
        throw Self.kind(dir.fd, dir.name) == S_IFLNK ? .linked : .changed
    }

    private static func isUnsupported(_ code: Int32) -> Bool { code == ENOTSUP || code == EOPNOTSUPP || code == EINVAL }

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

    /// A text that lost its place gets a free name beside it.
    private static func keep(_ dir: Int32, _ temp: String, as name: String) {
        let s = name as NSString, ext = s.pathExtension
        for n in 2..<100 where (try? rename(dir, temp, dir, "\(s.deletingPathExtension) (\(n))" + (ext.isEmpty ? "" : "." + ext))) != nil { return }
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
    /// made at that moment is seen, and gets the name back.
    func remove(_ path: String, saying data: Data) throws(Problem) {
        let dir = try folder(of: path)
        defer { close(dir.fd) }
        guard try Self.read(dir.fd, dir.name) == data else { throw .changed }
        let temp = ".lumi-\(UUID().uuidString).tmp"
        guard renameat(dir.fd, dir.name, dir.fd, temp) == 0 else { throw .failed }
        func back() { if (try? Self.rename(dir.fd, temp, dir.fd, dir.name)) == nil { Self.keep(dir.fd, temp, as: dir.name) } }
        guard (try? Self.read(dir.fd, temp)) == data else { back(); throw .changed }
        guard unlinkat(dir.fd, temp, 0) == 0 else { back(); throw .failed }
    }
}
