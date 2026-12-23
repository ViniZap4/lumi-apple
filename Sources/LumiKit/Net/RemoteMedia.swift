import Foundation

// Images, video, audio and PDF that a note names by an address on the
// network. Nothing of them is asked for because the note is drawn: whoever
// wrote the address would learn that it was read, when, and from where. One
// item is loaded when the person presses it, by this loader and nothing
// else: https only, no cookies, no account token, no referrer, and never to
// an address of the private network, by redirect or by name either.

public enum RemoteMediaRefusal: Error, Equatable, Sendable {
    /// Not an https address.
    case notHTTPS
    /// Not a public name on the usual port, or a name of the private network.
    case address
    case tooLarge
    /// No answer, or not the item.
    case failed
    /// It came, and is not what it says.
    case unreadable
    /// "Load all" reached what one note may bring at once.
    case total

    /// Asking again gives the same: the address itself is not allowed.
    public var isFinal: Bool { self == .notHTTPS || self == .address }
}

public enum RemoteMedia {
    /// Has to be asked for over the network (or by a scheme that nobody
    /// knows). A file and a `data:` address do not.
    public static func isRemote(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme != "file" && scheme != "data"
    }

    /// Why the address may not be asked for, by what is written in it: no
    /// lookup, so it can be shown before the person chose anything.
    public static func refusal(_ url: URL) -> RemoteMediaRefusal? {
        guard url.scheme?.lowercased() == "https" else { return .notHTTPS }
        guard url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host(percentEncoded: false).flatMap(FaviconHost.normalize) else { return .address }
        let own = [".local", ".localhost", ".internal", ".lan", ".home.arpa", ".onion"]
        return own.contains { host.hasSuffix($0) } ? .address : nil
    }

    /// The name shown to the person, as it is asked for (punycode).
    public static func host(_ url: URL) -> String {
        let raw = url.host(percentEncoded: false) ?? ""
        return FaviconHost.normalize(raw) ?? raw
    }

    // MARK: Files

    /// The files of earlier runs (at launch).
    public static func sweepFiles() { RemoteFile.sweep() }

    /// Every file, this run's too (at sign-out).
    public static func eraseFiles() {
        RemoteFile.sweep()
        try? FileManager.default.removeItem(at: RemoteFile.directory)
    }

    /// May the system's player open it? Not a playlist, whatever its name:
    /// it lists other addresses, and the player would ask for them. One
    /// that cannot be read, or is not on this device, is refused too.
    public static func isPlayable(_ url: URL) -> Bool {
        guard url.isFileURL, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard var head = try? handle.read(upToCount: 64 << 10), !head.isEmpty else { return false }
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { head = Data(head.dropFirst(3)) }
        let text = head.drop { $0 <= 0x20 }
        // Blanks for as far as was read: no medium starts so.
        return !text.isEmpty && !text.prefix(7).elementsEqual("#EXTM3U".utf8)
    }

    // MARK: Addresses

