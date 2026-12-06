import Foundation
import Testing
@testable import LumiKit

@Suite("Settings: store and apple.yaml bridge", .serialized)
struct SettingsStoreTests {
    func tmp() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-settings-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test("a legacy apple.yaml migrates, keeps working, and is dual-written")
    @MainActor func roundTrip() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml")
        try """
        # lumi-apple preferences
        default_open_mode: edit
        escape_sequences: jk jj
        theme_mode: dark
        reading_measure: wide
        vim_enabled: false
        reading_scale: 1.2
        motion_level: gentle
        link_favicons: false
        some_unknown_key: token123
        """.write(to: apple, atomically: true, encoding: .utf8)

        let p = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(p.defaultOpenMode == .edit)
        #expect(p.escapeSequences == ["jk", "jj"])
        #expect(p.themeMode == .dark)
        #expect(p.readingMeasure == .wide)
        #expect(p.vimEnabled == false)
        #expect(p.readingScale == 1.2)
        #expect(p.motionLevel == .gentle)
        #expect(p.showLinkFavicons == false)
        // behavior of an upgrading install is pinned
        #expect(p.jjEscapeMapping == true)
        #expect(p.editorFontSize == 14)
        #expect(p.previewLines == 20)

        let s = try String(contentsOf: dir.appendingPathComponent("settings.yaml"), encoding: .utf8)
        #expect(s.contains("  general.open-in: source\n"))
        #expect(s.contains("  appearance.motion: soft\n"))
        #expect(s.contains("  editor.escape-sequences:\n    - jk\n    - jj\n"))
        #expect(!s.contains("some_unknown_key"))
        #expect(!s.contains("token123"))

        // writes go to both files, in the legacy spelling for apple.yaml
        p.defaultOpenMode = .view
        p.motionLevel = .reduced
        let a = try String(contentsOf: apple, encoding: .utf8)
        #expect(a.contains("default_open_mode: view"))
        #expect(a.contains("motion_level: reduced"))
        #expect(a.contains("some_unknown_key: token123"))
        let q = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(q.defaultOpenMode == .view)
        #expect(q.motionLevel == .reduced)
        #expect(q.reduceMotion == true)
        #expect(q.escapeSequences == ["jk", "jj"])
    }

    @Test("a fresh install uses registry defaults and does not pin old ones")
    @MainActor func fresh() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml")
        let p = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(p.jjEscapeMapping == false)
        #expect(p.editorFontSize == 15)
        p.vimEnabled = false
        let again = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(again.vimEnabled == false)
        #expect(again.jjEscapeMapping == false)
    }

    @Test("a settings.yaml written by the TUI wins and its unknown keys survive")
    @MainActor func sharedFile() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml")
        try "vim_enabled: true\n".write(to: apple, atomically: true, encoding: .utf8)
        let p = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(p.vimEnabled == true)
        // the TUI rewrites the shared file
        let text = "# ~/.config/lumi/settings.yaml — lumi device settings. Format: SPEC-SETTINGS §6.\nversion: 1\nregistry: 1\nsettings:\n  editor.vim: false\nunknown:\n  future.thing: 3\n"
        try text.write(to: dir.appendingPathComponent("settings.yaml"), atomically: true, encoding: .utf8)
        let q = LumiPreferences(store: PreferencesStore(fileURL: apple))
        #expect(q.vimEnabled == false)
        q.zenMode = true
        let s = try String(contentsOf: dir.appendingPathComponent("settings.yaml"), encoding: .utf8)
        #expect(s.contains("  appearance.zen: true\n"))
        #expect(s.contains("  editor.vim: false\n"))
        #expect(s.hasSuffix("unknown:\n  future.thing: 3\n"))
        let perms = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("settings.yaml").path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }

    @Test("an unreadable settings.yaml is left untouched")
    func unreadable() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.yaml")
        try "version: 1\nsettings:\n  editor.vim: [oops\n".write(to: url, atomically: true, encoding: .utf8)
        let store = SettingsStore(fileURL: url)
        #expect(store.warning != nil)
        #expect(store.value("editor.vim") == .bool(true))
        #expect(store.set("editor.vim", .bool(false)) == false)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("[oops"))
    }

    @Test("writes are validated")
    func validation() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(fileURL: dir.appendingPathComponent("settings.yaml"))
        #expect(store.set("editor.vim", .string("banana")) == false)
        #expect(store.set("nope.id", .bool(true)) == false)
        #expect(store.set("editor.escape-timeout", .number(50)) == false)
        #expect(store.set("editor.escape-timeout", .number(300)) == true)
        #expect(store.value("editor.escape-timeout") == .number(300))
    }
}
