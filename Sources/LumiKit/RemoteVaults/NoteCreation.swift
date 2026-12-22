import Foundation

/// A new note in a folder of a server book. A note made at the root and
/// moved later is open to the whole book meanwhile, and for good when the
/// move fails, while its folder may be a restricted one: the text is only
/// ever sent to its final place (SPEC-ENTERPRISE §8.5).
extension LumiAPIClient {
    /// `folder` is relative to the book; "" is its root. A taken name gets a
    /// number. By the executor's `note.create`; without it by create and
    /// move, only on a server that has no restricted folders. `hasRules`:
    /// the book is known to have some.
    public func createNote(vaultID: UUID, folder: String, title: String, body: String = "", tags: [String] = [],
                           kind: String? = nil, frontmatter: [String: String]? = nil, hasRules: Bool = false) async throws(LumiAPIError) -> RemoteNote {
        let folder = NoteTree.normalizePath(folder)
        guard !folder.isEmpty else {
            return try await createNote(vaultID: vaultID, title: title, body: body, tags: tags, kind: kind, frontmatter: frontmatter)
        }
        let isCanvas = kind == "canvas", ext = isCanvas ? ".canvas" : ".md"
        let stem = folder + "/" + LinkScan.slug(title)
        for n in 1...50 {
            let path = stem + (n == 1 ? "" : "-\(n)") + ext
            switch try await createByOp(vaultID: vaultID, path: path, title: title, body: body, tags: tags, isCanvas: isCanvas, frontmatter: frontmatter ?? [:]) {
            case let .made(note): return note
            case .taken: continue
            case .noOp:
                guard !hasRules else { throw Self.noCreateInFolder }
                return try await createAndMove(vaultID: vaultID, path: path, title: title, body: body, tags: tags, kind: kind, frontmatter: frontmatter)
            }
        }
        throw .server(status: 409, code: "conflict", detail: nil)
    }

    private enum OpCreation: Sendable { case made(RemoteNote), taken, noOp }

    private func createByOp(vaultID: UUID, path: String, title: String, body: String, tags: [String], isCanvas: Bool,
                            frontmatter: [String: String]) async throws(LumiAPIError) -> OpCreation {
        // As written: no folder rule names or fills a copy.
        let args = JV.obj(["path": .str(GS(path)), "rules": .bool(false)])
        if isCanvas {
            args.set("kind", .str("canvas"))
        } else {
            let meta = JV.obj(["title": .str(GS(title))])
            for (k, v) in frontmatter.sorted(by: { $0.key < $1.key }) { meta.set(GS(k), .str(GS(v))) }
            if !tags.isEmpty { meta.set("tags", .arr(tags.map { .str(GS($0)) })) }
            args.set("meta", meta)
            if !body.isEmpty { args.set("text", .str(GS(body))) }
        }
        let r = try await OpsExecutorClient(client: self).run(vaultID: vaultID, ops: [OpCall(op: "note.create", args: args)])
        if r.lacksOp { return .noOp }
        if let e = r.firstError {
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

    private static var noCreateInFolder: LumiAPIError {
        .server(status: 422, code: "unsupported", detail: L("errors.no_create_in_folder"))
    }

    /// An old server. One with restricted folders, now or at any time since
    /// the app opened, or that does not say, gets no text at the root.
    private func createAndMove(vaultID: UUID, path: String, title: String, body: String, tags: [String], kind: String?,
                               frontmatter: [String: String]?) async throws(LumiAPIError) -> RemoteNote {
        guard await !hasFolderRoutes(vaultID: vaultID), !FolderRoutes.wereSeen(baseURL) else { throw Self.noCreateInFolder }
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
