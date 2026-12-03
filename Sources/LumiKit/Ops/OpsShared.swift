import Foundation

// Types and helpers shared across the planner files (tokens.go, meta.go,
// kanban.go, multi.go), defined once so every file ports against the same
// shapes.

extension Ops {
    // MARK: tokens.go types

    /// One recognised token on a line; offsets are bytes into the line.
    struct Token {
        /// due|time|priority|tag|assignee|est|created|done|id
        var field: GS
        var value: GS
        var start: Int
        var end: Int
        var vStart: Int
        var vEnd: Int
    }

    /// The inline metadata of a card or task line.
    struct CardMeta {
        var due: GS = ""
        var time: GS = ""
        var priority: GS = ""
        var tags: [GS] = []
        var assignees: [GS] = []
        var est: Double?
        var created: GS = ""
        var done: GS = ""
        var cancelled: GS = ""
        var id: GS = ""

        func isZero() -> Bool {
            due.isEmpty && time.isEmpty && priority.isEmpty && tags.isEmpty && assignees.isEmpty &&
                est == nil && created.isEmpty && done.isEmpty && cancelled.isEmpty && id.isEmpty
        }

        /// JSON form (every field omitempty).
        var jv: JV {
            let o = JV.emptyObj()
            if !due.isEmpty { o.set("due", .str(due)) }
            if !time.isEmpty { o.set("time", .str(time)) }
            if !priority.isEmpty { o.set("priority", .str(priority)) }
            if !tags.isEmpty { o.set("tags", .strs(tags)) }
            if !assignees.isEmpty { o.set("assignees", .strs(assignees)) }
            if let est { o.set("est", .num(est)) }
            if !created.isEmpty { o.set("created", .str(created)) }
            if !done.isEmpty { o.set("done", .str(done)) }
            if !cancelled.isEmpty { o.set("cancelled", .str(cancelled)) }
            if !id.isEmpty { o.set("id", .str(id)) }
            return o
        }
    }

    /// A JSON value that may be null (unset) or a scalar (tokens.go `nullable`).
    struct Nullable {
        /// Present in the args (null included).
        var set = false
        var null = false
        var s: GS = ""
    }

    struct AddRemove {
        var add: [GS]?
        var remove: [GS]?
    }

    /// card.setMeta / task meta args (tokens.go `MetaChange`).
    struct MetaChange {
        var due = Nullable()
        var time = Nullable()
        var priority = Nullable()
        var est = Nullable()
        var created = Nullable()
        var done = Nullable()
        /// The ❌ stamp (status changes; not a card.setMeta arg).
        var cancelled = Nullable()
        var tags: AddRemove?
        var assignees: AddRemove?
    }

    // MARK: meta.go types

    struct FmBlock {
        var ok = false
        /// Whole block [start, end), end after the closing line.
        var start = 0
        var end = 0
        /// After the opening line.
        var bodyStart = 0
        /// Start of the closing line.
        var closeStart = 0
        var eol: GS = ""
    }

    // MARK: kanban.go types

    struct KLine {
        var start: Int
        var cEnd: Int
        var end: Int
        var s: GS
    }

    /// One board card. Offsets are bytes into `Board.text`. A class: the
    /// Go code compares `*Card` pointers.
    final class Card {
        var index = 0
        var lane = 0
        /// Card lines, trailing line break included.
        var start = 0
        var end = 0
        var raw: GS = ""
        var marker: GS = ""
        var hasCheckbox = false
        /// Byte offset of the checkbox character, or -1.
        var checkOffset = -1
        /// Byte length of the checkbox character.
        var checkLen = 0
        /// Done under the default registry (DONE / CANCELLED).
        var checked = false
        /// The status character ("" without a checkbox).
        var status: GS = ""
        /// "" or ! ? * (compound marker).
        var modifier: GS = ""
        /// After marker + checkbox.
        var textStart = 0
        /// End of the last line's content (no EOL).
        var textEnd = 0
        var text: GS = ""
        var indent: GS = ""
        init() {}
    }

    /// One `## ` section.
    final class Lane {
        var index = 0
        var title: GS = ""
        var start = 0
        var end = 0
        var headingEnd = 0
        var titleStart = 0
        var titleEnd = 0
        var complete = false
        var cards: [Card] = []
        init() {}
    }

    /// A parsed board.
    final class Board {
        var text: GS = ""
        /// board | basic | ""
        var format: GS = ""
        var eol: GS = ""
        /// End of the frontmatter block (0 when none).
        var frontEnd = 0
        var preambleEnd = 0
        var lanes: [Lane] = []
        var footerStart = 0
        /// [start, end) of the settings block, or (-1, -1).
        var settings: (Int, Int) = (-1, -1)
        var marker: GS = ""
        var indent: GS = ""
        init() {}
    }

    // MARK: multi.go helpers shared with canvas.create

    static func exists(_ input: MultiIn, _ p: GS) -> Bool {
        if input.notes[p] != nil { return true }
        return input.paths.contains(p)
    }

    static func note(_ input: MultiIn, _ p: GS) throws -> NoteIn {
        guard let n = input.notes[p] else { throw errf(errNotFound, "note \"\(p)\" not found") }
        return n
    }

    static let reBadPath = GoRegexp(#"(^|/)\.\.?(/|$)|^/|\\"#)

    static func cleanPath(_ p0: GS, _ ext: GS) throws -> GS {
        var p = GoStr.trimSpace(p0)
        if p.isEmpty || reBadPath.matches(p) || GoStr.containsAny(p, GS(bytes: [0])) {
            throw errf(errInvalidArgs, "invalid path \"\(p)\"")
        }
        if !ext.isEmpty && !GoStr.hasSuffix(p, ext) { p += ext }
        return p
    }

    /// A new note: body plus frontmatter meta, folded into the text in
    /// inline mode.
    static func createStep(_ p: GS, _ kind: GS, _ body: GS, _ meta: JV?, _ ctx: OpCtx) -> RawStep {
        var st = RawStep(note: p, create: true, kind: kind)
        var text = body
        if let meta, !meta.obj.isEmpty, kind != "canvas" {
            if ctx.inline {
                text = OpsEdits.apply(body, planMetaInline(body, MetaPatch(set: meta)))
            } else {
                st.meta = MetaPatch(set: meta)
            }
        }
        if !text.isEmpty { st.edits = [OpEdit(0, 0, text)] }
        return st
    }
}
