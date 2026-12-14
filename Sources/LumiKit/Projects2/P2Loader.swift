import Foundation

// Where a projects v2 view gets its book (SPEC-PROJECTS-V2 §7): a local
// book is read from its folder (the same frontmatter reader the planners
// use); a bound book is read through the executor (`issue.list` paged and
// `project.list`) and rebuilt as notes, so one P2Book serves both.

public enum P2Loader {
    /// A local book: every markdown note's frontmatter under `root`.
    public static func local(root: URL, config: P2Config, today: String, me: String) async -> P2Book {
        let scan = await Task.detached(priority: .userInitiated) { LinkOps.scanLocalBook(root: root) }.value
        return P2Book(notes: P2Local.notes(scan.texts, today: today), paths: scan.paths, config: config, today: today, me: me)
    }

    /// A bound book through its backend (the executor).
    @MainActor public static func remote(backend: ProjectBackend, config: P2Config, today: String, me: String) async throws -> P2Book {
        var rows: [JV] = []
        var cursor: String?
        for _ in 0..<40 {
            var args: [GS: JV] = ["query": .str("status:all"), "limit": .int(200)]
            if let cursor { args["cursor"] = .str(GS(cursor)) }
            let r = try await backend.runMulti("issue.list", args: .obj(pairs: args.map { ($0.key, $0.value) }.sorted { $0.0.str < $1.0.str }))
            if let a = r?["rows"], a.isArr { rows += a.arr }
            guard let n = r?["next"], n.isStr, !n.s.isEmpty else { break }
            cursor = n.s.str
        }
        let plist = try await backend.runMulti("project.list", args: .emptyObj())
        let projects = plist?["projects"]?.isArr == true ? plist!["projects"]!.arr : []
        return synthesize(rows: rows, projects: projects, config: config, today: today, me: me)
    }

    /// Notes for rows and project notes, with references as path links.
    public static func synthesize(rows: [JV], projects: [JV], config: P2Config, today: String, me: String) -> P2Book {
        func link(_ p: String) -> JV { .str(GS("[[" + (p.hasSuffix(".md") ? String(p.dropLast(3)) : p) + "]]")) }
        func s(_ v: JV, _ k: GS) -> String { v[k]?.isStr == true ? v[k]!.s.str : "" }
        var notes: [P2NoteIn] = []
        var paths = Set<String>()
        var extra: [String: String] = [:]   // cycle / release path -> kind
        for v in rows {
            let path = s(v, "path")
            guard !path.isEmpty else { continue }
            paths.insert(path)
            var o: [(GS, JV)] = [("lumi", .str("issue"))]
            for k in ["key", "title", "type", "status", "priority", "assignee", "start", "due", "rank", "closed_at"] where !s(v, GS(k)).isEmpty {
                o.append((GS(k), .str(GS(s(v, GS(k))))))
            }
            if let e = v["est"], e.isNum { o.append(("est", e)) }
            if let l = v["labels"], l.isArr { o.append(("labels", l)) }
            if let p = v["projects"], p.isArr { o.append(("projects", .arr(p.arr.compactMap { $0.isStr ? link($0.s.str) : nil }))) }
            for k in ["parent", "cycle", "release"] where !s(v, GS(k)).isEmpty {
                o.append((GS(k), link(s(v, GS(k)))))
                if k != "parent" { extra[s(v, GS(k))] = k }
            }
            notes.append(P2NoteIn(path: path, meta: .obj(pairs: o), extras: P2CardExtras.from(row: v)))
        }
        for v in projects {
            let path = s(v, "path")
            guard !path.isEmpty else { continue }
            paths.insert(path)
            var o: [(GS, JV)] = [("lumi", .str("project"))]
            for k in ["title", "status", "owner", "filter"] where !s(v, GS(k)).isEmpty { o.append((GS(k), .str(GS(s(v, GS(k)))))) }
            if v["overview"]?.b == true { o.append(("scope", .str("all"))) }
            notes.append(P2NoteIn(path: path, meta: .obj(pairs: o)))
        }
        for (p, kind) in extra where !paths.contains(p) {
            paths.insert(p)
            notes.append(P2NoteIn(path: p, meta: .obj(pairs: [("lumi", .str(GS(kind))), ("status", .str("active"))])))
        }
        return P2Book(notes: notes, paths: Array(paths), config: config, today: today, me: me)
    }
}
