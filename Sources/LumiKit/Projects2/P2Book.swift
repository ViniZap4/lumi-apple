import Foundation

// Projects v2 read side (SPEC-PROJECTS-V2 §3, §3.4, §4.2, §6.1, §13): the
// book model every v2 view reads. A port of go/ops `projects2.go` and
// `projects2_views.go` (loadBook, readIssue, resolve, resolveRows, rollup,
// ParseQuery, queryCtx.matches, ParseCapture, issue.list rows); held to
// vectors/projects2/{refs,query,capture,tree}.json by P2VectorTests.
// Nothing here writes.

/// One note handed to the model: its path and frontmatter.
public struct P2NoteIn: Sendable {
    public var path: String
    public var meta: JV?
    /// Card extras (progress, overdue, returns, comments; SPEC-QUADRO-VIVO §3).
    public var extras: P2CardExtras?
    public init(path: String, meta: JV?, extras: P2CardExtras? = nil) {
        self.path = path
        self.meta = meta
        self.extras = extras
    }
}

public enum P2Ref {
    public static let ok = "ok", stale = "stale", ambiguous = "ambiguous", broken = "broken"
}

/// A resolved reference: `path` is "" for ambiguous and broken.
public struct P2Resolved: Equatable, Sendable {
    public var path: String
    public var state: String
    public init(path: String = "", state: String) {
        self.path = path
        self.state = state
    }
}

/// A computed progress over a parent's descendant leaves (§6.1).
public struct P2Rollup: Equatable, Sendable {
    public var leaves = 0
    public var done = 0
    public var est = 0.0
    public var doneEst = 0.0
    public var percent = 0
}

/// A project, cycle or release note.
public struct P2Entity: Equatable, Sendable {
    public var path: String
    public var stem: String
    public var title: String
    public var aliases: [String]
    public var status: String
    public var start: String
    public var end: String
    public var due: String
    public var filter: String
    public var owner: String
    public var overview: Bool
    public var meta: JV?

    public static func == (l: P2Entity, r: P2Entity) -> Bool { l.path == r.path && l.title == r.title && l.status == r.status }
}

/// An issue as the views read it (the shape of an `issue.list` row).
public struct P2Row: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public var path: String
    public var key: String
    public var title: String
    public var type: String
    public var status: String
    public var category: String
    public var priority = ""
    public var assignee = ""
    public var start = ""
    public var due = ""
    public var closedAt = ""
    public var rank = ""
    public var est: Double?
    public var labels: [String] = []
    public var projects: [String] = []
    public var parent: String?
    public var cycle: String?
    public var release: String?
    public var broken = false
    public var stale = false
    public var brokenParent = false
    public var duplicateKey = false
    public var incomplete = false
    public var statusKnown = true
    public var typeKnown = true
    public var level = 2
    // tree reads
    public var depth = 0
    public var ghost = false
    public var rollup: P2Rollup?
    public var hasChildren = false
    /// Progress, overdue, returns and comments (SPEC-QUADRO-VIVO §3).
    public var extras = P2CardExtras()

    public static func == (l: P2Row, r: P2Row) -> Bool {
        l.extras == r.extras && l.path == r.path && l.key == r.key && l.status == r.status && l.rank == r.rank && l.title == r.title && l.depth == r.depth
            && l.ghost == r.ghost && l.projects == r.projects && l.type == r.type && l.est == r.est && l.assignee == r.assignee
            && l.priority == r.priority && l.due == r.due && l.parent == r.parent && l.cycle == r.cycle && l.release == r.release
    }

    /// The row decoded from an `issue.list` result row (bound books).
    public static func from(json v: JV, registry: P2Registry) -> P2Row? {
        guard let path = v["path"], path.isStr else { return nil }
        func s(_ k: GS) -> String { v[k]?.strOr("").str ?? "" }
        var r = P2Row(path: path.s.str, key: s("key"), title: s("title"), type: s("type"), status: s("status"), category: s("category"))
        if r.category.isEmpty { r.category = registry.category(r.status).category }
        r.priority = s("priority"); r.assignee = s("assignee"); r.start = s("start"); r.due = s("due"); r.closedAt = s("closed_at")
        r.rank = s("rank")
        if let e = v["est"], e.isNum { r.est = e.n }
        if let l = v["labels"], l.isArr { r.labels = l.arr.compactMap { $0.isStr ? $0.s.str : nil } }
        if let p = v["projects"], p.isArr { r.projects = p.arr.compactMap { $0.isStr ? $0.s.str : nil } }
        r.parent = v["parent"]?.isStr == true ? s("parent") : nil
        r.cycle = v["cycle"]?.isStr == true ? s("cycle") : nil
        r.release = v["release"]?.isStr == true ? s("release") : nil
        r.broken = v["broken"]?.b == true; r.stale = v["stale"]?.b == true; r.brokenParent = v["broken_parent"]?.b == true
        r.duplicateKey = v["duplicate_key"]?.b == true; r.incomplete = v["incomplete"]?.b == true
        r.statusKnown = registry.status(r.status) != nil
        r.level = registry.level(r.type).level
        r.typeKnown = registry.type(r.type) != nil
        if let d = v["depth"], d.isNum { r.depth = Int(d.n) }
        r.ghost = v["ghost"]?.b == true
        return r
    }
}

