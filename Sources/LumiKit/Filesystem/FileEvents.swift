import Foundation
#if os(macOS)
import CoreServices
#endif

/// FSEvents for whole folders, or for single files by their path (also when
/// another takes its place): file-level, recursive, coalesced by the kernel. Nothing runs while nothing is written. It stops when released.
final class FileEvents: @unchecked Sendable {
    #if os(macOS)
    private final class Handler {
        let run: @Sendable ([String]) -> Void
        init(_ run: @escaping @Sendable ([String]) -> Void) { self.run = run }
    }

    private let stream: FSEventStreamRef
    private let handler: Unmanaged<Handler>
    private let queue: DispatchQueue
    #endif

    /// `onPaths` gets the absolute paths written, on `queue` (a serial one).
    /// nil when the system cannot watch (always, off the Mac).
    init?(paths: [String], queue: DispatchQueue, onPaths: @escaping @Sendable ([String]) -> Void) {
        #if os(macOS)
        let handler = Unmanaged.passRetained(Handler(onPaths))
        var ctx = FSEventStreamContext(version: 0, info: handler.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().run(Array(list.prefix(count)))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &ctx, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15, flags) else {
            handler.release()
            return nil
        }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            handler.release()
            return nil
        }
        (stream, self.handler, self.queue) = (s, handler, queue)
        #else
        return nil
        #endif
    }

    #if os(macOS)
    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // After a callback that is running now.
        nonisolated(unsafe) let handler = handler
        queue.async { handler.release() }
    }
    #endif
}
