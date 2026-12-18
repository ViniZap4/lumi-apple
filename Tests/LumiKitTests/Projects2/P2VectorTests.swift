import Foundation
import Testing
@testable import LumiKit

/// The projects v2 conformance vectors (lumi-spec `vectors/projects2`,
/// SPEC-PROJECTS-V2 §10) against the Swift read and write sides: rank,
/// refs, query (parse + match), capture, tree, registry and the
/// `issue.create` / `issue.set` / `issue.move` cases of ops.json.
/// Skipped without the spec checkout.
enum P2SpecDir {
    static let url: URL? = {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var bases = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let env = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { bases.insert(URL(fileURLWithPath: env), at: 0) }
        for b in bases where FileManager.default.fileExists(atPath: b.appendingPathComponent("vectors/projects2/rank.json").path) { return b }
        return nil
    }()

    static func json(_ name: String) throws -> JV {
        let u = try #require(url).appendingPathComponent("vectors/projects2/" + name)
        return try JV.parse(data: Data(contentsOf: u))
    }

    static func notes(_ v: JV?) -> [P2NoteIn] {
        (v?.obj ?? []).map { P2NoteIn(path: $0.k.str, meta: $0.v["meta"] ?? ($0.v["text"].flatMap { Ops.readFrontmatter($0.s) })) }
    }

    static func ctx(_ v: JV?) -> (P2Config, P2Context) {
        var cfg = P2Config.from(json: v)
        if let p = v?["projects"], p.isObj {
            cfg = P2Config.from(json: p)
            if cfg.prefix.isEmpty, let x = p["prefix"], x.isStr { cfg.prefix = x.s.str }
        }
        if let a = v?["issue_statuses"], a.isArr || (v?["issue_types"]?.isArr ?? false) { cfg = P2Config.from(json: v) }
        var c = P2Context(today: v?["today"]?.strOr("").str ?? "2026-12-08", me: v?["me"]?.strOr("").str ?? "",
                          now: v?["now"]?.strOr("").str ?? "", tz: v?["tz"]?.strOr("").str ?? "",
                          flowPolicy: v?["flow_policy"]?.strOr("").str ?? "", trail: v?["trail"].flatMap { $0.isBool ? $0.b : nil })
        if let n = v?["neighbors"], n.isObj {
            c.neighbors = (n["before_rank"]?.strOr("").str ?? "", n["after_rank"]?.strOr("").str ?? "")
        }
        return (cfg, c)
    }
}

@Suite("Projects v2: conformance vectors", .enabled(if: P2SpecDir.url != nil))
struct P2VectorTests {
    @Test("rank: valid, between, growth, keys, order")
    func rank() throws {
        let d = try P2SpecDir.json("rank.json")
        for c in d["valid"]?.arr ?? [] {
            #expect(P2Rank.isValid(c["rank"]?.s.str ?? "") == (c["expect"]?.b ?? false), "valid \(c["rank"]?.s.str ?? "")")
        }
        for c in d["between"]?.arr ?? [] {
            let got = P2Rank.between(c["a"]?.s.str ?? "", c["b"]?.s.str ?? "", key: c["key"]?.s.str ?? "")
            let want = c["expect"]?.isStr == true ? c["expect"]?.s.str : nil
            #expect(got == want, "between \(c["name"]?.s.str ?? "?"): \(got ?? "nil") want \(want ?? "nil")")
        }
        for g in d["growth"]?.arr ?? [] {
            var a = g["lo"]?.s.str ?? "", b = g["hi"]?.s.str ?? ""
            var final = "", longest = 0
            let pattern = g["pattern"]?.s.str ?? ""
            for i in 0..<Int(g["inserts"]?.n ?? 0) {
                let x = try #require(P2Rank.between(a, b, key: "k\(i)"))
                final = x
                longest = max(longest, x.count)
                switch pattern {
                case "after": a = x
                case "before": b = x
                default: if i % 2 == 0 { a = x } else { b = x }
                }
            }
            #expect(final == g["final"]?.s.str && longest == Int(g["longest"]?.n ?? -1), "growth \(g["name"]?.s.str ?? "?")")
            #expect(longest <= Int(g["max_len"]?.n ?? 0))
        }
        for c in d["keys"]?.arr ?? [] {
            #expect(P2Rank.compareKeys(c["a"]?.s.str ?? "", c["b"]?.s.str ?? "") == Int(c["expect"]?.n ?? 9))
        }
        for c in d["order"]?.arr ?? [] {
            var rows = (c["rows"]?.arr ?? []).map { (path: $0["path"]?.s.str ?? "", key: $0["key"]?.strOr("").str ?? "", rank: $0["rank"]?.strOr("").str ?? "") }
            rows.sort { P2Rank.order($0, $1) }
            #expect(rows.map(\.path) == (c["expect"]?.arr ?? []).map { $0.s.str }, "order \(c["name"]?.s.str ?? "?")")
        }
    }

