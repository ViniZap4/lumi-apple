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

    @Test("the migration merges with settings.yaml as it is when it writes, not as it was when the store opened")
    func migrationReReads() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml"), url = dir.appendingPathComponent("settings.yaml")
        try "reading_scale: 1.2\n".write(to: apple, atomically: true, encoding: .utf8)
        SettingsStore(fileURL: url).set("editor.vim", .bool(true))
        let store = PreferencesStore(fileURL: apple)      // has read settings.yaml
        // The terminal writes before this store merges.
        SettingsStore(fileURL: url).set("editor.vim", .bool(false))
        SettingsStore(fileURL: url).set("appearance.theme-dark", .string("nord"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: url.path)
        #expect(store.double("reading_scale") == 1.2)
        let after = SettingsStore(fileURL: url)
        #expect(after.value("editor.vim") == .bool(false) && after.value("appearance.theme-dark") == .string("nord"))
        #expect(after.value("appearance.reading-scale") == .number(1.2))
    }

    @Test("settings.yaml created between the migration's first look and its lock is merged into, not replaced")
    func migrationFindsANewFile() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml"), url = dir.appendingPathComponent("settings.yaml")
        try "vim_enabled: true\n".write(to: apple, atomically: true, encoding: .utf8)
        let other = dir.appendingPathComponent("other.yaml")
        SettingsStore(fileURL: other).set("editor.vim", .bool(false))
        SettingsStore(fileURL: other).set("appearance.theme-dark", .string("nord"))
        // The terminal holds the lock: the store has seen no settings.yaml
        // and waits here to write its own.
        let lock = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
        let store = PreferencesStore(fileURL: apple)
        let read = Task.detached { store.bool("vim_enabled") }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try FileManager.default.copyItem(at: other, to: url)
        close(lock)
        _ = await read.value
        #expect(SettingsStore(fileURL: url).value("appearance.theme-dark") == .string("nord"))
        #expect(SettingsStore(fileURL: url).value("editor.vim") == .bool(false))
    }

    @Test("a write that fails leaves the store on what the file holds")
    func failedWrite() throws {
        guard getuid() != 0 else { return }
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(fileURL: dir.appendingPathComponent("settings.yaml"))
        #expect(store.set("appearance.theme-dark", .string("nord")))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        #expect(!store.set("appearance.theme-dark", .string("lumi-farol")))
        #expect(store.value("appearance.theme-dark") == .string("nord"))
    }

    // MARK: Windows line endings in the other files the app rewrites

    @Test("apple.yaml with CRLF keeps its other settings on a write")
    func appleCRLF() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dir.appendingPathComponent("apple.yaml")
        try Data("reading_scale: 1.2\r\nsome_unknown_key: a\r\nother: b\r\n".utf8).write(to: apple)
        let store = PreferencesStore(fileURL: apple)
        #expect(store.string("some_unknown_key") == "a" && store.string("other") == "b")
        store.set("third", "c")
        let text = try String(contentsOf: apple, encoding: .utf8)
        for l in ["some_unknown_key: a\n", "other: b\n", "third: c\n"] { #expect(text.contains(l), "\(l)") }
    }

    @Test("vaults.yaml with CRLF reads and keeps every row")
    func vaultsCRLF() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("vaults.yaml")
        let rows = (0..<2).map { "  - id: \(UUID().uuidString.lowercased())\r\n    name: b\($0)\r\n    path: /tmp/b\($0)\r\n    added_at: 2026-01-0\($0 + 1)T00:00:00Z\r\n" }
        try Data(("# vaults\r\nvaults:\r\n" + rows.joined()).utf8).write(to: url)
        let reg = VaultRegistry(fileURL: url)
        #expect(Set(reg.entries().map(\.name)) == ["b0", "b1"])
        reg.remove(id: UUID())
        #expect(VaultRegistry(fileURL: url).entries().count == 2)
    }

    @Test("a duplicated CRLF note gets its own id and title, and keeps its line endings")
    func duplicateCRLF() throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let note = dir.appendingPathComponent("a.md")
        try Data("---\r\nid: a\r\ntitle: Ata\r\n---\r\n\r\ntext\r\n".utf8).write(to: note)
        let copy = try FileOperations.duplicateNote(at: note)
        #expect(try Data(contentsOf: copy) == Data("---\r\nid: a-copy\r\ntitle: Ata (copy)\r\n---\r\n\r\ntext\r\n".utf8))
    }
}
