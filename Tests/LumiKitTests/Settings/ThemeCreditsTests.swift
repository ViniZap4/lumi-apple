import Testing
@testable import LumiKit

@Suite("Theme credits")
struct ThemeCreditsTests {
    @Test("every table row of the credits is shown, with its licence; the notices come along")
    func rows() {
        let rows = ThemeCatalog.creditRows
        let lines = ThemeCatalog.credits.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("| ") && !$0.hasPrefix("| themes") }
        #expect(rows.count == lines.count && rows.count > 20)
        #expect(rows.allSatisfy { !$0.themes.isEmpty && !$0.author.isEmpty && !$0.license.isEmpty })
        #expect(rows.contains { $0.source != nil } && ThemeCatalog.licenses.contains("Copyright"))
        let all = rows.map(\.themes).joined(separator: ", ")
        #expect(ThemeCatalog.all.map { $0.name(.en) }.filter { !all.contains($0) } == [])
    }

    @Test("Sobre is in the settings although it has only rows of its own")
    @MainActor
    func about() throws {
        let src = try BookSettingsFileTests.appSource("Shell/AppState+Settings.swift")
        #expect(src.contains("SettingsExtraRow(id: \"x.credits\", section: \"about\""))
        #expect(SettingsRegistry.shared.sections.contains("about"))
    }
}
