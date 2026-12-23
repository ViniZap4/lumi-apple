import Foundation

/// One request of a text that must not become two notes. It is kept before
/// the text goes: the same key and path again get the first answer, for as
/// long as the server remembers the key.
public struct NoteCreationTry: Codable, Sendable, Equatable {
    public var key: String
    public var path: String

    /// The server forgets a key after 24 h, and would then make a second
    /// note. A key with no readable time counts as forgotten.
    func isRemembered(now: Date = Date()) -> Bool {
        ULID.date(of: key).map { abs(now.timeIntervalSince($0)) < 23 * 3600 } ?? false
    }
}

/// A new note in a folder of a server book. A note made at the root and
/// moved later is open to the whole book meanwhile, and for good when the
/// move fails, while its folder may be a restricted one: the text is only
/// ever sent to its final place (SPEC-ENTERPRISE §8.5).
extension LumiAPIClient {
    /// `folder` is relative to the book; "" is its root. A taken name gets a
    /// number. By the executor's `note.create`; without it by create and
    /// move, only on a server that has no restricted folders. `hasRules`:
    /// the book is known to have some. `keep` writes each request down before
    /// it goes (nil: nothing is waiting for an answer); false stops there.
    /// What is still kept after an error may have arrived.
    /// `resuming`: the one an earlier call got no answer to. When it cannot
    /// be asked again, no other note is made: `may_have_arrived`.
    public func createNote(vaultID: UUID, folder: String, title: String, body: String = "", tags: [String] = [],
                           kind: String? = nil, frontmatter: [String: String]? = nil, hasRules: Bool = false,
                           resuming: NoteCreationTry? = nil,
                           keep: (@Sendable (NoteCreationTry?) -> Bool)? = nil) async throws(LumiAPIError) -> RemoteNote {
        let folder = NoteTree.normalizePath(folder)
        guard !folder.isEmpty || keep != nil else {
            return try await createNote(vaultID: vaultID, title: title, body: body, tags: tags, kind: kind, frontmatter: frontmatter)
        }
        let isCanvas = kind == "canvas", ext = isCanvas ? ".canvas" : ".md"
        // Its folder is another one now: the text goes to neither. Or the
        // server no longer knows the request: nothing is sent.
        if let resuming, NoteTree.dirOf(resuming.path) != folder || !resuming.isRemembered() { throw Self.mayHaveArrived }
        var rules = true, n = 1
        let stem = (folder.isEmpty ? "" : folder + "/") + LinkScan.slug(title)
        while n <= 50 {
            let sent = resuming ?? NoteCreationTry(key: ULID.make(), path: stem + (n == 1 ? "" : "-\(n)") + ext), path = sent.path
            if let keep, !keep(sent) { throw .server(status: 503, code: "not_kept", detail: nil) }
            let delivery = RequestDelivery()
            let answer: OpCreation
            do {
                answer = try await createByOp(vaultID: vaultID, path: path, title: title, body: body, tags: tags, isCanvas: isCanvas, rules: rules,
                                              frontmatter: frontmatter ?? [:], key: sent.key, delivery: delivery)
            } catch {
                // Let go of it only when nothing arrived, or when every try
                // got a clear no.
                if resuming == nil, !delivery.mayHaveArrived || !delivery.lostAnswer && WriteAnswer.of(error) != .later { _ = keep?(nil) }
                // The key was used, and its note cannot be shown.
                if resuming != nil, case let .server(_, code, _) = error, ["idempotency_mismatch", "not_found"].contains(code) {
                    throw Self.mayHaveArrived
                }
                throw error
            }
            switch answer {
            case let .made(note): return note
            case .taken:
                // By the first request, once the server forgot its key.
                if resuming != nil { throw Self.mayHaveArrived }
                n += 1
            case .noOp:
                // It had the executor when the text went, or an earlier try of
                // this same call may have reached one.
                if resuming != nil || delivery.lostBeforeLast { throw .server(status: 503, code: "ops_unknown", detail: nil) }
                _ = keep?(nil)
                guard !folder.isEmpty else {
                    return try await createNote(vaultID: vaultID, title: title, body: body, tags: tags, kind: kind, frontmatter: frontmatter)
                }
                guard !hasRules else { throw Self.noCreateInFolder }
                return try await createAndMove(vaultID: vaultID, path: path, title: title, body: body, tags: tags, kind: kind, frontmatter: frontmatter)
            case .noRulesArg:
                // It read the request and did nothing. Without the argument a
                // folder rule could name or fill the note, so only the root,
                // which no rule covers, is asked for again; with a new key.
                if resuming != nil || delivery.lostBeforeLast { throw Self.mayHaveArrived }
                _ = keep?(nil)
                guard folder.isEmpty, rules else { throw Self.noCreateInFolder }
                rules = false
            }
        }
        throw .server(status: 409, code: "conflict", detail: nil)
    }

    private enum OpCreation: Sendable { case made(RemoteNote), taken, noOp, noRulesArg }

