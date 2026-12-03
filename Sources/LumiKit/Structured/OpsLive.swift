import Foundation

// Live application of lumi-ops/1 planners (SPEC-OPS §11): a live client
// plans against the CURRENT Y.Text string and applies the planner's
// edits in ONE transaction with the tracked local origin `lumi:op`
// (`CollaborativeDocument.applyOp`, `LiveText.apply…`), so `u` / ⌘Z
// undoes one op as one step and only the user's own ops are undoable
// (protocol §8). Headless callers (no live session) go through
// `OpsExecutorClient` instead.

/// One op to plan: registry name + args.
public struct OpRequest: @unchecked Sendable {
    public var name: String
    public var args: JV
    public init(_ name: String, _ args: JV) {
        self.name = name
        self.args = args
    }
}

/// The outcome of a planned batch.
public struct OpsLiveResult: @unchecked Sendable {
    /// Per op, in order.
    public var outputs: [OpOutput]
    /// The whole batch as one sequential edit list (UTF-16).
    public var sequential: [TextEdit]
    /// The text after the batch.
    public var text: String
    /// External-mode frontmatter patches the ops returned (in order).
    public var metas: [MetaPatch]
    public var changed: Bool { !sequential.isEmpty }
}

public enum OpsLive {
    /// A planning context for a live client: the note kind, the
    /// frontmatter mode of the text, the local date and a fresh ULID seed
    /// (generated `^id`s / canvas ids are unique per action).
    public static func context(kind: String, frontmatter: String, meta: JV? = nil, seed: String = ULID.make(),
                               today: Date = Date(), timeZone: TimeZone = .current) -> OpCtx {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: today)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
        let ctx = OpCtx(kind: GS(kind), frontmatter: GS(frontmatter), meta: meta, today: GS(day), seed: GS(seed))
        activeBook.fill(ctx)
        return ctx
    }

    private static let activeLock = NSLock()
    nonisolated(unsafe) private static var activeStore = BookDateSettings()
    nonisolated(unsafe) private static var activeSet = StatusSet.default

    /// The open book's settings (daily notes, templates folder, folder
    /// rules, task statuses): every live planning context carries them
    /// (SPEC-TEMPLATES §4.1, SPEC-PROJECTS §2.1) and renderers draw task
    /// statuses with its registry. The app sets it when a book opens and
    /// when its settings change.
    public static var activeBook: BookDateSettings {
        get { activeLock.lock(); defer { activeLock.unlock() }; return activeStore }
        set {
            let set = newValue.statusSet
            activeLock.lock(); activeStore = newValue; activeSet = set; activeLock.unlock()
        }
    }

    /// The open book's status registry.
    public static var activeStatuses: StatusSet {
        activeLock.lock(); defer { activeLock.unlock() }
        return activeSet
    }

    /// Plan a batch against `text`: each op against the text the previous
    /// one left (the executor's per-note semantics, §10.2). Throws the
    /// first `OpError`; a failed batch yields nothing.
    public static func plan(_ ops: [OpRequest], text: String, ctx: OpCtx) throws -> OpsLiveResult {
        var cur = GS(text)
        var outputs: [OpOutput] = []
        var sequential: [TextEdit] = []
        var metas: [MetaPatch] = []
        for op in ops {
            let out = try Ops.run(op.name, cur, op.args, ctx)
            outputs.append(out)
            if let m = out.meta { metas.append(m) }
            guard !out.edits.isEmpty else { continue }
            // Disjoint edits in `cur` coordinates → right to left is a
            // valid sequential list; later ops continue from the result.
            sequential += out.edits.reversed().map(\.textEdit)
            cur = try OpsEdits.applyWire(cur, out.edits)
        }
        return OpsLiveResult(outputs: outputs, sequential: sequential, text: cur.str, metas: metas)
    }

    /// Plan against the live text and apply in one `lumi:op` transaction.
    @MainActor
    @discardableResult
    public static func apply(_ ops: [OpRequest], to doc: LiveText, kind: String, meta: JV? = nil) throws -> OpsLiveResult {
        let text = doc.read()
        // A whole local file carries its own frontmatter (`lumi: sprint`
        // turns ✅/➕ stamps on); a server body has none here.
        let fm = doc.opsFrontmatter
        let ctx = context(kind: kind, frontmatter: fm, meta: meta ?? (fm == "inline" ? Ops.readFrontmatter(GS(text)) : nil))
        let r = try plan(ops, text: text, ctx: ctx)
        if r.changed { doc.applySequential(r.sequential) }
        return r
    }

    /// Plan against a collaborative document's text and apply with
    /// `applyOp` (reader toggles through the fan-out, editors).
    @MainActor
    @discardableResult
    public static func apply(_ ops: [OpRequest], to doc: CollaborativeDocument, kind: String,
                             frontmatter: String = "external", meta: JV? = nil) throws -> OpsLiveResult {
        let ctx = context(kind: kind, frontmatter: frontmatter, meta: meta)
        let r = try plan(ops, text: doc.text, ctx: ctx)
        if r.changed, doc.isEditable { doc.applyOp(r.sequential) }
        return r
    }

    // MARK: - Addresses from live positions

    /// The content address of the card at (lane, index) of `text`
    /// (SPEC-OPS §5.1): live clients address by position, the planner by
    /// content; the hinted slot resolves to exactly this card.
    public static func cardAddress(_ text: String, lane: Int, index: Int) -> JV? {
        let b = Ops.parseKanban(GS(text))
        guard b.lanes.indices.contains(lane), b.lanes[lane].cards.indices.contains(index) else { return nil }
        let l = b.lanes[lane]
        let c = l.cards[index]
        return .obj(["lane": .str(l.title), "h": .str(Ops.cardHash(b, c)), "i": .int(index)])
    }

    /// A lane reference `{title, i}` for lane `index` of `text`.
    public static func laneRef(_ text: String, lane: Int) -> JV? {
        let b = Ops.parseKanban(GS(text))
        guard b.lanes.indices.contains(lane) else { return nil }
        return .obj(["title": .str(b.lanes[lane].title), "i": .int(lane)])
    }

    /// The `task.*` address of the task whose checkbox sits at UTF-16
    /// offset `marker` (the reader's / Live Preview's task box), or nil
    /// when that line is not a planner task (e.g. a task inside a
    /// blockquote, which the op grammar does not address).
    public static func taskAddress(_ text: String, markerOffset marker: Int) -> JV? {
        let ns = text as NSString
        guard marker >= 0, marker <= ns.length else { return nil }
        // 1-based line of the marker.
        var line = 1
        var i = 0
        while i < marker {
            if ns.character(at: i) == 10 { line += 1 }
            i += 1
        }
        guard let out = try? Ops.run("note.outline", GS(text), nil, OpCtx(frontmatter: "inline")),
              let tasks = out.result?["tasks"]?.arr else { return nil }
        return tasks.first { Int($0["line"]?.n ?? -1) == line }?["addr"]
    }
}

