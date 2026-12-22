import Foundation

// Attachments v1 (batch 2026-12-02, SPEC.md "Files"): binary files live
// in the book directory beside the notes, outside the CRDT. Book-relative
// paths, the same path rules as notes. The client reads them with the
// account's session token (an image URL cannot carry it), caches the
// bytes in memory by strong ETag (sha256), and uploads pasted / dropped
// files to `attachments/<name>` with `If-None-Match: *` so it never
// clobbers someone else's file.

/// One attachment as the server lists / returns it.
public struct AttachmentInfo: Decodable, Sendable, Equatable {
    public let path: String
    public let size: Int64
    public let mime: String?
    public let sha256: String?

    enum CodingKeys: String, CodingKey { case path, size, mime, sha256 }

    public init(path: String, size: Int64, mime: String? = nil, sha256: String? = nil) {
        self.path = path
        self.size = size
        self.mime = mime
        self.sha256 = sha256
    }
}

/// Why an attachment request failed, with the pt-BR copy the UI shows.
public enum AttachmentError: Error, Sendable, Equatable {
    case notFound
    case exists
    case tooLarge(maxBytes: Int64?)
    case unsupportedType
    case invalidPath
    case forbidden(String)
    case unauthorized
    case network(String)
    case server(Int)

    public var message: String {
        switch self {
        case .notFound: return L("errors.file.not_found")
        case .exists: return L("errors.file.exists")
        case let .tooLarge(max):
            let mb = max.map { Int(($0 + 1_048_575) / 1_048_576) } ?? 25
            return L("errors.file.too_large", mb)
        case .unsupportedType: return L("errors.file.unsupported")
        case .invalidPath: return L("errors.file.invalid_name")
        case let .forbidden(code):
            return code == "mirror_read_only" ? L("errors.file.read_only") : L("errors.file.forbidden")
        case .unauthorized: return L("errors.file.unauthorized")
        case let .network(m): return L("errors.file.network", m)
        case let .server(s): return L("errors.file.server", s)
        }
    }

    static func from(status: Int, body: Data) -> AttachmentError {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let code = obj?["error"] as? String ?? ""
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden(code)
        case 404: return .notFound
        case 412: return .exists
        case 413: return .tooLarge(maxBytes: (obj?["max_bytes"] as? NSNumber)?.int64Value)
        case 415: return .unsupportedType
        case 400: return code == "invalid_path" ? .invalidPath : .server(400)
        default: return .server(status)
        }
    }
}

/// The file types v1 accepts (extension; the server also sniffs).
public enum AttachmentKind {
    public static let mimeByExtension: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
        "webp": "image/webp", "avif": "image/avif",
        "mp4": "video/mp4", "webm": "video/webm", "mov": "video/quicktime",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "ogg": "audio/ogg", "wav": "audio/wav",
        "pdf": "application/pdf",
    ]

    public static func mime(for path: String) -> String? {
        mimeByExtension[(path as NSString).pathExtension.lowercased()]
    }

    public static func isAllowed(_ path: String) -> Bool { mime(for: path) != nil }
}

/// Upload naming (ATTACHMENTS "Upload UX").
public enum AttachmentNaming {
    public static let folder = "attachments"

    /// `colado-YYYYMMDD-HHMMSS.png` for a pasted clipboard image.
    public static func pastedName(now: Date = Date(), ext: String = "png", timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "colado-\(f.string(from: now)).\(ext)"
    }

    /// A dropped file's name made safe for a book path: no slashes,
    /// backslashes, control characters or leading dots, and none of the
    /// signs that end or split a link (the web's rule).
    public static func sanitize(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        s = String(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.map(Character.init))
        s = s.map { "[]|#^".contains($0) ? " " : String($0) }.joined().split(separator: " ").joined(separator: " ")
        while s.hasPrefix(".") { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "arquivo" : s
    }

    /// `foto.png` → `foto 2.png`, `foto 3.png`… (`n` ≥ 2).
    public static func deduped(_ name: String, _ n: Int) -> String {
        guard n >= 2 else { return name }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        return ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
    }
}

/// REST for `/api/vaults/:vault/files`. Raw bytes in and out.
public struct AttachmentsClient: Sendable {
    public let baseURL: URL
    public let token: String?
    public let vaultID: UUID
    public let session: URLSession

