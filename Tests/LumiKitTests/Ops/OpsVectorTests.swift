import Foundation
import Testing
@testable import LumiKit

/// `lumi-spec` `ops/` (registry + conformance vectors, SPEC-OPS §8).
/// Read from this repo's `spec/` submodule, else the umbrella's `spec/`
/// (this repo checked out inside it), else `$LUMI_SPEC_DIR`; skipped
/// when absent.
enum OpsSpecDir {
    static let url: URL? = {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var bases = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let env = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { bases.insert(URL(fileURLWithPath: env), at: 0) }
        for base in bases {
            let d = base.appendingPathComponent("ops")
            if FileManager.default.fileExists(atPath: d.appendingPathComponent("vectors/board.json").path) { return d }
        }
        return nil
    }()
}

/// The SPEC-OPS §8.3 runner: every vector of every family, with the
/// floors of the Go runner. `LUMI_OPS_FILTER=card.,lane.` restricts the
/// run to ops with those prefixes (development only; floors skipped).
@Suite("Ops: lumi-ops/1 conformance vectors", .enabled(if: OpsSpecDir.url != nil))
struct OpsVectorTests {
    struct Vector {
        let family: String
        let v: JV
        var name: String { family + "/" + (v["name"]?.s.str ?? "?") }
    }

    static func load() throws -> [Vector] {
        let dir = try #require(OpsSpecDir.url).appendingPathComponent("vectors")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") && !$0.hasSuffix(".schema.json") }.sorted()
        var out: [Vector] = []
        for f in files {
            let doc = try JV.parse(data: Data(contentsOf: dir.appendingPathComponent(f)))
            let family = doc["family"]?.s.str ?? f
            for v in doc["vectors"]?.arr ?? [] { out.append(Vector(family: family, v: v)) }
        }
        return out
    }

    static var filter: [String]? {
        guard let f = ProcessInfo.processInfo.environment["LUMI_OPS_FILTER"], !f.isEmpty else { return nil }
        return f.split(separator: ",").map(String.init)
    }

    static func wanted(_ op: String) -> Bool {
        guard let f = filter else { return true }
        return f.contains { op.hasPrefix($0) }
    }

    static func wires(_ v: JV?) -> [WireEdit] {
        (v?.arr ?? []).map { WireEdit(from: Int($0["from"]?.n ?? 0), to: Int($0["to"]?.n ?? 0), insert: $0["insert"]?.s.str ?? "") }
    }

    static func jv(_ es: [WireEdit]) -> JV { .arr(es.map(\.jv)) }

    static func eq(_ what: String, _ got: JV?, _ want: JV?, _ fails: inout [String]) {
        let g = got ?? .null
        let w = want ?? .null
        if !g.jsonEqual(w) { fails.append("\(what):\n  got  \(g)\n  want \(w)") }
    }

