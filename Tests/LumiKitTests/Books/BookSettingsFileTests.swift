import Foundation
import Testing
@testable import LumiKit

/// A book's settings are never saved over what was not read: the forms
/// Pastas, Tarefas, Calendário and "Estilo das pastas".
@Suite("book settings: never save over what was not read")
struct BookSettingsFileTests {
    static let full = """
    # my book
    timezone: "UTC"   # keep
    daily:
      folder: "Diário"
      format: "YYYY-MM-DD"

    # rules of the house
    rules:
      - folder: "Projetos"
        template: "Modelos/Projeto.md"
    task_statuses:
      - symbol: " "
        name: "A fazer"
        type: "TODO"
        next: "x"
      - symbol: "x"
        name: "Feito"
        type: "DONE"
        next: " "
    projects:
      model: 2
    explorer:
      folders:
        - {path: "Projetos", tone: primary}

    """

    func withBook(_ data: Data?, _ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-bs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".lumi"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        if let data { try data.write(to: BookSettingsFile.url(root: root)) }
        try body(root)
    }

    @Test("a file that cannot be read refuses every form's save and stays byte for byte")
    func unreadable() throws {
        let bytes = Data(Self.full.utf8) + Data([0xFF, 0xFE, 0x0A])
        try withBook(bytes) { root in
            #expect(throws: BookSettingsFileError.unreadable) { try BookDateSettings.read(root: root) }
            for part in [BookSettingsPart.dates, .folders, .statuses] {
                #expect(throws: BookSettingsFileError.unreadable) { try BookDateSettings.writeLocal(root: root, part) { $0.rules = [] } }
            }
            #expect(throws: BookSettingsFileError.unreadable) { try FolderStyles.saveLocal(root: root, [.init(path: "A", tone: "info")]) }
            #expect(throws: BookSettingsFileError.unreadable) { try FolderStyles.removeLocal(root: root, path: "Projetos") }
            #expect(!FolderStyles.followLocal(root: root, from: "Projetos", to: "X"))
            let after = try Data(contentsOf: BookSettingsFile.url(root: root))
            #expect(after == bytes)
        }
    }

    @Test("no permission is a failed read, not an empty book")
    func noPermission() throws {
        guard getuid() != 0 else { return }
        try withBook(Data(Self.full.utf8)) { root in
            let path = BookSettingsFile.url(root: root).path
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
            #expect(throws: BookSettingsFileError.unreadable) { try BookDateSettings.writeLocal(root: root, .statuses) { $0.taskStatuses = [] } }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            #expect(try String(contentsOfFile: path, encoding: .utf8) == Self.full)
        }
    }

    @Test("a missing file is a book with the defaults and can be saved")
    func missingFile() throws {
        try withBook(nil) { root in
            #expect(try BookDateSettings.read(root: root) == BookDateSettings())
            let s = try BookDateSettings.writeLocal(root: root, .folders) { $0.rules = [FolderRule(folder: "A", template: "", name: "", kind: "note", promoteTarget: false)] }
            #expect(s.rules.count == 1)
        }
    }

    @Test("a missing book folder is not recreated by a save")
    func missingBook() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-gone-\(UUID().uuidString)")
        #expect(throws: BookSettingsFileError.unreadable) { try BookDateSettings.writeLocal(root: root, .dates) { $0.timezone = "UTC" } }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("each form replaces only its own sections")
    func onlyItsPart() throws {
        let tasks = try BookDateSettings.rewriting(Self.full, .statuses) { $0.taskStatuses = []; $0.taskStatusesCustom = false }
        #expect(!tasks.contains("task_statuses"))
        let (a, b) = (Self.full.range(of: "task_statuses:")!, Self.full.range(of: "projects:\n")!)
        #expect(tasks == Self.full[..<a.lowerBound] + Self.full[b.lowerBound...])

        let folders = try BookDateSettings.rewriting(Self.full, .folders) { $0.rules[0].folder = "Casa" }
        #expect(folders == Self.full.replacingOccurrences(of: "folder: \"Projetos\"", with: "folder: \"Casa\""))

        let dates = try BookDateSettings.rewriting(Self.full, .dates) { $0.daily.folder = "Hoje" }
        #expect(dates.hasPrefix("# my book\n") && dates.contains("  folder: \"Hoje\"") && dates.contains("\n\n# rules of the house\nrules:"))
        let s = BookDateSettings.parseYAML(dates)
        #expect(s.rules.count == 1 && s.taskStatuses.count == 2 && s.folderStyles.count == 1 && s.timezone == "UTC")
    }

