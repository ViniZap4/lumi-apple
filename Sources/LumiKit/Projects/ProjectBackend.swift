import Foundation

// Where the project sheet's ops run. The app has two: server books send
// every op to the executor (`POST /api/vaults/:vault/ops`); local books
// plan them here over the book's files (inline frontmatter) and write
// through the live path. `MemoryProjectBackend` plans over an in-memory
// book (tests, offscreen renders) with the same planners.

/// A failed project op, with a pt-BR message for people.
public struct ProjectError: Error, Equatable, Sendable {
    public var code: String
    public var message: String

    public init(_ message: String, code: String = "internal") {
        self.code = code
        self.message = message
    }

    public init(_ e: OpError) {
        code = e.code
        message = e.localizedMessage
    }

    /// Any error as a pt-BR message.
    public static func message(_ e: any Error, fallback: String) -> String {
        if let p = e as? ProjectError { return p.message }
        if let o = e as? OpError { return o.localizedMessage }
        return fallback
    }
}

@MainActor
public protocol ProjectBackend: AnyObject {
    /// Today, YYYY-MM-DD (the planners' ctx.today).
    var today: String { get }
    /// Frontmatter links in new notes: wikilinks instead of markdown.
    var wikiLinks: Bool { get }
    /// The book can be written (Viewers and mirrors read only).
    var canWrite: Bool { get }
    /// Every note path of the book (table views, ceremonies).
    func notePaths() -> [String]
    /// Run a multi-note op (`project.*`, `issue.*`, `sprint.create|plan|close`,
    /// `roadmap.read`, `note.create`); its result.
    func runMulti(_ op: String, args: JV) async throws -> JV?
    /// Run a single-note op on the note at `path` (`sprint.status`,
    /// `board.read`, `note.meta.set`); its result.
    func runNote(_ op: String, path: String, args: JV) async throws -> JV?
    /// The note's frontmatter (sprint capacity, table rows).
    func frontmatter(_ path: String) async -> JV?
    /// The note's body without frontmatter (ceremony templates).
    func body(_ path: String) async -> String?
}

public extension ProjectBackend {
    func exists(_ path: String) -> Bool { notePaths().contains(path) }
}

/// Undo and batches (projects v2: `u` reverts the last project change,
/// "Desfazer" on every write, "Converter cartões em issues" in ONE
/// changeset). A server book answers with the executor's changeset id; a
/// local book with its own local changeset. Backends that cannot undo
/// keep the defaults (no token; one op after the other).
@MainActor
public protocol ProjectUndoable: ProjectBackend {
    /// Several ops in ONE request (one changeset, one undo); the results.
    func runBatch(_ calls: [ProjectVerbCall]) async throws -> [JV?]
    /// The undo token of the last write, consumed.
    func takeUndo() -> String?
    /// Revert a write by its token.
    func revert(_ token: String) async throws
}

public extension ProjectBackend {
    /// One op of a batch (multi when `note` is nil).
    func runCall(_ c: ProjectVerbCall) async throws -> JV? {
        if let n = c.note { return try await runNote(c.op, path: n, args: c.args) }
        return try await runMulti(c.op, args: c.args)
    }

    func batch(_ calls: [ProjectVerbCall]) async throws -> [JV?] {
        if let u = self as? any ProjectUndoable { return try await u.runBatch(calls) }
        var out: [JV?] = []
        for c in calls { out.append(try await runCall(c)) }
        return out
    }

    func undoToken() -> String? { (self as? any ProjectUndoable)?.takeUndo() }

    /// Comments can be written (Commenters have `note.comment` without
    /// `note.edit`; SPEC-QUADRO-VIVO §10.3). The executor checks it.
    var canComment: Bool { canWrite }

    func revertWrite(_ token: String) async throws {
        guard let u = self as? any ProjectUndoable else { throw ProjectError(L("projects.msg.nothing_to_undo")) }
        try await u.revert(token)
    }
}

/// A whole book in memory: planners run inline over whole files and
/// writes land in `texts` (tests and offscreen renders).
@MainActor
public final class MemoryProjectBackend: ProjectUndoable {
    public var texts: [String: String]
    /// The book before each write (by token) and the last write's token.
    var snapshots: [String: [String: String]] = [:]
    var lastToken: String?
    var nextToken = 0
    public var today: String
    public var wikiLinks = false
    public var canWrite = true
    /// Projects v2 settings (a model-2 book routes issue ops to P2Local).
    public var p2: P2Config?
    /// Ops run, in order (tests).
    public private(set) var log: [String] = []

