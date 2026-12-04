import Foundation
import Testing
@testable import LumiKit

/// English copy for settings, preferences, dates, templates and task
/// statuses; pt-BR stays the pinned default.
@Suite struct SettingsEnglishTests {
    @Test func preferenceLabels() {
        #expect(LaunchTarget.home.label == "Início")
        #expect(MotionLevel.gentle.label == "Suave")
        L10n.$override.withValue(.en) {
            #expect(LaunchTarget.home.label == "Home")
            #expect(LaunchTarget.last.label == "Last opened note")
            #expect(BookOpenTarget.lastNote.label == "Last note, as it was")
            #expect(MotionLevel.gentle.label == "Gentle")
            #expect(ReadingMeasure.full.label == "Full")
            #expect(ShellDensity.compact.label == "Compact")
            #expect(MarkdownHrStyle.gradient.label == "Gradient")
            #expect(LinkFormat.wiki.label == "Wikilink — Obsidian style")
            #expect(EscapeSequences.validate("j").failureMessage == "Use at least 2 characters (e.g. jk).")
        }
    }

    @Test func datesFollowTheLanguage() {
        #expect(AgendaCalendar.monthTitle("2026-12-02") == "dezembro de 2026")
        #expect(AgendaCalendar.shortLabel("2026-12-02") == "qua, 2 dez")
        #expect(AgendaSection.week.title == "Próximos 7 dias")
        L10n.$override.withValue(.en) {
            #expect(AgendaCalendar.monthTitle("2026-12-02") == "December 2026")
            #expect(AgendaCalendar.shortLabel("2026-12-02") == "Wed, Dec 2")
            #expect(AgendaCalendar.dayMonth("2026-12-02") == "Dec 2")
            #expect(AgendaCalendar.weekdayShort.first == "Mon")
            #expect(AgendaSection.today.title == "Today")
            #expect(AgendaSection.week.title == "Next 7 days")
            #expect(QuickDate.nextWeek.title == "Next week")
            #expect(CalendarViewKind.month.title == "Month")
            #expect(CalendarFilter.kindLabel("card") == "Cards")
        }
    }

    @Test func templateCopy() throws {
        let c = try #require(TemplateCreated.from(
            result: try JV.parse(#"{"path":"Notas/Ideia.md","template":"Modelos/Projeto.md","rule":""}"#)))
        #expect(c.appliedSuffix == " · modelo Projeto · regra da pasta raiz")
        L10n.$override.withValue(.en) {
            #expect(c.appliedSuffix == " · template Projeto · folder rule root")
            #expect(TemplateRules.ptBR(TemplateSettingsError(rule: 1, message: "rule 2: duplicate folder")) == "Rule 2: duplicate folder.")
        }
        #expect(TemplateRules.ptBR(TemplateSettingsError(rule: 1, message: "rule 2: duplicate folder")) == "Regra 2: pasta repetida.")
    }

    @Test func pluralsInBothLanguages() {
        #expect(L("dates.cal.items", 1) == "1 item")
        #expect(L("dates.cal.items", 3) == "3 itens")
        L10n.$override.withValue(.en) {
            #expect(L("dates.cal.items", 3) == "3 items")
            #expect(L("settings.vimrc.mappings", 1) == "1 mapping")
            #expect(L("settings.vimrc.mappings", 2) == "2 mappings")
            #expect(L("dates.cal.week_of", "2026", 49) == "2026 · week 49")
        }
        #expect(L("dates.cal.week_of", "2026", 49) == "2026 · semana 49")
    }
}

private extension Result where Failure == EscapeSequences.ValidationError {
    var failureMessage: String? { if case let .failure(e) = self { return e.message } else { return nil } }
}
