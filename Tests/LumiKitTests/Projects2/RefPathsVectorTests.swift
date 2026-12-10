import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/projects2/refpaths.json` (owner decision 2026-12-08,
/// SPEC-PROJECTS-V2 §3.4): frontmatter references as book-relative paths.
/// parse → P2Book.resolve; write → P2Book.plan (issue.set); rename and
/// migrate → Ops.runMulti (note.move, links.convert part frontmatter).
@Suite("Projects v2: reference paths vectors", .enabled(if: P2SpecDir.url != nil))
struct RefPathsVectorTests {
    static func multiNotes(_ v: JV?) -> [GS: NoteIn] {
        var out: [GS: NoteIn] = [:]
        for kv in v?.obj ?? [] {
            out[kv.k] = NoteIn(text: kv.v["text"]?.strOr("") ?? "", meta: kv.v["meta"].flatMap { $0.isObj ? $0 : nil })
        }
        return out
    }

    /// The case's notes: notes_replace, else fixture (base) overlaid with notes.
    static func caseNotes(_ d: JV, _ c: JV) -> [GS: NoteIn] {
        if let r = c["notes_replace"], r.isObj { return multiNotes(r) }
        var notes = c["base"]?.strOr("") == "fixture" ? multiNotes(d["fixture"]) : [:]
        for (k, v) in multiNotes(c["notes"]) { notes[k] = v }
        return notes
    }

    @Test("parse: every written form resolves")
    func parse() throws {
        let d = try P2SpecDir.json("refpaths.json")
        #expect(d["status"]?.s.str == "active")
        var cfg = P2Config()
        cfg.model = 2
        let book = P2Book(notes: P2SpecDir.notes(d["fixture"]), config: cfg, today: "2026-12-08")
        let cases = d["parse"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            var refs = (c["refs"]?.arr ?? []).map { $0.s.str }
            if let r = c["ref"], r.isStr { refs.append(r.s.str) }
            for r in refs {
                let got = book.resolve(c["kind"]?.s.str ?? "", from: c["from"]?.s.str ?? "", r)
                let want = c["expect"]
                #expect(got.state == want?["state"]?.s.str && got.path == (want?["path"]?.strOr("").str ?? ""),
                        "parse \(c["name"]?.s.str ?? "?") (\(r)): \(got)")
            }
        }
    }

    @Test("write: issue.set writes paths")
    func write() throws {
        let d = try P2SpecDir.json("refpaths.json")
        let fixture = P2SpecDir.notes(d["fixture"])
        for c in d["write"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? "?"
            var notes = c["base"]?.s.str == "fixture" ? fixture : []
            for n in P2SpecDir.notes(c["notes"]) {
                notes.removeAll { $0.path == n.path }
                notes.append(n)
            }
            let (cfg, ctx) = P2SpecDir.ctx(c["ctx"])
            let inline = c["ctx"]?["frontmatter"]?.s.str == "inline"
            let book = P2Book(notes: notes, config: cfg, today: ctx.today, me: ctx.me)
            let expect = c["expect"]
            do {
                let plan = try book.plan(c["op"]?.s.str ?? "", args: c["args"] ?? .emptyObj(), ctx: ctx)
                #expect(plan.result.jsonEqual(expect?["result"] ?? .null), "\(name) result: \(plan.result)")
                if inline {
                    // the inline lowering: P2Local applies the patch as minimal edits
                    if let out = expect?["output"]?.s, let st = plan.steps.first, let src = c["notes"]?[GS(st.path)]?["text"]?.s {
                        let patch = MetaPatch(set: st.patch.sets, unset: st.patch.unset)
                        #expect(OpsEdits.apply(src, Ops.planMetaInline(src, patch)) == out, "\(name) output")
                    }
                    continue
                }
                let want = expect?["steps"]?.arr ?? []
                #expect(plan.steps.count == want.count, "\(name): \(plan.steps.count) steps, want \(want.count)")
                for (s, w) in zip(plan.steps, want) {
                    #expect(s.path == w["note"]?.s.str, "\(name) note")
                    let ws = w["meta"]?["set"] ?? .emptyObj()
                    #expect(s.patch.sets.jsonEqual(ws), "\(name) set:\n got \(s.patch.sets)\n want \(ws)")
                }
            } catch {
                Issue.record("\(name): \(error)")
            }
        }
    }

    @Test("rename and migrate: note.move and links.convert part frontmatter")
    func multi() throws {
        let d = try P2SpecDir.json("refpaths.json")
        let cases = (d["rename"]?.arr ?? []) + (d["migrate"]?.arr ?? [])
        #expect(cases.count >= 9)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let notes = Self.caseNotes(d, c)
            let args = (c["args"] ?? .emptyObj()).clone()
            if c["dry_run"]?.b == true { args.set("dry_run", .bool(true)) }
            let expect = c["expect"] ?? .emptyObj()
            do {
                let out = try Ops.runMulti(c["op"]?.s.str ?? "", MultiIn(notes: notes), args, OpCtx.from(c["ctx"]))
                if let e = expect["error"] {
                    Issue.record("\(name): want error \(e["code"]?.s.str ?? "?"), got a plan")
                    continue
                }
                let got = JV.arr(out.steps.map(\.jv)), want = expect["steps"] ?? .arr([])
                #expect(got.jsonEqual(want), "\(name) steps:\n got \(got)\n want \(want)")
                let res = out.result ?? .null, wres = expect["result"] ?? .null
                #expect(res.jsonEqual(wres), "\(name) result:\n got \(res)\n want \(wres)")
                var outputs: [GS: GS] = [:]
                if let o = expect["output"], o.isStr, let st = out.steps.first { outputs[st.moveTo.isEmpty ? st.note : st.moveTo] = o.s }
                for kv in expect["outputs"]?.obj ?? [] { outputs[kv.k] = kv.v.s }
                for (p, w) in outputs {
                    guard let st = out.steps.first(where: { $0.note == p || $0.moveTo == p }), let src = notes[st.note] else {
                        Issue.record("\(name): no step for \(p)")
                        continue
                    }
                    #expect(try OpsEdits.applyWire(src.text, st.edits) == w, "\(name) output of \(p)")
                }
                if expect["rerun"]?.b == true && !out.steps.isEmpty && args["part"]?.strOr("") == "frontmatter" {
                    // a re-run over the converted book is a no-op
                    var after = notes
                    for st in out.steps {
                        guard var n = after[st.note] else { continue }
                        n.text = try OpsEdits.applyWire(n.text, st.edits)
                        if let m = st.meta {
                            let cur = n.meta?.clone() ?? .emptyObj()
                            for kv in m.sets.obj { cur.set(kv.k, kv.v) }
                            for k in m.unset { cur.del(k) }
                            n.meta = cur
                        }
                        after[st.note] = n
                    }
                    let again = try Ops.runMulti(c["op"]?.s.str ?? "", MultiIn(notes: after), args, OpCtx.from(c["ctx"]))
                    #expect(again.steps.isEmpty, "\(name): a re-run is not a no-op")
                }
            } catch let e as OpError {
                #expect(expect["error"]?["code"]?.s.str == e.code, "\(name): error \(e.code) \(e.message)")
            }
        }
    }

    @Test("QVRefPaths.convert: local book preview and apply")
    func convert() throws {
        let notes = [
            "Issues/LUMI-1 A.md": "---\nlumi: issue\nkey: LUMI-1\ntitle: A\ntype: task\nstatus: todo\nprojects:\n  - \"[[Web]]\"\n  - \"[[Nada]]\"\nrank: M\n---\n# A [[Web]]\n",
            "Projetos/Web.md": "---\nlumi: project\ntitle: Web\n---\n# Web\n",
        ]
        let ctx = OpCtx(today: "2026-12-08")
        var cfg = P2Config()
        cfg.model = 2
        ctx.p2 = cfg
        let dry = try QVRefPaths.convert(notes: notes, dryRun: true, ctx: ctx)
        #expect(dry.texts.isEmpty)
        #expect(dry.preview.changes.count == 1 && dry.preview.changes.first?.to == "Projetos/Web.md")
        #expect(dry.preview.skipped.count == 1 && dry.preview.skipped.first?.reason == "missing")
        let wet = try QVRefPaths.convert(notes: notes, dryRun: false, ctx: ctx)
        #expect(wet.texts["Issues/LUMI-1 A.md"]?.contains("  - \"Projetos/Web.md\"\n  - \"[[Nada]]\"\n") == true)
        #expect(wet.texts["Issues/LUMI-1 A.md"]?.hasSuffix("# A [[Web]]\n") == true)
    }
}
