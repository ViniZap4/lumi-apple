import Foundation

/// Job mode (§2.2): a new vault or a merge into an existing one.
public enum LinkMode: String, Codable, Sendable {
    case create, merge
}

/// The resumable upload state (§2.3). It holds paths, hashes and keys,
/// never content or secrets. The JSON is the TUI's job file.
public struct LinkJob: Codable, Sendable {
    public static let version = 1

    public var v: Int
    public var job: String
    public var server: String
    public var account: String
    public var vault: String?
    public var mode: LinkMode
    public var name: String
    public var bookID: String
    public var root: String
    /// The disclosure was accepted for this job (resume does not ask again).
    public var accepted: Bool
    /// Merge conflicts were already collected and resolved.
    public var dryRunDone: Bool
    public var files: [LinkEntry]
    public var startedAt: Date
    /// Accumulate over every run of the job.
    public var elapsedMS: Int64
    public var bytesSent: Int64
    public var batches: Int
    public var resumed: Int

    /// Where the job is stored (not part of the file).
    public var path: URL?

    public init(path: URL?, server: String, account: String, mode: LinkMode, name: String,
                manifest: LinkManifest, now: Date = Date()) {
        v = Self.version
        job = ULID.make()
        self.server = server
        self.account = account
        vault = nil
        self.mode = mode
        self.name = name
        bookID = ""
        root = ""
        accepted = false
        dryRunDone = false
        files = manifest.entries
        startedAt = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        elapsedMS = 0
        bytesSent = 0
        batches = 0
        resumed = 0
        self.path = path
    }

    enum CodingKeys: String, CodingKey {
        case v, job, server, account, vault, mode, name, root, accepted, files, batches, resumed
        case bookID = "book_id"
        case dryRunDone = "dry_run_done"
        case startedAt = "started_at"
        case elapsedMS = "elapsed_ms"
        case bytesSent = "bytes_sent"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
        job = try c.decode(String.self, forKey: .job)
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        account = try c.decodeIfPresent(String.self, forKey: .account) ?? ""
        vault = try c.decodeIfPresent(String.self, forKey: .vault)
        mode = try c.decodeIfPresent(LinkMode.self, forKey: .mode) ?? .create
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        bookID = try c.decodeIfPresent(String.self, forKey: .bookID) ?? ""
        root = try c.decodeIfPresent(String.self, forKey: .root) ?? ""
        accepted = try c.decodeIfPresent(Bool.self, forKey: .accepted) ?? false
        dryRunDone = try c.decodeIfPresent(Bool.self, forKey: .dryRunDone) ?? false
        files = try c.decodeIfPresent([LinkEntry].self, forKey: .files) ?? []
        let started = try c.decodeIfPresent(String.self, forKey: .startedAt)
        startedAt = started.flatMap(Self.parseDate) ?? Date(timeIntervalSince1970: 0)
        elapsedMS = try c.decodeIfPresent(Int64.self, forKey: .elapsedMS) ?? 0
        bytesSent = try c.decodeIfPresent(Int64.self, forKey: .bytesSent) ?? 0
        batches = try c.decodeIfPresent(Int.self, forKey: .batches) ?? 0
        resumed = try c.decodeIfPresent(Int.self, forKey: .resumed) ?? 0
        path = nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(job, forKey: .job)
        try c.encode(server, forKey: .server)
        if !account.isEmpty { try c.encode(account, forKey: .account) }
        try c.encode(vault, forKey: .vault)
        try c.encode(mode, forKey: .mode)
        if !name.isEmpty { try c.encode(name, forKey: .name) }
        if !bookID.isEmpty { try c.encode(bookID, forKey: .bookID) }
        if !root.isEmpty { try c.encode(root, forKey: .root) }
        if accepted { try c.encode(true, forKey: .accepted) }
        if dryRunDone { try c.encode(true, forKey: .dryRunDone) }
        try c.encode(files, forKey: .files)
        try c.encode(Self.formatDate(startedAt), forKey: .startedAt)
        if elapsedMS != 0 { try c.encode(elapsedMS, forKey: .elapsedMS) }
        if bytesSent != 0 { try c.encode(bytesSent, forKey: .bytesSent) }
        if batches != 0 { try c.encode(batches, forKey: .batches) }
        if resumed != 0 { try c.encode(resumed, forKey: .resumed) }
    }

