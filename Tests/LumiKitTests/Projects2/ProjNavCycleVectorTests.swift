import Foundation
import Testing
@testable import LumiKit

/// Wave N3 of SPEC-NAVEGACAO-PROJETOS (§6): ruler.json (labels, window,
/// positions, ticks, group, buckets, step), jump.json (cmdline, numbers,
/// number with its notices, name) and picker.json (match, rows, cursor)
/// against `ProjNavCycles`. Skipped without the spec checkout.
@Suite("Project navigation — N3 cycle vectors (spec/vectors/projnav)", .enabled(if: P2SpecDir.url != nil))
struct ProjNavCycleVectorTests {
    static func file(_ name: String) throws -> JV {
        let u = try #require(P2SpecDir.url).appendingPathComponent("vectors/projnav/" + name)
        return try JV.parse(data: Data(contentsOf: u))
    }

    static func cycles(_ v: JV?) -> [PNCycle] { (v?.arr ?? []).map(PNCycle.from) }
    static func str(_ v: JV?) -> String? { v?.isStr == true ? v!.s.str : nil }
    static func num(_ v: JV?) -> Double { v?.isNum == true ? v!.n : 0 }

    @Test("ruler: labels, window, positions, ticks and defaults, groups, buckets, steps")
    func ruler() throws {
        let f = try Self.file("ruler.json")
        for c in f["labels"]?.arr ?? [] where c["px"]?.isNum == true {
            #expect(ProjNavCycles.labels(width: Self.num(c["px"])) == Int(Self.num(c["expect"])), "labels \(Self.num(c["px"]))")
        }
        var n = 0
        for c in f["window"]?.arr ?? [] {
            let w = ProjNavCycles.window(n: Int(Self.num(c["n"])), viewed: Int(Self.num(c["viewed"])), labels: Int(Self.num(c["labels"])))
            let name = Self.str(c["name"]) ?? "?"
            if let e = c["expect"], e.isObj {
                #expect(w?.first == Int(Self.num(e["first"])) && w?.last == Int(Self.num(e["last"])) && w?.centre == Int(Self.num(e["centre"])), "window \(name)")
            } else {
                #expect(w == nil, "window \(name)")
            }
            n += 1
        }
        #expect(n >= 26)
        for c in f["positions"]?.arr ?? [] {
            let xs = ProjNavCycles.positions(n: Int(Self.num(c["n"])), labels: Int(Self.num(c["labels"])), centre: Self.num(c["centre"]))
            for (i, k) in (c["at"]?.arr ?? []).enumerated() {
                let want = Self.num(c["expect"]?.arr[i])
                #expect(abs(xs[Int(k.n)] - want) <= 0.01, "positions \(Self.str(c["name"]) ?? "?") x[\(Int(k.n))] = \(xs[Int(k.n)]) want \(want)")
            }
        }
        let base = Self.cycles(f["cycles"])
        for c in f["ticks"]?.arr ?? [] {
            let name = Self.str(c["name"]) ?? "?"
            let ord = ProjNavCycles.order(c["cycles"]?.isArr == true ? Self.cycles(c["cycles"]) : base)
            let e = c["expect"]
            #expect(ord.map(\.name) == (e?["order"]?.arr ?? []).map { $0.s.str }, "ticks \(name) order")
            if let want = e?["ticks"], want.isArr {
                let got = ProjNavCycles.ticks(ord)
                #expect(got.count == want.arr.count, "ticks \(name) count")
                for (g, w) in zip(got, want.arr) {
                    #expect(g == PNTick(height: Self.num(w["height"]), tone: Self.str(w["tone"]) ?? "", style: Self.str(w["style"]) ?? "",
                                        under: w["under"]?.b == true), "ticks \(name): \(g)")
                }
            }
            let d = ProjNavCycles.defaultIndex(ord), a = ProjNavCycles.activeIndex(ord)
            #expect((d >= 0 ? ord[d].name : nil) == Self.str(e?["default"]), "ticks \(name) default")
            #expect((a >= 0 ? ord[a].name : nil) == Self.str(e?["active"]), "ticks \(name) active")
        }
        for c in f["group"]?.arr ?? [] {
            let got = ProjNavCycles.groupSize(n: Int(Self.num(c["n"])), labels: Int(Self.num(c["labels"])), track: Self.num(c["track"]),
                                              minPitch: Self.num(c["min_pitch"]))
            #expect(got == Int(Self.num(c["expect"])), "group \(Self.str(c["name"]) ?? "?")")
        }
        let ord = ProjNavCycles.order(base)
        let ticks = ProjNavCycles.ticks(ord)
        for c in f["buckets"]?.arr ?? [] {
            let v = ProjNavCycles.resolveName(ord, Self.str(c["viewed"]) ?? "") ?? -1
            let w = try #require(ProjNavCycles.window(n: ord.count, viewed: v, labels: Int(Self.num(c["labels"]))))
            let got = ProjNavCycles.buckets(ticks, first: w.first, last: w.last, m: Int(Self.num(c["m"])))
            let want = (c["expect"]?.arr ?? []).map {
                PNBucket(from: Int(Self.num($0["from"])), to: Int(Self.num($0["to"])), height: Self.num($0["height"]),
                         tone: Self.str($0["tone"]) ?? "", style: Self.str($0["style"]) ?? "")
            }
            #expect(got == want, "buckets \(Self.str(c["name"]) ?? "?")")
        }
        for c in f["step"]?.arr ?? [] {
            let got = ProjNavCycles.step(n: Int(Self.num(c["n"])), viewed: Int(Self.num(c["viewed"])), by: Int(Self.num(c["by"])))
            #expect(got.to == Int(Self.num(c["expect"]?["to"])) && got.edge == (Self.str(c["expect"]?["edge"]) ?? ""), "step \(Self.str(c["name"]) ?? "?")")
        }
    }

    @Test("jump: :ciclo, numbers in names, by number with its notice, by name")
    func jump() throws {
        let f = try Self.file("jump.json")
        for c in f["cmdline"]?.arr ?? [] {
            let line = Self.str(c["line"]) ?? ""
            let got = ProjNavCycles.parseCommand(line)
            guard let e = c["expect"], e.isObj else {
                #expect(got == nil, "cmdline \(line)")
                continue
            }
            #expect(got?.command == Self.str(e["command"]), "cmdline \(line): \(got?.command ?? "nil")")
            let want = e["args"]?.obj ?? []
            #expect((got?.args.count ?? 0) == want.count, "cmdline \(line) args")
            for kv in want {
                let w: P2Arg? = kv.v.isNum ? .int(Int(kv.v.n)) : kv.v.isStr ? .str(kv.v.s.str) : nil
                #expect(got?.args[kv.k.str] == w, "cmdline \(line) \(kv.k.str)")
            }
        }
        for c in f["numbers"]?.arr ?? [] {
            let want = c["expect"]?.isNum == true ? Int(c["expect"]!.n) : nil
            #expect(ProjNavCycles.number(Self.str(c["name"]) ?? "") == want, "number of \(Self.str(c["name"]) ?? "")")
        }
        let base = Self.cycles(f["cycles"])
        for c in f["number"]?.arr ?? [] {
            let cs = c["cycles"]?.isArr == true ? Self.cycles(c["cycles"]) : base
            let n = Int(Self.num(c["n"]))
            let (i, nf) = ProjNavCycles.resolveNumber(cs, n)
            let name = Self.str(c["name"]) ?? "?"
            #expect((i >= 0 ? cs[i].name : nil) == Self.str(c["expect"]?["cycle"]), "number \(name)")
            if let e = c["expect"]?["error"], e.isObj {
                #expect(nf == PNNotFound(first: Self.str(e["first"]) ?? "", last: Self.str(e["last"]) ?? ""), "number \(name) error")
                if let nf, let notice = c["expect"]?["notice"], notice.isObj {
                    #expect(ProjNavCycles.notice(n, nf) == Self.str(notice["pt-BR"]), "number \(name) notice pt-BR")
                    L10n.$override.withValue(.en) {
                        #expect(ProjNavCycles.notice(n, nf) == Self.str(notice["en"]), "number \(name) notice en")
                    }
                }
            } else {
                #expect(nf == nil, "number \(name) error")
            }
        }
        for c in f["name"]?.arr ?? [] {
            let i = ProjNavCycles.resolveName(base, Self.str(c["query"]) ?? "")
            #expect(i.map { base[$0].name } == Self.str(c["expect"]), "name \(Self.str(c["query"]) ?? "")")
        }
    }

    @Test("picker: match, rows and the cursor")
    func picker() throws {
        let f = try Self.file("picker.json")
        let ord = ProjNavCycles.order(Self.cycles(f["cycles"]))
        var byName: [String: PNCycle] = [:]
        for c in ord { byName[c.name] = c }
        for c in f["match"]?.arr ?? [] {
            let cy = try #require(byName[Self.str(c["cycle"]) ?? ""])
            #expect(ProjNavCycles.matches(cy, Self.str(c["query"]) ?? "") == (c["expect"]?.b ?? false),
                    "match \(cy.name) \(Self.str(c["query"]) ?? "")")
        }
        for c in f["rows"]?.arr ?? [] {
            let q = Self.str(c["query"]) ?? "", viewed = Self.str(c["viewed"]) ?? ""
            let rows = ProjNavCycles.pickerRows(ord, query: q, viewed: viewed)
            let want = (c["expect"]?.arr ?? []).map {
                PNPickerRow(kind: Self.str($0["kind"]) ?? "", path: Self.str($0["path"]) ?? "", name: Self.str($0["name"]) ?? "",
                            key: Self.str($0["key"]) ?? "", count: Int(Self.num($0["count"])), open: $0["open"]?.b == true)
            }
            #expect(rows == want, "rows \(Self.str(c["name"]) ?? "?")")
            #expect(ProjNavCycles.pickerCursor(rows, query: q, viewed: viewed) == (Self.str(c["cursor"]) ?? ""), "rows \(Self.str(c["name"]) ?? "?") cursor")
        }
    }
}
