import Foundation
#if os(macOS)
import CoreServices
#endif

/// Watches a local (folder) book for changes made outside the app — the
/// TUI, `$EDITOR`, a file sync — with FSEvents (recursive, file-level,
/// coalesced by the kernel). Events are batched: `onChange` gets the
/// book-relative paths of the notes that changed once the folder has been
/// quiet for `debounce`, on the main actor. Nothing runs per keystroke:
/// the stream only wakes on writes to disk.
public final class BookFolderWatcher: @unchecked Sendable {
    public let root: URL
    private let debounce: TimeInterval
    private let onChange: @MainActor @Sendable (Set<String>) -> Void
    private let queue = DispatchQueue(label: "lumi.book-watcher", qos: .utility)
    /// `pending` and `flush` are guarded by `lock` (the stream's queue
    /// and the caller's thread both touch them).
    private let lock = NSLock()
    private var pending: Set<String> = []
    private var flush: DispatchWorkItem?
    #if os(macOS)
    private var stream: FSEventStreamRef?
    #endif

    public init(root: URL, debounce: TimeInterval = 0.4, onChange: @escaping @MainActor @Sendable (Set<String>) -> Void) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.debounce = debounce
        self.onChange = onChange
    }

    deinit { stop() }

    /// False when the stream could not start (the folder is gone).
    @discardableResult
    public func start() -> Bool {
        #if os(macOS)
        stop()
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<BookFolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            me.received(Array(list.prefix(count)))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &ctx, [root.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15, flags) else { return false }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return false
        }
        stream = s
        return true
        #else
        return false
        #endif
    }

    public func stop() {
        #if os(macOS)
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
        #endif
        lock.lock()
        flush?.cancel()
        flush = nil
        pending.removeAll()
        lock.unlock()
    }

    /// Absolute event paths (on the watcher queue): keep the notes, wait
    /// for quiet, deliver once.
    func received(_ paths: [String]) {
        let rel = Self.relevant(paths, root: root)
        guard !rel.isEmpty else { return }
        let deliver = onChange
        lock.lock()
        pending.formUnion(rel)
        flush?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let batch = self.pending
            self.pending.removeAll()
            self.lock.unlock()
            guard !batch.isEmpty else { return }
            Task { @MainActor in deliver(batch) }
        }
        flush = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    /// The book-relative note paths among absolute event paths: `.md` and
    /// `.canvas` files under `root`, outside hidden folders (`.git`,
    /// `.lumi`, editors' swap files) — the files the explorer lists.
    public static func relevant(_ paths: [String], root: URL) -> Set<String> {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let alt = root.standardizedFileURL.path
        var out: Set<String> = []
        for p in paths {
            let full = (p as NSString).standardizingPath
            var rel: String?
            for b in [base, alt] where full.hasPrefix(b + "/") {
                rel = String(full.dropFirst(b.count + 1))
                break
            }
            // FSEvents reports /private/var/… for /var/… (and the like).
            if rel == nil, full.hasPrefix("/private/") {
                let short = String(full.dropFirst("/private".count))
                for b in [base, alt] where short.hasPrefix(b + "/") {
                    rel = String(short.dropFirst(b.count + 1))
                    break
                }
            }
            guard let r = rel, !r.isEmpty else { continue }
            let parts = r.split(separator: "/")
            guard !parts.contains(where: { $0.hasPrefix(".") }) else { continue }
            let ext = (r as NSString).pathExtension.lowercased()
            guard ext == "md" || ext == "canvas" else { continue }
            out.insert(r)
        }
        return out
    }

    /// The projects (their `project.md` paths) a batch of changed note
    /// paths touches: a note inside a project's folder, at any depth.
    public static func projectsTouched(by changed: Set<String>, projects: some Sequence<String>) -> Set<String> {
        var out: Set<String> = []
        for p in projects {
            let dir = ProjectPaths.dir(of: p)
            if changed.contains(where: { dir.isEmpty || $0.hasPrefix(dir + "/") || $0 == p }) { out.insert(p) }
        }
        return out
    }
}

/// What an open note's buffer does when its file changed outside the app
/// (the TUI, `$EDITOR`, a file sync) — a local book, watched by
/// `BookFolderWatcher`.
public enum ExternalFileChange: Equatable, Sendable {
    /// The file already says what the buffer says (a no-op write, or the
    /// same edit made twice): adopt the file as the saved baseline.
    case same
    /// No unsaved changes: take the file's text live (the editor keeps
    /// its cursor and scroll, mapped through the diff, and flashes what
    /// arrived).
    case reload
    /// Unsaved changes: keep them — saving shows today's conflict flow
    /// (reload or overwrite).
    case keepConflict

    /// `buffer`: the editor's text now; `baseline`: the text last loaded
    /// or saved; `disk`: the file's text now.
    public static func decide(buffer: String, baseline: String, disk: String) -> ExternalFileChange {
        if disk == buffer { return .same }
        return buffer == baseline ? .reload : .keepConflict
    }

    /// The open note's file went away outside the app (deleted, renamed
    /// or moved): close it — the explorer comes up on its folder — unless
    /// it has unsaved changes, which stay on screen (saving writes them
    /// back rather than losing them).
    public static func openNoteGone(open: String?, changed: Set<String>, existsOnDisk: Bool, dirty: Bool) -> Bool {
        guard let open, changed.contains(open) else { return false }
        return !existsOnDisk && !dirty
    }
}
