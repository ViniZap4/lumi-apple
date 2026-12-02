#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// The AI confirmation card (SPEC-AI §6.3), offscreen. PNGs land in
/// `LUMI_RENDER_DIR` when set.
@Suite("AI confirmation card (offscreen)", .serialized)
@MainActor
struct AIConfirmationCardTests {
    private func request() -> AIConfirmationRequest {
        var r = AIConfirmationRequest(id: "lcf_1", account: AccountKey(serverURL: "https://lumi.test", username: "ana"),
                                      vaultID: "v1", tokenName: "Claude Code no Mac", runtime: "mcp",
                                      ops: ["task.delete", "card.delete"], notes: ["n1", "n2"],
                                      reasons: ["destructive", "tainted"], expiresAt: Date().addingTimeInterval(95))
        r.addsRemoteURLs = true
        return r
    }

    private func inkRatio(_ v: NSView) -> Double {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return 0 }
        v.cacheDisplay(in: v.bounds, to: rep)
        let bg = rep.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB)
        var ink = 0, total = 0
        for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                total += 1
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let bg else { continue }
                if abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent) > 0.2 { ink += 1 }
            }
        }
        return Double(ink) / Double(max(total, 1))
    }

    @Test("renders armed and unarmed, dark and light", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func render(theme: LumiTheme) throws {
        for armed in [false, true] {
            let card = AIConfirmationCard(request: request(), bookName: "Trabalho", noteTitles: ["Sprint 12", "Backlog"],
                                          secondsLeft: 95, canApprove: armed, busy: false, queued: 1, error: nil,
                                          onApprove: {}, onDeny: {})
            let h = StructuredRenderTests.host(card.padding(30), theme: theme, size: NSSize(width: 540, height: 420))
            StructuredRenderTests.settle(h, 0.1)
            try StructuredRenderTests.png(h, "ai-confirm-\(theme.rawValue)-\(armed ? "armed" : "unarmed")")
            #expect(inkRatio(h) > 0.03)
        }
    }

    @Test("countdown and list helpers")
    func helpers() {
        #expect(AIConfirmationCard.countdown(95) == "1:35")
        #expect(AIConfirmationCard.countdown(-3) == "0:00")
        #expect(AIConfirmationCard.list(["a", "b", "c"], max: 2) == "a, b e mais 1")
    }
}
#endif
