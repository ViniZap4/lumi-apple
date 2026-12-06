import Foundation

/// Progress, reported after every batch and file.
public struct LinkProgress: Sendable, Equatable {
    public var notesDone = 0
    public var notesTotal = 0
    public var filesDone = 0
    public var filesTotal = 0
    public var bytesSent: Int64 = 0
}

/// Waits `seconds` or throws when cancelled; tests replace it.
public typealias LinkSleeper = @Sendable (TimeInterval) async throws -> Void

public let linkRealSleep: LinkSleeper = { seconds in
    try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
}

/// Everything the command layer steers about a run; all optional.
public struct LinkHooks: Sendable {
    public var root: URL
    public var sleep: LinkSleeper = linkRealSleep
    /// Handed the merge conflicts of a dry run; returns the choice per entry
    /// key. Missing (or no hook) means keep both.
    public var resolve: (@Sendable ([LinkEntry]) async -> [String: LinkResolution])?
    /// Runs once the target vault exists (bind it in books.yaml).
    public var onVault: (@Sendable (LinkRemoteVault) async throws -> Void)?
    public var progress: (@Sendable (LinkProgress) -> Void)?
    /// After a batch is saved; throwing aborts the run there (crash points).
    public var afterBatch: (@Sendable (Int) throws -> Void)?

    public init(root: URL) { self.root = root }
}

/// One note to send.
struct LinkItem: Sendable {
    var key: String
    var path: String
    var content: String
    var mtime: String
}

public enum LinkRunner {
    static let maxAttempts = 6
    static let maxBackoff: TimeInterval = 30
    static let busyAttempts = 4

    /// Network trouble, 429 and 5xx retry; a 401 and everything else do not.
    static func retryable(_ error: Error) -> (hint: TimeInterval, again: Bool) {
        if error is CancellationError { return (0, false) }
        guard let e = error as? LinkAPIError else { return (0, false) }
        switch e {
        case .unauthorized, .fileExists, .filesUnsupported: return (0, false)
        case let .http(status, retry, _):
            return status == 429 || status >= 500 ? (retry ?? 0, true) : (0, false)
        case .network: return (0, true)
        }
    }

    public static func isAuth(_ error: Error) -> Bool { (error as? LinkAPIError) == .unauthorized }

    /// A transient failure a later resume can ride out.
    public static func isTransient(_ error: Error) -> Bool { retryable(error).again }

    static func backoff(_ attempt: Int, _ hint: TimeInterval) -> TimeInterval {
        if hint > 0 { return hint }
        return min(maxBackoff, TimeInterval(1 << min(attempt, 10)))
    }

    /// Notes per request; tests and vectors force small batches.
    nonisolated(unsafe) public static var batchNotes = LinkLimits.maxBatchNotes