    @Test("the file on disk wins over an older form: another writer's sections stay")
    func freshFromDisk() throws {
        try withBook(Data("timezone: \"UTC\"\n".utf8)) { root in
            // Calendário was opened; meanwhile the terminal wrote the rest.
            var edited = try BookDateSettings.read(root: root)
            edited.daily.folder = "Hoje"
            try Data(Self.full.utf8).write(to: BookSettingsFile.url(root: root))
            let s = try BookDateSettings.writeLocal(root: root, .dates) { $0.daily = edited.daily }
            #expect(s.daily.folder == "Hoje" && s.rules.count == 1 && s.taskStatuses.count == 2)
        }
    }

    @Test("a section in YAML lumi does not read refuses the save of that form only", arguments: [
        "rules: [{folder: A, kind: board}]", "rules:\n  - {folder: A, kind: board}", "rules: &r\n  - folder: A", "rules: x",
    ])
    func unsupported(_ rules: String) throws {
        let text = "timezone: \"UTC\"\n\(rules)\n"
        #expect(throws: BookSettingsFileError.unsupported("rules")) { try BookDateSettings.rewriting(text, .folders) { $0.rules = [] } }
        #expect(try BookDateSettings.rewriting(text, .dates) { $0.timezone = "Europe/Lisbon" }.contains(rules))
    }

    @Test("empty flow lists and bare marks are fine")
    func supported() throws {
        #expect(try BookDateSettings.rewriting("rules: []\n", .folders) { $0.templatesFolder = "M" } == "templates:\n  folder: \"M\"\n"
            || BookDateSettings.rewriting("rules: []\n", .folders) { $0.templatesFolder = "M" }.contains("folder: \"M\""))
        #expect(BookYAML.parse("task_statuses:\n  - symbol: !\n    name: Importante\n    next: >\n").understands("task_statuses"))
    }

    @Test("a 2xx without a settings object is a failed read, not a book with defaults")
    func serverAnswer() throws {
        #expect(throws: BookSettingsFileError.unreadable) { try LumiAPIClient.settingsAnswer(nil) }
        #expect(throws: BookSettingsFileError.unreadable) { try LumiAPIClient.settingsAnswer(try JV.parse("[]")) }
        #expect(try LumiAPIClient.settingsAnswer(try JV.parse(#"{"timezone":"UTC"}"#)).timezone == "UTC")
    }

    @Test("a form saves only what it read, for the book it read it from")
    func gate() {
        var g = BookFormGate()
        #expect(!g.isReady(for: nil))
        g.begin("a")
        #expect(!g.isReady(for: "a"))
        let failed = g.finish("a", ok: false)
        #expect(failed && !g.isReady(for: "a") && g.phase == .failed)
        // "a" is asked again, then "b" opens: a's late answer changes nothing.
        g.begin("a")
        g.begin("b")
        let late = g.finish("a", ok: true)
        #expect(!late && g.phase == .loading && !g.accepts("a"))
        let ok = g.finish("b", ok: true)
        #expect(ok && g.isReady(for: "b"))
        // The shell already opened "c"; the form still holds "b".
        #expect(!g.isReady(for: "c") && !g.isReady(for: nil))
    }
}