// MARK: - the filter grammar (§6.1)

public struct P2QueryTerm: Equatable, Sendable {
    public var field: String
    public var values: [String]
    public var negate: Bool
}

public struct P2Query: Equatable, Sendable {
    public var terms: [P2QueryTerm] = []
    public var text: [String] = []

    static let fields: Set<String> = ["type", "status", "project", "assignee", "cycle", "release", "parent", "label", "priority", "due"]

    /// Split on `sep` outside double quotes, keeping the quotes.
    static func splitQuoted(_ s: String, _ sep: (Character) -> Bool) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQ = false
        for r in s.unicodeScalars {
            let c = Character(r)
            if c == "\"" {
                inQ.toggle()
                cur.append(c)
            } else if !inQ, sep(c) {
                if !cur.isEmpty { out.append(cur); cur = "" }
            } else {
                cur.append(c)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func unquote(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "") }

    /// Never fails: an unknown field or an empty value is a bare word.
    public static func parse(_ s: String) -> P2Query {
        var q = P2Query()
        for tok in splitQuoted(s, { $0 == " " || $0 == "\t" || $0 == "\n" }) {
            // `#tag` is an alias of `label:tag`, `-#tag` of `label:!tag` (§6.1)
            let hashNeg = tok.hasPrefix("-#")
            if (tok.hasPrefix("#") || hashNeg) && tok.utf8.count > (hashNeg ? 2 : 1) {
                var vals: [String] = []
                for v in splitQuoted(String(tok.dropFirst(hashNeg ? 2 : 1)), { $0 == "," }) {
                    var u = unquote(v)
                    if u.hasPrefix("#") { u.removeFirst() }
                    if !u.isEmpty { vals.append(u) }
                }
                if !vals.isEmpty {
                    q.terms.append(P2QueryTerm(field: "label", values: vals, negate: hashNeg))
                    continue
                }
            }
            let parts = tok.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let hasColon = parts.count == 2
            let field = String(parts.first ?? "").lowercased()
            var rest = hasColon ? String(parts[1]) : ""
            if !hasColon || !fields.contains(field) || field.contains("\"") || rest.isEmpty {
                let w = unquote(tok)
                if !w.isEmpty { q.text.append(w) }
                continue
            }
            var neg = false
            if rest.hasPrefix("!") {
                neg = true
                rest.removeFirst()
            }
            var vals: [String] = []
            for v in splitQuoted(rest, { $0 == "," }) {
                let u = unquote(v)
                if !u.isEmpty { vals.append(u) }
            }
            if vals.isEmpty {
                let w = unquote(tok)
                if !w.isEmpty { q.text.append(w) }
                continue
            }
            q.terms.append(P2QueryTerm(field: field, values: vals, negate: neg))
        }
        return q
    }

    public func hasField(_ f: String) -> Bool { terms.contains { $0.field == f } }
}

// MARK: - the capture line (§6.1)

public struct P2Capture: Equatable, Sendable {
    public var title = ""
    public var type = ""
    public var assignee = ""
    public var priority = ""
    public var labels: [String] = []
    public var projects: [String] = []
    public var parent = ""
    public var est: Double?
    public var warnings: [String] = []

    static func containsFold(_ xs: [String], _ x: String) -> Bool {
        let f = p2Fold(x)
        return xs.contains { p2Fold($0) == f }
    }

