import Foundation
import Testing
@testable import LumiKit

/// Registry version 5 puts the theme rows on the Mac: `R` must take the row
/// out of the store, not write the default into it (SPEC-THEMES §8.0).
@Suite("Theme rows: reset")
@MainActor
struct ThemeResetTests {
    final class Access: SettingsAccess {
        var stored: [String: SettingValue] = [:]
        func value(_ id: String) -> SettingValue { stored[id] ?? SettingsRegistry.shared.byID[id]?.defaultValue ?? .null }
        func set(_ id: String, _ value: SettingValue) -> Bool { stored[id] = value == .null ? nil : value; return true }
        func isChanged(_ row: SettingRow) -> Bool { stored[row.id] != nil }
    }

    @Test("R removes a chosen theme, u brings it back, Ctrl-r removes it again")
    func reset() throws {
        let a = Access()
        // The terminal has these rows in every registry version.
        let m = SettingsScreenModel(platform: "tui", access: a, lang: { "en" })
        let id = "appearance.theme-dark"
        a.stored[id] = SettingsRegistry.shared.byID[id]?.defaultValue
        m.apply(link: .init(.row, section: "appearance", id: id))
        m.press(.char("R"))
        #expect(m.pendingReset == .row(id))
        m.confirmReset()
        #expect(a.stored[id] == nil)
        m.undo()
        #expect(a.stored[id] != nil)
        m.redo()
        #expect(a.stored[id] == nil)
    }
}
