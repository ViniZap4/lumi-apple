import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/taskstatus/cases.json` (SPEC-PROJECTS §2) against
/// the Swift registry, the markdown scanner and the card parser (port of
/// go/ops/taskstatus_vectors_test.go); skipped without the spec checkout.
@Suite("Task statuses: shared vectors", .enabled(if: OpsSpecDir.url != nil))
struct TaskStatusVectorTests {
    static func load() throws -> JV {
        let url = try #require(OpsSpecDir.url).deletingLastPathComponent().appendingPathComponent("vectors/taskstatus/cases.json")
        return try JV.parse(data: Data(contentsOf: url))
    }

    static func str(_ v: JV?, _ k: GS) -> GS { v?[k]?.strOr("") ?? "" }

    @Test("defaults and modifiers match the registry")
    func defaults() throws {
        let v = try Self.load()
        let defaults = TaskStatus.list(v["defaults"])
        #expect(defaults == TaskStatus.defaults)
        let mods = (v["modifiers"]?.arr ?? []).map {
            TaskModifier(symbol: Self.str($0, "symbol"), name: Self.str($0, "name"), icon: Self.str($0, "icon"), tone: Self.str($0, "tone"))
        }
        #expect(mods == TaskModifier.all)
    }

    @Test("parse: scanner, card parser and the public marker reader agree")
    func parse() throws {
        let set = StatusSet.default
        let cases = try Self.load()["parse"]?.arr ?? []
        #expect(cases.count >= 20)
        for c in cases {
            let name = Self.str(c, "name").str
            let line = Self.str(c, "line")
            let task = c["task"]?.b ?? false
            let l = Ops.scanMarkdown(line)[0]
            #expect(l.task == task, "\(name): task=\(l.task)")
            if l.task != task { continue }
            if line[0] == ch("-") || line[0] == ch("*") || line[0] == ch("+") {
                let im = Ops.itemMatch(line)
                #expect((im.box >= 0) == task, "\(name): card checkbox=\(im.box >= 0)")
                let card = Kanban.parse("## L\n\n" + line.str + "\n").lanes.first?.cards.first
                #expect((card?.hasCheckbox ?? false) == task, "\(name): app card checkbox")
                if task, let card {
                    #expect(card.status == Self.str(c, "symbol").str && card.modifier == Self.str(c, "modifier").str,
                            "\(name): app card \(card.status)/\(card.modifier)")
                    #expect(card.checked == (c["done"]?.b ?? false), "\(name): app card checked")
                }
            }
            #expect((Ops.taskMarker(line.str) != nil) == task, "\(name): taskMarker")
            if !task { continue }
            let st = set.of(l.status)
            let got = [l.status, l.mod, st.type, st.isDone ? "true" : "false", line.s(l.contentStart, l.cEnd)]
            let want = [Self.str(c, "symbol"), Self.str(c, "modifier"), Self.str(c, "type"),
                        (c["done"]?.b ?? false) ? "true" : "false", Self.str(c, "text")]
            #expect(got == want, "\(name): got \(got.map(\.str)), want \(want.map(\.str))")
            if let m = Ops.taskMarker(line.str) {
                #expect(m.symbol == Self.str(c, "symbol").str && m.modifier == Self.str(c, "modifier").str && m.isDone == (c["done"]?.b ?? false),
                        "\(name): taskMarker \(m)")
                let u = line.str.utf16
                #expect(String(u[u.index(u.startIndex, offsetBy: m.contentStart)...]) == Self.str(c, "text").str, "\(name): marker content")
            }
        }
    }

    @Test("cycle")
    func cycle() throws {
        for c in try Self.load()["cycle"]?.arr ?? [] {
            let sym = Self.str(c, "symbol")
            #expect(StatusSet.default.of(sym).next == Self.str(c, "next"), "cycle \(sym.str)")
        }
    }

    @Test("toggle")
    func toggle() throws {
        let set = StatusSet.default
        for c in try Self.load()["toggle"]?.arr ?? [] {
            let sym = Self.str(c, "symbol")
            let st = set.of(sym)
            var got: GS?
            if st.isTask { got = st.isDone ? set.todoSymbol : set.doneSymbol }
            let want: GS? = (c["to"]?.isStr ?? false) ? c["to"]!.s : nil
            #expect(got == want, "toggle \(sym.str): \(got?.str ?? "nil")")
            #expect(Ops.toggledSymbol(sym.str) == want?.str, "toggledSymbol \(sym.str)")
        }
    }

    @Test("validate")
    func validate() throws {
        for c in try Self.load()["validate"]?.arr ?? [] {
            let msg = Ops.validateTaskStatuses(TaskStatus.list(c["statuses"]))
            #expect(msg.isEmpty == (c["ok"]?.b ?? false), "validate \(Self.str(c, "name").str): \(msg.str)")
        }
    }
}
