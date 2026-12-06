import CoreGraphics
import Testing
@testable import LumiKit

@Suite("Settings: panel focus order")
struct PanelFocusOrderTests {
    @Test("reading order: rows top to bottom, left to right, near-equal tops share a row")
    func order() {
        let f = [CGRect(x: 200, y: 52, width: 40, height: 20), CGRect(x: 10, y: 100, width: 40, height: 20),
                 CGRect(x: 10, y: 50, width: 40, height: 20), CGRect(x: 120, y: 48, width: 40, height: 20)]
        #expect(PanelFocusOrder.order(f) == [2, 3, 0, 1])
    }

    @Test("only controls inside the row's frame belong to its panel")
    func inside() {
        let f = [CGRect(x: 10, y: 10, width: 50, height: 20), CGRect(x: 10, y: 300, width: 50, height: 20)]
        #expect(PanelFocusOrder.inside(f, container: CGRect(x: 0, y: 0, width: 400, height: 100)) == [0])
    }

    @Test("Tab wraps in both directions and starts at the ends")
    func step() {
        #expect(PanelFocusOrder.step(count: 0, current: nil, backward: false) == nil)
        #expect(PanelFocusOrder.step(count: 3, current: nil, backward: false) == 0)
        #expect(PanelFocusOrder.step(count: 3, current: nil, backward: true) == 2)
        #expect(PanelFocusOrder.step(count: 3, current: 2, backward: false) == 0)
        #expect(PanelFocusOrder.step(count: 3, current: 0, backward: true) == 2)
    }
}

@Suite("Settings: hidden rows")
struct SettingsHiddenRowsTests {
    @Test("a hidden registry row is on no screen, search or deep link")
    func hidden() throws {
        let reg = SettingsRegistry.shared
        let row = try #require(reg.byID["appearance.reading.enabled"])
        #expect(row.hidden)
        #expect(!SettingsUI.onPlatform(row, "apple"))
        #expect(!SettingsUI.search(reg, query: "leitura assistida", lang: "pt-BR", platform: "apple").contains(row.id))
        #expect(!SettingsUI.search(reg, query: "", lang: "en", platform: "apple").contains(row.id))
        #expect(reg.rows.filter(\.hidden).count >= 1)
    }
}
