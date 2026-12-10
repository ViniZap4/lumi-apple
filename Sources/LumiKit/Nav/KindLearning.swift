import Foundation

/// The kind index of a bound book learns from what the client already
/// holds (SPEC-CORES-TIPOS §3.1, LUMI-273), so icons and tones are right
/// before (or without) the note list's `meta`: the projects index
/// (`issue.list` / `project.list` rows the Quadro loads), frontmatter
/// fetched with `/content` (previews, panels, boards), opened note
/// bodies (a board's `%% kanban:settings` block). Pure; never reads files.
/// The note list's own `meta`, when the server sends it, wins.
public enum KindLearning {
    /// The kind-index subset each issue / project / cycle / release of a
    /// projects index implies, by book path.
    public static func metas(book: P2Book) -> [String: KindStyle.Meta] {
        var out: [String: KindStyle.Meta] = [:]
        for p in book.projects {
            out[p.path] = KindStyle.Meta(lumi: "project", overview: p.overview)
        }
        for c in book.cycles where out[c.path] == nil { out[c.path] = KindStyle.Meta(lumi: "cycle") }
        for r in book.releases where out[r.path] == nil { out[r.path] = KindStyle.Meta(lumi: "release") }
        for r in book.allRows where out[r.path] == nil {
            out[r.path] = KindStyle.Meta(lumi: "issue", type: r.type.isEmpty ? nil : r.type)
        }
        return out
    }

    /// From a `/content` frontmatter object and its `kanban-plugin` flag.
    public static func meta(frontmatter: AuditJSONValue?, kanbanPlugin: String? = nil) -> KindStyle.Meta? {
        var kv: [String: String] = [:]
        if case let .object(o)? = frontmatter {
            for k in ["lumi", "type", "scope", "lumi-view", "kanban-plugin", "overview"] {
                switch o[k] {
                case let .string(s)?: kv[k] = s
                case let .bool(b)?: kv[k] = b ? "true" : "false"
                default: break
                }
            }
        }
        if let k = kanbanPlugin, !k.isEmpty, kv["kanban-plugin"] == nil { kv["kanban-plugin"] = k }
        guard !kv.isEmpty else { return nil }
        return KindStyle.Meta(scalars: kv)
    }

    /// From a note's text as held: a full file (frontmatter) or a server
    /// body (no frontmatter; a board still carries its settings block).
    /// nil = the text says nothing (a body without frontmatter is no
    /// evidence that the note is plain).
    public static func meta(text: String) -> KindStyle.Meta? {
        if let m = KindStyle.Meta(text: text) { return m }
        if Kanban.hasSettingsBlock(text) { return KindStyle.Meta(kanbanPlugin: "board") }
        return nil
    }

    /// The index for a note list: the list's own `meta` wins; learned
    /// sources fill the rest, earlier sources first (projects index,
    /// then frontmatter, then bodies).
    public static func merge(list: [(path: String, meta: KindStyle.Meta?)], learned: [[String: KindStyle.Meta]]) -> [String: KindStyle.Meta] {
        var out: [String: KindStyle.Meta] = [:]
        for n in list { if let m = n.meta { out[n.path] = m } }
        let server = Set(out.keys)
        for src in learned {
            for (p, m) in src where !server.contains(p) && out[p] == nil { out[p] = m }
        }
        return out
    }
}
