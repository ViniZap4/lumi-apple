import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/props/cases.json` (SPEC-PROPRIEDADES) against the
/// Swift port: `Props.resolve`, `Props.noteRef`, `Props.parseDateInput`.
/// Skipped without the spec checkout.
@Suite("Props: typed-property vectors", .enabled(if: OpsSpecDir.url != nil))
struct PropsVectorTests {
    static func load() throws -> JV {
        let url = try #require(OpsSpecDir.url).deletingLastPathComponent().appendingPathComponent("vectors/props/cases.json")
        return try JV.parse(data: Data(contentsOf: url))
    }

    static func strs(_ v: JV?) -> [String] { (v?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil } }

    @Test("resolve")
    func resolve() throws {
        let c = try Self.load()
        let notes = Self.strs(c["notes"])
        let cases = c["resolve"]?.arr ?? []
        #expect(cases.count >= 20)
        for x in cases {
            let name = x["name"]?.s.str ?? "?"
            let ctx = PropCtx(issue: x["issue"]?.b == true, schema: x["schema"]?.b == true ? c["schema"] : nil, notes: notes)
            let got = Props.resolve(x["key"]?.s.str ?? "", x["value"], ctx)
            let e = x["expect"]
            let want = PropDesc(type: PropType(rawValue: e?["type"]?.s.str ?? "") ?? .text, multi: e?["multi"]?.b == true,
                                source: e?["source"]?.s.str ?? "", options: Self.strs(e?["options"]), readonly: e?["readonly"]?.b == true)
            #expect(got == want, "\(name): got \(got) want \(want)")
        }
    }

    @Test("note references")
    func noteRef() throws {
        let c = try Self.load()
        let notes = Self.strs(c["notes"])
        for x in c["note_ref"]?.arr ?? [] {
            let name = x["name"]?.s.str ?? "?"
            let want: String? = x["expect"]?.isStr == true ? x["expect"]!.s.str : nil
            #expect(Props.noteRef(x["value"]?.s.str ?? "", notes) == want, "\(name)")
        }
    }

    @Test("typed dates")
    func dateInput() throws {
        let c = try Self.load()
        let today = c["today"]?.s.str ?? ""
        let cases = c["date_input"]?.arr ?? []
        #expect(cases.count >= 20)
        for x in cases {
            let name = x["name"]?.s.str ?? "?"
            let want: String? = x["expect"]?.isStr == true ? x["expect"]!.s.str : nil
            let got = Props.parseDateInput(x["input"]?.s.str ?? "", today: today, withTime: x["time"]?.b == true)
            #expect(got == want, "\(name): \(x["input"]?.s.str ?? "") → \(got ?? "nil") want \(want ?? "nil")")
        }
    }

    @Test("write routes")
    func route() throws {
        let c = try Self.load()
        let cases = c["route"]?.arr ?? []
        #expect(!cases.isEmpty)
        for x in cases {
            let got = Props.route(x["key"]?.s.str ?? "", issue: x["issue"]?.b == true)
            #expect(got.rawValue == x["expect"]?.s.str, "\(x["name"]?.s.str ?? "?")")
        }
    }

    @Test("typed inline text")
    func coerce() throws {
        let c = try Self.load()
        let cases = c["coerce"]?.arr ?? []
        #expect(!cases.isEmpty)
        for x in cases {
            let want = try #require(x["expect"])
            let got = Props.coerce(x["input"]?.s.str ?? "")
            #expect(got.jsonEqual(want), "\(x["name"]?.s.str ?? "?"): \(got) want \(want)")
        }
    }
}

/// Writes, rows and the keyboards (SPEC-PROPRIEDADES §4, §7, §9).
struct PropRowsTests {
    @Test func builtinsFirstThenFileOrderHiddenSkipped() throws {
        let fm = try JV.parse(#"{"id":"x","title":"T","lumi":"issue","zeta":"a","status":"todo","alpha":true,"lumi-view":"table"}"#)
        let rows = PropRows.rows(fm, ctx: PropCtx(issue: true))
        #expect(rows.prefix(Props.issueFieldOrder.count).map(\.key) == Props.issueFieldOrder)
        #expect(rows.dropFirst(Props.issueFieldOrder.count).map(\.key) == ["zeta", "alpha"])
        #expect(rows.last?.desc.type == .checkbox)
        let plain = PropRows.rows(fm, ctx: PropCtx())
        #expect(plain.map(\.key) == ["zeta", "status", "alpha"])
    }

    @Test func writesRouteBuiltinsToIssueSetAndOthersToMetaSet() throws {
        let fm = try JV.parse(#"{"lumi":"issue","labels":["a","b"],"owner_note":"x"}"#)
        let rows = PropRows.rows(fm, ctx: PropCtx(issue: true, notes: ["n/alvo.md"]))
        let labels = try #require(rows.first { $0.key == "labels" })
        let w = PropValues.write(labels.desc, .list(["#b", "c"]), builtin: true)
        let call = try #require(PropValues.call(path: "i.md", row: labels, w))
        #expect(call.op == "issue.set" && call.note == nil)
        #expect(call.args["value"]?["add"].map(PropValues.asList) == ["c"])
        #expect(call.args["value"]?["remove"].map(PropValues.asList) == ["a"])

        let other = try #require(rows.first { $0.key == "owner_note" })
        let set = try #require(PropValues.call(path: "i.md", row: other, .value(.str("n/alvo.md"))))
        #expect(set.op == "note.meta.set" && set.note == "i.md")
        #expect(set.args["set"]?["owner_note"]?.s.str == "n/alvo.md")
        let unset = try #require(PropValues.call(path: "i.md", row: other, .unset))
        #expect(PropValues.asList(unset.args["unset"]) == ["owner_note"])

        let assignee = try #require(rows.first { $0.key == "assignee" })
        #expect(PropValues.write(assignee.desc, .text("@ana"), builtin: true) == .value(.str("ana")))
        #expect(PropValues.write(PropDesc(type: .person), .text("ana")) == .value(.str("@ana")))
        #expect(PropValues.write(PropDesc(type: .number), .text("2,5")) == .value(.num(2.5)))
        #expect(PropValues.write(PropDesc(type: .number), .text("x")) == .invalid)
        #expect(PropValues.write(PropDesc(type: .text), .text("  ")) == .unset)
    }

    @Test func targetAndEpicOnAnIssueWriteThroughNoteMetaSet() throws {
        let fm = try JV.parse(#"{"lumi":"issue","target":"2026-12-01","due":"2026-12-02"}"#)
        let rows = PropRows.rows(fm, ctx: PropCtx(issue: true))
        let target = try #require(rows.first { $0.key == "target" })
        let call = try #require(PropValues.call(path: "i.md", row: target, PropValues.write(target, .text("2026-12-24"))))
        #expect(call.op == "note.meta.set" && call.args["set"]?["target"]?.s.str == "2026-12-24")
        let due = try #require(rows.first { $0.key == "due" })
        #expect(PropValues.call(path: "i.md", row: due, .unset)?.op == "issue.set")
    }

    @Test func aNewUntypedKeyIsTypedOnSave() {
        let fresh = { (k: String) in PropRow(key: k, label: k, desc: Props.resolve(k, nil, PropCtx(issue: true)), value: nil, builtin: false) }
        #expect(PropValues.write(fresh("pontos"), .text("3")) == .value(.num(3)))
        #expect(PropValues.write(fresh("pago"), .text("true")) == .value(.bool(true)))
        #expect(PropValues.write(fresh("versao"), .text("0042")) == .value(.str("0042")))
        #expect(PropValues.write(fresh("vazio"), .text("  ")) == .unset)
        let existing = PropRow(key: "codigo", label: "codigo", desc: Props.resolve("codigo", .str("abc"), PropCtx()), value: .str("abc"), builtin: false)
        #expect(PropValues.write(existing, .text("3")) == .value(.str("3")))
    }

    @Test func addKeysFollowTheWritableAndHiddenChecksOnly() {
        #expect(PropRows.canAdd("luminance"))
        #expect(PropRows.canAdd("cliente"))
        #expect(!PropRows.canAdd("lumi-x") && !PropRows.canAdd("lumi_x") && !PropRows.canAdd("lumi"))
        #expect(!PropRows.canAdd("updated_at") && !PropRows.canAdd("id"))
        #expect(!Props.writable("updated_at"))
        let s = PropRows.addSuggestions(present: [], schema: nil, bookKeys: ["luminance": 2, "updated_at": 9, "lumi-view": 9])
        #expect(s == ["luminance"])
    }

    @Test func userPropertyKeysAreWritableButNotLumiOrKeywords() {
        #expect(Props.writable("cliente"))
        #expect(!Props.writable("lumi_secret"))
        #expect(!Props.writable("yes"))
        #expect(!Props.writable("ação"))
        #expect(Props.resolve("ação", .str("x"), PropCtx()).readonly)
    }

    @Test func dateGridKeys() {
        var g = PropDateGrid(value: nil, today: "2026-12-11")
        #expect(g.key("l") == .moved && g.cursorString == "2026-12-12")
        _ = g.key("j")
        #expect(g.cursorString == "2026-12-19")
        _ = g.key("L")
        #expect(g.cursorString == "2027-01-19")
        _ = g.key("t")
        #expect(g.cursorString == "2026-12-11")
        #expect(g.key("<CR>") == .pick("2026-12-11"))
        #expect(g.key("x") == .clear)
        #expect(g.weeks.first?.compactMap { $0 }.first.map(PropDateGrid.dayOfMonth) == 1)
    }

    @Test func rowKeys() {
        var k = PropRowKeys()
        #expect(k.key("j", count: 3) == .moved && k.cursor == 1)
        #expect(k.key("<CR>", count: 3) == .edit(1))
        #expect(k.key("d", count: 3) == .pending)
        #expect(k.key("d", count: 3) == .remove(1))
        #expect(k.key("a", count: 3) == .add)
        #expect(k.key("<Esc>", count: 3) == .leave)
    }
}
