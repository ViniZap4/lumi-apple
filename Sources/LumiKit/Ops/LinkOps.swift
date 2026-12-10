import Foundation

// The client side of `links.convert` and `note.move` (CONTRACT links §3,
// §4): Swift-String wrappers over the planners, for live notes (planned
// on the live text, applied as one `lumi:op` transaction) and local
// books (planned over the files on disk, applied file by file). Server
// books send the same ops to the executor.

/// One link the converter left alone.
public struct LinkSkip: Sendable, Hashable {
    public var note: String
    public var line: Int
    public var text: String
    /// missing | ambiguous | unsupported
    public var reason: String

    public init(note: String, line: Int, text: String, reason: String) {
        self.note = note
        self.line = line
        self.text = text
        self.reason = reason
    }

    public var reasonPT: String {
        switch reason {
        case "missing": return L("links.skip.missing")
        case "ambiguous": return L("links.skip.ambiguous")
        default: return L("links.skip.unsupported")
        }
    }
}

/// A planned multi-note link op, ready to apply.
public struct LinkPlan: @unchecked Sendable {
    /// Per rewritten note (its path BEFORE a move): the sequential edits
    /// (UTF-16, right to left), its inverse, and the text it applies to.
    public struct NoteEdits: @unchecked Sendable {
        public var path: String
        public var moveTo: String?
        public var edits: [TextEdit]
        /// Undo: sequential edits on the text after `edits`.
        public var inverse: [TextEdit]
        public var before: String
        public var after: String

        public init(path: String, moveTo: String?, edits: [TextEdit], inverse: [TextEdit], before: String, after: String) {
            self.path = path; self.moveTo = moveTo; self.edits = edits; self.inverse = inverse; self.before = before; self.after = after
        }
    }

    public var notes: [NoteEdits]
    /// links.convert
    public var converted = 0
    public var skipped: [LinkSkip] = []
    /// note.move: links rewritten and the notes holding them (the moved
    /// note's own relative links included).
    public var rewrittenLinks = 0
    public var rewrittenNotes = 0
    public var result: JV?

    /// Notes whose text changes.
    public var changed: [NoteEdits] { notes.filter { !$0.edits.isEmpty } }
}

public enum LinkOps {
    /// The ops context: `inline` for a whole file (local books: the text
    /// carries its frontmatter), `external` for a server body.
    static func ctx(inline: Bool, linkStyle: LinkFormat) -> OpCtx {
        OpCtx(frontmatter: inline ? Ops.frontmatterInline : Ops.frontmatterExternal, linkStyle: GS(linkStyle.rawValue))
    }

