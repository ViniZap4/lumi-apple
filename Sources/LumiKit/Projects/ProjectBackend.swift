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
        message = e.messagePT
    }

    /// Any error as a pt-BR message.
    public static func message(_ e: any Error, fallback: String) -> String {
        if let p = e as? ProjectError { return p.message }
        if let o = e as? OpError { return o.messagePT }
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

/// A whole book in memory: planners run inline over whole files and
/// writes land in `texts` (tests and offscreen renders).
@MainActor
public final class MemoryProjectBackend: ProjectBackend {
    public var texts: [String: String]
    public var today: String
    public var wikiLinks = false
    public var canWrite = true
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
        return c
    }

    public func runMulti(_ op: String, args: JV) async throws -> JV? {
        log.append(op)
        do {
            let plan = try LocalTemplateOps.plan(op, args: args, texts: texts, paths: Array(texts.keys), ctx: ctx())
            for c in plan.creates {
                if texts[c.path] != nil { throw ProjectError("\(c.path) já existe.", code: "conflict") }
                texts[c.path] = c.text
            }
            for r in plan.rewrites { texts[r.path] = r.after }
            return plan.result
        } catch let e as OpError {
            throw ProjectError(e)
        }
    }

    public func runNote(_ op: String, path: String, args: JV) async throws -> JV? {
        log.append(op)
        guard let text = texts[path] else { throw ProjectError("Nota não encontrada: \(path)", code: "not_found") }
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