    public init(baseURL: URL, token: String?, vaultID: UUID, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.vaultID = vaultID
        self.session = session
    }

    /// `files/a%20b/c.png`: each segment percent-encoded.
    func url(_ path: String, query: String? = nil) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#;")
        let enc = path.split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        let base = "/api/vaults/\(vaultID.uuidString.lowercased())/files" + (enc.isEmpty ? "" : "/" + enc)
        return LumiAPIClient.endpoint(baseURL, base + (query.map { "?" + $0 } ?? ""))
    }

    private func authorized(_ url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token { req.setValue(token, forHTTPHeaderField: "X-Lumi-Token") }
        return req
    }

    public enum Fetched: Sendable, Equatable {
        case data(Data, etag: String?, mime: String?)
        case notModified
    }

    /// `GET files/*path`, conditional on `etag`.
    public func get(_ path: String, etag: String? = nil) async throws(AttachmentError) -> Fetched {
        guard let url = url(path) else { throw .invalidPath }
        var req = authorized(url, method: "GET")
        if let etag { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, resp) = try await send(req)
        if resp.statusCode == 304 { return .notModified }
        guard (200..<300).contains(resp.statusCode) else { throw AttachmentError.from(status: resp.statusCode, body: data) }
        return .data(data, etag: resp.value(forHTTPHeaderField: "ETag"), mime: resp.value(forHTTPHeaderField: "Content-Type"))
    }

    /// `PUT files/*path`; `create` → `If-None-Match: *` (412 → `.exists`).
    public func put(_ path: String, data: Data, mime: String, create: Bool = true) async throws(AttachmentError) -> AttachmentInfo {
        guard let url = url(path) else { throw .invalidPath }
        var req = authorized(url, method: "PUT")
        req.setValue(mime, forHTTPHeaderField: "Content-Type")
        if create { req.setValue("*", forHTTPHeaderField: "If-None-Match") }
        req.httpBody = data
        let (body, resp) = try await send(req)
        guard (200..<300).contains(resp.statusCode) else { throw AttachmentError.from(status: resp.statusCode, body: body) }
        if let info = try? JSONDecoder().decode(AttachmentInfo.self, from: body) { return info }
        return AttachmentInfo(path: path, size: Int64(data.count), mime: mime, sha256: resp.value(forHTTPHeaderField: "ETag"))
    }

    /// `GET files?prefix=` — a bare array.
    public func list(prefix: String = "") async throws(AttachmentError) -> [AttachmentInfo] {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        let q = prefix.isEmpty ? nil : "prefix=" + (prefix.addingPercentEncoding(withAllowedCharacters: allowed) ?? prefix)
        guard let url = url("", query: q) else { throw .invalidPath }
        let (data, resp) = try await send(authorized(url, method: "GET"))
        guard (200..<300).contains(resp.statusCode) else { throw AttachmentError.from(status: resp.statusCode, body: data) }
        do { return try JSONDecoder().decode([AttachmentInfo].self, from: data) } catch { throw .server(resp.statusCode) }
    }

    /// Upload `data` as `attachments/<name>`, adding " 2", " 3"… while the
    /// name is taken (412). Returns the book path written.
    public func upload(name: String, data: Data, maxTries: Int = 20) async throws(AttachmentError) -> String {
        let clean = AttachmentNaming.sanitize(name)
        guard let mime = AttachmentKind.mime(for: clean) else { throw .unsupportedType }
        for n in 1...maxTries {
            let path = AttachmentNaming.folder + "/" + AttachmentNaming.deduped(clean, n)
            do {
                let info = try await put(path, data: data, mime: mime, create: true)
                return info.path.isEmpty ? path : info.path
            } catch .exists {
                continue
            }
        }
        throw .exists
    }

    private func send(_ req: URLRequest) async throws(AttachmentError) -> (Data, HTTPURLResponse) {
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw AttachmentError.server(0) }
            return (data, http)
        } catch let e as AttachmentError {
            throw e
        } catch {
            throw .network(error.localizedDescription)
        }
    }
}

