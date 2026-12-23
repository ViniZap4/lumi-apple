import Foundation
import Observation

/// Resolution of the conflicts of a merge, one by one with "apply to all
/// remaining" (§2.5, owner decision 1).
public struct LinkConflictPlan: Sendable, Equatable {
    public private(set) var items: [LinkEntry]
    public private(set) var choices: [String: LinkResolution] = [:]
    public private(set) var cursor = 0

    public init(items: [LinkEntry]) { self.items = items }

    public var current: LinkEntry? { cursor < items.count ? items[cursor] : nil }
    public var isDone: Bool { cursor >= items.count }

    /// Choose for the current conflict; `applyToRest` fills every remaining
    /// one with the same choice.
    public mutating func choose(_ r: LinkResolution, applyToRest: Bool = false) {
        guard cursor < items.count else { return }
        if applyToRest {
            for e in items[cursor...] { choices[e.key] = r }
            cursor = items.count
        } else {
            choices[items[cursor].key] = r
            cursor += 1
        }
    }

    /// Step back to change the previous choice.
    public mutating func back() {
        guard cursor > 0 else { return }
        cursor -= 1
        choices[items[cursor].key] = nil
    }
}

/// The write step "give the notes an id" (§2.5, D6): files without a
/// frontmatter `id` get the one the server will derive for them, once per
/// job, never when two files would share an id.
public enum LinkIDWriter {
    /// Indices (into `entries`) of pending notes that would get an id.
    public static func candidates(root: URL, entries: [LinkEntry]) -> [Int] {
        var taken = Set<String>()
        var idx: [Int] = []
        for i in entries.indices where entries[i].state == .pending && entries[i].kind == .note {
            let e = entries[i]
            if let data = try? Data(contentsOf: root.appendingPathComponent(e.path)),
               let text = String(data: data, encoding: .utf8), !LinkScan.hasFrontmatterID(text) {
                idx.append(i)
            } else {
                taken.insert(e.noteID)
            }
        }
        var todo: [Int] = []
        for i in idx where !taken.contains(entries[i].noteID) {
            taken.insert(entries[i].noteID)
            todo.append(i)
        }
        return todo
    }

    /// Write the ids, updating size and hash of each entry. Returns the count.
    @discardableResult
    public static func write(root: URL, entries: inout [LinkEntry], at todo: [Int]) -> Int {
        var n = 0
        for i in todo {
            let files = BookFiles(root: root)
            guard let data = try? files.read(entries[i].path), let text = String(data: data, encoding: .utf8) else { continue }
            let out = Data(LinkScan.withID(text, id: entries[i].noteID).utf8)
            do { try files.write(out, to: entries[i].path, over: data) } catch { continue }
            entries[i].sha256 = LinkScan.sha256Hex(out)
            entries[i].size = Int64(out.count)
            n += 1
        }
        return n
    }
}

/// Drives "Ligar a um servidor..." for one local book (SPEC-LIVROS-SERVIDORES
/// §2): scan, disclosure, run, conflicts, bind, report. Network traffic goes
/// only through `api` and only after `accept()`; the disclosure gate is
/// enforced here, not by the view.
@MainActor
@Observable
public final class LinkFlow {
    public enum Phase: Equatable, Sendable {
        case choose
        case disclosure
        case running
        case conflicts
        case report
        /// The run stopped; the job file stays resumable.
        case interrupted(needsSignIn: Bool)
    }

    public let book: Book
    public let root: URL
    public let account: AccountKey

    public var mode: LinkMode = .create
    public var name: String
    public var target: LinkRemoteVault?
    /// Usernames shown in the disclosure when merging.
    public var targetMembers: [String] = []
    /// Per-book job file (`.lumi/link.json`) instead of the cache.
    public var jobInBook = false
    /// Write missing frontmatter ids into the local files (default yes).
    public var writeIDs = true
    /// Sensitive-looking files the person chose to leave out.
    public var excluded: Set<String> = []

    public private(set) var phase: Phase = .choose
    public private(set) var manifest = LinkManifest()
    public private(set) var totals = LinkTotals()
    public private(set) var progress = LinkProgress()
    public private(set) var conflictPlan: LinkConflictPlan?
    public private(set) var report: LinkReport?
    public private(set) var job: LinkJob?
    public private(set) var idsWritten = 0
    public private(set) var bindNote: BindNote = .none
    /// What happened to the folder's `.lumi/book.yaml` (LUMI-248).
    public private(set) var settingsNote: SettingsNote = .none
    public private(set) var error: String?
    /// Another program keeps the folder: nothing is written or sent.
    public private(set) var keeper: MirrorKeeper.Found?

    public enum SettingsNote: Equatable, Sendable {
        /// No `.lumi/book.yaml`, or nothing in it the server takes.
        case none
        /// Sent to the new vault: these top-level keys.
        case sent([String])
        /// A merge: the server book keeps its own settings; the file stays.
        case keptServer
        /// Not sent (unreadable file, refused patch); the link stands.
        case failed(String)
    }