    /// 4 or 16 bytes that belong to the public network.
    public static func isPublic(_ a: [UInt8]) -> Bool {
        if a.count == 4 { return isPublic4(a) }
        guard a.count == 16 else { return false }
        // The IPv4 address that some IPv6 ones carry.
        if a.prefix(12) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF] { return isPublic4(Array(a.suffix(4))) }
        if a.prefix(12) == [0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublic4(Array(a.suffix(4))) }
        if a[0] == 0x20, a[1] == 0x02 { return isPublic4(Array(a[2..<6])) }
        // Only global unicast, without 2001::/23 (Teredo, ORCHID) and the
        // ranges of documentation.
        guard a[0] & 0xE0 == 0x20 else { return false }
        if a[0] == 0x20, a[1] == 0x01, a[2] < 2 || a[2] == 0x0D && a[3] == 0xB8 { return false }
        return !(a[0] == 0x3F && a[1] == 0xFF && a[2] < 0x10)
    }

    private static func isPublic4(_ a: [UInt8]) -> Bool {
        switch (a[0], a[1], a[2]) {
        case (0, _, _), (10, _, _), (127, _, _), (224..., _, _): false
        case (100, 64...127, _), (169, 254, _), (172, 16...31, _), (192, 168, _), (198, 18...19, _): false
        case (192, 0, 0), (192, 0, 2), (192, 88, 99), (198, 51, 100), (203, 0, 113): false
        default: true
        }
    }

    /// The bytes of a written address (`fe80::1%en0` too).
    static func bytes(_ written: String) -> [UInt8]? {
        let s = String(written.prefix { $0 != "%" })
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, s, &v4) == 1 { return withUnsafeBytes(of: v4) { Array($0) } }
        if inet_pton(AF_INET6, s, &v6) == 1 { return withUnsafeBytes(of: v6) { Array($0) } }
        return nil
    }

    /// Every address of a name; none when it has none, or there is no network.
    public static func lookUp(_ host: String) async -> [[UInt8]] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
                hints.ai_socktype = SOCK_STREAM
                var out: [[UInt8]] = []
                if getaddrinfo(host, "443", &hints, &list) == 0 {
                    var next = list
                    while let info = next?.pointee {
                        if info.ai_family == AF_INET {
                            info.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
                                out.append(withUnsafeBytes(of: p.pointee.sin_addr) { Array($0) })
                            }
                        } else if info.ai_family == AF_INET6 {
                            info.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                                out.append(withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) })
                            }
                        }
                        next = info.ai_next
                    }
                    freeaddrinfo(list)
                }
                done.resume(returning: out)
            }
        }
    }
}

/// What was loaded: a file of this process, gone with its last use.
public final class RemoteFile: Sendable {
    public let url: URL

    init(url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url) }

    public var size: Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    private static let base = FileManager.default.temporaryDirectory
    private static let prefix = "lumi-remote-"

    /// This process's folder.
    static let directory = base.appendingPathComponent(prefix + String(getpid()), isDirectory: true)

    /// Removes the folders of processes that ended.
    static func sweep() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] where name.hasPrefix(prefix) {
            guard let pid = Int32(name.dropFirst(prefix.count)), pid != getpid() else { continue }
            #if os(macOS)
            // Another lumi may be running.
            guard kill(pid, 0) != 0, errno == ESRCH else { continue }
            #endif
            try? fm.removeItem(at: base.appendingPathComponent(name))
        }
    }

    /// An empty file; the extension tells the player what it is.
    static func make(ext: String) -> RemoteFile? {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let safe = String(ext.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(5))
        let url = directory.appendingPathComponent(UUID().uuidString + (safe.isEmpty ? "" : "." + safe))
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
        return RemoteFile(url: url)
    }
}

/// Loads one item that the person pressed.
public struct RemoteMediaLoader: Sendable {
    var lookUp: @Sendable (_ host: String) async -> [[UInt8]]
    /// Tests put their own protocol in.
    var configure: @Sendable (URLSessionConfiguration) -> Void

    static let maxRedirects = 5

    public init() { self.init(lookUp: RemoteMedia.lookUp) }

    init(lookUp: @escaping @Sendable (_ host: String) async -> [[UInt8]],
         configure: @escaping @Sendable (URLSessionConfiguration) -> Void = { _ in }) {
        self.lookUp = lookUp
        self.configure = configure
    }

