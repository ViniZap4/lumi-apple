import AppKit
import SwiftUI
import Testing
@testable import LumiKit
@testable import LumiUI

@Suite("Theme credits (render)")
@MainActor
struct ThemeCreditsRenderTests {
    @Test("the credits in Sobre, open and closed", arguments: [LumiTheme.tokyoNight, .tokyoDay])
    func credits(theme: LumiTheme) throws {
        try L10n.$override.withValue(.ptBR) {
            for open in [false, true] {
                let v = ThemeCreditsView(open: .constant(open)).padding(20).frame(maxHeight: .infinity, alignment: .top).background(theme.tokens.background)
                let h = StructuredRenderTests.host(v, theme: theme, size: NSSize(width: 640, height: open ? 2600 : 120))
                StructuredRenderTests.settle(h)
                try StructuredRenderTests.png(h, "credits-\(open ? "open" : "closed")-\(theme.tokens.isDark ? "dark" : "light")")
            }
        }
    }
}
