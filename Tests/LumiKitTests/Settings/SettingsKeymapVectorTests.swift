import Foundation
import Testing
@testable import LumiKit

/// The `settings` context of `spec/vectors/keymap/keymap.cases.json`
/// (SPEC-KEYMAP §4.7) run against `SettingsScreenModel`.
@MainActor
@Suite("Settings: keymap vectors (context settings)", .enabled(if: SettingsSpecDir.url != nil))
struct SettingsKeymapVectorTests {
    static func parse(_ k: String) -> SettingsKey? {
        switch k {
        case "<Down>": return .down
        case "<Up>": return .up
        case "<Left>": return .left
        case "<Right>": return .right
        case "<CR>": return .enter
        case "<Esc>": return .escape
        case "<Tab>": return .tab
        case "<S-Tab>": return .shiftTab
        case "<Space>": return .char(" ")
        case let s where s.hasPrefix("<D-") && s.hasSuffix(">") && s.count == 5: return .command(s[s.index(s.startIndex, offsetBy: 3)])
        case let s where s.hasPrefix("<C-") && s.hasSuffix(">") && s.count == 5: return .ctrl(s[s.index(s.startIndex, offsetBy: 3)])
        case let s where s.count == 1: return .char(s.first!)
        default: return nil
        }
    }

    @Test("every settings case resolves to its command")
    func cases() throws {
        let doc = try SettingsSpecDir.json("vectors/keymap/keymap.cases.json")
        let all = try #require(doc.mapValue?["cases"]?.listValue)
        let cases = all.filter { $0.mapValue?["context"]?.stringValue == "settings" }
        #expect(cases.count >= 40)
        for c in cases {
            let m = try #require(c.mapValue)
            let id = m["id"]?.stringValue ?? "?"
            if let only = m["clients"]?.listValue?.compactMap(\.stringValue), !only.isEmpty, !only.contains("apple") { continue }
            // Web first (SPEC-KEYMAP §4.16).
            if m["change"]?.stringValue == "LUMI-362", m["changes_for"]?.listValue?.compactMap(\.stringValue).contains("apple") == true { continue }
            let model = SettingsScreenModel(access: MemAccess(), lang: { "pt-BR" })
            // A number row for the stepper cases, else the sections list.
            if m["state"]?.mapValue?["stepper"]?.boolValue == true {
                model.focusRow("editor.escape-timeout")
                model.press(.char("l"))
                #expect(model.stepperOpen, "\(id)")
            }
            let keys = (m["keys"]?.listValue ?? []).compactMap(\.stringValue)
            for k in keys { model.press(try #require(Self.parse(k), "\(id): \(k)")) }
            let want = try #require(m["expect"]?.mapValue)
            let got = model.lastCommand
            #expect(got.id == want["command"]?.stringValue, "\(id)")
            #expect(got.n == want["args"]?.mapValue?["n"]?.intValue, "\(id)")
            if want["command"]?.stringValue == "pending" {
                #expect(got.pending == want["pending"]?.stringValue, "\(id)")
            }
        }
    }

    @Test("extra rows join the list and a cycle row changes in place")
    func extras() {
        let m = SettingsScreenModel(access: MemAccess(), lang: { "en" })
        var n = 0
        m.extraRows = [SettingsExtraRow(id: "x.theme", section: "appearance", cycle: { n += 1 }),
                       SettingsExtraRow(id: "x.panel", section: "appearance")]
        m.focusRow("appearance.density")
        m.press(.char("G"))
        #expect(m.focusedID == "x.panel")
        #expect(m.press(.enter) == .openPanel("x.panel"))
        m.press(.char("k"))
        #expect(m.focusedID == "x.theme")
        m.press(.char("l"))
        #expect(n == 1)
    }
}