    /// An exact id or folded name wins, else a unique id prefix.
    static func matchType(_ types: [P2Type], _ v: String) -> String? {
        let f = p2Fold(v)
        if f.isEmpty { return nil }
        for t in types where t.id == f || p2Fold(t.name) == f { return t.id }
        var hit: String?
        for t in types where t.id.hasPrefix(f) {
            if hit != nil { return nil }
            hit = t.id
        }
        return hit
    }

    static func isEstimate(_ s: String) -> Double? {
        guard Ops.reYAMLNum.matches(GS(s)), let f = Double(s), f >= 0 else { return nil }
        return f
    }

    /// `!bug Crash ao abrir canvas @ana p1 #sync +Web >LUMI-3 ~5`.
    /// `labels`: the book's label registry ids (issues.labels): a `#tag`
    /// takes the registry's spelling (Go `ParseCaptureLabels`).
    public static func parse(_ line: String, types: [P2Type] = [], labels registry: [String]) -> P2Capture {
        var c = parse(line, types: types)
        var out: [String] = []
        for l0 in c.labels {
            let l = registry.first { p2Fold($0) == p2Fold(l0) } ?? l0
            if !containsFold(out, l) { out.append(l) }
        }
        c.labels = out
        return c
    }

    public static func parse(_ line: String, types: [P2Type] = []) -> P2Capture {
        let types = types.isEmpty ? P2Registry.defaultTypes : types
        var c = P2Capture()
        var title: [String] = []
        for tok in P2Query.splitQuoted(line, { $0 == " " || $0 == "\t" || $0 == "\n" }) {
            let first = tok.first
            let tail = String(tok.dropFirst())
            if first == "\\", tok.count > 1 {
                title.append(P2Query.unquote(tail))
                continue
            }
            if first == "!", tok.count > 1 {
                if let id = matchType(types, tail) { c.type = id } else {
                    c.warnings.append("unknown_type:" + tail)
                    title.append(tok)
                }
            } else if first == "@", tok.count > 1 {
                c.assignee = tail
            } else if tok.count == 2, tok.hasPrefix("p"), let d = tok.last, ("0"..."3").contains(d) {
                c.priority = tok
            } else if first == "#", tok.count > 1 {
                if !containsFold(c.labels, tail) { c.labels.append(tail) }
            } else if first == "+", tok.count > 1 {
                let p = P2Query.unquote(tail).trimmingCharacters(in: .whitespacesAndNewlines)
                if p.isEmpty { title.append(tok) } else if !containsFold(c.projects, p) { c.projects.append(p) }
            } else if first == ">", tok.count > 1 {
                if Ops.reKeyArgP2.matches(GS(tail)) { c.parent = tail } else {
                    c.warnings.append("bad_parent:" + tail)
                    title.append(tok)
                }
            } else if first == "~", tok.count > 1 {
                if let f = isEstimate(tail) { c.est = f } else {
                    c.warnings.append("bad_estimate:" + tail)
                    title.append(tok)
                }
            } else {
                title.append(P2Query.unquote(tok))
            }
        }
        c.title = title.joined(separator: " ")
        return c
    }
}

extension Ops {
    static let reKeyArgP2 = GoRegexp(#"^[A-Za-z][A-Za-z0-9]*-[0-9]+$"#)
    static let reKeyTokenP2 = GoRegexp(#"^([A-Za-z][A-Za-z0-9]*-[0-9]+)(?:[\s]|$)"#)
}

// MARK: - the book

public final class P2Book {
    /// An issue as read from frontmatter, references resolved.
    final class IRow {
        var path = "", key = "", title = "", typ = "", status = "", category = ""
        var priority = "", assignee = "", due = "", start = "", closedAt = "", rank = ""
        var est: Double?
        var labels: [String] = []
        var projectsRaw: [String] = []
        var parentRaw = "", cycleRaw = "", releaseRaw = ""
        var meta: JV?
        var projects: [String] = []
        var parent: P2Resolved?
        var cycle: P2Resolved?
        var rel: P2Resolved?
        weak var treeParent: IRow?
        var level = 2
        var statusKnown = true, typeKnown = true
        var dupKey = false, incomplete = false, broken = false, stale = false, brokenParent = false

        var leafEst: Double { est ?? 1 }
    }

    struct Kind {
        var notes: [P2Entity] = []
        var ix: Ops.LinkIndex
        var keys: [String: [P2Entity]] = [:]
    }

    public let config: P2Config
    public let registry: P2Registry
    public let today: String
    public let me: String
    var rows: [IRow] = []
    var byPath: [String: IRow] = [:]
    var kinds: [String: Kind] = [:]
    var extras: [String: P2CardExtras] = [:]
    let allIndex: Ops.LinkIndex
    var maxN = 0

    public init(notes: [P2NoteIn], paths: [String] = [], config: P2Config, today: String, me: String = "") {
        self.config = config
        registry = config.registry
        self.today = today
        self.me = me
        var all = Set(paths)
        for n in notes { all.insert(n.path) }
        let sortedAll = all.sorted { P2Rank.less($0, $1) }
        allIndex = Ops.LinkIndex(sortedAll.map { GS($0) })
        var byKind: [String: [P2Entity]] = [:]
        var issueMeta: [String: JV?] = [:]
        for n in notes.sorted(by: { P2Rank.less($0.path, $1.path) }) where n.path.hasSuffix(".md") {
            let kind = Ops.metaString(n.meta, "lumi").str
            // epic / milestone: v1 reference kinds (links.convert part frontmatter)
            guard ["issue", "project", "cycle", "release", "epic", "milestone"].contains(kind) else { continue }
            let m = n.meta
            let title = Ops.pmTitle(GS(n.path), m).str
            let e = P2Entity(path: n.path, stem: Ops.linkStem(GS(n.path)).str, title: title,
                             aliases: Ops.stringList(m?["aliases"]).map(\.str), status: Ops.metaString(m, "status").str,
                             start: Ops.metaString(m, "start").str, end: Ops.metaString(m, "end").str, due: Ops.metaString(m, "due").str,
                             filter: Ops.metaString(m, "filter").str, owner: Ops.metaString(m, "owner").str,
                             overview: kind == "project" && Ops.metaString(m, "scope") == "all", meta: m)
            byKind[kind, default: []].append(e)
            if kind == "issue" {
                issueMeta[n.path] = m
                if let x = n.extras { extras[n.path] = x } else if let tr = m?["trail"], tr.isObj {
                    var x = P2CardExtras()
                    x.trail = tr
                    x.returns = QVTrail.returns(tr)
                    extras[n.path] = x
                }
            }
        }
        for k in ["issue", "project", "cycle", "release", "epic", "milestone"] {
            let list = byKind[k] ?? []
            var keys: [String: [P2Entity]] = [:]
            if k == "issue" {
                for e in list {
                    let key = Ops.metaString(e.meta, "key").str
                    if !key.isEmpty { keys[key, default: []].append(e) }
                }
            }
            kinds[k] = Kind(notes: list, ix: Ops.LinkIndex(list.map { GS($0.path) }), keys: keys)
        }
        for e in byKind["issue"] ?? [] {
            let r = readIssue(e)
            rows.append(r)
            byPath[r.path] = r
        }
        resolveRows()
        rows.sort { P2Rank.order(($0.path, $0.key, $0.rank), ($1.path, $1.key, $1.rank)) }
    }

    // MARK: reading

    func readIssue(_ e: P2Entity) -> IRow {
        let m = e.meta
        let r = IRow()
        r.path = e.path; r.meta = m; r.title = e.title
        r.key = Ops.metaString(m, "key").str
        r.typ = Ops.metaString(m, "type").str
        r.status = Ops.metaString(m, "status").str
        if r.status.isEmpty {
            r.status = registry.defaultStatus.id
            r.incomplete = true
        }
        if r.typ.isEmpty {
            r.typ = registry.defaultType.id
            r.incomplete = true
        }
        if Ops.metaString(m, "title").isEmpty { r.incomplete = true }
        (r.category, r.statusKnown) = registry.category(r.status)
        (r.level, r.typeKnown) = registry.level(r.typ)
        r.priority = Ops.metaString(m, "priority").str
        r.assignee = Ops.metaString(m, "assignee").str
        r.due = Ops.metaString(m, "due").str
        r.start = Ops.metaString(m, "start").str
        r.closedAt = Ops.metaString(m, "closed_at").str
        r.est = Ops.metaNumber(m, "est")
        r.labels = Ops.stringList(m?["labels"]).map(\.str)
        r.projectsRaw = Ops.stringList(m?["projects"]).map(\.str)
        if r.projectsRaw.isEmpty { r.incomplete = true }
        r.parentRaw = Ops.metaString(m, "parent").str
        r.cycleRaw = Ops.metaString(m, "cycle").str
        r.releaseRaw = Ops.metaString(m, "release").str
        let rk = Ops.metaString(m, "rank").str
        if P2Rank.isValid(rk) { r.rank = rk }
        maxN = max(maxN, Self.keyNumber(r.key), Self.keyNumber(Ops.issueKeyOf(GS(e.path)).str))
        return r
    }

    static func keyNumber(_ key: String) -> Int {
        let (_, n, ok) = P2Rank.splitKey(key)
        guard ok, n.utf8.count <= 12 else { return 0 }
        return Int(n) ?? 0
    }

    func resolveRows() {
        var keyCount: [String: Int] = [:]
        for r in rows where !r.key.isEmpty { keyCount[r.key, default: 0] += 1 }
        for r in rows {
            if !r.key.isEmpty, keyCount[r.key, default: 0] > 1 { r.dupKey = true }
            var seen = Set<String>()
            for raw in r.projectsRaw {
                let res = resolve("project", from: r.path, raw)
                if res.state == P2Ref.broken || res.state == P2Ref.ambiguous {
                    r.broken = true
                    continue
                }
                if res.state == P2Ref.stale { r.stale = true }
                if noteOf("project", res.path)?.overview == true { continue }
                if seen.insert(res.path).inserted { r.projects.append(res.path) }
            }
            func ref(_ kind: String, _ raw: String) -> P2Resolved? {
                if raw.isEmpty { return nil }
                let res = resolve(kind, from: r.path, raw)
                if res.state == P2Ref.broken || res.state == P2Ref.ambiguous { r.broken = true }
                if res.state == P2Ref.stale { r.stale = true }
                return res
            }
            r.parent = ref("issue", r.parentRaw)
            r.cycle = ref("cycle", r.cycleRaw)
            r.rel = ref("release", r.releaseRaw)
        }
        // the level rule, then the cycle / depth walk over level-valid edges
        var cand: [ObjectIdentifier: IRow] = [:]
        for r in rows {
            guard let pr = r.parent, !pr.path.isEmpty else { continue }
            guard let p = byPath[pr.path], p !== r, p.level < r.level else {
                r.brokenParent = true
                continue
            }
            cand[ObjectIdentifier(r)] = p
        }
        for r in rows {
            guard let p = cand[ObjectIdentifier(r)] else { continue }
            var visited: Set<ObjectIdentifier> = [ObjectIdentifier(r)]
            var cur = p
            var steps = 1
            var bad = false
            while true {
                if visited.contains(ObjectIdentifier(cur)) || steps > 8 {
                    bad = true
                    break
                }
                visited.insert(ObjectIdentifier(cur))
                guard let next = cand[ObjectIdentifier(cur)] else { break }
                cur = next
                steps += 1
            }
            if bad { r.brokenParent = true } else { r.treeParent = p }
        }
    }

    func noteOf(_ kind: String, _ path: String) -> P2Entity? { kinds[kind]?.notes.first { $0.path == path } }

    // MARK: references (§3.4)

    static func stemOfTarget(_ t: String) -> String {
        var s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = s.lastIndex(of: "/") { s = String(s[s.index(after: i)...]) }
        if s.hasSuffix(".md") { s.removeLast(3) }
        return s
    }

    /// The name a reference points at, for the key and name stages.
    static func refName(_ v: String) -> String {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        let g = GS(t)
        if let m = Ops.reRefWiki.find(g) { return stemOfTarget(m[1].str) }
        if let m = Ops.reRefMD.find(g) {
            var d = m[2].str.trimmingCharacters(in: .whitespacesAndNewlines)
            if d.hasPrefix("<"), d.hasSuffix(">") { d = String(d.dropFirst().dropLast()) }
            if let i = d.firstIndex(where: { $0 == "#" || $0 == "?" }) { d = String(d[..<i]) }
            if !d.isEmpty { return stemOfTarget(Ops.unescapeMD(GS(d)).str) }
            return m[1].str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return stemOfTarget(t)
    }

    /// The §3.4 chain: the link, the leading KEY token, stem / title / alias.
    public func resolve(_ kind: String, from: String, _ raw0: String) -> P2Resolved {
        let raw = raw0.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return P2Resolved(state: P2Ref.broken) }
        guard let ki = kinds[kind] else { return P2Resolved(state: P2Ref.broken) }
        let name = Self.refName(raw)
        let g = GS(raw)
        if let m = Ops.reRefMD.find(g) {
            if let p = ki.ix.resolveMarkdown(GS(from), m[2]) { return P2Resolved(path: p.str, state: P2Ref.ok) }
        } else if let m = Ops.reRefWiki.find(g) {
            if let (p, amb) = ki.ix.resolve(GS(from), m[1], nil) {
                return amb ? P2Resolved(state: P2Ref.ambiguous) : P2Resolved(path: p.str, state: P2Ref.ok)
            }
        } else if Ops.isPathRef(g) {
            // a book-relative path, exactly (refpaths.go ResolvePath)
            if let (p, amb) = ki.ix.resolvePath(g) {
                return amb ? P2Resolved(state: P2Ref.ambiguous) : P2Resolved(path: p.str, state: P2Ref.ok)
            }
        }
        if kind == "issue", let m = Ops.reKeyTokenP2.find(GS(name)) {
            let hits = ki.keys[m[1].str] ?? []
            if hits.count == 1 { return P2Resolved(path: hits[0].path, state: P2Ref.stale) }
            if hits.count > 1 { return P2Resolved(state: P2Ref.ambiguous) }
        }
        let f = p2Fold(name)
        if f.isEmpty { return P2Resolved(state: P2Ref.broken) }
        var hits: [P2Entity] = []
        for n in ki.notes where p2Fold(n.stem) == f || p2Fold(n.title) == f || n.aliases.contains(where: { p2Fold($0) == f }) {
            hits.append(n)
        }
        if hits.count == 1 { return P2Resolved(path: hits[0].path, state: P2Ref.stale) }
        return hits.isEmpty ? P2Resolved(state: P2Ref.broken) : P2Resolved(state: P2Ref.ambiguous)
    }

    /// The shortest unambiguous wikilink from `from` to `target`.
    func wikiLink(from: String, to target: String, extra: [String] = []) -> String {
        var ix = allIndex
        if !extra.isEmpty { ix = Ops.LinkIndex((allIndex.all.map(\.path) + extra.map { GS($0) })) }
        if let t = ix.shortestWikiTarget(GS(from), GS(target)) { return "[[" + t.str + "]]" }
        return "[[" + Ops.linkName(GS(target)).str + "]]"
    }

    // MARK: tree and rollup (§6.1)

    func children() -> [ObjectIdentifier: [IRow]] {
        var ch: [ObjectIdentifier: [IRow]] = [:]
        for r in rows { if let p = r.treeParent { ch[ObjectIdentifier(p), default: []].append(r) } }
        return ch
    }

    func rollup(_ r: IRow, _ ch: [ObjectIdentifier: [IRow]]) -> P2Rollup? {
        guard !(ch[ObjectIdentifier(r)] ?? []).isEmpty else { return nil }
        var out = P2Rollup()
        func walk(_ x: IRow) {
            let kids = ch[ObjectIdentifier(x)] ?? []
            if kids.isEmpty {
                if x.category == P2Category.canceled { return }
                out.leaves += 1
                out.est += x.leafEst
                if x.category == P2Category.done {
                    out.done += 1
                    out.doneEst += x.leafEst
                }
                return
            }
            for k in kids { walk(k) }
        }
        walk(r)
        out.est = (out.est * 100).rounded() / 100
        out.doneEst = (out.doneEst * 100).rounded() / 100
        out.percent = out.est <= 0 ? 0 : Int((out.doneEst * 100 / out.est).rounded(.down))
        return out
    }

    // MARK: queries (§6.1)

    /// The current and the next cycle (paths).
    public func currentCycles() -> (current: String, next: String) {
        struct Cy { var path, start, end, status: String }
        var cs = (kinds["cycle"]?.notes ?? []).map { Cy(path: $0.path, start: $0.start, end: $0.end, status: p2Fold($0.status)) }
        cs.sort { $0.start != $1.start ? P2Rank.less($0.start, $1.start) : P2Rank.less($0.path, $1.path) }
        var current = ""
        if let c = cs.first(where: { $0.status == "active" }) { current = c.path }
        if current.isEmpty, let c = cs.first(where: { $0.status != "closed" && !$0.start.isEmpty && !$0.end.isEmpty && $0.start <= today && today <= $0.end }) {
            current = c.path
        }
        var after = today
        if let c = cs.first(where: { $0.path == current }) { after = c.end }
        var next = ""
        if let c = cs.first(where: { $0.path != current && $0.status != "closed" && $0.start > after }) { next = c.path }
        return (current, next)
    }

    func nameMatches(_ kind: String, _ path: String, _ name: String) -> Bool {
        guard let n = noteOf(kind, path) else { return false }
        let f = p2Fold(name)
        return p2Fold(n.stem) == f || p2Fold(n.title) == f || n.aliases.contains { p2Fold($0) == f }
    }

    static func addDays(_ date: String, _ n: Int) -> String {
        guard let d = Ops.dayNumber(GS(date)) else { return "" }
        return Ops.formatDay(d + n).str
    }

    final class QCtx {
        let b: P2Book
        let today: String, me: String
        let current: String, next: String
        init(_ b: P2Book) {
            self.b = b
            today = b.today
            me = b.me
            (current, next) = b.currentCycles()
        }

        func termMatches(_ r: IRow, _ t: P2QueryTerm) -> Bool {
            var m = false
            for v in t.values where valueMatches(r, t.field, v) {
                m = true
                break
            }
            return m != t.negate
        }

        func valueMatches(_ r: IRow, _ field: String, _ v: String) -> Bool {
            let b = self.b
            let reg = b.registry
            switch field {
            case "type":
                if let t = reg.type(v) {
                    return t.id == r.typ || p2Fold(r.typ) == p2Fold(t.id) || p2Fold(r.typ) == p2Fold(t.name)
                }
                return p2Fold(r.typ) == p2Fold(v)
            case "status":
                let fv = p2Fold(v)
                switch fv {
                case "all": return true
                case "open": return P2Category.isOpen(r.category)
                case P2Category.backlog, P2Category.todo, P2Category.active, P2Category.done, P2Category.canceled:
                    return r.category == fv
                default: break
                }
                if let s = reg.status(v) {
                    return r.statusKnown && !p2Fold(r.status).isEmpty && (r.status == s.id || p2Fold(r.status) == p2Fold(s.name) || p2Fold(r.status) == s.id)
                }
                return p2Fold(r.status) == p2Fold(v)
            case "project":
                if p2Fold(v) == "none" { return r.projects.isEmpty }
                return r.projects.contains { b.nameMatches("project", $0, v) }
            case "assignee":
                let fv = p2Fold(v)
                if fv == "none" { return r.assignee.isEmpty }
                if fv == "me" { return !me.isEmpty && r.assignee == me }
                return r.assignee == v || p2Fold(r.assignee) == fv
            case "cycle":
                guard let c = r.cycle, !c.path.isEmpty else { return p2Fold(v) == "none" && r.cycleRaw.isEmpty }
                switch p2Fold(v) {
                case "none": return false
                case "current": return !current.isEmpty && c.path == current
                case "next": return !next.isEmpty && c.path == next
                default: return b.nameMatches("cycle", c.path, v)
                }
            case "release":
                guard let c = r.rel, !c.path.isEmpty else { return p2Fold(v) == "none" && r.releaseRaw.isEmpty }
                if p2Fold(v) == "none" { return false }
                return b.nameMatches("release", c.path, v)
            case "parent":
                if p2Fold(v) == "none" { return r.treeParent == nil }
                guard let p = r.treeParent else { return false }
                return p.key == v || p2Fold(p.key) == p2Fold(v)
            case "label":
                return r.labels.contains { p2Fold($0) == p2Fold(v) }
            case "priority":
                return p2Fold(r.priority) == p2Fold(v)
            case "due":
                let fv = p2Fold(v)
                if fv == "none" { return r.due.isEmpty }
                if fv == "overdue" { return !r.due.isEmpty && r.due < today && P2Category.isOpen(r.category) }
                if Ops.isoDate(GS(v)) { return r.due == v }
                if fv.hasSuffix("d"), let n = Int(fv.dropLast()), n >= 0, n <= 3650 {
                    return !r.due.isEmpty && r.due >= today && r.due <= P2Book.addDays(today, n)
                }
                return false
            default:
                return false
            }
        }

        func matches(_ r: IRow, _ q: P2Query) -> Bool {
            if !q.hasField("status"), !P2Category.isOpen(r.category) { return false }
            for t in q.terms where !termMatches(r, t) { return false }
            let hay = p2Fold(r.key + " " + r.title)
            for w in q.text where !hay.contains(p2Fold(w)) { return false }
            return true
        }
    }

    // MARK: public reads

    public var projects: [P2Entity] { kinds["project"]?.notes ?? [] }
    public var cycles: [P2Entity] { kinds["cycle"]?.notes ?? [] }
    public var releases: [P2Entity] { kinds["release"]?.notes ?? [] }
    /// The overview note (`scope: all`), when there is one.
    public var overview: P2Entity? { projects.first { $0.overview } }
    public var duplicateKeys: Bool { rows.contains { $0.dupKey } }

    func view(_ r: IRow) -> P2Row {
        var v = P2Row(path: r.path, key: r.key, title: r.title, type: r.typ, status: r.status, category: r.category)
        v.priority = r.priority; v.assignee = r.assignee; v.start = r.start; v.due = r.due; v.rank = r.rank
        v.est = r.est; v.labels = r.labels; v.projects = r.projects
        if let p = r.parent, !p.path.isEmpty { v.parent = p.path }
        if let c = r.cycle, !c.path.isEmpty { v.cycle = c.path }
        if let c = r.rel, !c.path.isEmpty { v.release = c.path }
        if P2Category.isClosed(r.category) {
            var ca = r.closedAt
            if ca.isEmpty {
                let u = Ops.metaString(r.meta, "updated_at").str
                if u.count >= 10, Ops.isoDate(GS(String(u.prefix(10)))) { ca = String(u.prefix(10)) }
            }
            v.closedAt = ca
        }
        v.broken = r.broken; v.stale = r.stale; v.brokenParent = r.brokenParent; v.duplicateKey = r.dupKey; v.incomplete = r.incomplete
        v.statusKnown = r.statusKnown; v.typeKnown = r.typeKnown; v.level = r.level
        if let x = extras[r.path] { v.extras = x }
        return v
    }

    /// Every issue, in the global order.
    public var allRows: [P2Row] { rows.map(view) }

    /// `issue.list`: the rows a query keeps in the global order, or the
    /// tree (depth, ghost ancestors, rollups) with `tree`.
    public func list(query: String = "", tree: Bool = false, project: String = "") -> [P2Row] {
        let q = P2Query.parse(query)
        let qc = QCtx(self)
        var scope = rows
        if !project.isEmpty, p2Fold(project) != "all", let n = projects.first(where: { $0.path == project }), !n.overview {
            scope = rows.filter { $0.projects.contains(n.path) }
        }
        let hit = scope.filter { qc.matches($0, q) }
        let hitSet = Set(hit.map { ObjectIdentifier($0) })
        let ch = children()
        guard tree else { return hit.map(view) }
        var show = Set<ObjectIdentifier>()
        for r in hit {
            var cur: IRow? = r
            while let c = cur, !show.contains(ObjectIdentifier(c)) {
                show.insert(ObjectIdentifier(c))
                cur = c.treeParent
            }
        }
        var out: [P2Row] = []
        func walk(_ r: IRow, _ d: Int) {
            var v = view(r)
            v.depth = d
            v.ghost = !hitSet.contains(ObjectIdentifier(r))
            v.rollup = rollup(r, ch)
            v.hasChildren = (ch[ObjectIdentifier(r)] ?? []).contains { show.contains(ObjectIdentifier($0)) }
            out.append(v)
            for c in ch[ObjectIdentifier(r)] ?? [] where show.contains(ObjectIdentifier(c)) { walk(c, d + 1) }
        }
        for r in rows where show.contains(ObjectIdentifier(r)) && r.treeParent == nil { walk(r, 0) }
        return out
    }

    /// Issue counts per project path (the picker): (total, open).
    public func counts(project path: String) -> (total: Int, open: Int) {
        let isOverview = noteOf("project", path)?.overview == true
        var t = 0, o = 0
        for r in rows where isOverview || r.projects.contains(path) {
            t += 1
            if P2Category.isOpen(r.category) { o += 1 }
        }
        return (t, o)
    }
}
