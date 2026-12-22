import Darwin
import Foundation

// Two programs may change `.lumi/book.yaml` at once: this app and the
// terminal. Both take the same lock (an `flock` on the `.lumi` directory),
// read the file only then, and compare it again right before the rename,
// which also covers editors and sync programs that take no lock.
extension BookSettingsFile {
    private static let mutex = NSLock()
    private static let pause: useconds_t = 10_000

    /// Replace the file with `edit` of its text ("" when there is none).
    /// `edit` may run more than once: it gets the text as it is each time.
    /// Waits up to `wait` for another writer, so never call it on the main
    /// thread. `beforeRename` lets a test come between.
    @discardableResult
    static func change(root: URL, wait: TimeInterval = 2, beforeRename: () -> Void = {},
                       _ edit: (String) throws -> String) throws -> (text: String, changed: Bool) {
        let until = Date().addingTimeInterval(wait)
        // An flock taken twice by one process waits for itself.
        guard mutex.lock(before: until) else { throw BookSettingsFileError.busy }
        defer { mutex.unlock() }
        // The book's folder must be there: a disk unmounted meanwhile is
        // not an empty book to create.
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { throw BookSettingsFileError.unreadable }
        let path = url(root: root).path, dir = url(root: root).deletingLastPathComponent().path
        var st = stat()
        if stat(dir, &st) != 0, errno == ENOENT {
            // A book without settings, and nothing to store: no `.lumi`.
            if try edit("").isEmpty { return ("", false) }
            guard mkdir(dir, 0o755) == 0 || errno == EEXIST else { throw failure(errno) }
        }
        let lock = try lockDirectory(dir, until: until)
        defer { if lock >= 0 { close(lock) } }
        for attempt in 0..<5 where attempt == 0 || Date() < until {
            if let done = try replace(path, beforeRename: beforeRename, edit) { return done }
        }
        throw BookSettingsFileError.busy
    }

    /// The locked descriptor of `.lumi`; -1 on a disk without `flock`.
    private static func lockDirectory(_ dir: String, until: Date) throws -> Int32 {
        while true {
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            if fd < 0 {
                guard errno == ENOENT || errno == EINTR else { throw failure(errno) }
            } else {
                if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                    var held = stat(), now = stat()
                    guard fstat(fd, &held) == 0 else { let e = errno; close(fd); throw failure(e) }
                    if stat(dir, &now) == 0 {
                        if held.st_dev == now.st_dev, held.st_ino == now.st_ino { return fd }
                    } else if errno != ENOENT {
                        let e = errno
                        close(fd)
                        throw failure(e)
                    }
                    // `.lumi` was replaced: nobody else opens this one.
                } else if errno != EWOULDBLOCK, errno != EINTR {
                    close(fd)
                    return -1
                }
                close(fd)
            }
            guard Date() < until else { throw BookSettingsFileError.busy }
            usleep(pause)
        }
    }

    /// One read, edit and replace; nil when the file changed meanwhile.
    private static func replace(_ named: String, beforeRename: () -> Void,
                                _ edit: (String) throws -> String) throws -> (text: String, changed: Bool)? {
        // The file a link points to is the one replaced; the link stays.
        let path = realpath(named, nil).map { p in defer { free(p) }; return String(cString: p) } ?? named
        let old = try bytes(path)
        guard let before = old.map({ String(validating: $0, as: UTF8.self) }) ?? "" else { throw BookSettingsFileError.unreadable }
        let after = try edit(before)
        // By the bytes: `==` takes a composed and a decomposed "é" as one.
        guard !after.utf8.elementsEqual(before.utf8) else { return (before, false) }
        var mode: mode_t = 0o644
        if old != nil {
            var st = stat()
            guard stat(path, &st) == 0 else { if errno == ENOENT { return nil }; throw failure(errno) }
            mode = st.st_mode & 0o7777
            // The rename would replace it all the same.
            guard mode & 0o222 != 0 else { throw BookSettingsFileError.readOnly }
            let fd = open(path, O_WRONLY | O_CLOEXEC)
            guard fd >= 0 else { if errno == ENOENT { return nil }; throw failure(errno) }
            close(fd)
        }
        let temp = (path as NSString).deletingLastPathComponent + "/.book-\(UUID().uuidString).tmp"
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure(errno) }
        var renamed = false
        defer { if !renamed { unlink(temp) } }
        do {
            defer { close(fd) }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data(after.utf8))
            guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw failure(errno) }
        }
        beforeRename()
        // One that appeared or went away is different too.
        guard try bytes(path) == old else { return nil }
        guard rename(temp, path) == 0 else { throw failure(errno) }
        renamed = true
        return (after, true)
    }

    /// The bytes of `path`; nil when nothing is there. A link that leads
    /// nowhere, and any other failure, throws.
    private static func bytes(_ path: String) throws -> Data? {
        do {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            var st = stat()
            if lstat(path, &st) != 0, errno == ENOENT { return nil }
            throw BookSettingsFileError.unreadable
        } catch {
            throw BookSettingsFileError.unreadable
        }
    }

    private static func failure(_ code: Int32) -> any Error {
        [EACCES, EPERM, EROFS].contains(code) ? BookSettingsFileError.readOnly : POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