    public enum BindNote: Equatable, Sendable {
        case none
        /// Another entry of the list already holds the vault.
        case vaultAlreadyListed
    }

    @ObservationIgnored private let api: any LinkAPI
    @ObservationIgnored private let registry: BooksRegistry
    @ObservationIgnored private let cacheDir: URL
    @ObservationIgnored private let sleep: LinkSleeper
    @ObservationIgnored private let serverText: @Sendable (String) async -> String?
    @ObservationIgnored private var conflictWaiter: CheckedContinuation<[String: LinkResolution], Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored public var afterBatch: (@Sendable (Int) throws -> Void)?

    /// `serverText(noteID)` returns the server's note as a file (frontmatter
    /// and body, `LinkServerText.render`) for `keep_server` and `keep_both`;
    /// nil leaves the local file alone.
    public init(book: Book, root: URL, account: AccountKey, api: any LinkAPI, registry: BooksRegistry,
                cacheDir: URL = LinkJob.defaultCacheDir(), sleep: @escaping LinkSleeper = linkRealSleep,
                serverText: @escaping @Sendable (String) async -> String? = { _ in nil }) {
        self.book = book
        self.root = root
        self.account = account
        self.api = api
        self.registry = registry
        self.cacheDir = cacheDir
        self.sleep = sleep
        self.serverText = serverText
        self.name = book.name
    }

    // MARK: Choose and scan

    /// The unfinished job of this book, when a previous run was interrupted.
    public func existingJob() -> LinkJob? {
        guard let j = try? LinkJob.find(bookID: book.id, root: root, cacheDir: cacheDir), j.unfinished else { return nil }
        return j
    }

    /// Scan the folder (no network) and fill the totals.
    public func scan() throws {
        manifest = try LinkScan.scan(root: root)
        totals = LinkScan.totals(manifest.entries)
    }

    /// Whether the §3.4 disclosure must be shown for this run.
    public var needsDisclosure: Bool {
        guard let d = book.disclosure else { return true }
        let same = d.server.map { ServerURL.normalizedOrRaw($0) == account.serverURL } ?? false
        return LinkScan.needsDisclosure(accepted: true, sameServer: same, prevFiles: d.files, prevBytes: d.bytes, totals: totals)
    }

    /// Move on from the choice step: the disclosure sheet, or straight to the
    /// run when the same server was already accepted and nothing grew.
    public func review() {
        guard totals.count > 0 else { error = "empty"; return }
        error = nil
        if needsDisclosure { phase = .disclosure } else { accept() }
    }

    // MARK: Accept and run

    /// The only way to start sending: the person accepted the disclosure.
    public func accept() {
        guard task == nil else { return }
        phase = .running
        task = Task { [weak self] in
            await self?.start()
            self?.task = nil
        }
    }

    /// Resume an interrupted job (already accepted).
    public func resume(_ existing: LinkJob) {
        guard task == nil else { return }
        job = existing
        phase = .running
        task = Task { [weak self] in
            await self?.continueRun()
            self?.task = nil
        }
    }

    public func cancel() {
        task?.cancel()
        conflictWaiter?.resume(returning: [:])
        conflictWaiter = nil
    }

    /// A mark or a row may have come since the person looked.
    private func isKeptElsewhere() async -> Bool {
        let root = root, rows = registry.keptElsewhere
        keeper = await Task.detached { MirrorKeeper.other(root, rows: rows, deep: true) }.value
        guard keeper != nil else { return false }
        phase = .interrupted(needsSignIn: false)
        return true
    }

    private func start() async {
        if await isKeptElsewhere() { return }
        var entries = manifest.entries
        for i in entries.indices where excluded.contains(entries[i].path) && entries[i].state == .pending {
            entries[i].state = .skipped
            entries[i].err = LinkReason.excluded
        }
        if writeIDs {
            let todo = LinkIDWriter.candidates(root: root, entries: entries)
            idsWritten = LinkIDWriter.write(root: root, entries: &entries, at: todo)
        }
        manifest.entries = entries
        totals = LinkScan.totals(entries)
        let path = jobInBook ? LinkJob.inBookPath(root: root) : LinkJob.cachePath(cacheDir: cacheDir, bookID: book.id)
        var j = LinkJob(path: path, server: account.serverURL, account: account.username, mode: mode, name: name, manifest: manifest)
        j.bookID = book.id
        j.root = root.path
        j.accepted = true
        if let t = target { j.vault = t.id }
        do { try j.save() } catch {
            self.error = "job"
            phase = .interrupted(needsSignIn: false)
            return
        }
        let disclosure = BookDisclosure(server: account.serverURL, at: Date(), files: totals.count, bytes: totals.bytes)
        if let t = target { bind(vault: t, disclosure: disclosure) }
        else { pendingDisclosure = disclosure }
        job = j
        await runJob()
    }

    @ObservationIgnored private var pendingDisclosure: BookDisclosure?