    @Test("every vector")
    func vectors() throws {
        let all = try Self.load()
        var total = 0, conc = 0, nonBMP = 0, passed = 0, ran = 0
        var covered = Set<String>()
        var failures: [String] = []
        for vec in all {
            total += 1
            let v = vec.v
            if (v["tags"]?.arr ?? []).contains(where: { $0.s == "non-bmp" }) { nonBMP += 1 }
            var fails: [String] = []
            let isConc = v["kind"]?.s == "concurrent"
            if isConc {
                conc += 1
                let a = v["a"]?["op"]?.s.str ?? "", b = v["b"]?["op"]?.s.str ?? ""
                covered.insert(a)
                covered.insert(b)
                guard Self.wanted(a) || Self.wanted(b) else { continue }
                Self.runConcurrent(v, &fails)
            } else {
                let op = v["op"]?.s.str ?? ""
                covered.insert(op)
                guard Self.wanted(op) else { continue }
                if Ops.isMulti(op) { Self.runMulti(v, &fails) } else { Self.runSingle(v, &fails) }
            }
            ran += 1
            if fails.isEmpty {
                passed += 1
            } else {
                failures.append("\(vec.name): " + fails.joined(separator: "\n"))
            }
        }
        print("ops vectors: \(passed)/\(ran) passed (\(total) total, \(conc) concurrency, \(nonBMP) non-BMP)")
        for f in failures { Issue.record(Comment(rawValue: f)) }
        if Self.filter == nil {
            #expect(total >= 120 && conc >= 10 && nonBMP >= 5, "vector floor not met")
            let (single, multi) = Ops.plannerNames()
            for n in single + multi { #expect(covered.contains(n), "op \(n) has no vector") }
        }
    }

    static func checkError(_ v: JV, _ err: Error?, _ fails: inout [String]) {
        guard let want = v["expect"]?["error"] else { return }
        let code = want["code"]?.s.str ?? ""
        guard let oe = err as? OpError else {
            fails.append("want error \(code), got \(String(describing: err))")
            return
        }
        if oe.code != code { fails.append("want error \(code), got \(oe.code): \(oe.message)") }
        if want["has_fresh"]?.b == true && oe.fresh == nil { fails.append("error lacks details.fresh") }
    }

    static func runSingle(_ v: JV, _ fails: inout [String]) {
        let input = v["input"]?.s ?? GS()
        let ctx = OpCtx.from(v["ctx"])
        let expect = v["expect"] ?? .emptyObj()
        let out: OpOutput
        do {
            out = try Ops.run(v["op"]?.s.str ?? "", input, v["args"], ctx)
        } catch {
            if expect["error"] != nil { checkError(v, error, &fails) } else { fails.append("unexpected error \(error)") }
            return
        }
        if expect["error"] != nil {
            fails.append("want error \(expect["error"]?["code"]?.s.str ?? ""), got success")
            return
        }
        eq("edits", jv(out.edits), expect["edits"], &fails)
        eq("inverse", jv(out.inverse), expect["inverse"], &fails)
        if let r = expect["result"] { eq("result", out.result, r, &fails) }
        if let m = expect["meta"] {
            eq("meta", out.meta?.jv, m, &fails)
            eq("meta_inverse", out.metaInverse?.jv, expect["meta_inverse"], &fails)
        } else if out.meta != nil {
            fails.append("unexpected meta \(out.meta!.jv)")
        }
        let want = expect["output"]?.s ?? GS()
        guard let got = try? OpsEdits.applyWire(input, out.edits), got == want else {
            fails.append("output differs: \((try? OpsEdits.applyWire(input, out.edits))?.str.debugDescription ?? "apply failed") want \(want.str.debugDescription)")
            return
        }
        if (try? OpsEdits.applyWire(got, out.inverse)) != input { fails.append("inverse does not restore the input") }
    }

    static func runMulti(_ v: JV, _ fails: inout [String]) {
        var notes: [GS: NoteIn] = [:]
        for kv in v["notes"]?.obj ?? [] {
            notes[kv.k] = NoteIn(text: kv.v["text"]?.s ?? GS(), kind: kv.v["kind"]?.s ?? GS(),
                                 meta: kv.v["meta"].flatMap { $0.isObj ? $0 : nil })
        }
        let paths = (v["paths"]?.arr ?? []).map(\.s)
        let expect = v["expect"] ?? .emptyObj()
        let out: MultiOutput
        do {
            out = try Ops.runMulti(v["op"]?.s.str ?? "", MultiIn(notes: notes, paths: paths), v["args"], OpCtx.from(v["ctx"]))
        } catch {
            if expect["error"] != nil { checkError(v, error, &fails) } else { fails.append("unexpected error \(error)") }
            return
        }
        if expect["error"] != nil {
            fails.append("want error, got success")
            return
        }
        eq("steps", .arr(out.steps.map(\.jv)), expect["steps"], &fails)
        eq("result", out.result, expect["result"], &fails)
        var texts: [GS: GS] = notes.mapValues(\.text)
        for (i, s) in out.steps.enumerated() {
            let cur = s.create ? GS() : (texts[s.note] ?? GS())
            guard let next = try? OpsEdits.applyWire(cur, s.edits) else {
                fails.append("step \(i): edits do not apply")
                continue
            }
            if (try? OpsEdits.applyWire(next, s.inverse)) != cur { fails.append("step \(i) (\(s.note)): inverse does not restore") }
            var key = s.note
            if !s.moveTo.isEmpty {
                // note.move: the file is renamed; its text continues at the new path.
                texts[s.note] = nil
                key = s.moveTo
            }
            texts[key] = next
            if expect["outputs"]?[key]?.s != next {
                fails.append("step \(i) (\(key)): output \(next.str.debugDescription), want \(expect["outputs"]?[key]?.s.str.debugDescription ?? "nil")")
            }
        }
        var lastInsert = -1, firstDelete = out.steps.count
        for (i, s) in out.steps.enumerated() {
            let ins = s.edits.contains { !$0.insert.isEmpty }
            let del = s.edits.contains { $0.to > $0.from && $0.insert.isEmpty }
            if ins { lastInsert = i }
            if del && !ins && i < firstDelete { firstDelete = i }
        }
        if firstDelete < lastInsert { fails.append("a delete-only step (\(firstDelete)) runs before an insert step (\(lastInsert))") }
    }

    /// One side of a concurrency pair (Go ops.RunOnNote): a single-note
    /// op runs on the input; a multi-note op runs over `notes` and yields
    /// the edits of its step on `note`.
    static func runOnNote(_ op: String, _ input: GS, _ args: JV?, _ ctx: OpCtx, _ v: JV) throws -> OpOutput {
        guard Ops.isMulti(op) else { return try Ops.run(op, input, args, ctx) }
        let note = v["note"]?.s ?? GS()
        var notes: [GS: NoteIn] = [:]
        for kv in v["notes"]?.obj ?? [] {
            notes[kv.k] = NoteIn(text: kv.v["text"]?.s ?? GS(), kind: kv.v["kind"]?.s ?? GS(),
                                 meta: kv.v["meta"].flatMap { $0.isObj ? $0 : nil })
        }
        guard notes[note]?.text == input else { throw CancellationError() }
        let out = try Ops.runMulti(op, MultiIn(notes: notes, paths: []), args, ctx)
        var o = OpOutput(edits: [], inverse: [], result: out.result, meta: nil, metaInverse: nil)
        for st in out.steps where st.note == note && !st.create {
            o.edits = st.edits
            o.inverse = st.inverse
        }
        return o
    }

    static func runConcurrent(_ v: JV, _ fails: inout [String]) {
        let input = v["input"]?.s ?? GS()
        let ctx = OpCtx.from(v["ctx"])
        let expect = v["expect"] ?? .emptyObj()
        let oa: OpOutput, ob: OpOutput
        do {
            oa = try runOnNote(v["a"]?["op"]?.s.str ?? "", input, v["a"]?["args"], ctx, v)
            ob = try runOnNote(v["b"]?["op"]?.s.str ?? "", input, v["b"]?["args"], ctx, v)
        } catch {
            fails.append("plan failed: \(error)")
            return
        }
        eq("a_edits", jv(oa.edits), expect["a_edits"], &fails)
        eq("b_edits", jv(ob.edits), expect["b_edits"], &fails)
        let want = expect["merged"]?.s ?? GS()
        // The reference merge (merge.go) …
        if let m = try? OpsEdits.mergeConcurrent(input, oa.edits, ob.edits), m != want {
            fails.append("mergeConcurrent \(m.str.debugDescription), want \(want.str.debugDescription)")
        }
        // … and real Yjs docs, A integrating left of B (clientID 1 < 2).
        #if !OPS_MINI
        if LumiCRDT.isSupported, let merged = OpsYjsMerge.merge(input.str, oa.edits, ob.edits), GS(merged) != want {
            fails.append("Yjs merge \(merged.debugDescription), want \(want.str.debugDescription)")
        }
        #endif
        let merged = want
        let check = expect["check"] ?? .emptyObj()
        if let board = check["board"] {
            guard let out = try? Ops.run("board.read", merged, nil, OpCtx(kind: "board")) else {
                fails.append("merged board does not read")
                return
            }
            let lanes = (out.result?["lanes"]?.arr ?? []).map { l -> JV in
                .obj(["title": l["title"] ?? .null, "cards": .arr((l["cards"]?.arr ?? []).map { $0["text"] ?? .null })])
            }
            eq("check.board", .arr(lanes), board, &fails)
        } else if let canvas = check["canvas"] {
            guard let out = try? Ops.run("canvas.read", merged, nil, OpCtx(kind: "canvas")) else {
                fails.append("merged canvas does not parse")
                return
            }
            func ids(_ k: GS) -> JV { .strs((out.result?[k]?.arr ?? []).map { $0["id"]?.s ?? GS() }.sorted()) }
            eq("check.canvas", .obj(["nodes": ids("nodes"), "edges": ids("edges")]), canvas, &fails)
        } else if let tasks = check["tasks"] {
            guard let out = try? Ops.run("note.outline", merged, nil, OpCtx()) else {
                fails.append("merged note does not outline")
                return
            }
            let ts = (out.result?["tasks"]?.arr ?? []).map { t -> JV in
                .obj(["text": t["text"] ?? .null, "checked": t["checked"] ?? .null])
            }
            eq("check.tasks", .arr(ts), tasks, &fails)
        } else {
            fails.append("vector has no structural check")
        }
    }
}

#if !OPS_MINI
/// Merge two edit sets through real Yjs replicas (SPEC-OPS §8.3): both
/// start from one shared base; A's edits go to the replica with the
/// lower clientID, so it integrates to the left like Yjs clientID 1.
enum OpsYjsMerge {
    static func clientID(_ crdt: LumiCRDT, excluding base: Set<UInt64>) -> UInt64? {
        guard let sv = try? StateVector(decoding: crdt.stateVector()) else { return nil }
        return sv.clocks.keys.first { !base.contains($0) }
    }

