import Foundation
import Testing
@testable import LumiKit

@Suite("Settings: screen writes and live reload", .serialized)
struct SettingsLiveTests {
    func tmp() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-settings-live-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test("a screen write reaches LumiPreferences and both files")
    @MainActor func writeThrough() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = PreferencesStore(fileURL: dir.appendingPathComponent("apple.yaml"))
        let prefs = LumiPreferences(store: store)
        let access = PreferencesSettingsAccess(prefs: prefs, store: store)
        #expect(prefs.lineWrapping == true)
        #expect(access.set("editor.wrap", .bool(false)))
        #expect(prefs.lineWrapping == false)
        #expect(store.settings.value("editor.wrap") == .bool(false))
        #expect(try String(contentsOf: dir.appendingPathComponent("apple.yaml"), encoding: .utf8).contains("line_wrapping: false"))
        // enum values go through the legacy map; invalid values are refused
        #expect(access.set("general.open-in", .string("source")))
        #expect(prefs.defaultOpenMode == .edit)
        #expect(!access.set("general.open-in", .string("nope")))
        #expect(!access.set("editor.escape-timeout", .number(5)))
        // reset to the default
        #expect(access.set("editor.wrap", SettingsRegistry.shared.byID["editor.wrap"]!.defaultValue))
        #expect(prefs.lineWrapping == true)
    }

    @Test("the model drives the real store: undo restores the preference")
    @MainActor func modelOverStore() {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = PreferencesStore(fileURL: dir.appendingPathComponent("apple.yaml"))
        let prefs = LumiPreferences(store: store)
        let m = SettingsScreenModel(access: PreferencesSettingsAccess(prefs: prefs, store: store), lang: { "en" })
        m.focusRow("editor.line-numbers")
        m.press(.char("l"))
        #expect(prefs.showLineNumbers == true)
        m.press(.char("u"))
        #expect(prefs.showLineNumbers == false)
    }

    @Test("an external settings.yaml change is picked up by the watcher and applied")
    @MainActor func watcher() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = PreferencesStore(fileURL: dir.appendingPathComponent("apple.yaml"))
        let prefs = LumiPreferences(store: store)
        let fired = Fired()
        let w = SettingsFileWatcher(fileURL: store.settings.fileURL) {
            prefs.reloadFromStore()
            fired.n += 1
        }
        w.start()
        defer { w.stop() }
        try await Task.sleep(nanoseconds: 300_000_000)
        // The TUI writes through its own store on the same file.
        let tui = SettingsStore(fileURL: store.settings.fileURL)
        #expect(tui.set("editor.relative-line-numbers", .bool(true)))
        for _ in 0..<40 where fired.n == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(fired.n >= 1)
        #expect(prefs.relativeLineNumbers == true)
    }
}

@MainActor final class Fired { var n = 0 }
