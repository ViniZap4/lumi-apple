#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// i18n: Início and the AI cards rendered in English, offscreen. PNGs land
/// in `LUMI_RENDER_DIR` when set (`*-en.png`).
@Suite("AI + Início in English (offscreen)", .serialized)
@MainActor
struct AIHomeEnglishRenderTests {
    @Test("Início in English")
    func inicio() throws {
        try L10n.$override.withValue(.en) {
            let now = Date()
            let view = InicioView(
                greeting: InicioClock.greeting(), date: InicioClock.longDate(now),
                accounts: [InicioAccountDot(id: "ana", label: "ana@lumi.example", color: .green)],
                today: [], todayTotal: 0, day: "2026-12-02", todayLoading: false,
                recents: [.init(id: "1", title: "Launch plan", book: "Examples", when: InicioClock.relative(now.addingTimeInterval(-300)), kind: .markdown)],
                groups: [], nav: InicioNav(section: .acoes, index: 0), callbacks: InicioCallbacks())
                .environment(\.lumiMotionPolicy, .reduced)
            #expect(InicioNav.Section.hoje.title == "Today")
            try PanesRenderTests.render(view, size: CGSize(width: 1100, height: 720), theme: .tokyoNight, name: "home-mac-en")
        }
    }

    @Test("AI confirmation card in English")
    func confirmation() throws {
        try L10n.$override.withValue(.en) {
            let r = AIConfirmationRequest(id: "lcf_1", account: AccountKey(serverURL: "https://lumi.test", username: "ana"),
                                          vaultID: "v1", tokenName: "Claude Code on the Mac", runtime: "mcp",
                                          ops: ["task.delete"], notes: ["n1"], reasons: ["destructive"],
                                          expiresAt: Date().addingTimeInterval(95))
            let card = AIConfirmationCard(request: r, bookName: "Work", noteTitles: ["Sprint 12"],
                                          secondsLeft: 95, canApprove: true, busy: false, queued: 2, error: nil,
                                          onApprove: {}, onDeny: {})
            let h = StructuredRenderTests.host(card.padding(30), theme: .tokyoNight, size: NSSize(width: 540, height: 420))
            StructuredRenderTests.settle(h, 0.1)
            try StructuredRenderTests.png(h, "ai-confirm-en")
            #expect(AIConfirmationCard.list(["a", "b", "c"], max: 2) == "a, b and 1 more")
        }
    }

    @Test("AI settings in English")
    func settings() throws {
        try L10n.$override.withValue(.en) {
            let s = AIConsentPrompt(provider: .anthropic, bookName: "Work", onAnswer: { _ in })
            let h = StructuredRenderTests.host(s, theme: .tokyoDay, size: NSSize(width: 460, height: 260))
            StructuredRenderTests.settle(h, 0.1)
            try StructuredRenderTests.png(h, "ai-consent-en")
            #expect(AIInAppGate.consentTitle() == "Use AI in this book?")
        }
    }
}
#endif
