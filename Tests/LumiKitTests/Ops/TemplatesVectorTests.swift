import Foundation
import Testing
@testable import LumiKit

/// lumi-spec `vectors/templates/cases.json` (SPEC-TEMPLATES) against the
/// Swift renderer, rules and settings (port of go/ops
/// templates_vectors_test.go); skipped without the spec checkout.
@Suite("Templates: shared renderer vectors", .enabled(if: OpsSpecDir.url != nil))
struct TemplatesVectorTests {
    static func load() throws -> JV {
        let url = try #require(OpsSpecDir.url).deletingLastPathComponent().appendingPathComponent("vectors/templates/cases.json")
        return try JV.parse(data: Data(contentsOf: url))
    }

    static func str(_ v: JV?) -> GS? { v.flatMap { $0.isStr ? $0.s : nil } }

    @Test("moment-style formats")
    func format() throws {
        let cases = try Self.load()["format"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let got = Ops.formatMoment(c["date"]?.s ?? "", Self.str(c["time"]) ?? "", c["format"]?.s ?? "")
            if let want = Self.str(c["expect"]) {
                #expect(got == want, "format \(name): got \(got?.str ?? "nil"), want \(want)")
            } else {
                #expect(got == nil, "format \(name): want none, got \(got?.str ?? "")")
            }
        }
    }

    @Test("render")
    func render() throws {
        let cases = try Self.load()["render"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let (got, cur) = Ops.renderTemplate(c["template"]?.s ?? "", TemplateVars.from(c["vars"]))
            let wantText = c["expect"]?["text"]?.s ?? ""
            var want = -1
            if let w = c["expect"]?["cursor"], w.isNum { want = Int(w.n) }
            #expect(got == wantText && cur == want,
                    "render \(name): got \(got.str.debugDescription) cursor \(cur), want \(wantText.str.debugDescription) cursor \(want)")
        }
    }

    @Test("rule file names")
    func names() throws {
        let cases = try Self.load()["names"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let got = Ops.ruleFileName(c["pattern"]?.s ?? "", TemplateVars.from(c["vars"]))
            #expect(got == (c["expect"]?.s ?? ""), "name \(c["name"]?.s.str ?? "?"): got \(got)")
        }
    }

    @Test("folder rules")
    func rules() throws {
        let cases = try Self.load()["rules"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            var tf = c["templates_folder"]?.strOr("") ?? ""
            if tf.isEmpty { tf = TemplatesConfig.defaultFolder }
            let got = Ops.matchRule(FolderRule.list(c["rules"]), c["dir"]?.strOr("") ?? "", tf)
            var want = -1
            if let w = c["expect"], w.isNum { want = Int(w.n) }
            #expect(got == want, "rules \(c["name"]?.s.str ?? "?"): got \(got), want \(want)")
        }
    }

    @Test("template candidates")
    func candidates() throws {
        let cases = try Self.load()["candidates"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let ctx = OpCtx()
            if let tf = Self.str(c["templates_folder"]), !tf.isEmpty { ctx.templates = TemplatesConfig(folder: tf) }
            let got = try? Ops.templateCandidates(c["arg"]?.strOr("") ?? "", ctx)
            if let w = c["expect"], w.isArr {
                #expect(got == w.arr.map(\.s), "candidates \(name): got \(got?.map(\.str) ?? [])")
            } else {
                #expect(got == nil, "candidates \(name): want refused, got \(got?.map(\.str) ?? [])")
            }
        }
    }

    @Test("settings normalisation")
    func settings() throws {
        let cases = try Self.load()["settings"]?.arr ?? []
        #expect(!cases.isEmpty)
        for c in cases {
            let name = c["name"]?.s.str ?? "?"
            let got = Result { try Ops.normalizeTemplateSettings(c["folder"]?.strOr("") ?? "", FolderRule.list(c["rules"])) }
            if let w = c["expect"], w.isObj {
                switch got {
                case .failure(let e):
                    Issue.record("settings \(name): \(e)")
                case .success(let r):
                    #expect(r.folder == (w["folder"]?.strOr("") ?? ""), "settings \(name): folder \(r.folder)")
                    #expect(r.rules == FolderRule.list(w["rules"]), "settings \(name): rules \(r.rules.map(\.jv))")
                }
            } else if case .success(let r) = got {
                Issue.record("settings \(name): want refused, got \(r.folder) \(r.rules.map(\.jv))")
            }
        }
    }
}