    static func formatDate(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    // MARK: Locations (owner decision 2)

    /// Default job location, `<cache>/lumi/books/<id>.link.json`.
    public static func cachePath(cacheDir: URL, bookID: String) -> URL {
        cacheDir.appendingPathComponent(bookID + ".link.json")
    }

    /// The per-book option: `<book>/.lumi/link.json` (portable).
    public static func inBookPath(root: URL) -> URL {
        root.appendingPathComponent(".lumi", isDirectory: true).appendingPathComponent("link.json")
    }

    /// `<UserCacheDir>/lumi/books`.
    public static func defaultCacheDir() -> URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("lumi", isDirectory: true)
            .appendingPathComponent("books", isDirectory: true)
    }

    // MARK: Persistence

    /// The job at `url`, nil when there is none.
    public static func load(_ url: URL) throws -> LinkJob? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var j = try JSONDecoder().decode(LinkJob.self, from: data)
        if j.v > Self.version { throw LinkJobError.newerFormat(j.v) }
        j.path = url
        return j
    }

    /// The first job found for a book, cache location first.
    public static func find(bookID: String, root: URL?, cacheDir: URL = defaultCacheDir()) throws -> LinkJob? {
        var candidates = [cachePath(cacheDir: cacheDir, bookID: bookID)]
        if let root { candidates.append(inBookPath(root: root)) }
        for url in candidates {
            if let j = try load(url) { return j }
        }
        return nil
    }

    /// Write atomically (temp file in the same folder, fsync, rename) at 0600.
    public func save() throws {
        guard let path else { throw LinkJobError.noPath }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try enc.encode(self)
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let tmp = dir.appendingPathComponent(".link-\(UUID().uuidString.prefix(8)).json")
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw LinkJobError.writeFailed
        }
        do {
            let h = try FileHandle(forWritingTo: tmp)
            try h.write(contentsOf: data)
            try h.synchronize()
            try h.close()
            if rename(tmp.path, path.path) != 0 { throw LinkJobError.writeFailed }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    /// Delete the job file (a finished job the person dismissed).
    public func discard() {
        if let path { try? FileManager.default.removeItem(at: path) }
    }

    // MARK: Queries

    public var remaining: Int { files.filter { $0.state == .pending }.count }

    /// Something is still pending, or a failure needs attention
    /// ("Subida incompleta", §2.6).
    public var unfinished: Bool {
        files.contains { $0.state == .pending || $0.state == .failed }
    }

    /// Merge a fresh scan into a job being resumed (§2.3): a sent entry whose
    /// size or sha256 changed goes back to pending (it goes through the merge
    /// rules as an edit); a file that vanished is failed; a new file is
    /// appended as pending. Returns how many entries changed.
    @discardableResult
    public mutating func refresh(with m: LinkManifest) -> Int {
        var cur: [String: LinkEntry] = [:]
        for e in m.entries { cur[e.path] = e }
        var changed = 0
        var seen = Set<String>()
        for i in files.indices {
            seen.insert(files[i].path)
            guard let now = cur[files[i].path] else {
                if !(files[i].state == .failed && files[i].err == LinkReason.vanished) { changed += 1 }
                files[i].state = .failed
                files[i].err = LinkReason.vanished
                continue
            }
            if now.sha256 != files[i].sha256 || now.size != files[i].size {
                changed += 1
                files[i].sha256 = now.sha256
                files[i].size = now.size
                files[i].mtime = now.mtime
                files[i].noteID = now.noteID
                files[i].sensitive = now.sensitive
                if now.state == .skipped {
                    files[i].state = .skipped
                    files[i].err = now.err
                } else {
                    files[i].state = .pending
                    files[i].err = ""
                    files[i].status = ""
                }
            } else if files[i].state == .failed && files[i].err == LinkReason.vanished {
                files[i].state = .pending
                files[i].err = ""
                changed += 1
            }
            files[i].sensitive = now.sensitive
        }
        for e in m.entries where !seen.contains(e.path) {
            files.append(e)
            changed += 1
        }
        return changed
    }

    public var vaultID: String { vault ?? "" }
}