    public init(texts: [String: String], today: String) {
        self.texts = texts
        self.today = today
    }

    public func notePaths() -> [String] { texts.keys.sorted() }

    func ctx(kind: String = "markdown", meta: JV? = nil) -> OpCtx {
        let c = OpCtx(kind: GS(kind), frontmatter: "inline", meta: meta, today: GS(today), seed: "seed",
                      linkStyle: wikiLinks ? "wiki" : "")
        c.now = GS(today + "T09:00:00")
        c.p2 = p2
        return c
    }

    /// Record the book before a write that changed it.
    func recorded<T>(_ body: () async throws -> T) async rethrows -> T {
        let before = texts
        let r = try await body()
        if texts != before {
            nextToken += 1
            let t = "mem-\(nextToken)"
            snapshots[t] = before
            lastToken = t
        }
        return r
    }

    public func runBatch(_ calls: [ProjectVerbCall]) async throws -> [JV?] {
        let before = texts
        do {
            return try await recorded {
                var out: [JV?] = []
                for c in calls {
                    if let n = c.note { out.append(try await runNoteRaw(c.op, path: n, args: c.args)) } else { out.append(try await runMultiRaw(c.op, args: c.args)) }
                }
                return out
            }
        } catch {
            texts = before
            throw error
        }
    }

    public func takeUndo() -> String? {
        defer { lastToken = nil }
        return lastToken
    }

    public func revert(_ token: String) async throws {
        guard let snap = snapshots.removeValue(forKey: token) else { throw ProjectError(L("projects.msg.nothing_to_undo")) }
        log.append("revert")
        texts = snap
    }

    public func runMulti(_ op: String, args: JV) async throws -> JV? {
        try await recorded { try await runMultiRaw(op, args: args) }
    }

    public func runNote(_ op: String, path: String, args: JV) async throws -> JV? {
        try await recorded { try await runNoteRaw(op, path: path, args: args) }
    }

    func runMultiRaw(_ op: String, args: JV) async throws -> JV? {
        log.append(op)
        do {
            let plan = try LocalTemplateOps.plan(op, args: args, texts: texts, paths: Array(texts.keys), ctx: ctx())
            for c in plan.creates {
                if texts[c.path] != nil { throw ProjectError(L("projects.error.exists", c.path), code: "conflict") }
                texts[c.path] = c.text
            }
            for r in plan.rewrites { texts[r.path] = r.after }
            return plan.result
        } catch let e as OpError {
            throw ProjectError(e)
        }
    }

    func runNoteRaw(_ op: String, path: String, args: JV) async throws -> JV? {
        log.append(op)
        guard let text = texts[path] else { throw ProjectError(L("projects.error.note_not_found", path), code: "not_found") }
        let c = ctx(kind: Ops.kindOfPath(GS(path), GS(text)).str, meta: Ops.readFrontmatter(GS(text)))
        do {
            let out = try Ops.run(op, GS(text), args, c)
            var after = try OpsEdits.applyWire(text, out.edits)
            if let m = out.meta, !m.isEmpty { after = try LocalTemplateOps.foldMeta(after, m, c) }
            if after != text { texts[path] = after }
            return out.result
        } catch let e as OpError {
            throw ProjectError(e)
        }
    }

    public func frontmatter(_ path: String) async -> JV? {
        texts[path].flatMap { Ops.readFrontmatter(GS($0)) }
    }

    public func body(_ path: String) async -> String? {
        guard let t = texts[path] else { return nil }
        return ProjectText.stripFrontmatter(t)
    }
}

public enum ProjectText {
    /// The text after a leading `---` frontmatter block.
    public static func stripFrontmatter(_ t: String) -> String {
        guard t.hasPrefix("---\n") else { return t }
        let lines = t.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, l) in lines.enumerated().dropFirst() where l == "---" || l == "..." {
            var rest = lines[(i + 1)...].joined(separator: "\n")
            if rest.hasPrefix("\n") { rest.removeFirst() }
            return rest
        }
        return t
    }
}
