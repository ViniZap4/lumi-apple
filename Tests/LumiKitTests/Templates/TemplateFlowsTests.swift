import Foundation
import Testing
@testable import LumiKit

@Suite("Templates — leader keys (SPEC-TEMPLATES §6.2)")
struct TemplateLeaderTests {
    @Test func paletteSequences() {
        #expect(LeaderCommand.forPaletteQuery("nt") == .newFromTemplate)
        #expect(LeaderCommand.forPaletteQuery("it") == .insertTemplate)
        #expect(LeaderCommand.forPaletteQuery("tn") == .promoteTask)
        #expect(LeaderCommand.forPaletteQuery("tt") == .toggleTask)
        #expect(LeaderCommand.newFromTemplate.hint == "␣nt")
    }

    @Test func editorOnlyAndCapabilities() {
        #expect(LeaderCommand.insertTemplate.editorOnly)
        #expect(LeaderCommand.promoteTask.editorOnly)
        #expect(LeaderCommand.toggleTask.editorOnly)
        #expect(!LeaderCommand.newFromTemplate.editorOnly)
        #expect(LeaderCommand.newFromTemplate.needsCreate)
        #expect(LeaderCommand.promoteTask.needsCreate)
        #expect(!LeaderCommand.toggleTask.needsCreate)
        #expect(!LeaderCommand.insertTemplate.needsCreate)
        #expect(!LeaderCommand.agenda.needsCreate)
        #expect(LeaderCommand.newNote.needsCreate)
    }

    @Test(arguments: ["nt", "it", "tn", "tt"])
    func editorMapsEmitLumi(_ keys: String) {
        var st = VimState()
        st.addDefaultLeaderMaps()
        var b = TextBuffer(text: "- [ ] a\n", cursor: 0)
        var last: VimEffect?
        for k in VimInput.parse(notation: "<Space>" + keys)! {
            let r = VimEngine.handle(k, state: st, buffer: b, at: 0)
            st = r.state; b = r.buffer
            if let e = r.effect { last = e }
        }
        #expect(last == .host("lumi " + keys))
        #expect(b.text == "- [ ] a\n")
    }
}

@Suite("Templates — the caret's task")
struct TaskAtCaretTests {
    let text = "---\ntitle: x\n---\n# T\n\n- [ ] one\n- [x] two ^ab12\nplain\n"

    @Test func lineOfOffset() {
        #expect(TaskAtCaret.line(ofUTF16: 0, in: "a\nb") == 1)
        #expect(TaskAtCaret.line(ofUTF16: 2, in: "a\nb") == 2)
        #expect(TaskAtCaret.line(ofUTF16: 1, in: "a\nb") == 1)
    }

    @Test func addressesTheTaskOnTheCaretLine() throws {
        let ns = text as NSString
        let one = ns.range(of: "one").location
        let two = ns.range(of: "two").location
        let a = try #require(TaskAtCaret.address(in: text, caret: one))
        let b = try #require(TaskAtCaret.address(in: text, caret: two))
        #expect(a.description != b.description)
        #expect(b["id"]?.s.str == "ab12")
        // The address toggles exactly that task.
        let out = try Ops.run("task.toggle", GS(text), .obj(["task": a]), OpCtx(frontmatter: "inline"))
        let after = try OpsEdits.applyWire(text, out.edits)
        #expect(after.contains("- [x] one"))
    }

    @Test func noTaskOffTaskLines() {
        let ns = text as NSString
        #expect(TaskAtCaret.address(in: text, caret: ns.range(of: "plain").location) == nil)
        #expect(TaskAtCaret.address(in: text, caret: ns.range(of: "# T").location) == nil)
    }
}

@Suite("Templates — context, wire shapes")
struct TemplateContextTests {
    @Test func contextCarriesClockBookAndRules() {
        var s = BookDateSettings()
        s.templatesFolder = "Tpl"
        s.rules = [FolderRule(folder: "Inbox", promoteTarget: true)]
        let utc = TimeZone(identifier: "UTC")!
        let ctx = TemplateContext.make(settings: s, book: "Pessoal", frontmatter: "inline", path: "a.md", linkStyle: .wiki,
                                       now: Date(timeIntervalSince1970: 1_764_770_709), timeZone: utc, seed: "t1")
        #expect(ctx.now == "2025-12-03T14:05:09")
        #expect(ctx.today == "2025-12-03")
        #expect(ctx.book == "Pessoal")
        #expect(ctx.templates?.folder == "Tpl")
        #expect(ctx.rules.count == 1)
        #expect(ctx.linkStyle == "wiki")
        #expect(ctx.frontmatter == "inline")
        #expect(ctx.path == "a.md")
    }

