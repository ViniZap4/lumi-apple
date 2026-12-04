import Foundation
import Testing
@testable import LumiKit

/// i18n: Início and the AI layer in English (pt-BR stays the pinned
/// default; these bind `L10n.$override`).
@Suite struct AIHomeEnglishTests {
    static let utc = TimeZone(identifier: "UTC")!
    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    @Test func inicioClockInEnglish() {
        let now = Self.date("2026-12-02T15:00:00Z")
        L10n.$override.withValue(.en) {
            #expect(InicioClock.greeting(hour: 9) == "Good morning")
            #expect(InicioClock.greeting(hour: 14) == "Good afternoon")
            #expect(InicioClock.greeting(hour: 22) == "Good evening")
            #expect(InicioClock.longDate(now, zone: Self.utc).contains("December"))
            #expect(InicioClock.longDate(now, zone: Self.utc).contains("Wednesday"))
            #expect(InicioClock.relative(now.addingTimeInterval(-20), now: now, zone: Self.utc) == "now")
            #expect(InicioClock.relative(now.addingTimeInterval(-300), now: now, zone: Self.utc) == "5 min ago")
            #expect(InicioClock.relative(now.addingTimeInterval(-7200), now: now, zone: Self.utc) == "2 h ago")
            #expect(InicioClock.relative(now.addingTimeInterval(-86400), now: now, zone: Self.utc) == "yesterday")
            #expect(InicioClock.relative(now.addingTimeInterval(-3 * 86400), now: now, zone: Self.utc) == "3 days ago")
            #expect(InicioClock.relative(Self.date("2026-11-12T10:00:00Z"), now: now, zone: Self.utc).contains("Nov"))
            #expect(InicioClock.relative(Self.date("2025-11-12T10:00:00Z"), now: now, zone: Self.utc).contains("2025"))
        }
        // pt-BR unchanged.
        #expect(InicioClock.relative(now.addingTimeInterval(-3 * 86400), now: now, zone: Self.utc) == "há 3 dias")
    }

    @Test func inicioLabelsInEnglish() {
        L10n.$override.withValue(.en) {
            #expect(LaunchTarget.home.label == "Home")
            #expect(LaunchTarget.last.label == "Last opened note")
            #expect(BookOpenTarget.lastNote.label == "Last note, as you left it")
            #expect(InicioAction.newNote.title == "New note")
            #expect(InicioNav.Section.allCases.map(\.title) == ["Today", "Recent", "Books", "Actions"])
            let labels = InicioMenu.entries(.livros).map(\.label)
            #expect(labels == ["Open the book", "Recent from this book"])
            #expect(L("home.books.notes", 1) == "1 note")
            #expect(L("home.books.notes", 42) == "42 notes")
        }
        #expect(L("home.books.notes", 42) == "42 notas")
        #expect(InicioNav.Section.allCases.map(\.title) == ["Hoje", "Recentes", "Livros", "Ações"])
    }

    @Test func aiLabelsInEnglish() {
        L10n.$override.withValue(.en) {
            #expect(AIPolicy.off.label == "Off")
            #expect(AIConsentScope.once.label == "Just this once")
            #expect(AISelectionAction.resumir.label == "Summarize")
            #expect(AIProviderKind.anthropic.label == "Your own key (Anthropic)")
            #expect(AIProviderError.cancelled.messagePT == "Cancelled.")
            #expect(AIProviderError.server(500, "boom").messagePT == "The model answered with an error (500): boom")
            #expect(AIInAppGate.consentTitle() == "Use AI in this book?")
            #expect(AIInAppGate.consentBody(.ollama).contains("Ollama, on this Mac"))
            #expect(AIRules.defaultLabel(shared: true) == "Default (shared book: off)")
            #expect(AIConfirmationRequest.labels(reasons: ["destructive"], addsRemoteURLs: true)
                    == ["Deletes or removes content.", "Adds links to addresses outside lumi."])
            #expect(L("ai.agents.days", 30) == "30 days")
            #expect(L("ai.confirm.expires_in", 1) == "expires in 1 second")
            var d = AgentTokenDraft()
            d.name = ""
            #expect(d.problem == "Give the token a name.")
        }
        #expect(AIPolicy.off.label == "Desligada")
        #expect(L("ai.agents.days", 30) == "30 dias")
    }
}
