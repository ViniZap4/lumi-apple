import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/quadro/comments.json` (SPEC-QUADRO-VIVO §10)
/// against QVComments: parse, serialize, round trip, next id and the
/// comment.* planner outcomes. Skipped without the spec checkout.
@Suite("Quadro vivo: comments vectors", .enabled(if: P2SpecDir.url != nil))
struct CommentsVectorTests {
    static func load() throws -> JV {
        let u = try #require(P2SpecDir.url).appendingPathComponent("vectors/quadro/comments.json")
        return try JV.parse(data: Data(contentsOf: u))
    }

    static func view(_ c: QVComment) -> JV {
        if c.malformed { return .obj(["line": .int(c.line), "end_line": .int(c.endLine), "malformed": .bool(true)]) }
        let m = JV.obj(["line": .int(c.line), "end_line": .int(c.endLine), "id": .str(c.id), "author": .str(c.author),
                        "agent": .bool(c.agent), "at": .str(c.at), "edited": .bool(c.edited), "fold": .str(c.fold),
                        "body": .str(c.body)])
        if !c.re.isEmpty { m.set("re", .str(c.re)) }
        return m
    }

    static func view(_ t: QVCommentThread) -> JV {
        let m = JV.obj(["root": .str(t.root), "replies": .arr(t.replies.map { .str($0) }), "resolved": .bool(t.resolved)])
        if t.rootMissing { m.set("root_missing", .bool(true)) }
        return m
    }

    @Test("parse")
    func parse() throws {
        let d = try Self.load()
        let cases = d["parse"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let (cs, ths) = QVComments.parse(c["text"]?.s.str ?? "")
            let got = JV.arr(cs.map(Self.view)), want = c["expect"]?["comments"] ?? .arr([])
            #expect(got.jsonEqual(want), "parse \(name) comments:\n got \(got)\n want \(want)")
            let gt = JV.arr(ths.map(Self.view)), wt = c["expect"]?["threads"] ?? .arr([])
            #expect(gt.jsonEqual(wt), "parse \(name) threads:\n got \(gt)\n want \(wt)")
            for x in cs where !x.malformed {
                #expect(QVComments.headerHash(x.header) == QVComments.headerHash(QVComments.title(x)), "parse \(name): header of ^\(x.id)")
            }
        }
    }

    @Test("section: ops.CommentSectionLines (comments.heading, fences, frontmatter)")
    func section() throws {
        let d = try Self.load()
        let cases = d["section"]?.arr ?? []
        #expect(cases.count >= 14)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let got = NoteLine.commentSection(text: c["text"]?.s.str ?? "", heading: c["heading"]?.s.str ?? "")
            let e = c["expect"]
            if let e, e.isObj, let s = e["start"].map({ Int($0.n) }), let en = e["end"].map({ Int($0.n) }) {
                #expect(got == s..<en, "section \(name): got \(String(describing: got)), want \(s)..<\(en)")
            } else {
                #expect(got == nil, "section \(name): got \(String(describing: got)), want none")
            }
        }
    }

    @Test("serialize and parse back")
    func serialize() throws {
        let d = try Self.load()
        for c in d["serialize"]?.arr ?? [] {
            let name = c["name"]?.s.str ?? "?"
            let o = c["comment"] ?? .emptyObj()
            func s(_ k: GS) -> String { o[k]?.strOr("").str ?? "" }
            let x = QVComment(id: s("id"), author: s("author"), agent: o["agent"]?.b ?? false, at: s("at"),
                              edited: o["edited"]?.b ?? false, fold: s("fold"), re: s("re"), body: s("body"))
            let want = c["expect"]?.s.str ?? ""
            #expect(QVComments.serialize(x) == want, "serialize \(name)")
            let back = QVComments.parse(want + "\n").comments
            #expect(back.count == 1 && back.first?.body == x.body && back.first?.id == x.id, "serialize \(name): parse back")
        }
    }

    @Test("round trip")
    func roundtrip() throws {
        let d = try Self.load()
        for c in d["roundtrip"]?.arr ?? [] {
            let text = c["text"]?.s.str ?? ""
            let lines = text.components(separatedBy: "\n")
            for x in QVComments.parse(text).comments where !x.malformed {
                let want = lines[(x.line - 1)..<x.endLine].joined(separator: "\n")
                #expect(QVComments.serialize(x) == want, "roundtrip ^\(x.id)")
            }
        }
    }

    @Test("next id")
    func nextID() throws {
        let d = try Self.load()
        for c in d["next_id"]?.arr ?? [] {
            #expect(QVComments.nextID(c["text"]?.s.str ?? "") == c["expect"]?.s.str ?? "", "next_id \(c["name"]?.s.str ?? "?")")
        }
    }

    @Test("planner outcomes")
    func plan() throws {
        let d = try Self.load()
        let cases = d["plan"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let op = c["op"]?.s.str ?? ""
            let text = c["text"]?.s.str ?? ""
            do {
                let out = try Ops.run(op, GS(text), c["args"], OpCtx.from(c["ctx"]))
                let after = try OpsEdits.applyWire(text, out.edits)
                #expect(after == c["expect"]?["text"]?.s.str, "plan \(name):\n got \(after.debugDescription)")
                let want = c["expect"]?["result"] ?? .null
                #expect((out.result ?? .null).jsonEqual(want), "plan \(name) result: \(out.result ?? .null)")
                if op == "comment.resolve" || op == "comment.reopen" {
                    for e in out.edits { #expect(e.to - e.from + e.insert.utf16.count == 1, "plan \(name): \(e) is not one character") }
                }
            } catch {
                Issue.record("plan \(name): \(error)")
            }
        }
    }

    @Test("LFM 1.4: comment callout kind and title-line block id")
    func lfmCallout() throws {
        let doc = MarkdownParser.parse("> [!COMMENT]- @vinizap (agente) · 2026-12-07 21:20 · re ^c1 ^c2\n> Resposta.")
        guard case let .callout(c)? = doc.blocks.first else {
            Issue.record("not a callout")
            return
        }
        #expect(c.kind == "comment" && c.fold == .closed && c.id == "c2")
        #expect(c.title == [.text("@vinizap (agente) · 2026-12-07 21:20 · re ^c1")])
        guard case let .callout(d)? = MarkdownParser.parse("> [!comment]\n> body").blocks.first else { return }
        #expect(d.kind == "comment" && d.id == nil && d.title.isEmpty)
    }

    @Test("local-book apply: add, reply, edit, resolve, delete")
    func apply() throws {
        let tz = TimeZone(identifier: "America/Sao_Paulo")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let now = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 10, minute: 0)))
        func run(_ op: String, _ args: JV, _ text: String, agent: Bool = false) throws -> String {
            try QVComments.apply(op, args: args, text: text, author: "vini", agent: agent, now: now, tz: tz, heading: "Comentários")
        }
        var t = try run("comment.add", .obj(["body": .str("Oi")]), "# N\n")
        #expect(t == "# N\n\n## Comentários\n\n> [!comment] @vini · 2026-12-08 10:00 ^c1\n> Oi\n")
        t = try run("comment.reply", .obj(["re": .str("c1"), "body": .str("Ok")]), t, agent: true)
        #expect(QVComments.parse(t).threads == [QVCommentThread(root: "c1", replies: ["c2"])])
        t = try run("comment.edit", .obj(["id": .str("c2"), "body": .str("Feito")]), t)
        #expect(t.contains("> [!comment] @vini (agente) · 2026-12-08 10:00 · editado · re ^c1 ^c2\n> Feito"))
        t = try run("comment.resolve", .obj(["id": .str("c1")]), t)
        #expect(QVComments.parse(t).threads.first?.resolved == true)
        t = try run("comment.delete", .obj(["id": .str("c1")]), t)
        #expect(QVComments.parse(t).threads.first?.rootMissing == true)
        #expect(throws: OpError.self) { try run("comment.edit", .obj(["id": .str("c9"), "body": .str("x")]), t) }
    }
}
