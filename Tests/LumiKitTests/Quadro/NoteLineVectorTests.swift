import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/notaline` (SPEC-QUADRO-VIVO §10.5, §11.1) against
/// `NoteLine`: the properties line (`compose`, `fit`) and the
/// conversation line (`summarise`). Skipped without the spec checkout.
@Suite("Quiet note: notaline vectors", .enabled(if: P2SpecDir.url != nil))
struct NoteLineVectorTests {
    static func load(_ name: String) throws -> JV {
        try JV.parse(data: Data(contentsOf: #require(P2SpecDir.url).appendingPathComponent("vectors/notaline/" + name)))
    }

    static func drop(_ d: Int?) -> JV { d.map { .int($0) } ?? JV(kind: .null) }

    /// An item in the vectors' JSON shape.
    static func view(_ it: NoteLine.Item) -> JV {
        let m = JV.obj(["kind": .str(it.kind.rawValue), "drop": drop(it.drop), "prop": .bool(it.prop)])
        switch it.kind {
        case .status: m.set("key", .str(it.key)); m.set("value", .str(it.value))
        case .priority: m.set("key", .str(it.key)); m.set("value", .str(it.value)); m.set("tone", .str(it.tone))
        case .assignee, .tags: m.set("key", .str(it.key)); m.set("value", .strs(it.values.map { GS($0) }))
        case .date: m.set("key", .str(it.key)); m.set("value", .str(it.value)); m.set("overdue", .bool(it.overdue))
        case .progress: m.set("done", .int(it.done)); m.set("total", .int(it.total))
        case .late: m.set("n", .int(it.late))
        }
        return m
    }

    @Test("compose")
    func compose() throws {
        let cases = try Self.load("propline.json")["compose"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let i = c["input"] ?? .emptyObj()
            let t = i["tasks"]
            let input = NoteLine.Input(
                today: i["today"]?.strOr("").str ?? "", closed: i["closed"]?.b ?? false,
                props: (i["props"]?.arr ?? []).map { NoteLine.Prop($0["key"]?.strOr("").str ?? "", $0["value"]) },
                tasks: NoteLine.Tasks(total: Int(t?["total"]?.n ?? 0), done: Int(t?["done"]?.n ?? 0), late: Int(t?["late"]?.n ?? 0)))
            let line = NoteLine.compose(input)
            let got = JV.obj(["items": .arr(line.items.map(Self.view)), "more": .int(line.more)])
            let want = c["expect"] ?? .emptyObj()
            #expect(got.jsonEqual(want), "compose \(c["name"]?.s.str ?? "?"):\n got  \(got)\n want \(want)")
        }
    }

    @Test("fit")
    func fit() throws {
        let cases = try Self.load("propline.json")["fit"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let i = c["input"] ?? .emptyObj()
            let items = (i["items"]?.arr ?? []).map {
                NoteLine.FitItem(w: $0["w"]?.n ?? 0, drop: $0["drop"].flatMap { $0.isNum ? Int($0.n) : nil }, prop: $0["prop"]?.b ?? false)
            }
            let f = NoteLine.fit(items, sep: i["sep"]?.n ?? 0, budget: i["budget"]?.n ?? 0, more: Int(i["more"]?.n ?? 0))
            let got = JV.obj(["kept": .arr(f.kept.map { .int($0) }), "more": .int(f.more), "clipped": .bool(f.clipped)])
            let want = c["expect"] ?? .emptyObj()
            #expect(got.jsonEqual(want), "fit \(c["name"]?.s.str ?? "?"):\n got  \(got)\n want \(want)")
        }
    }

    @Test("summarise")
    func summarise() throws {
        let cases = try Self.load("convline.json")["cases"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let i = c["input"] ?? .emptyObj()
            let threads = (i["threads"]?.arr ?? []).map { t in
                NoteLine.Thread(root: t["root"]?.strOr("").str ?? "", resolved: t["resolved"]?.b ?? false,
                                comments: (t["comments"]?.arr ?? []).map {
                                    NoteLine.Comment(id: $0["id"]?.strOr("").str ?? "", author: $0["author"]?.strOr("").str ?? "",
                                                     agent: $0["agent"]?.b ?? false, at: $0["at"]?.strOr("").str ?? "")
                                })
            }
            let seen = i["last_seen"].flatMap { $0.isStr ? $0.s.str : nil }
            let conv = NoteLine.summarise(NoteLine.ConvInput(me: i["me"]?.strOr("").str ?? "", lastSeen: seen, draft: i["draft"]?.b ?? false,
                                                             pending: Int(i["pending"]?.n ?? 0), canComment: i["can_comment"]?.b ?? false,
                                                             threads: threads))
            let last: JV = conv.last.map {
                .obj(["id": .str($0.id), "author": .str($0.author), "agent": .bool($0.agent), "at": .str($0.at)])
            } ?? JV(kind: .null)
            let got = JV.obj(["show": .bool(conv.show), "open": .int(conv.open), "resolved": .int(conv.resolved), "last": last,
                              "unread": .bool(conv.unread), "draft": .bool(conv.draft), "pending": .int(conv.pending), "hint": .bool(conv.hint)])
            let want = c["expect"] ?? .emptyObj()
            #expect(got.jsonEqual(want), "summarise \(c["name"]?.s.str ?? "?"):\n got  \(got)\n want \(want)")
        }
    }

    /// Compose's drop ranks feed Fit directly (the Go reference's check).
    @Test("a composed line fits a wide budget untouched")
    func composeFeedsFit() {
        let l = NoteLine.compose(NoteLine.Input(today: "2026-12-11", props: [NoteLine.Prop("status", .str("revisao")), NoteLine.Prop("assignee", .str("ana"))],
                                                tasks: NoteLine.Tasks(total: 2, done: 1)))
        let items = l.items.map { NoteLine.FitItem(w: 5, drop: $0.drop, prop: $0.prop) }
        let wide = NoteLine.fit(items, sep: 3, budget: 80, more: l.more)
        #expect(wide.kept.count == items.count && wide.more == 0 && !wide.clipped)
        let narrow = NoteLine.fit(items, sep: 3, budget: 5, more: l.more)
        #expect(narrow.kept.count == 1 && narrow.more == 1)
    }
}
