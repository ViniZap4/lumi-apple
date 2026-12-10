import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/quadro` (SPEC-QUADRO-VIVO §16): flow, trail,
/// progress and follow against the Swift ports (port of
/// go/ops/quadro_vectors_test.go). Comments are QVCommentsVectorTests'.
/// Skipped without the spec checkout.
@Suite("Quadro vivo: shared vectors", .enabled(if: P2SpecDir.url != nil))
struct QuadroVectorTests {
    static func load(_ name: String) throws -> JV {
        let u = try #require(P2SpecDir.url).appendingPathComponent("vectors/quadro/" + name)
        return try JV.parse(data: Data(contentsOf: u))
    }

    static func reg(_ d: JV, _ v: JV?) -> [P2Status] {
        guard let v else { return [] }
        let list = v.isStr ? d["registries"]?[v.s] : v
        return (list?.arr ?? []).map(P2Status.from(json:))
    }

    static func strs(_ a: [String]) -> JV { .arr(a.map { .str($0) }) }

    /// FlowOutcome as Go marshals it (omitempty).
    static func jv(_ o: QVFlowOutcome) -> JV {
        let r = JV.obj(["action": .str(o.action)])
        if !o.to.isEmpty { r.set("to", .str(o.to)) }
        if let x = o.inFlow { r.set("in_flow", .bool(x)) }
        if let x = o.isReturn { r.set("return", .bool(x)) }
        if let x = o.warn { r.set("warn", .bool(x)) }
        if o.fallback { r.set("fallback", .bool(true)) }
        if !o.targets.isEmpty { r.set("targets", strs(o.targets)) }
        if !o.reason.isEmpty { r.set("reason", .str(o.reason)) }
        return r
    }

    static func check(_ what: String, _ got: JV, _ want: JV?) {
        #expect(got.jsonEqual(want ?? .null), "\(what):\n got  \(got)\n want \(want ?? .null)")
    }

    @Test("flow: validate, columns, transitions, arrows, resolve, vertical, check, picker, note boards")
    func flow() throws {
        let d = try Self.load("flow.json")
        for c in d["validate"]?.arr ?? [] {
            let got = QVFlow.validate(Self.reg(d, c["registry"]))
            let want = c["error"]?.isStr == true ? c["error"]!.s.str : ""
            #expect(got == want, "validate \(c["name"]?.s.str ?? "?"): \(got) want \(want)")
        }
        for c in d["columns"]?.arr ?? [] {
            Self.check("columns", .arr(QVFlow.columns(Self.reg(d, c["registry"])).map(Self.strs)), c["columns"])
        }
        for c in d["transitions"]?.arr ?? [] {
            let (ts, explicit) = QVFlow.transitions(Self.reg(d, c["registry"]))
            #expect(explicit == (c["explicit"]?.b ?? false))
            let o = JV.emptyObj()
            for (k, t) in ts { o.set(GS(k), .obj(["forward": Self.strs(t.forward), "branch": Self.strs(t.branch), "return": Self.strs(t.ret)])) }
            Self.check("transitions", o, c["transitions"])
        }
        for c in d["arrows"]?.arr ?? [] {
            let got = JV.arr(QVFlow.arrows(Self.reg(d, c["registry"])).map { .obj(["from": .str($0.from), "to": .str($0.to), "kind": .str($0.kind)]) })
            Self.check("arrows", got, c["arrows"])
        }
        for k in ["resolve", "vertical"] {
            for c in d[GS(k)]?.arr ?? [] {
                let o = QVFlow.resolve(Self.reg(d, c["registry"]), policy: c["policy"]?.strOr("").str ?? "", status: c["status"]?.s.str ?? "",
                                       key: c["key"]?.s.str ?? "", trail: c["trail"].flatMap { $0.isNull ? nil : $0 })
                Self.check("\(k) \(c["name"]?.s.str ?? "?")", Self.jv(o), c["expect"])
            }
        }
        for c in d["check"]?.arr ?? [] {
            let o = QVFlow.check(Self.reg(d, c["registry"]), policy: c["policy"]?.strOr("").str ?? "", from: c["from"]?.s.str ?? "", to: c["to"]?.s.str ?? "")
            Self.check("check \(c["name"]?.s.str ?? "?")", Self.jv(o), c["expect"])
        }
        for c in d["picker"]?.arr ?? [] {
            let rows = QVFlow.picker(Self.reg(d, c["registry"]), status: c["status"]?.s.str ?? "")
            Self.check("picker \(c["name"]?.s.str ?? "?")", .arr(rows.map { .obj(["id": .str($0.id), "off": .bool($0.off)]) }), c["expect"])
        }
        for c in d["note_board"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? "?"
            let lanes = (c["lanes_in_file"]?.arr ?? []).map(\.s.str)
            let (f0, warn) = QVBoardFlow.read("---\n" + (c["frontmatter"]?.s.str ?? "") + "---\n", lanes: lanes)
            let f = try #require(f0, "note_board \(name): \(warn)")
            Self.check("note_board \(name)", .arr(f.columns(lanes: lanes).map(Self.strs)), c["columns"])
            let w = f.yaml(eol: "\n")
            #expect(!w.contains("[[") && !w.contains("]]"), "note_board \(name): canonical form has [[ or ]]: \(w)")
            let (g, warn2) = QVBoardFlow.read("---\nkanban-plugin: board\n" + w + "---\n", lanes: lanes)
            #expect(g == f, "note_board roundtrip \(name) (\(warn2)): \(w)")
        }
    }

    @Test("trail: record and display")
    func trail() throws {
        let d = try Self.load("trail.json")
        for c in d["record"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? "?"
            let nowS = c["now"]?.s.str ?? ""
            let now = try #require(QVTime.parseInstant(nowS, tz: "UTC"), "record \(name): now")
            // Go formats in now's own zone: the offset written in the vector
            let off = nowS.hasSuffix("Z") ? 0 : {
                let z = nowS.suffix(6)
                let sign = z.hasPrefix("-") ? -1 : 1
                return sign * ((Int(z.dropFirst().prefix(2)) ?? 0) * 3600 + (Int(z.suffix(2)) ?? 0) * 60)
            }()
            let got = QVTrail.record(Self.reg(d, c["registry"]), trail: c["trail"].flatMap { $0.isNull ? nil : $0 },
                                     status: c["status"]?.strOr("").str ?? "", to: c["to"]?.strOr("").str ?? "", now: now,
                                     tz: TimeZone(secondsFromGMT: off)!)
            Self.check("record \(name)", got, c["expect"])
        }
        for c in d["display"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? "?"
            let v = try #require(QVTrail.display(Self.reg(d, c["registry"]), trail: c["trail"]), "display \(name): unparsable")
            let got = JV.obj(["shown": Self.strs(v.shown), "before": .int(v.before), "return_hops": .arr(v.returnHops.map { .bool($0) }),
                              "visits": v.visits.isEmpty ? .null : .arr(v.visits.map { .obj(["id": .str($0.id), "n": .int($0.n)]) }),
                              "returns": .int(v.returns)])
            Self.check("display \(name)", got, c["expect"])
        }
    }

    @Test("progress: counts, next, overdue, label")
    func progress() throws {
        let d = try Self.load("progress.json")
        for c in d["cases"]?.arr ?? [] {
            let p = QVTasks.progress(c["text"]?.s.str ?? "", today: c["today"]?.strOr("").str ?? "")
            let n = p.counts
            let got = JV.obj(["done": .int(n.done), "doing": .int(n.doing), "todo": .int(n.todo), "canceled": .int(n.canceled),
                              "total": .int(n.total), "late": .int(p.late), "late_lines": .arr(p.lateLines.map { .int($0) }),
                              "due_open": Self.strs(p.dueOpen),
                              "next": p.next.map { .obj(["line": .int($0.line), "from": .str($0.from), "to": .str($0.to)]) } ?? .null,
                              "label_pt": p.labelPT.isEmpty ? .null : .str(p.labelPT)])
            Self.check("progress \(c["name"]?.s.str ?? "?")", got, c["expect"])
        }
    }

    @Test("follow: triggers, forward only, block, implicit flow")
    func follow() throws {
        let d = try Self.load("follow.json")
        func counts(_ v: JV?) -> QVTaskCounts {
            QVTaskCounts(done: Int(v?["done"]?.n ?? 0), doing: Int(v?["doing"]?.n ?? 0), todo: Int(v?["todo"]?.n ?? 0),
                         canceled: Int(v?["canceled"]?.n ?? 0), total: Int(v?["total"]?.n ?? 0))
        }
        for c in d["cases"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? "?"
            let rule = c["rule"].flatMap { $0.isNull ? nil : QVFollowRule.from($0) }
            let f = QVTasks.follow(Self.reg(d, c["registry"]), rule: rule, policy: c["policy"]?.strOr("").str ?? "",
                                   status: c["status"]?.s.str ?? "", before: counts(c["before"]), after: counts(c["after"]))
            if let e = c["expect"], !e.isNull {
                #expect(f.to == e["to"]?.s.str && f.trigger == e["trigger"]?.s.str, "follow \(name): \(f)")
            } else {
                #expect(f.to.isEmpty, "follow \(name): moved to \(f.to)")
                if let r = c["reason"], r.isStr, !r.s.isEmpty { #expect(f.reason == r.s.str, "follow \(name): reason \(f.reason)") }
            }
        }
    }

    @Test("lumi-flow writer: canonical, quoted titles, read back")
    func boardFlowWriter() throws {
        let f = QVBoardFlow(steps: [["Backlog"], ["Revisão: final", "#2"]], to: ["Revisão: final": ["Backlog"]], policy: "block",
                            follow: ["started": "#2", "all_done": nil], tones: ["#2": "danger"])
        let y = f.yaml(eol: "\n")
        #expect(y == "lumi-flow:\n  steps: [ [Backlog], [\"Revisão: final\", \"#2\"] ]\n  to: {\"Revisão: final\": [Backlog]}\n  policy: block\n"
            + "  follow: {started: \"#2\", all_done: null}\n  tones: {\"#2\": danger}\n", "\(y)")
        let (g, w) = QVBoardFlow.read("---\n" + y + "---\n", lanes: ["Backlog", "Revisão: final", "#2"])
        #expect(g == f, "\(w)")
        #expect(f.rule == QVFollowRule(started: "#2"))
    }
}