    /// Nothing of the person or of the account goes with it.
    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        r.httpShouldHandleCookies = false
        r.setValue("*/*", forHTTPHeaderField: "Accept")
        r.setValue("*", forHTTPHeaderField: "Accept-Language")
        r.setValue("lumi", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// The written address, and then every address its name has now. One
    /// that changes in between meets TLS: a machine of the private network
    /// has no certificate for the name, so no request reaches it.
    func refusal(_ url: URL) async -> RemoteMediaRefusal? {
        if let r = RemoteMedia.refusal(url) { return r }
        let found = await lookUp(RemoteMedia.host(url))
        if found.isEmpty { return .failed }
        return found.allSatisfy(RemoteMedia.isPublic) ? nil : .address
    }

    public func load(_ url: URL, maxBytes: Int64) async throws(RemoteMediaRefusal) -> RemoteFile {
        if let r = await refusal(url) { throw r }
        guard !Task.isCancelled else { throw .failed }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.tlsMinimumSupportedProtocolVersion = .TLSv12
        cfg.timeoutIntervalForResource = 600
        configure(cfg)
        let transfer = Transfer(loader: self, ext: url.pathExtension, maxBytes: maxBytes)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { transfer.start(Self.request(url), cfg, done: $0) }
        } onCancel: {
            transfer.cancel()
        }
        return try result.get()
    }

    /// One transfer. The session calls it on its own serial queue; the lock
    /// is for the redirect's lookup and for a cancel.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let loader: RemoteMediaLoader
        private let ext: String
        private let maxBytes: Int64
        private let lock = NSLock()
        private var done: CheckedContinuation<Result<RemoteFile, RemoteMediaRefusal>, Never>?
        private var task: URLSessionDataTask?
        private var why: RemoteMediaRefusal?
        private var file: RemoteFile?
        private var handle: FileHandle?
        private var count: Int64 = 0
        private var redirects = 0

        init(loader: RemoteMediaLoader, ext: String, maxBytes: Int64) {
            self.loader = loader
            self.ext = ext
            self.maxBytes = maxBytes
        }

        func start(_ request: URLRequest, _ cfg: URLSessionConfiguration, done: CheckedContinuation<Result<RemoteFile, RemoteMediaRefusal>, Never>) {
            let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil), task = session.dataTask(with: request)
            let stopped = lock.withLock {
                self.done = done
                self.task = task
                return why != nil
            }
            task.resume()
            if stopped { task.cancel() }
            session.finishTasksAndInvalidate()
        }

        func cancel() { stop(.failed) }

        /// The first reason stays.
        private func stop(_ r: RemoteMediaRefusal) {
            let task = lock.withLock {
                if why == nil { why = r }
                return self.task
            }
            task?.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            redirects += 1
            guard redirects <= RemoteMediaLoader.maxRedirects, let url = request.url else {
                stop(.failed)
                return completionHandler(nil)
            }
            Task {
                if let r = await loader.refusal(url) {
                    stop(r)
                    completionHandler(nil)
                } else {
                    // A new request: nothing is carried over from the last site.
                    completionHandler(RemoteMediaLoader.request(url))
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let isServer = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            // Never a password, a saved one or a certificate of the person.
            completionHandler(isServer ? .performDefaultHandling : .rejectProtectionSpace, nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard (response as? HTTPURLResponse)?.statusCode == 200, let file = RemoteFile.make(ext: ext),
                  let handle = try? FileHandle(forWritingTo: file.url) else {
                stop(.failed)
                return completionHandler(.cancel)
            }
            guard response.expectedContentLength <= maxBytes else {
                stop(.tooLarge)
                return completionHandler(.cancel)
            }
            self.file = file
            self.handle = handle
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            count += Int64(data.count)
            guard count <= maxBytes else { return stop(.tooLarge) }
            do { try handle?.write(contentsOf: data) } catch { stop(.failed) }
        }

        /// The address that answered, once more: the name may have moved.
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            for t in metrics.transactionMetrics where !t.isProxyConnection {
                if let a = t.remoteAddress.flatMap(RemoteMedia.bytes), !RemoteMedia.isPublic(a) { stop(.address) }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            try? handle?.close()
            let (done, why) = lock.withLock {
                defer { self.done = nil }
                return (self.done, self.why)
            }
            if let file, error == nil, why == nil {
                done?.resume(returning: .success(file))
            } else {
                done?.resume(returning: .failure(why ?? .failed))
            }
            file = nil
        }
    }
}