    /// `422 invalid_args` of the whole request: `details.errors` has
    /// `args: unexpected property "rules"`.
    static func refusesRules(_ e: OpError) -> Bool {
        e.code == "invalid_args" && e.details?["errors"]?.arr.contains { $0.s.str.contains(#"unexpected property "rules""#) } == true
    }

    private func createByOp(vaultID: UUID, path: String, title: String, body: String, tags: [String], isCanvas: Bool, rules: Bool,
                            frontmatter: [String: String], key: String, delivery: RequestDelivery) async throws(LumiAPIError) -> OpCreation {
        // As written: no folder rule names or fills a copy.
        let args = JV.obj(["path": .str(GS(path))])
        if rules { args.set("rules", .bool(false)) }
        if isCanvas {
            args.set("kind", .str("canvas"))
        } else {
            let meta = JV.obj(["title": .str(GS(title))])
            for (k, v) in frontmatter.sorted(by: { $0.key < $1.key }) { meta.set(GS(k), .str(GS(v))) }
            if !tags.isEmpty { meta.set("tags", .arr(tags.map { .str(GS($0)) })) }
            args.set("meta", meta)
            if !body.isEmpty { args.set("text", .str(GS(body))) }
        }
        let r = try await OpsExecutorClient(client: self).run(vaultID: vaultID, ops: [OpCall(op: "note.create", args: args)],
                                                              idempotencyKey: key, delivery: delivery)
        if r.lacksOp { return .noOp }
        if let e = r.firstError {
            // Arguments are strict: a server from before this one refuses.
            if rules, Self.refusesRules(e) { return .noRulesArg }
            // The same request is still running: the name may be its own.
            if e.code == "conflict", !WriteAnswer.refuses(status: r.status, code: e.code, reason: e.message) {
                throw .server(status: 503, code: "still_running", detail: L("errors.still_running"))
            }
            if e.code == "conflict" { return .taken }
            throw .server(status: (200..<300).contains(r.status) ? 422 : r.status, code: e.code, detail: e.localizedMessage)
        }
        let res = r.results.first
        guard let made = TemplateCreated.from(result: res?.result, steps: res?.steps), let id = made.noteID else {
            throw .invalidResponse(status: r.status)
        }
        // The op takes no text for a canvas: it goes to the note, which is
        // in its place by now. That canvas is never deleted: after a lost
        // answer it may hold the text, or somebody's edits. The error is for
        // good, so that nothing makes a second one on its own.
        if isCanvas, !body.isEmpty, body != FileOperations.emptyCanvas {
            do {
                _ = try await applyNoteDiff(vaultID: vaultID, noteID: id, baseClock: nil, text: body)
            } catch {
                throw .server(status: 422, code: "canvas_unconfirmed", detail: L("errors.canvas_unconfirmed"))
            }
        }
        let now = Date()
        return .made(RemoteNote(id: id, vaultID: vaultID, path: made.path,
                                title: isCanvas ? String(NoteTree.baseName(made.path).dropLast(".canvas".count)) : title,
                                createdAt: now, updatedAt: now, crdtEpoch: res?.crdtEpoch ?? res?.steps?.arr.first?["crdt_epoch"].flatMap { $0.isStr ? $0.s.str : nil },
                                kind: isCanvas ? "canvas" : nil))
    }

    static let mayHaveArrivedCode = "may_have_arrived"
    private static var mayHaveArrived: LumiAPIError {
        .server(status: 422, code: mayHaveArrivedCode, detail: L("sync.recovery.may_have_arrived"))
    }

    private static var noCreateInFolder: LumiAPIError {
        .server(status: 422, code: "unsupported", detail: L("errors.no_create_in_folder"))
    }

    /// An old server. One with restricted folders, now or at any time since
    /// the app opened, or that does not say, gets no text at the root.
    private func createAndMove(vaultID: UUID, path: String, title: String, body: String, tags: [String], kind: String?,
                               frontmatter: [String: String]?) async throws(LumiAPIError) -> RemoteNote {
        guard await !hasFolderRoutes(vaultID: vaultID) else { throw Self.noCreateInFolder }
        // Not for good: it had them before, so the 404 is what is new.
        guard !FolderRoutes.wereSeen(baseURL) else {
            throw .server(status: 503, code: "folders_unknown", detail: L("errors.folders_unknown"))
        }
        let made = try await createNote(vaultID: vaultID, title: title, body: body, tags: tags, kind: kind, frontmatter: frontmatter)
        let file = NoteTree.baseName(made.path.isEmpty ? made.id + ".md" : made.path)
        return try await updateNote(vaultID: vaultID, noteID: made.id, path: NoteTree.dirOf(path) + "/" + file)
    }
}

/// The servers that answered `GET .../folders` since the app opened. A 404
/// from one of them later (a proxy, a rollback) does not make it a server
/// without restricted folders.
enum FolderRoutes {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var servers: Set<String> = []

    static func saw(_ server: URL?) {
        guard let s = server?.absoluteString.lowercased() else { return }
        lock.withLock { _ = servers.insert(s) }
    }

    static func wereSeen(_ server: URL?) -> Bool {
        guard let s = server?.absoluteString.lowercased() else { return false }
        return lock.withLock { servers.contains(s) }
    }

    /// A refusal from the route itself: it is there.
    static func isAnswer(_ e: LumiAPIError) -> Bool {
        switch e {
        case let .server(status, _, _), let .invalidResponse(status): (400..<500).contains(status) && ![401, 404, 405, 408, 429].contains(status)
        case .decoding: true
        default: false
        }
    }
}
