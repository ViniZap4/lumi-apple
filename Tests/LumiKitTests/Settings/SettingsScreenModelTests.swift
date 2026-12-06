import Foundation
import Testing
@testable import LumiKit

@MainActor
final class MemAccess: SettingsAccess {
    var store: [String: SettingValue] = [:]
    let reg = SettingsRegistry.shared
    func value(_ id: String) -> SettingValue { store[id] ?? reg.byID[id]?.defaultValue ?? .null }
    func set(_ id: String, _ v: SettingValue) -> Bool {
        guard let row = reg.byID[id], row.isValid(v) else { return false }
        store[id] = v
        return true
    }
}

@MainActor
@Suite("Settings: screen model")
struct SettingsScreenModelTests {
    func make(_ lang: String = "pt-BR") -> (SettingsScreenModel, MemAccess) {
        let a = MemAccess()
        return (SettingsScreenModel(access: a, lang: { lang }), a)
    }

    @Test("sections follow the taxonomy and only list sections with rows on apple")
    func sections() {
        let (m, _) = make()
        #expect(m.sections == ["general", "appearance", "editor", "keyboard", "books", "accounts", "ai", "privacy"])
        for r in m.registry.rows where r.platforms.contains("apple") {
            #expect(!m.label(r).isEmpty && !m.help(r).isEmpty)
        }
    }

    @Test("toggle, undo, redo and the non-default marker")
    func undoRedo() {
        let (m, _) = make()
        m.apply(link: SettingsUI.resolveLink(m.registry, input: ":settings editor.wrap", platform: "apple"))
        #expect(m.focusedRow?.id == "editor.wrap")
        #expect(m.value("editor.wrap") == .bool(true))
        m.press(.char("l"))
        #expect(m.value("editor.wrap") == .bool(false))
        #expect(m.isNonDefault(m.focusedRow!))
        m.press(.char("u"))
        #expect(m.value("editor.wrap") == .bool(true))
        m.press(.ctrl("r"))
        #expect(m.value("editor.wrap") == .bool(false))
    }

    @Test("stepper steps, coalesces into one undo unit and clamps")
    func stepper() {
        let (m, _) = make()
        m.focusRow("editor.escape-timeout")
        m.press(.char("l"))
        #expect(m.stepperOpen)
        m.press(.char("+")); m.press(.char("+")); m.press(.char("H"))
        #expect(m.value("editor.escape-timeout") == .number(100))
        #expect(m.undoStack.count == 1)
        m.press(.enter)
        m.press(.char("u"))
        #expect(m.value("editor.escape-timeout") == .number(200))
    }

    @Test("R resets a row after the inline confirm; Esc cancels")
    func resetRow() {
        let (m, a) = make()
        m.focusRow("editor.wrap")
        a.store["editor.wrap"] = .bool(false)
        m.press(.char("R"))
        #expect(m.pendingReset == .row("editor.wrap"))
        m.press(.escape)
        #expect(m.pendingReset == nil && m.value("editor.wrap") == .bool(false))
        m.press(.char("R")); m.press(.char("y"))
        #expect(m.value("editor.wrap") == .bool(true))
        m.press(.char("u"))
        #expect(m.value("editor.wrap") == .bool(false))
    }

    @Test("R on a section resets the non-default rows as one unit and names the count")
    func resetSection() {
        let (m, a) = make()
        a.store["editor.wrap"] = .bool(false)
        a.store["editor.line-numbers"] = .bool(true)
        m.apply(link: SettingsUI.resolveLink(m.registry, input: ":settings editor", platform: "apple"))
        #expect(m.focus == .sections)
        #expect(m.nonDefaultCount("editor") == 2)
        m.press(.char("R"))
        #expect(m.pendingReset == .section("editor") && m.confirmCount() == 2)
        m.press(.enter)
        #expect(m.nonDefaultCount("editor") == 0)
        m.press(.char("u"))
        #expect(m.nonDefaultCount("editor") == 2)
    }

    @Test("j/k with counts, gg/G, h and l move between the lists")
    func navigation() {
        let (m, _) = make()
        m.press(.char("j"))
        #expect(m.currentSection == "appearance")
        m.press(.char("l"))
        #expect(m.focus == .options)
        m.press(.char("3")); m.press(.char("j"))
        #expect(m.optionIndex == 3)
        m.press(.char("G"))
        #expect(m.optionIndex == m.optionIDs.count - 1)
        m.press(.char("g")); m.press(.char("g"))
        #expect(m.optionIndex == 0)
        m.press(.char("h"))
        #expect(m.focus == .sections)
        #expect(m.press(.escape) == .close)
    }

    @Test("search narrows across sections; n/N step; Esc clears then leaves")
    func search() {
        let (m, _) = make("en")
        #expect(m.press(.char("/")) == .beginSearch)
        m.setQuery("vim")
        let ids = m.optionIDs
        #expect(ids.first == "editor.vim")
        m.searching = false
        m.press(.char("n"))
        #expect(m.optionIndex == 1)
        m.press(.char("N"))
        #expect(m.optionIndex == 0)
        m.press(.escape)
        #expect(m.query.isEmpty)
        #expect(m.press(.escape) == .none)
        #expect(m.press(.escape) == .close)
    }

    @Test("l on enum cycles, on action asks the view")
    func enumAndAction() {
        let (m, _) = make()
        m.focusRow("appearance.density")
        let first = m.value("appearance.density")
        m.press(.char("l"))
        #expect(m.value("appearance.density") != first)
        m.focusRow("accounts.add")
        #expect(m.press(.char("l")) == .runAction("accounts.add"))
    }
}