    static func merge(_ input: String, _ a: [WireEdit], _ b: [WireEdit]) -> String? {
        #if canImport(YSwift)
        let base = LumiCRDT()
        let seed = input.isEmpty ? Data() : (base.initialiseFromFile(input) ?? Data())
        let baseClients = Set((try? StateVector(decoding: base.stateVector()))?.clocks.keys.map { $0 } ?? [])
        let x = LumiCRDT(), y = LumiCRDT()
        if !seed.isEmpty {
            _ = try? x.applyRemote(update: seed)
            _ = try? y.applyRemote(update: seed)
        }
        func desc(_ es: [WireEdit]) -> [TextEdit] {
            RangedEdits.sortedDescending(es.map(\.textEdit))
        }
        // Each replica gets a clientID on its first local transaction;
        // probe with the real edits and swap roles when needed.
        let ux = x.applyLocal(desc(a)).update
        let uy = y.applyLocal(desc(b)).update
        var aDoc = x, bDoc = y, ua = ux, ub = uy
        if let ix = clientID(x, excluding: baseClients), let iy = clientID(y, excluding: baseClients), ix > iy {
            // Fresh replicas until the one applying A has the lower id.
            for _ in 0..<64 {
                let p = LumiCRDT(), q = LumiCRDT()
                if !seed.isEmpty {
                    _ = try? p.applyRemote(update: seed)
                    _ = try? q.applyRemote(update: seed)
                }
                let up = p.applyLocal(desc(a)).update
                let uq = q.applyLocal(desc(b)).update
                if let ip = clientID(p, excluding: baseClients), let iq = clientID(q, excluding: baseClients), ip < iq {
                    aDoc = p; bDoc = q; ua = up; ub = uq
                    break
                }
            }
        }
        _ = try? aDoc.applyRemote(update: ub)
        _ = try? bDoc.applyRemote(update: ua)
        guard aDoc.text == bDoc.text else { return "<replicas diverged>" }
        return aDoc.text
        #else
        return nil
        #endif
    }
}
#endif