public enum LinkJobError: Error, Equatable {
    case newerFormat(Int)
    case noPath
    case writeFailed
    case noTargetVault
}

/// A conflict, skipped, invalid or failed entry of the report.
public struct LinkProblem: Sendable, Equatable, Hashable {
    public var path: String
    public var state: LinkState
    public var reason: String
    public var resolution: String
    public var resolved: String
    public var copyPath: String
}

/// The final account of a job (§2.6).
public struct LinkReport: Sendable, Equatable {
    public var job: String
    public var server: String
    public var vault: String
    public var mode: LinkMode
    public var notes = 0
    public var canvases = 0
    public var files = 0
    public var counts: [String: Int] = [:]
    public var serverCounts: [String: Int] = [:]
    public var bytes: Int64
    public var elapsedMS: Int64
    public var resumed: Int
    public var epochs: [String] = []
    public var problems: [LinkProblem] = []
    /// The book stays bound but flagged "Subida incompleta".
    public var incomplete: Bool

    public static func build(_ j: LinkJob) -> LinkReport {
        var r = LinkReport(job: j.job, server: j.server, vault: j.vaultID, mode: j.mode, bytes: j.bytesSent,
                           elapsedMS: j.elapsedMS, resumed: j.resumed, incomplete: j.unfinished)
        var epochs: [String] = []
        for e in j.files {
            switch e.kind {
            case .note: r.notes += 1
            case .canvas: r.canvases += 1
            case .file: r.files += 1
            }
            r.counts[e.state.rawValue, default: 0] += 1
            if !e.status.isEmpty { r.serverCounts[e.status, default: 0] += 1 }
            if !e.epoch.isEmpty { epochs.append(e.epoch) }
            switch e.state {
            case .conflict, .skipped, .failed:
                r.problems.append(LinkProblem(path: e.path, state: e.state, reason: e.err, resolution: e.resolution,
                                              resolved: "", copyPath: ""))
            case .sent, .exists:
                if e.resolved == LinkResolution.keepBoth.rawValue, !e.serverPath.isEmpty, e.serverPath != e.path {
                    r.problems.append(LinkProblem(path: e.path, state: e.state, reason: "",
                                                  resolution: LinkResolution.keepBoth.rawValue,
                                                  resolved: e.resolved, copyPath: e.serverPath))
                }
            case .pending: break
            }
        }
        if !epochs.isEmpty {
            epochs.sort()
            r.epochs = [epochs[0], epochs[epochs.count - 1]]
        }
        return r
    }

    /// A copyable plain-text block (no note text, only paths and counts).
    public func plainText(name: String) -> String {
        var out = ["\(name) -> \(server) (\(vault))"]
        out.append("notes \(notes), canvases \(canvases), files \(files)")
        out.append("sent \(counts["sent", default: 0]), exists \(counts["exists", default: 0]), conflict \(counts["conflict", default: 0]), skipped \(counts["skipped", default: 0]), failed \(counts["failed", default: 0]), pending \(counts["pending", default: 0])")
        out.append("bytes \(bytes), ms \(elapsedMS)")
        if epochs.count == 2 { out.append("epochs \(epochs[0]) .. \(epochs[1])") }
        for p in problems {
            var line = "\(p.state.rawValue) \(p.path)"
            let why = p.reason.isEmpty ? p.resolution : p.reason
            if !why.isEmpty { line += " (\(why))" }
            if !p.copyPath.isEmpty { line += " -> \(p.copyPath)" }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }
}