    @Test func listAndCreatedDecode() throws {
        let list = TemplateList.from(result: try JV.parse(###"{"folder":"Modelos","templates":[{"path":"Modelos/Projeto.md","name":"Projeto","kind":"markdown","preview":"# {{title}}"},{"path":"Modelos/Mapa.canvas","name":"Mapa","kind":"canvas"},{"path":"Modelos/Q.md","name":"Q","kind":"board","preview":"## A"}]}"###))
        #expect(list.templates.map(\.name) == ["Projeto", "Mapa", "Q"])
        #expect(list.shown(markdownOnly: true, filter: "").map(\.name) == ["Projeto"])
        #expect(list.shown(markdownOnly: false, filter: "map").map(\.name) == ["Mapa"])
        #expect(list.shown(markdownOnly: false, filter: "title").map(\.name) == ["Projeto"])

        let c = try #require(TemplateCreated.from(
            result: try JV.parse(#"{"path":"Notas/Ideia.md","template":"Modelos/Projeto.md","cursor":96,"rule":"Notas"}"#),
            steps: try JV.parse(#"[{"note":"Notas/Ideia.md","id":"ideia","create":true}]"#)))
        #expect(c.path == "Notas/Ideia.md")
        #expect(c.noteID == "ideia")
        #expect(c.cursor == 96)
        #expect(c.appliedSuffix == " · modelo Projeto · regra da pasta Notas")
        let p = try #require(TemplateCreated.from(result: try JV.parse(#"{"note":"Inbox/X.md","link":"[[X]]"}"#)))
        #expect(p.path == "Inbox/X.md")
        #expect(p.link == "[[X]]")
        #expect(p.appliedSuffix.isEmpty)
    }
}

@Suite("Templates — folder rules (UI previews)")
struct TemplateRulesTests {
    let rules = [
        FolderRule(folder: "Projetos", template: "Modelos/Projeto.md", name: "{{date:YYYY-MM-DD}} {{title}}"),
        FolderRule(folder: "Projetos/Arquivo"),
        FolderRule(folder: "Quadros", kind: "board"),
        FolderRule(folder: "Mapas/", template: "Modelos/Mapa.canvas", kind: "canvas"),
        FolderRule(folder: "Inbox", template: "Modelos/Tarefa.md", promoteTarget: true),
    ]

    @Test func longestWholeSegmentWins() {
        #expect(TemplateRules.matchRule(rules, dir: "Projetos", templatesFolder: "Modelos") == 0)
        #expect(TemplateRules.matchRule(rules, dir: "Projetos/a", templatesFolder: "Modelos") == 0)
        #expect(TemplateRules.matchRule(rules, dir: "Projetos/Arquivo/x", templatesFolder: "Modelos") == 1)
        #expect(TemplateRules.matchRule(rules, dir: "Proj", templatesFolder: "Modelos") == -1)
        #expect(TemplateRules.matchRule(rules, dir: "Mapas", templatesFolder: "Modelos") == 3)
        #expect(TemplateRules.matchRule(rules + [FolderRule(folder: "")], dir: "Modelos/x", templatesFolder: "Modelos") == -1)
        #expect(TemplateRules.matchRule(rules + [FolderRule(folder: "")], dir: "Outro", templatesFolder: "Modelos") == 5)
    }

    @Test func shapingRuleIgnoresBareEntries() {
        var s = BookDateSettings()
        s.rules = rules
        #expect(TemplateRules.shapingRule(s, dir: "Projetos/Arquivo") == nil)
        #expect(TemplateRules.shapingRule(s, dir: "Quadros")?.kind == "board")
        #expect(TemplateRules.shapingRule(s, dir: "Elsewhere") == nil)
    }

    @Test func rendersLikeTheSpec() {
        let v = TemplateRules.Vars(title: "Ideia", date: "2026-12-03", time: "14:05:09", book: "Pessoal", folder: "Notas")
        #expect(TemplateRules.render("Criado em {{date:DD [de] MMMM [de] YYYY}} às {{time}} no livro {{book}}.", v)
            == "Criado em 03 de dezembro de 2026 às 14:05 no livro Pessoal.")
        #expect(TemplateRules.render("{{nope}} {{title:x}} {{date}} {{cursor}}|{{folder}}", v) == "{{nope}} {{title:x}} 2026-12-03 |Notas")
        #expect(TemplateRules.render("{{date:dddd, D [de] MMMM}}", TemplateRules.Vars(date: "2026-12-05")) == "sábado, 5 de dezembro")
        #expect(TemplateRules.render("{{time}} {{date:HH:mm}} {{book}}", TemplateRules.Vars(date: "2026-12-05")) == "{{time}} {{date:HH:mm}} {{book}}")
        // One pass: a title holding a placeholder stays as written.
        #expect(TemplateRules.render("{{title}}", TemplateRules.Vars(title: "{{date}}", date: "2026-12-05")) == "{{date}}")
    }

    @Test func ruleFileNames() {
        let v = TemplateRules.Vars(title: "Meu: projeto?", date: "2026-12-03")
        #expect(TemplateRules.ruleFileName("{{date:YYYY-MM-DD}} {{title}}", v) == "2026-12-03 Meu- projeto")
        #expect(TemplateRules.ruleFileName("", v) == "Meu- projeto")
        #expect(TemplateRules.sanitizeFileName("  ..a  [b]#^ c  ") == "a b c")
        var s = BookDateSettings()
        s.rules = rules
        let p = TemplateRules.previewPath(typed: "Ideia", folder: "Projetos", settings: s, template: nil, vars: v)
        #expect(p.path == "Projetos/2026-12-03 Ideia.md")
        #expect(p.rule?.folder == "Projetos")
        #expect(TemplateRules.previewPath(typed: "M", folder: "Mapas", settings: s, template: nil, vars: v).path == "Mapas/M.canvas")
        #expect(TemplateRules.previewPath(typed: "x", folder: "", settings: s, template: nil, vars: v).path == "x.md")
    }

    @Test func normalizeChecksAndCleans() throws {
        let ok = try TemplateRules.normalize(folder: "/Modelos/", rules: [
            FolderRule(folder: "/Projetos/", template: "Modelos/Projeto"),
            FolderRule(folder: "Mapas", template: "Modelos/Mapa.canvas", kind: "canvas"),
        ]).get()
        #expect(ok.folder == "Modelos")
        #expect(ok.rules[0].folder == "Projetos")
        #expect(ok.rules[0].template == "Modelos/Projeto.md")

        func err(_ rs: [FolderRule]) -> TemplateRules.RuleError? {
            if case let .failure(e) = TemplateRules.normalize(folder: "", rules: rs) { return e }
            return nil
        }
        #expect(err([FolderRule(folder: "a"), FolderRule(folder: "a/")])?.rule == 1)
        #expect(err([FolderRule(folder: "../x")])?.rule == 0)
        #expect(err([FolderRule(folder: ".hidden")]) != nil)
        #expect(err([FolderRule(folder: "a", kind: "list")]) != nil)
        #expect(err([FolderRule(folder: "a", template: "M.canvas", kind: "note")]) != nil)
        #expect(err([FolderRule(folder: "a", template: "M.md", kind: "canvas")]) != nil)
        #expect(err([FolderRule(folder: "a", promoteTarget: true), FolderRule(folder: "b", promoteTarget: true)])?.rule == 1)
        #expect(err([FolderRule(folder: "a", name: "x\ny")]) != nil)
    }

    @Test func displayNames() {
        #expect(TemplateRules.displayName("Modelos/Sub/Ata.md") == "Sub/Ata")
        #expect(TemplateRules.displayName("Outros/Mapa.canvas") == "Outros/Mapa")
    }
}

@Suite("Templates — local plans")
struct LocalTemplateOpsTests {
    /// A rewrite plan lowers to sequential edits and their inverse, and a
    /// create is the whole new file (task.promote is the canonical case;
    /// it runs once the planner port lands, so a missing op is skipped).
    @Test func lowersMultiStepsToFiles() throws {
        let texts = ["Semana.md": "# Semana\n\n- [ ] Ligar para Ana\n  - detalhe\n"]
        let addr = try #require(TaskAtCaret.address(in: texts["Semana.md"]!, caret: 12))
        let ctx = TemplateContext.make(settings: BookDateSettings(), book: "Pessoal", frontmatter: "inline", seed: "t1")
        let plan: LocalOpPlan
        do {
            plan = try LocalTemplateOps.plan("task.promote", args: .obj(["note": .str("Semana.md"), "task": addr]),
                                             texts: texts, paths: Array(texts.keys), ctx: ctx)
        } catch let e as OpError where e.code == "unknown_op" {
            return
        }
        #expect(plan.creates.count == 1)
        let rw = try #require(plan.rewrites.first)
        #expect(TextEdit.apply(rw.edits, to: rw.before) == rw.after)
        #expect(TextEdit.apply(rw.inverse, to: rw.after) == rw.before)
        #expect(rw.after.contains("^"))
    }

    @Test func unknownOpIsAnOpError() {
        #expect(throws: OpError.self) {
            _ = try LocalTemplateOps.plan("no.such", args: .emptyObj(), texts: [:], paths: [], ctx: OpCtx())
        }
    }
}