    private func continueRun() async {
        guard var j = job else { return }
        if await isKeptElsewhere() { return }
        j.resumed += 1
        if let m = try? LinkScan.scan(root: root) {
            if j.refresh(with: m) > 0 { j.dryRunDone = false }
        }
        manifest = LinkManifest(entries: j.files)
        totals = LinkScan.totals(j.files)
        job = j
        await runJob()
    }

    private func bind(vault: LinkRemoteVault, disclosure: BookDisclosure?) {
        guard let uuid = UUID(uuidString: vault.id) else { return }
        let ok = registry.bindLinked(book.id, account: account, vaultID: uuid, name: vault.name, disclosure: disclosure)
        bindNote = ok ? .none : .vaultAlreadyListed
    }

    private func runJob() async {
        guard var j = job else { return }
        let max = await api.maxFileMB()
        var m = LinkManifest(entries: j.files)
        m.applyFileLimit(maxMB: max)
        j.files = m.entries
        var hooks = LinkHooks(root: root)
        hooks.sleep = sleep
        let disclosure = pendingDisclosure
        hooks.onVault = { [weak self] v in
            await self?.bind(vault: v, disclosure: disclosure)
        }
        hooks.progress = { [weak self] p in
            Task { @MainActor in self?.progress = p }
        }
        hooks.afterBatch = afterBatch
        hooks.resolve = { [weak self] entries in
            guard let self else { return [:] }
            return await self.awaitConflicts(entries)
        }
        do {
            try await LinkRunner.run(api: api, job: &j, hooks: hooks)
            job = j
            await finish()
        } catch {
            job = j
            if error is CancellationError || Task.isCancelled {
                phase = .interrupted(needsSignIn: false)
            } else {
                self.error = "\(error)"
                phase = .interrupted(needsSignIn: LinkRunner.isAuth(error))
            }
        }
    }

    private func awaitConflicts(_ entries: [LinkEntry]) async -> [String: LinkResolution] {
        conflictPlan = LinkConflictPlan(items: entries)
        phase = .conflicts
        let result = await withCheckedContinuation { (c: CheckedContinuation<[String: LinkResolution], Never>) in
            conflictWaiter = c
        }
        conflictPlan = nil
        phase = .running
        return result
    }

    /// The person finished the conflict list.
    public func submitConflicts() {
        guard let plan = conflictPlan, plan.isDone, let c = conflictWaiter else { return }
        conflictWaiter = nil
        c.resume(returning: plan.choices)
    }

    public func chooseConflict(_ r: LinkResolution, applyToRest: Bool = false) {
        conflictPlan?.choose(r, applyToRest: applyToRest)
        if conflictPlan?.isDone == true { submitConflicts() }
    }

    public func backConflict() { conflictPlan?.back() }

    // MARK: Finish

    private func finish() async {
        guard var j = job else { return }
        // keep_server: the local file is saved to .lumi/replaced/ first.
        for i in j.files.indices {
            let e = j.files[i]
            guard e.state == .skipped, e.err == LinkReason.keepServer, let c = e.conflict else { continue }
            let id = c.otherNoteID
            guard !id.isEmpty, let text = await serverText(id) else { continue }
            if (try? LinkReplace.replaceLocal(root: root, path: e.path, with: text)) != nil {
                j.files[i].resolved = LinkResolution.keepServer.rawValue
            }
        }
        // keep_both: the local text moves to the "(importado)" path and the
        // server's original is pulled into the freed one (§2.5).
        for e in j.files where e.isNote && (e.state == .sent || e.state == .exists)
            && e.resolved == LinkResolution.keepBoth.rawValue && !e.serverPath.isEmpty && e.serverPath != e.path {
            await LinkSettle.keepBoth(root: root, entry: e, serverText: serverText)
        }
        job = j
        try? j.save()
        await sendSettings(j)
        report = LinkReport.build(j)
        phase = .report
    }

    /// Take the folder's book settings to the vault this job CREATED
    /// (`PATCH .../settings`, the TUI's `sendSettings`). A merge keeps the
    /// server's settings and says so. Best effort: a failure is reported,
    /// the link itself stands. Sent once per job (a resume does not repeat).
    private func sendSettings(_ j: LinkJob) async {
        guard settingsNote == .none else { return }
        let patch: LinkSettings.Patch?
        do { patch = try LinkSettings.patch(root: root) } catch {
            settingsNote = .failed(error.description)
            return
        }
        guard let patch else { return }
        guard j.mode == .create else {
            settingsNote = .keptServer
            return
        }
        guard let vault = j.vault, !vault.isEmpty else { return }
        do {
            try await api.patchSettings(vaultID: vault, body: patch.json)
            settingsNote = .sent(patch.keys)
        } catch {
            switch error {
            case let .http(status, _, code): settingsNote = .failed(code.map { "\(status) \($0)" } ?? "HTTP \(status)")
            case .unauthorized: settingsNote = .failed("401")
            case let .network(m): settingsNote = .failed(m)
            default: settingsNote = .failed("\(error)")
            }
        }
    }

    /// Remove the job file once its report was seen and nothing is left.
    public func dismissJob() {
        if let j = job, !j.unfinished { j.discard() }
    }
}