// MARK: - Task toggles (Reading, Live Preview, split preview)

public extension MarkdownTasks {
    /// Toggle task `index` (the reader's N-th checkbox) through the
    /// `task.toggle` planner (SPEC-OPS §7.2): a sequential edit list for
    /// ONE `lumi:op` transaction. Task markers the op grammar does not
    /// address (a task inside a blockquote) keep the single-character
    /// toggle. Nil when there is no such task.
    static func toggleEdits(in src: String, index: Int) -> [TextEdit]? {
        let all = markers(in: src)
        guard index >= 0, index < all.count else { return nil }
        return toggleEdits(in: src, markerOffset: all[index])
    }

    /// The same for the task whose checkbox character is at UTF-16 offset
    /// `marker`.
    static func toggleEdits(in src: String, markerOffset marker: Int) -> [TextEdit]? {
        if let addr = OpsLive.taskAddress(src, markerOffset: marker) {
            // Stamps follow the text's own YAML (local files); server
            // bodies carry none.
            let ctx = OpsLive.context(kind: "markdown", frontmatter: "inline", meta: Ops.readFrontmatter(GS(src)))
            if let r = try? OpsLive.plan([OpRequest("task.toggle", .obj(["task": addr]))], text: src, ctx: ctx) {
                return r.sequential
            }
        }
        let ns = src as NSString
        guard marker >= 1, marker < ns.length else { return nil }
        return LivePreview.taskToggle(ns, at: marker - 1).map { [$0] }
    }
}

public extension LivePreview {
    /// The planned toggle of the task marker whose `[` is at `location`
    /// (Live Preview task boxes), or nil when there is none.
    static func taskToggleOp(_ text: String, at location: Int) -> [TextEdit]? {
        guard taskToggle(text as NSString, at: location) != nil else { return nil }
        return MarkdownTasks.toggleEdits(in: text, markerOffset: location + 1)
    }
}