    /// A stand-in for a note whose text is not loaded: only its title
    /// (link labels read it).
    public static func titleOnly(_ title: String, inline: Bool) -> (text: String, meta: JV?) {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return ("", nil) }
        if inline { return ("---\ntitle: " + JSONText.jsQuote(GS(t)).str + "\n---\n", nil) }
        return ("", .obj(["title": .str(GS(t))]))
    }

    static func input(texts: [String: (text: String, meta: JV?)], paths: [String]) -> MultiIn {
        var notes: [GS: NoteIn] = [:]
        for (p, n) in texts { notes[GS(p)] = NoteIn(text: GS(n.text), meta: n.meta) }
        return MultiIn(notes: notes, paths: paths.map { GS($0) })
    }

    static func plan(_ out: MultiOutput, texts: [String: (text: String, meta: JV?)]) throws -> LinkPlan {
        var plan = LinkPlan(notes: [], result: out.result)
        for s in out.steps {
            let path = s.note.str
            let before = texts[path]?.text ?? ""
            let after = try OpsEdits.applyWire(GS(before), s.edits).str
            plan.notes.append(.init(path: path, moveTo: s.moveTo.isEmpty ? nil : s.moveTo.str,
                                    edits: s.edits.reversed().map(\.textEdit), inverse: s.inverse.reversed().map(\.textEdit),
                                    before: before, after: after))
        }
        if let r = out.result {
            plan.converted = Int(r["converted"]?.n ?? 0)
            plan.skipped = (r["skipped"]?.arr ?? []).map {
                LinkSkip(note: $0["note"]?.s.str ?? "", line: Int($0["line"]?.n ?? 0), text: $0["text"]?.s.str ?? "",
                         reason: $0["reason"]?.s.str ?? "")
            }
            let rw = r["rewritten"]?.arr ?? []
            plan.rewrittenNotes = rw.count
            plan.rewrittenLinks = rw.reduce(0) { $0 + Int($1["count"]?.n ?? 0) }
        }
        return plan
    }

    /// `links.convert` over `texts` (path → text, and meta in external
    /// mode). `note` nil = the whole book. Throws `OpError`.
    public static func convert(to format: LinkFormat = .markdown, note: String?, texts: [String: (text: String, meta: JV?)],
                               paths: [String], inline: Bool, targets: [String]? = nil,
                               includeEmbeds: Bool = false) throws -> LinkPlan {
        var args: [(GS, JV)] = [("to", .str(GS(format.rawValue))), ("scope", .str(note == nil ? "book" : "note"))]
        if let note { args.append(("note", .str(GS(note)))) }
        if let targets { args.append(("targets", .arr(targets.map { .obj(["text": .str(GS($0))]) }))) }
        if includeEmbeds { args.append(("include_embeds", .bool(true))) }
        let out = try Ops.runMulti("links.convert", input(texts: texts, paths: paths), .obj(pairs: args),
                                   ctx(inline: inline, linkStyle: format))
        return try plan(out, texts: texts)
    }

    /// `note.move {path, to}` over the book: the move plus every inbound
    /// link rewrite (and the moved note's own relative links).
    public static func move(_ path: String, to: String, texts: [String: (text: String, meta: JV?)], paths: [String],
                            inline: Bool) throws -> LinkPlan {
        let out = try Ops.runMulti("note.move", input(texts: texts, paths: paths),
                                   .obj(["path": .str(GS(path)), "to": .str(GS(to))]), ctx(inline: inline, linkStyle: .markdown))
        return try plan(out, texts: texts)
    }

    /// The `[[…]]` sources (not embeds) in `text` whose target is written
    /// `target` — the hover card's single-link convert finds its link.
    public static func wikiSources(in text: String, target: String) -> [String] {
        let t = GS(text)
        let want = LinkRouting.wikiName(target)
        var out: [String] = []
        for l in Ops.scanLinks(t, 0) where l.wiki && !l.embed && GoStr.trimSpace(l.target).str == want {
            let s = t.s(l.start, l.end).str
            if !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// Convert every `[[target…]]` (not embeds) in `text` to the markdown
    /// link to `path` — the note the resolver picked, ambiguous or not
    /// (the planner skips ambiguous links; the hover card names its
    /// pick). Same label rules as `links.convert`: alias, else the
    /// heading, else `title`. Sequential edits (right to left).
    public static func convertPicked(in text: String, target: String, to path: String, title: String,
                                     from: String) -> [TextEdit] {
        let t = GS(text)
        let want = LinkRouting.wikiName(target)
        var edits: [OpEdit] = []
        for l in Ops.scanLinks(t, 0) where l.wiki && !l.embed && GoStr.trimSpace(l.target).str == want {
            var label = GoStr.trimSpace(l.alias)
            if label.isEmpty && l.hasFrag && !GoStr.hasPrefix(l.frag, "^") {
                label = l.frag
                let h = GoStr.lastIndexByte(label, ch("#"))
                if h >= 0 { label = GoStr.trimSpace(label.from(h + 1)) }
            }
            if label.isEmpty { label = GS(title) }
            let repl = Ops.markdownLink(GS(from), GS(path), label, l.frag, l.hasFrag)
            if let e = Ops.linkDiffEdit(t, l.start, l.end, repl) { edits.append(e) }
        }
        return OpsEdits.toWire(t, edits).reversed().map(\.textEdit)
    }

    /// Every file of a local book (book-relative), and the texts of its
    /// notes and canvases. Dot-folders are skipped.
    public static func scanLocalBook(root: URL, maxBytes: Int = 4 << 20) -> (paths: [String], texts: [String: String]) {
        let fm = FileManager.default
        let base = root.standardizedFileURL.path
        var paths: [String] = []
        var texts: [String: String] = [:]
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], [:]) }
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
            let p = url.standardizedFileURL.path
            guard p.hasPrefix(base + "/") else { continue }
            let rel = String(p.dropFirst(base.count + 1))
            paths.append(rel)
            let ext = url.pathExtension.lowercased()
            if ext == "md" || ext == "canvas", (v.fileSize ?? 0) <= maxBytes,
               let data = try? Data(contentsOf: url) {
                texts[rel] = String(decoding: data, as: UTF8.self)
            }
        }
        paths.sort()
        return (paths, texts)
    }
}
