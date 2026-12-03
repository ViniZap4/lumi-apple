import Foundation
import Testing
@testable import LumiKit

@Suite(".lumi/book.yaml: templates, rules and task statuses")
struct BookYAMLTests {
    @Test("reads what the TUI and the server shape write")
    func reads() {
        let text = """
        timezone: America/Sao_Paulo
        daily:
          folder: "Diário"
          format: YYYY-MM-DD
        templates:
          folder: Modelos
        rules:
          - folder: Projetos
            template: "Modelos/Projeto.md"
            name: "{{date:YYYY-MM-DD}} {{title}}"
          - folder: Inbox
            promote_target: true
        - folder: Quadros
          kind: board
        task_statuses:
          - symbol: " "
            name: A fazer
            type: TODO
            next: x
          - symbol: "x"
            name: Feito
            type: DONE
            next: ' '
          - symbol: "\\""
            name: 'Citação'
            type: NON_TASK
            next: "\\""
        calendar_feeds:
          - url: https://example.com/a.ics
        """
        let s = BookDateSettings.parseYAML(text)
        #expect(s.daily.folder == "Diário")
        #expect(s.templatesFolder == "Modelos")
        #expect(s.rules.count == 3)
        #expect(s.rules[0].name == "{{date:YYYY-MM-DD}} {{title}}")
        #expect(s.rules[1].promoteTarget)
        #expect(s.rules[2].kind == "board")
        #expect(s.taskStatuses.map(\.symbol) == [" ", "x", "\""])
        #expect(s.taskStatuses[1].next == " ")
        #expect(s.taskStatusesCustom)
        #expect(Ops.validateTaskStatuses(s.taskStatuses).isEmpty)
        // Round trip, unknown sections kept.
        let again = BookDateSettings.parseYAML(s.yaml)
        #expect(again.rules == s.rules)
        #expect(again.taskStatuses == s.taskStatuses)
        #expect(again.templatesFolder == "Modelos")
        #expect(s.yaml.contains("calendar_feeds:\n  - url: https://example.com/a.ics"))
    }

    @Test("an invalid local registry reads as the defaults")
    func invalidRegistry() {
        var s = BookDateSettings()
        s.taskStatuses = [TaskStatus(symbol: "x", name: "Feito", type: "DONE", next: "x")]
        s.taskStatusesCustom = true
        #expect(s.statusSet.list == TaskStatus.defaults)
        let ctx = OpCtx()
        s.fill(ctx)
        #expect(ctx.taskStatuses.isEmpty)
    }
}