/// In-memory blob cache keyed by (vault, path), validated by ETag. LGPD:
/// nothing touches disk; `clear()` on sign-out / revoke. Feed catch-up
/// invalidates changed paths and bumps `version` so open views refetch.
public final class AttachmentCache: @unchecked Sendable {
    public static let shared = AttachmentCache()

    public struct Entry: Sendable {
        public var data: Data
        public var etag: String?
        public var mime: String?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var bytes = 0
    private var versions: [String: Int] = [:]
    public let capacity: Int

    public init(capacity: Int = 96 * 1_048_576) { self.capacity = capacity }

    static func key(_ vault: String, _ path: String) -> String { vault + "\u{1}" + path }

    public func get(vault: String, path: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return entries[Self.key(vault, path)]
    }

    public func put(vault: String, path: String, _ entry: Entry) {
        lock.lock(); defer { lock.unlock() }
        let k = Self.key(vault, path)
        if let old = entries[k] { bytes -= old.data.count; order.removeAll { $0 == k } }
        entries[k] = entry
        order.append(k)
        bytes += entry.data.count
        while bytes > capacity, order.count > 1, let first = order.first {
            order.removeFirst()
            bytes -= entries.removeValue(forKey: first)?.data.count ?? 0
        }
    }

    /// Changed on the server: drop the bytes, bump the path's version.
    public func invalidate(vault: String, paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock()
        for p in paths {
            let k = Self.key(vault, p)
            bytes -= entries.removeValue(forKey: k)?.data.count ?? 0
            order.removeAll { $0 == k }
            versions[k, default: 0] += 1
        }
        lock.unlock()
        NotificationCenter.default.post(name: Self.didInvalidate, object: nil, userInfo: ["vault": vault, "paths": paths])
    }

    /// Version of a path (changes after each invalidation).
    public func version(vault: String, path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return versions[Self.key(vault, path)] ?? 0
    }

    public func clear() {
        lock.lock()
        entries.removeAll(); order.removeAll(); bytes = 0
        lock.unlock()
    }

    public static let didInvalidate = Notification.Name("lumi.attachments.invalidate")