    static func split(_ items: [LinkItem]) -> [[LinkItem]] {
        var out: [[LinkItem]] = []
        var cur: [LinkItem] = []
        var size = 0
        for it in items {
            let n = it.content.utf8.count
            if !cur.isEmpty && (cur.count >= batchNotes || size + n > LinkLimits.maxBatchBytes) {
                out.append(cur)
                cur = []
                size = 0
            }
            cur.append(it)
            size += n
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func request(_ batch: [LinkItem], job: String, policy: String, dry: Bool) -> LinkImportRequest {
        LinkImportRequest(job: job, dryRun: dry, onConflict: policy,
                          notes: batch.map { LinkImportNote(key: $0.key, path: $0.path, content: $0.content, mtime: $0.mtime) })
    }

    /// Post `items` in batches (<= 100 notes and <= 7 MiB each) under one
    /// policy, with the same keys on every retry, backoff that honours
    /// Retry-After, and a split on 413. `onBatch` gets every response in
    /// order; throwing stops the send.
    static func sendBatches(api: any LinkAPI, vault: String, job: String, policy: String, dry: Bool,
                            items: [LinkItem], sleep: LinkSleeper,
                            onBatch: ([LinkItem], LinkImportResponse) async throws -> Void) async throws {
        for b in split(items) {
            try await sendOne(api: api, vault: vault, job: job, policy: policy, dry: dry, batch: b, sleep: sleep, onBatch: onBatch)
        }
    }

    private static func sendOne(api: any LinkAPI, vault: String, job: String, policy: String, dry: Bool,
                                batch: [LinkItem], sleep: LinkSleeper,
                                onBatch: ([LinkItem], LinkImportResponse) async throws -> Void) async throws {
        let req = request(batch, job: job, policy: policy, dry: dry)
        var resp: LinkImportResponse?
        var failure: LinkAPIError?
        var attempt = 0
        while true {
            do {
                resp = try await api.importBatch(vaultID: vault, req)
                failure = nil
            } catch {
                failure = error
                resp = nil
            }
            let (hint, again) = failure.map { retryable($0) } ?? (0, false)
            if failure == nil || !again || attempt + 1 >= maxAttempts { break }
            try await sleep(backoff(attempt, hint))
            attempt += 1
        }
        if let f = failure, f.status == 413, batch.count > 1 {
            let half = batch.count / 2
            try await sendOne(api: api, vault: vault, job: job, policy: policy, dry: dry, batch: Array(batch[..<half]), sleep: sleep, onBatch: onBatch)
            try await sendOne(api: api, vault: vault, job: job, policy: policy, dry: dry, batch: Array(batch[half...]), sleep: sleep, onBatch: onBatch)
            return
        }
        if let f = failure { throw f }
        guard var resp else { return }

        // Entries another request of ours still holds come back
        // "skipped / request_in_progress": wait and resend just those.
        var byKey: [String: LinkItem] = [:]
        for it in batch { byKey[it.key] = it }
        var busy: [LinkItem] = []
        var kept: [LinkImportResult] = []
        for r in resp.results {
            if r.status == "skipped" && r.error == "request_in_progress", let it = byKey[r.key] {
                busy.append(it)
            } else {
                kept.append(r)
            }
        }
        if !busy.isEmpty && !dry {
            resp.results = kept
            try await onBatch(batch, resp)
            var i = 0
            while i < busyAttempts && !busy.isEmpty {
                try await sleep(backoff(i, 0))
                i += 1
                var r2: LinkImportResponse
                do {
                    r2 = try await api.importBatch(vaultID: vault, request(busy, job: job, policy: policy, dry: false))
                } catch {
                    if retryable(error).again { continue }
                    throw error
                }
                var left: [LinkItem] = []
                var done: [LinkImportResult] = []
                for r in r2.results {
                    if r.status == "skipped" && r.error == "request_in_progress", let it = byKey[r.key] {
                        left.append(it)
                    } else {
                        done.append(r)
                    }
                }
                r2.results = done
                try await onBatch(busy, r2)
                busy = left
            }
            return // still busy after the attempts: left to a resume
        }
        try await onBatch(batch, resp)
    }

    // MARK: Run

    /// Execute (or resume) a job: create the vault when asked, collect and
    /// resolve the conflicts of a merge, upload notes in batches, then
    /// attachments. The job file is written after every batch, so a kill
    /// leaves at most one batch pending.
    public static func run(api: any LinkAPI, job j: inout LinkJob, hooks h: LinkHooks) async throws {
        let start = Date()
        func finish(_ j: inout LinkJob) {
            j.elapsedMS += Int64(Date().timeIntervalSince(start) * 1000)
            try? j.save()
        }
        do {
            if j.vaultID.isEmpty {
                guard j.mode == .create else { throw LinkJobError.noTargetVault }
                let v: LinkRemoteVault
                do { v = try await api.createVault(name: j.name) } catch { throw error }
                j.vault = v.id
                try j.save()
                try await h.onVault?(v)
            }
            if j.mode == .merge && !j.dryRunDone {
                try await collectConflicts(api: api, job: &j, hooks: h)
                await resolveConflicts(&j, hooks: h)
                j.dryRunDone = true
                try j.save()
            }
            try await uploadNotes(api: api, job: &j, hooks: h)
            try await uploadFiles(api: api, job: &j, hooks: h)
        } catch {
            finish(&j)
            throw error
        }
        finish(&j)
    }

    static func pendingNotes(_ j: LinkJob) -> [Int] {
        j.files.indices.filter { j.files[$0].state == .pending && j.files[$0].isNote }
    }

    /// Read the pending notes from disk; a vanished file is failed and
    /// dropped, an edited one is sent as it is on disk now.
    static func readItems(_ idx: [Int], job j: inout LinkJob, root: URL) -> [LinkItem] {
        var items: [LinkItem] = []
        for i in idx {
            let url = root.appendingPathComponent(j.files[i].path)
            guard let data = try? Data(contentsOf: url) else {
                j.files[i].state = .failed
                j.files[i].err = LinkReason.vanished
                continue
            }
            let sum = LinkScan.sha256Hex(data)
            if sum != j.files[i].sha256 {
                j.files[i].sha256 = sum
                j.files[i].size = Int64(data.count)
            }
            guard let text = String(data: data, encoding: .utf8) else {
                j.files[i].state = .skipped
                j.files[i].err = LinkReason.invalidUTF8
                continue
            }
            items.append(LinkItem(key: j.files[i].key, path: j.files[i].path, content: text, mtime: j.files[i].mtime))
        }
        return items
    }

    static func indexByKey(_ j: LinkJob) -> [String: Int] {
        var m: [String: Int] = [:]
        for (i, e) in j.files.enumerated() { m[e.key] = i }
        return m
    }

    /// The dry run of a merge (`on_conflict=skip`, nothing written, no key
    /// consumed): marks conflicting entries; identical ones become `exists`
    /// so they are not sent.
    public static func collectConflicts(api: any LinkAPI, job j: inout LinkJob, hooks h: LinkHooks) async throws {
        let items = readItems(pendingNotes(j), job: &j, root: h.root)
        let keys = indexByKey(j)
        let vault = j.vaultID
        let jobID = j.job
        var file = j
        try await sendBatches(api: api, vault: vault, job: jobID, policy: "skip", dry: true, items: items, sleep: h.sleep) { _, resp in
            for r in resp.results {
                guard let i = keys[r.key] else { continue }
                switch r.status {
                case "conflict":
                    file.files[i].state = .conflict
                    file.files[i].status = "conflict"
                    if let c = r.conflict { file.files[i].conflict = c }
                case "exists":
                    file.files[i].state = .exists
                    file.files[i].status = "exists"
                    file.files[i].serverID = r.noteID
                    file.files[i].serverPath = r.path
                    if let e = r.epoch { file.files[i].epoch = e }
                case "invalid":
                    file.files[i].state = .failed
                    file.files[i].status = "invalid"
                    file.files[i].err = r.error
                default: break
                }
            }
        }
        j = file
    }

    static func resolveConflicts(_ j: inout LinkJob, hooks h: LinkHooks) async {
        let idx = j.files.indices.filter { j.files[$0].state == .conflict && j.files[$0].isNote }
        guard !idx.isEmpty else { return }
        var choices: [String: LinkResolution] = [:]
        if let resolve = h.resolve { choices = await resolve(idx.map { j.files[$0] }) }
        for i in idx {
            let choice = choices[j.files[i].key] ?? .keepBoth
            j.files[i].resolution = choice.rawValue
            switch choice {
            case .keepLocal:
                j.files[i].state = .pending
            case .keepServer:
                j.files[i].state = .skipped
                j.files[i].err = LinkReason.keepServer
            case .skip:
                j.files[i].state = .skipped
                j.files[i].err = LinkResolution.skip.rawValue
            case .keepBoth:
                j.files[i].state = .pending
            }
        }
    }

    static func applyResult(_ e: inout LinkEntry, _ r: LinkImportResult) {
        e.status = r.status
        e.serverID = r.noteID
        e.serverPath = r.path
        e.err = r.error
        e.resolved = r.resolution
        if let ep = r.epoch { e.epoch = ep }
        switch r.status {
        case "created", "updated":
            e.state = .sent
            e.err = ""
        case "exists":
            e.state = .exists
            e.err = ""
        case "conflict":
            e.state = .conflict
        case "skipped":
            e.state = .skipped
            if e.err.isEmpty { e.err = "skipped" }
        default:
            e.state = .failed
            if e.err.isEmpty { e.err = r.status }
        }
    }

    static func uploadNotes(api: any LinkAPI, job j: inout LinkJob, hooks h: LinkHooks) async throws {
        let pend = pendingNotes(j)
        let total = pend.count
        guard total > 0 else { return }
        var groups: [String: [Int]] = [:]
        for i in pend {
            let policy = j.files[i].resolution == LinkResolution.keepLocal.rawValue ? "overwrite" : "keep_both"
            groups[policy, default: []].append(i)
        }
        let keys = indexByKey(j)
        var done = 0
        for policy in ["keep_both", "overwrite"] {
            guard var es = groups[policy] else { continue }
            es.sort { j.files[$0].path < j.files[$1].path }
            let items = readItems(es, job: &j, root: h.root)
            var sentBytes: [String: Int] = [:]
            for it in items { sentBytes[it.key] = it.content.utf8.count }
            let vault = j.vaultID
            let jobID = j.job
            var file = j
            defer { j = file }
            try await sendBatches(api: api, vault: vault, job: jobID, policy: policy, dry: false, items: items, sleep: h.sleep) { _, resp in
                for r in resp.results {
                    guard let i = keys[r.key] else { continue }
                    applyResult(&file.files[i], r)
                    if file.files[i].state != .pending { done += 1 }
                    file.bytesSent += Int64(sentBytes[r.key] ?? 0)
                }
                file.batches += 1
                try file.save()
                h.progress?(LinkProgress(notesDone: done, notesTotal: total, bytesSent: file.bytesSent))
                try h.afterBatch?(file.batches)
            }
        }
    }

    static func withRetry<T: Sendable>(_ sleep: LinkSleeper, _ body: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do { return try await body() } catch {
                let (hint, again) = retryable(error)
                if !again || attempt + 1 >= maxAttempts { throw error }
                try await sleep(backoff(attempt, hint))
                attempt += 1
            }
        }
    }

    static func uploadFiles(api: any LinkAPI, job j: inout LinkJob, hooks h: LinkHooks) async throws {
        let pend = j.files.indices.filter { j.files[$0].state == .pending && j.files[$0].kind == .file }
        guard !pend.isEmpty else { return }
        let vault = j.vaultID
        var remote: [String: String] = [:]
        do {
            let list = try await withRetry(h.sleep) { try await api.listFiles(vaultID: vault) }
            for f in list { remote[f.path] = f.sha256 }
        } catch LinkAPIError.filesUnsupported {
            for i in pend {
                j.files[i].state = .skipped
                j.files[i].err = LinkReason.unsupported
            }
            try j.save()
            return
        }
        for (n, i) in pend.enumerated() {
            if let sha = remote[j.files[i].path] {
                if sha == j.files[i].sha256 {
                    j.files[i].state = .exists
                    j.files[i].status = "exists"
                } else {
                    j.files[i].state = .conflict
                    j.files[i].err = LinkReason.fileExists
                }
                continue
            }
            let path = j.files[i].path
            let url = h.root.appendingPathComponent(path)
            do {
                try await withRetry(h.sleep) {
                    guard let data = try? Data(contentsOf: url) else {
                        throw LinkAPIError.network(LinkReason.vanished)
                    }
                    try await api.uploadFile(vaultID: vault, path: path, data: data, createOnly: true)
                }
                j.files[i].state = .sent
                j.files[i].status = "created"
                j.bytesSent += j.files[i].size
            } catch LinkAPIError.fileExists {
                j.files[i].state = .conflict
                j.files[i].err = LinkReason.fileExists
            } catch LinkAPIError.filesUnsupported {
                j.files[i].state = .skipped
                j.files[i].err = LinkReason.unsupported
            } catch let e as LinkAPIError {
                switch e {
                case .unauthorized: throw e
                case .http(let s, _, _) where s == 413 || s == 415:
                    j.files[i].state = .skipped
                    j.files[i].err = s == 413 ? LinkReason.tooLarge : LinkReason.unsupported
                case .network(let m) where m == LinkReason.vanished:
                    j.files[i].state = .failed
                    j.files[i].err = LinkReason.vanished
                default:
                    if retryable(e).again { throw e } // transient and out of attempts: resume later
                    j.files[i].state = .failed
                    j.files[i].err = "\(e)"
                }
            }
            try j.save()
            h.progress?(LinkProgress(notesDone: 0, notesTotal: 0, filesDone: n + 1, filesTotal: pend.count, bytesSent: j.bytesSent))
        }
    }
}

/// The local side of `keep_server` (§2.5, owner decision 1): the person's
/// file is saved under `.lumi/replaced/<timestamp>/<path>` before the
/// server's text takes its place.
public enum LinkReplace {
    /// Returns the backup path, relative to the book.
    @discardableResult
    public static func replaceLocal(root: URL, path: String, with text: String, now: Date = Date()) throws -> String {
        let src = root.appendingPathComponent(path)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let rel = ".lumi/replaced/\(f.string(from: now))/\(path)"
        let backup = root.appendingPathComponent(rel)
        if let data = try? Data(contentsOf: src) {
            try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: backup.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw LinkJobError.writeFailed
            }
        }
        try FileManager.default.createDirectory(at: src.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: src, options: .atomic)
        return rel
    }
}
