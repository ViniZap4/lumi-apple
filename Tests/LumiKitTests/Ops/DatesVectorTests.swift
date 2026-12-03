import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/dates/cases.json` (SPEC-DATES §1, §4, §5) against
/// the Swift reader; skipped without the spec checkout.
@Suite("Dates: shared reader vectors", .enabled(if: OpsSpecDir.url != nil))
struct DatesVectorTests {
    static func load() throws -> JV {
        let url = try #require(OpsSpecDir.url).deletingLastPathComponent().appendingPathComponent("vectors/dates/cases.json")
        return try JV.parse(data: Data(contentsOf: url))
    }

    static func u16(_ s: GS, _ i: Int) -> Int { s.upTo(i).str.utf16.count }

    @Test("tokens and the typed view")
    func tokens() throws {
        let v = try Self.load()
        let cases = v["tokens"]?.arr ?? []
        #expect(cases.count >= 30)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let line = c["line"]?.s ?? GS()
            let got = Ops.parseDateTokens(line)
            let want = c["tokens"]?.arr ?? []
            #expect(got.count == want.count, "\(name): \(got.map { "\($0.field)/\($0.value)" })")
            for (g, w) in zip(got, want) {
                let ok = g.field == (w["field"]?.s ?? "") && g.form == (w["form"]?.s ?? "") && g.value == (w["value"]?.s ?? "")
                    && Self.u16(line, g.start) == Int(w["start"]?.n ?? -1) && Self.u16(line, g.end) == Int(w["end"]?.n ?? -1)
                #expect(ok, "\(name): got \(g.field)/\(g.form) \(g.value) [\(Self.u16(line, g.start)),\(Self.u16(line, g.end))) want \(w)")
            }
            let d = Ops.datesOf(line)
            #expect(d.jv.jsonEqual(c["dates"] ?? .emptyObj()), "\(name): dates \(d.jv) want \(c["dates"] ?? .null)")
        }
    }

    @Test("frontmatter dates")
    func frontmatter() throws {
        for c in try Self.load()["frontmatter"]?.arr ?? [] {
            let d = Ops.frontmatterDates(c["meta"])
            #expect(d.jv.jsonEqual(c["dates"] ?? .emptyObj()), "\(c["name"]?.s.str ?? ""): \(d.jv)")
        }
    }

    @Test("recurrence rules, next occurrence and RRULE")
    func recurrence() throws {
        for c in try Self.load()["recurrence"]?.arr ?? [] {
            let rule = c["rule"]?.s ?? GS()
            let r = Ops.parseRecurrence(rule)
            #expect((r != nil) == (c["ok"]?.b ?? false), "rule \(rule)")
            guard let r else { continue }
            if let want = c["rrule"], want.isStr { #expect(r.rrule == want.s, "rule \(rule): \(r.rrule)") }
            for p in c["next"]?.arr ?? [] {
                let from = Ops.dayNumber(p.arr[0].s)!
                #expect(Ops.dayString(r.next(from)) == p.arr[1].s, "rule \(rule) from \(p.arr[0].s)")
            }
        }
    }

    @Test("next occurrence of a recurring line")
    func occurrence() throws {
        for c in try Self.load()["occurrence"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? ""
            let got = Ops.nextOccurrenceLines([c["line"]?.s ?? GS()], c["today"]?.s ?? GS())
            if let want = c["expect"], want.isStr {
                #expect(got?.first == want.s, "\(name): \(got?.first?.str ?? "nil")")
            } else {
                #expect(got == nil, "\(name): want none")
            }
        }
    }

    @Test("daily-note paths and templates")
    func daily() throws {
        let v = try Self.load()
        for c in v["daily"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? ""
            let cfg = DailyConfig.from(c["config"])
            let date = c["date"].flatMap { $0.isStr ? $0.s : nil }
            if let path = c["path"]?.s, !path.isEmpty, let date {
                #expect(Ops.dailyPath(date, cfg) == path, "\(name)")
                #expect(Ops.dailyDate(path, cfg) == date, "\(name)")
            }
            if let parse = c["parse"]?.s, !parse.isEmpty {
                #expect(Ops.dailyDate(parse, cfg) == date, "\(name): \(Ops.dailyDate(parse, cfg)?.str ?? "nil")")
            }
        }
        for c in v["template"]?.arr ?? [] {
            let got = Ops.renderDailyTemplate(c["template"]?.s ?? "", c["date"]?.s ?? "", c["format"]?.s ?? "", c["title"]?.s ?? "")
            #expect(got == (c["expect"]?.s ?? ""), "\(c["name"]?.s.str ?? ""): \(got.str)")
        }
    }
}
