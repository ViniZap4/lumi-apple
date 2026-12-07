import Foundation

// Projects v2 on a local book: the v2 planners (P2Book.plan) lowered to
// whole-file rewrites with inline YAML edits (SPEC-OPS §4.3), the shape
// the local runner already applies, journals and undoes. Bound books send
// the same ops to the executor instead.

public enum P2Local {
    /// The ops this planner owns on a model-2 book.
    public static let ops: Set<String> = ["issue.create", "issue.set", "issue.move"]

    /// Frontmatter of every markdown note of a local book.
    public static func notes(_ texts: [String: String]) -> [P2NoteIn] {
        texts.compactMap { p, t in p.hasSuffix(".md") ? P2NoteIn(path: p, meta: Ops.readFrontmatter(GS(t))) : nil }
    }

    /// Plan op `name` over a local book (`texts`: path → whole file).
    public static func plan(_ name: String, args: JV, texts: [String: String], paths: [String], ctx: OpCtx, config: P2Config,
                            me: String = "") throws -> LocalOpPlan {
        let book = P2Book(notes: notes(texts), paths: paths, config: config, today: ctx.today.str, me: me)
        let p = try book.plan(name, args: args, ctx: P2Context(today: ctx.today.str, me: me))
        var out = LocalOpPlan(result: p.result)
        for st in p.steps {
            let patch = st.patch
            if st.create {
                let body = GS(st.body)
                let text = OpsEdits.apply(body, Ops.planMetaInline(body, patch)).str
                out.creates.append(.init(path: st.path, text: text))
                continue
            }
            guard let before = texts[st.path] else { throw OpError(code: "not_found", message: "note \(st.path) not loaded") }
            let g = GS(before)
            let after = OpsEdits.apply(g, Ops.planMetaInline(g, patch)).str
            if after == before { continue }
            out.rewrites.append(.init(path: st.path, before: before, after: after,
                                      edits: TextDiff.edit(from: before, to: after).map { [$0] } ?? [],
                                      inverse: TextDiff.edit(from: after, to: before).map { [$0] } ?? []))
        }
        return out
    }

    /// Raise `issues.seq` in `.lumi/book.yaml` to `seq` (never lowers it):
    /// the high-water mark that keeps a deleted newest key from coming back.
    public static func bumpSeq(root: URL, to seq: Int) {
        let url = root.appendingPathComponent(".lumi/book.yaml")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        guard let out = bumpedSeq(text, to: seq), out != text else { return }
        try? Data(out.utf8).write(to: url, options: .atomic)
    }

    /// The YAML with `issues.seq` raised to `seq` (nil: nothing to change).
    public static func bumpedSeq(_ text: String, to seq: Int) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard let at = lines.firstIndex(where: { $0.hasPrefix("issues:") }) else { return nil }
        var i = at + 1
        while i < lines.count, lines[i].hasPrefix(" ") || lines[i].hasPrefix("\t") {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("seq:") {
                let cur = Int(t.dropFirst(4).trimmingCharacters(in: .whitespaces)) ?? 0
                if cur >= seq { return nil }
                lines[i] = String(lines[i].prefix { $0 == " " || $0 == "\t" }) + "seq: \(seq)"
                return lines.joined(separator: "\n")
            }
            i += 1
        }
        lines.insert("  seq: \(seq)", at: at + 1)
        return lines.joined(separator: "\n")
    }
}
