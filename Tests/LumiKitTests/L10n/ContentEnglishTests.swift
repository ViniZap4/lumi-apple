import Foundation
import Testing
@testable import LumiKit

/// English copy of projects, boards, canvases and vim messages (the
/// default test locale stays pt-BR; these bind `L10n.$override`).
@Suite struct ContentEnglishTests {
    @Test func projectLabels() {
        #expect(PMFormat.health("at_risk") == "Em risco")
        #expect(PMFormat.cadence("2w") == "2 semanas")
        #expect(PMDate.short("2026-12-03") == "3 dez")
        #expect(PMFormat.est(2.5) == "2,5")
        L10n.$override.withValue(.en) {
            #expect(PMFormat.health("on_track") == "On track")
            #expect(PMFormat.health("at_risk") == "At risk")
            #expect(PMFormat.health("behind") == "Behind")
            #expect(PMFormat.cadence("1w") == "1 week")
            #expect(PMFormat.cadence("2w") == "2 weeks")
            #expect(PMDate.short("2026-12-03") == "Dec 3")
            #expect(PMDate.ddmm("2026-12-03") == "12/03")
            #expect(PMFormat.est(2.5) == "2.5")
            #expect(ProjectViewKind.reports.label == "Reports")
            #expect(IssueColumn.assignee.label == "Assignee")
            #expect(ProjectCreateKind.milestone.title == "New milestone")
            #expect(ProjectForms.validate(.issue, ProjectCreateForm())["title"] == "Give the issue a title.")
        }
    }

    @Test func boardLabels() {
        #expect(KanbanCardMeta.dueLabel("2026-12-04", today: "2026-12-03") == "amanhã")
        L10n.$override.withValue(.en) {
            #expect(KanbanCardMeta.dueLabel("2026-12-03", today: "2026-12-03") == "today")
            #expect(KanbanCardMeta.dueLabel("2026-12-04", today: "2026-12-03") == "tomorrow")
            #expect(KanbanCardMeta.dueLabel("2026-12-20", today: "2026-12-03") == "Dec 20")
            #expect(KanbanCardMeta.estimateLabel(2.5) == "2.5 pts")
            #expect(CanvasEmptyState.title == "Empty canvas")
        }
    }

    @Test func pluralsFollowLanguage() {
        #expect(L("projects.count.cards", 1) == "1 cartão")
        #expect(L("projects.count.cards", 3) == "3 cartões")
        L10n.$override.withValue(.en) {
            #expect(L("projects.count.cards", 1) == "1 card")
            #expect(L("projects.count.cards", 3) == "3 cards")
            #expect(L("vim.substitutions", 2) + L("vim.on_lines", 1) == "2 substitutions on 1 line")
        }
    }

    @Test func vimMessagesKeepTheirCodes() {
        #expect(L("vim.e492", "foo") == "E492: Não é um comando do editor: foo")
        L10n.$override.withValue(.en) {
            #expect(L("vim.e492", "foo") == "E492: Not an editor command: foo")
            #expect(L("vim.imgsize.usage").contains("50%,"))
        }
        let p = L10n.$override.withValue(.en) { Vimrc.parse("set ts=99") }
        #expect(p.diagnostics(forLine: 1).first?.message == "ts must be a number from 1 to 16")
    }
}