    /// Bytes for `path`: the cached copy when the server says 304.
    public func load(_ client: AttachmentsClient, path: String) async throws(AttachmentError) -> Entry {
        let vault = client.vaultID.uuidString.lowercased()
        let cached = get(vault: vault, path: path)
        switch try await client.get(path, etag: cached?.etag) {
        case .notModified:
            if let cached { return cached }
            // A 304 without a copy (raced eviction): fetch unconditionally.
            guard case let .data(d, etag, mime) = try await client.get(path) else { throw .server(304) }
            let e = Entry(data: d, etag: etag, mime: mime)
            put(vault: vault, path: path, e)
            return e
        case let .data(d, etag, mime):
            let e = Entry(data: d, etag: etag, mime: mime)
            put(vault: vault, path: path, e)
            return e
        }
    }
}

/// The written attachment reference behind a rendered media URL, and its
/// book path (ATTACHMENTS "Resolution": relative to the note's folder,
/// the book root, then a unique basename — `LinkRouting.resolveLinkPath`).
public enum AttachmentRef {
    /// What the note wrote, relative to its folder (`/x` = book root):
    /// a relative URL decodes once; a file URL under `root` is made
    /// relative to the note's folder again. nil: not a book file (http,
    /// or a file outside the book).
    public static func written(_ url: URL, root: URL?, notePath: String?) -> String? {
        if url.isFileURL {
            guard let root else { return nil }
            let r = root.standardizedFileURL.path
            let p = url.standardizedFileURL.path
            guard p.hasPrefix(r + "/") else { return nil }
            let rel = String(p.dropFirst(r.count + 1))
            let dir = notePath.map { NoteTree.dirOf(NoteTree.normalizePath($0)) } ?? ""
            if dir.isEmpty { return rel }
            if rel.hasPrefix(dir + "/") { return String(rel.dropFirst(dir.count + 1)) }
            return "/" + rel
        }
        guard url.scheme == nil else { return nil }
        let raw = url.relativeString
        let path = String(raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        let decoded = path.removingPercentEncoding ?? path
        return decoded.isEmpty ? nil : decoded
    }

    /// Book path of `written` among the book's files, or nil (missing).
    public static func resolve(_ written: String, notePath: String?, files: [String]) -> String? {
        // A `#` or `|` left after decoding is part of a file's name.
        if written.contains(where: { "#|".contains($0) }) {
            let dir = written.hasPrefix("/") ? "" : notePath.map { NoteTree.dirOf(NoteTree.normalizePath($0)) } ?? ""
            let want = LinkRouting.nfc(LinkRouting.joinPath(dir, written))
            if let hit = files.first(where: { LinkRouting.nfc($0) == want }) { return hit }
        }
        return LinkRouting.resolveLinkPath(written, from: notePath ?? "", paths: files, extensions: [])
    }
}

/// A server book's attachments: the file list (for resolution, refreshed
/// after file changes or a miss) and the bytes (ETag cache).
public actor RemoteAttachments {
    public let client: AttachmentsClient
    private var files: [String]?
    private var listedAt = Date.distantPast
    private let cache: AttachmentCache

    public init(client: AttachmentsClient, cache: AttachmentCache = .shared) {
        self.client = client
        self.cache = cache
    }

    public enum Result: Sendable, Equatable {
        case data(Data, path: String, mime: String?)
        case missing(String)
        case failed(String)
    }

    public func invalidateList() { files = nil }

    private func list(force: Bool) async throws(AttachmentError) -> [String] {
        if !force, let files { return files }
        let l = try await client.list().map(\.path)
        files = l
        listedAt = Date()
        return l
    }

    public func load(_ written: String, notePath: String?) async -> Result {
        do {
            var path = AttachmentRef.resolve(written, notePath: notePath, files: try await list(force: false))
            if path == nil, Date().timeIntervalSince(listedAt) > 5 {
                path = AttachmentRef.resolve(written, notePath: notePath, files: try await list(force: true))
            }
            guard let path else { return .missing(written) }
            let e = try await cache.load(client, path: path)
            return .data(e.data, path: path, mime: e.mime)
        } catch .notFound {
            return .missing(written)
        } catch {
            return .failed(error.message)
        }
    }
}

/// A local book's attachments: files under the root (allowlisted
/// extensions, `.lumi/` and dot-folders skipped), resolved like links.
public enum LocalAttachments {
    public static func files(in root: URL, limit: Int = 20_000) -> [String] {
        let fm = FileManager.default
        let r = root.standardizedFileURL.path
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        for case let url as URL in e {
            guard AttachmentKind.isAllowed(url.lastPathComponent) else { continue }
            let p = url.standardizedFileURL.path
            guard p.hasPrefix(r + "/") else { continue }
            out.append(String(p.dropFirst(r.count + 1)))
            if out.count >= limit { break }
        }
        return out
    }

    /// Write `data` as `name` into `root`'s `attachments/` (sanitised,
    /// deduped " 2", " 3"…, never overwriting): the book path. `root` is
    /// the folder of the book the note lives in — a cross-book pane's own,
    /// never the open book's (SPEC-PARTE2 §3.1).
    public static func write(name: String, data: Data, root: URL, maxBytes: Int = 25 * 1_048_576) throws(AttachmentError) -> String {
        let clean = AttachmentNaming.sanitize(name)
        guard AttachmentKind.isAllowed(clean) else { throw .unsupportedType }
        guard data.count <= maxBytes else { throw .tooLarge(maxBytes: Int64(maxBytes)) }
        let dir = root.appendingPathComponent(AttachmentNaming.folder, isDirectory: true)
        let fm = FileManager.default
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch { throw .network(error.localizedDescription) }
        for n in 1...50 {
            let file = AttachmentNaming.deduped(clean, n)
            let url = dir.appendingPathComponent(file)
            if fm.fileExists(atPath: url.path) { continue }
            do { try data.write(to: url, options: .withoutOverwriting) } catch { continue }
            return AttachmentNaming.folder + "/" + file
        }
        throw .exists
    }

    /// Book path of `written`, or nil.
    public static func resolve(_ written: String, notePath: String?, root: URL) -> String? {
        AttachmentRef.resolve(written, notePath: notePath, files: files(in: root))
    }
}