    @Test("registry: validation, reads, in_use")
    func registry() throws {
        let d = try P2SpecDir.json("registry.json")
        func statuses(_ v: JV?) -> [P2Status] {
            (v?.arr ?? []).map(P2Status.from(json:))
        }
        func types(_ v: JV?) -> [P2Type] {
            (v?.arr ?? []).map { P2Type(id: $0["id"]?.strOr("").str ?? "", name: $0["name"]?.strOr("").str ?? "", level: Int($0["level"]?.n ?? 0), isDefault: $0["default"]?.b == true, icon: $0["icon"]?.strOr("").str ?? "", tone: $0["tone"]?.strOr("").str ?? "") }
        }
        for c in d["statuses"]?.arr ?? [] {
            #expect((P2Registry.validateStatuses(statuses(c["list"])).isEmpty) == (c["expect"]?.b ?? false), "statuses \(c["name"]?.s.str ?? "?")")
        }
        for c in d["types"]?.arr ?? [] {
            #expect((P2Registry.validateTypes(types(c["list"])).isEmpty) == (c["expect"]?.b ?? false), "types \(c["name"]?.s.str ?? "?")")
        }
        for c in d["reads"]?.arr ?? [] {
            let (reg, msg) = P2Registry.make(statuses: statuses(c["statuses"]), types: types(c["types"]))
            let r = try #require(reg, "reads \(c["name"]?.s.str ?? "?"): \(msg)")
            let want = c["expect"]
            let v = c["value"]?.s.str ?? ""
            if c["kind"]?.s.str == "status" {
                let (cat, known) = r.category(v)
                #expect(cat == want?["category"]?.s.str && known == want?["known"]?.b, "reads \(c["name"]?.s.str ?? "?")")
                if let id = want?["id"] { #expect(r.status(v)?.id == id.s.str) }
            } else {
                let (lv, known) = r.level(v)
                #expect(lv == Int(want?["level"]?.n ?? -1) && known == want?["known"]?.b, "reads \(c["name"]?.s.str ?? "?")")
                if let id = want?["id"] { #expect(r.type(v)?.id == id.s.str) }
            }
        }
        for c in d["in_use"]?.arr ?? [] {
            let got = P2Registry.inUse(values: (c["values"]?.arr ?? []).map { $0.s.str }, removed: (c["removed"]?.arr ?? []).map { $0.s.str })
            var want: [String: Int] = [:]
            for kv in c["expect"]?.obj ?? [] { want[kv.k.str] = Int(kv.v.n) }
            #expect(got == want, "in_use \(c["name"]?.s.str ?? "?")")
        }
    }

    @Test("refs: the resolution chain")
    func refs() throws {
        let d = try P2SpecDir.json("refs.json")
        var cfg = P2Config()
        cfg.model = 2
        let book = P2Book(notes: P2SpecDir.notes(d["notes"]), config: cfg, today: "2026-12-08")
        for c in d["cases"]?.arr ?? [] {
            let got = book.resolve(c["kind"]?.s.str ?? "", from: c["from"]?.strOr("").str ?? "", c["ref"]?.s.str ?? "")
            let want = c["expect"]
            #expect(got.state == want?["state"]?.s.str && got.path == (want?["path"]?.strOr("").str ?? ""), "refs \(c["name"]?.s.str ?? "?"): \(got)")
        }
    }

    @Test("query: parse and match")
    func query() throws {
        let d = try P2SpecDir.json("query.json")
        for c in d["parse"]?.arr ?? [] {
            let q = P2Query.parse(c["query"]?.s.str ?? "")
            let want = c["expect"]
            let wt = (want?["terms"]?.arr ?? []).map {
                P2QueryTerm(field: $0["field"]?.s.str ?? "", values: ($0["values"]?.arr ?? []).map { $0.s.str }, negate: $0["negate"]?.b == true)
            }
            #expect(q.terms == wt && q.text == (want?["text"]?.arr ?? []).map { $0.s.str }, "parse \(c["name"]?.s.str ?? "?")")
        }
        var cfg = P2Config()
        cfg.model = 2
        cfg.prefix = "LUMI"
        let book = P2Book(notes: P2SpecDir.notes(d["notes"]), config: cfg, today: d["today"]?.s.str ?? "", me: d["me"]?.s.str ?? "")
        for c in d["match"]?.arr ?? [] {
            let keys = book.list(query: c["query"]?.s.str ?? "").map(\.key)
            #expect(keys == (c["expect"]?.arr ?? []).map { $0.s.str }, "match \(c["name"]?.s.str ?? "?"): \(keys)")
        }
    }

    @Test("capture line")
    func capture() throws {
        let d = try P2SpecDir.json("capture.json")
        for c in d["cases"]?.arr ?? [] {
            var types: [P2Type] = []
            for t in c["types"]?.arr ?? [] {
                types.append(P2Type(id: t["id"]?.s.str ?? "", name: t["name"]?.s.str ?? "", level: Int(t["level"]?.n ?? 2), isDefault: t["default"]?.b == true))
            }
            let reg = (c["labels_registry"]?.arr ?? []).map { $0["id"]?.s.str ?? "" }
            let got = P2Capture.parse(c["line"]?.s.str ?? "", types: types, labels: reg)
            let w = c["expect"]
            let name = "capture \(c["name"]?.s.str ?? "?")"
            #expect(got.title == (w?["title"]?.strOr("").str ?? ""), "\(name) title: \(got.title)")
            #expect(got.type == (w?["type"]?.strOr("").str ?? ""), "\(name) type")
            #expect(got.assignee == (w?["assignee"]?.strOr("").str ?? ""), "\(name) assignee")
            #expect(got.priority == (w?["priority"]?.strOr("").str ?? ""), "\(name) priority")
            #expect(got.labels == (w?["labels"]?.arr ?? []).map { $0.s.str }, "\(name) labels")
            #expect(got.projects == (w?["projects"]?.arr ?? []).map { $0.s.str }, "\(name) projects")
            #expect(got.parent == (w?["parent"]?.strOr("").str ?? ""), "\(name) parent")
            #expect(got.est == w?["est"].flatMap { $0.isNum ? $0.n : nil }, "\(name) est")
            #expect(got.warnings == (w?["warnings"]?.arr ?? []).map { $0.s.str }, "\(name) warnings")
        }
    }

    @Test("tree: depth, ghosts, broken parents, rollups")
    func tree() throws {
        let d = try P2SpecDir.json("tree.json")
        var cfg = P2Config()
        cfg.model = 2
        cfg.prefix = "LUMI"
        for c in d["cases"]?.arr ?? [] {
            let book = P2Book(notes: P2SpecDir.notes(c["notes"]), config: cfg, today: d["today"]?.s.str ?? "", me: "vinizap")
            let got = book.list(query: c["query"]?.strOr("").str ?? "", tree: true)
            let want = c["expect"]?.arr ?? []
            let name = "tree \(c["name"]?.s.str ?? "?")"
            #expect(got.map(\.key) == want.map { $0["key"]?.s.str ?? "" }, "\(name) keys: \(got.map(\.key))")
            for (g, w) in zip(got, want) {
                #expect(g.depth == Int(w["depth"]?.n ?? 0), "\(name) \(g.key) depth")
                #expect(g.ghost == (w["ghost"]?.b == true), "\(name) \(g.key) ghost")
                #expect(g.brokenParent == (w["broken_parent"]?.b == true), "\(name) \(g.key) broken_parent")
                #expect(g.broken == (w["broken"]?.b == true), "\(name) \(g.key) broken")
                if let ru = w["rollup"] {
                    #expect(g.rollup?.leaves == Int(ru["leaves"]?.n ?? -1) && g.rollup?.done == Int(ru["done"]?.n ?? -1)
                        && g.rollup?.est == ru["est"]?.n && g.rollup?.doneEst == ru["done_est"]?.n
                        && g.rollup?.percent == Int(ru["percent"]?.n ?? -1), "\(name) \(g.key) rollup \(String(describing: g.rollup))")
                } else {
                    #expect(g.rollup == nil, "\(name) \(g.key) no rollup")
                }
            }
        }
    }

    // MARK: ops

    static let supportedOps: Set<String> = ["issue.create", "issue.set", "issue.move", "roadmap.read",
                                            "cycle.create", "cycle.set", "cycle.plan", "cycle.close", "cycle.summary", "cycle.report"]

    /// Apply a plan to frontmatter-only notes (the executor's job).
    static func apply(_ notes: [P2NoteIn], _ plan: P2Plan) -> [P2NoteIn] {
        var out = notes
        for st in plan.steps {
            let patch = st.patch
            if st.create {
                let m = JV.emptyObj()
                for kv in patch.sets.obj { m.set(kv.k, kv.v) }
                out.append(P2NoteIn(path: st.path, meta: m))
                continue
            }
            guard let i = out.firstIndex(where: { $0.path == st.path }) else { continue }
            let m = out[i].meta?.clone() ?? .emptyObj()
            for kv in patch.sets.obj { m.set(kv.k, kv.v) }
            for k in patch.unset { m.del(k) }
            out[i].meta = m
        }
        return out
    }

    @Test("ops: issue.create, issue.set, issue.move, roadmap.read, cycle.* (summary, report, carried, closed-cycle refusal)")
    func ops() throws {
        let d = try P2SpecDir.json("ops.json")
        let fixture = P2SpecDir.notes(d["fixture"])
        var ran = 0
        var cycleRan = 0
        for c in d["cases"]?.arr ?? [] {
            let op = c["op"]?.s.str ?? ""
            guard Self.supportedOps.contains(op) else { continue }
            let name = c["name"]?.s.str ?? "?"
            var notes = c["base"]?.s.str == "fixture" ? fixture : []
            let remove = Set((c["remove"]?.arr ?? []).map { $0.s.str })
            notes.removeAll { remove.contains($0.path) }
            for n in P2SpecDir.notes(c["notes"]) {
                notes.removeAll { $0.path == n.path }
                notes.append(n)
            }
            let (cfg, ctx) = P2SpecDir.ctx(c["ctx"])
            let inline = c["ctx"]?["frontmatter"]?.s.str == "inline"
            let book = P2Book(notes: notes, config: cfg, today: ctx.today, me: ctx.me)
            let expect = c["expect"]
            ran += 1
            if op.hasPrefix("cycle.") { cycleRan += 1 }
            do {
                let plan = try book.plan(op, args: c["args"] ?? .emptyObj(), ctx: ctx)
                if let e = expect?["error"] {
                    Issue.record("\(name): want error \(e["code"]?.s.str ?? "?"), got a plan")
                    continue
                }
                let want = expect?["steps"]?.arr ?? []
                if inline {
                    #expect(plan.result.jsonEqual(expect?["result"] ?? .null), "\(name) result")
                    continue
                }
                #expect(plan.steps.count == want.count, "\(name): \(plan.steps.count) steps, want \(want.count)")
                for (s, w) in zip(plan.steps, want) {
                    #expect(s.path == w["note"]?.s.str, "\(name) note")
                    #expect(s.create == (w["create"]?.b == true), "\(name) create")
                    let ws = w["meta"]?["set"] ?? .emptyObj()
                    #expect(s.patch.sets.jsonEqual(ws), "\(name) set:\n got \(s.patch.sets)\n want \(ws)")
                    #expect(s.patch.unset.map(\.str).sorted() == (w["meta"]?["unset"]?.arr ?? []).map { $0.s.str }.sorted(), "\(name) unset")
                    if s.create, let ins = w["edits"]?.arr.first?["insert"] { #expect(s.body == ins.s.str, "\(name) body") }
                }
                #expect(plan.result.jsonEqual(expect?["result"] ?? .null), "\(name) result:\n got \(plan.result)\n want \(expect?["result"] ?? .null)")
                if expect?["rerun"]?.b == true {
                    let after = Self.apply(notes, plan)
                    let b2 = P2Book(notes: after, config: cfg, today: ctx.today, me: ctx.me)
                    let again = try b2.plan(op, args: c["args"] ?? .emptyObj(), ctx: ctx)
                    #expect(again.steps.isEmpty, "\(name): a re-run is not a no-op")
                }
            } catch let e as OpError {
                #expect(expect?["error"]?["code"]?.s.str == e.code, "\(name): error \(e.code) \(e.message), want \(expect?["error"]?["code"]?.s.str ?? "none")")
            }
        }
        #expect(ran >= 100)
        // 1.13.0: summary 14, report 6, close 7, plan 5, create 4, set 3
        #expect(cycleRan >= 39, "\(cycleRan) cycle cases")
    }
}
