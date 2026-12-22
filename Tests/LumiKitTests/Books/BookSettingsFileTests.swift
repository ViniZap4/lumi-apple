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
            #expect(throws: BookSettingsFileError.unreadable) { try FolderStyles.editLocal(root: root, .set(path: "A", tone: "info", icon: nil, inherit: true)) }
            #expect(throws: BookSettingsFileError.unreadable) { try FolderStyles.editLocal(root: root, .clear(path: "Projetos")) }
            #expect(throws: BookSettingsFileError.unreadable) { try P2Local.bumpSeq(root: root, to: 9) }
            #expect(throws: BookSettingsFileError.unreadable) { try FolderStyles.followLocal(root: root, from: "Projetos", to: "X") }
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
        let failed = g.finish("a", nil)
        #expect(failed && !g.isReady(for: "a") && g.phase == .failed)
        // "a" is asked again, then "b" opens: a's late answer changes nothing.
        g.begin("a")
        g.begin("b")
        let late = g.finish("a", BookDateSettings())
        #expect(!late && g.phase == .loading && !g.accepts("a"))
        let ok = g.finish("b", BookDateSettings())
        #expect(ok && g.isReady(for: "b"))
        // The shell already opened "c"; the form still holds "b".
        #expect(!g.isReady(for: "c") && !g.isReady(for: nil))
    }

    // MARK: Line endings, BOM, quoted keys

    static let endings = ["\r\n", "\r"]

    @Test("a file with Windows line endings keeps everything a form does not edit", arguments: endings)
    func crlf(_ end: String) throws {
        let full = Self.full.replacingOccurrences(of: "\n", with: end)
        let ends = { (s: String) in s.replacingOccurrences(of: "\n", with: end) }
        let dates = try BookDateSettings.rewriting(full, .dates) { $0.daily.folder = "Hoje" }
        #expect(dates == full.replacingOccurrences(of: "folder: \"Diário\"", with: "folder: \"Hoje\""))
        let folders = try BookDateSettings.rewriting(full, .folders) { $0.rules[0].folder = "Casa" }
        #expect(folders == full.replacingOccurrences(of: "folder: \"Projetos\"", with: "folder: \"Casa\""))
        let tasks = try BookDateSettings.rewriting(full, .statuses) { $0.taskStatuses[1].name = "Pronto" }
        #expect(tasks == full.replacingOccurrences(of: "Feito", with: "Pronto"))
        let style = try FolderStyles.writingYAML(full, .set(path: "Casa", tone: "info", icon: nil, inherit: true))
        #expect(style == full.replacingOccurrences(of: ends("tone: primary}\n"), with: ends("tone: primary}\n    - {path: \"Casa\", tone: info}\n")))
        #expect(try P2Local.bumpedSeq(ends("issues:\n  prefix: L\nrules: []\n"), to: 4) == ends("issues:\n  prefix: L\n  seq: 4\nrules: []\n"))
    }

    @Test("a mixed file keeps the endings of the lines that did not change")
    func mixed() throws {
        let y = "timezone: \"UTC\"\r\ndaily:\n  folder: \"A\"\r\n  format: \"YYYY-MM-DD\"\r\nx: 1\n"
        #expect(try BookDateSettings.rewriting(y, .dates) { $0.daily.folder = "B" } == y.replacingOccurrences(of: "\"A\"", with: "\"B\""))
    }

    @Test("a BOM and quoted keys are read, and stay")
    func bomAndQuotes() throws {
        let y = "\u{FEFF}\"timezone\": 'UTC'  # mine\n'rules':\n  - \"folder\": A\n    \"color\": red\n\"explorer\":\n  \"folders\":\n    - {\"path\": A, tone: info}\n"
        try withBook(Data(y.utf8)) { root in
            let s = try BookDateSettings.read(root: root)
            #expect(s.timezone == "UTC" && s.rules.map(\.folder) == ["A"] && s.folderStyles.count == 1)
            try BookDateSettings.writeLocal(root: root, .dates) { $0.timezone = "Europe/Lisbon" }
            try BookDateSettings.writeLocal(root: root, .folders) { $0.rules[0].folder = "B" }
            try FolderStyles.editLocal(root: root, .set(path: "A", tone: "danger", icon: nil, inherit: true))
            let after = try Data(contentsOf: BookSettingsFile.url(root: root))
            let want = y.replacingOccurrences(of: "'UTC'", with: "\"Europe/Lisbon\"").replacingOccurrences(of: "\"folder\": A", with: "\"folder\": \"B\"")
                .replacingOccurrences(of: "tone: info", with: "tone: danger")
            #expect(after == Data(want.utf8))
        }
    }

    @Test("a document that is not plain `key:` sections is refused, not appended to", arguments: [
        "{timezone: UTC, rules: []}\n", "timezone: UTC\n---\ntimezone: Europe/Lisbon\n", "timezone: UTC\n...\n", "&a timezone: UTC\n",
    ])
    func foreign(_ y: String) {
        #expect(throws: BookSettingsFileError.unsupported("templates")) { try BookDateSettings.rewriting(y, .folders) { $0.templatesFolder = "M" } }
    }

    // MARK: Comments and unknown keys of the form's own section

    static let own = """
    timezone: "UTC"   # keep
    daily:   # the diary
      # where it lives
      folder: "Diário"  # with accent
      color: "blue"
      extra:
        folder: "nested"
      format: "YYYY-MM-DD"
    rules:   # house rules
      # first
      - folder: "A"  # why
        owner: [x, y]
        kind: "board"
      # second
      - folder: "B"
        since: 2020-01-01
        # inside
        name: "{{title}}"
      # third
      - color: red
        folder: "C"
    # after

    """

    @Test("a changed value changes its own line only; comments and unknown keys stay")
    func inPlace() throws {
        let f = Self.own
        #expect(try BookDateSettings.rewriting(f, .dates) { $0.daily.folder = "Hoje" } == f.replacingOccurrences(of: "\"Diário\"", with: "\"Hoje\""))
        #expect(try BookDateSettings.rewriting(f, .dates) { $0.timezone = "Europe/Lisbon" } == f.replacingOccurrences(of: "\"UTC\"", with: "\"Europe/Lisbon\""))
        #expect(try BookDateSettings.rewriting(f, .dates) { $0.daily.template = "M.md" }
            == f.replacingOccurrences(of: "  format: \"YYYY-MM-DD\"\n", with: "  format: \"YYYY-MM-DD\"\n  template: \"M.md\"\n"))
        #expect(try BookDateSettings.rewriting(f, .folders) { $0.rules[1].name = "x"; $0.rules[2].folder = "D" }
            == f.replacingOccurrences(of: "{{title}}", with: "x").replacingOccurrences(of: "\"C\"", with: "\"D\""))
        // An emptied value takes its line away.
        #expect(try BookDateSettings.rewriting(f, .folders) { $0.rules[1].name = "" } == f.replacingOccurrences(of: "    name: \"{{title}}\"\n", with: ""))
        // Nothing changed: not a byte.
        #expect(try BookDateSettings.rewriting(f, .folders) { $0.templatesFolder = "" } == f)
    }

    @Test("a removed, an added and a renamed rule leave the others as written")
    func itemsFollowTheirOrigin() throws {
        // B is removed, A is renamed to what B was called, one is new.
        let out = try BookDateSettings.rewriting(Self.own, .folders, origins: [0, 2, nil]) {
            $0.rules = [$0.rules[0], $0.rules[2], FolderRule(folder: "New", kind: "note")]
            $0.rules[0].folder = "B"
        }
        let want = Self.own.replacingOccurrences(of: "folder: \"A\"", with: "folder: \"B\"")
            .replacingOccurrences(of: "  - folder: \"B\"\n    since: 2020-01-01\n    # inside\n    name: \"{{title}}\"\n", with: "")
            .replacingOccurrences(of: "    folder: \"C\"\n", with: "    folder: \"C\"\n  - folder: \"New\"\n    kind: \"note\"\n")
        #expect(out == want)
        // Emptied: the comments stay.
        let none = try BookDateSettings.rewriting(Self.own, .folders) { $0.rules = [] }
        #expect(BookDateSettings.parseYAML(none).rules.isEmpty && !none.contains("rules:"))
        for c in ["# house rules", "# first", "# second", "# third", "# after"] { #expect(none.contains(c), "\(c)") }
    }

    @Test("a value emptied on the dash's line hands the dash to the next key; its comment stays")
    func dashLine() throws {
        let y = "rules:\n  - promote_target: true\n    folder: \"A\"\n    x: 1\n  -   template: \"M.md\"  # why\n      folder: \"B\"\n"
        let out = try BookDateSettings.rewriting(y, .folders) { $0.rules[0].promoteTarget = false; $0.rules[1].template = "" }
        #expect(out == "rules:\n  - folder: \"A\"\n    x: 1\n      # why\n  -   folder: \"B\"\n")
    }

    // MARK: A form that is behind

    func gate(_ s: BookDateSettings, book: String = "a") -> BookFormGate {
        var g = BookFormGate()
        g.begin(book)
        _ = g.finish(book, s)
        return g
    }

    @Test("a local form does not write over newer values of its own section")
    func staleLocal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-bs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".lumi"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = BookSettingsFile.url(root: root)
        try Data(Self.full.utf8).write(to: url)
        let g = gate(try BookDateSettings.read(root: root))
        // The terminal adds a rule after the form was read.
        let newer = Self.full.replacingOccurrences(of: "task_statuses:", with: "  - folder: \"Terminal\"\ntask_statuses:")
        try Data(newer.utf8).write(to: url)
        await #expect(throws: BookSettingsFileError.changed) { try await g.save(.folders, open: "a", in: .local(root)) { $0.rules = [] } }
        #expect(try String(contentsOf: url, encoding: .utf8) == newer)
        // Another section moved on: that is no reason to stop.
        let s = try await g.save(.dates, open: "a", in: .local(root)) { $0.daily.folder = "Hoje" }
        #expect(s.rules.count == 2 && s.daily.folder == "Hoje")
    }

    @Test("a server form stops on newer values, and sends only what changed with the unknown keys")
    func staleRemote() async throws {
        let doc = #"{"timezone":"UTC","daily":{"folder":"D","format":"YYYY-MM-DD","x":1},"templates":{"folder":"Modelos"},"rules":[{"folder":"A","owner":"me"},{"folder":"B"}]}"#
        let server = FakeSettingsServer(doc)
        let g = gate(BookDateSettings.from(json: try JV.parse(doc)))
        _ = try await g.save(.folders, open: "a", in: .remote(server.remote), origins: [0]) { $0.rules = [FolderRule(folder: "Casa")] }
        #expect(server.patches == [#"{"rules":[{"owner":"me","folder":"Casa"}]}"#])
        // The rules are different now: the same form may not write again.
        await #expect(throws: BookSettingsFileError.changed) {
            try await g.save(.folders, open: "a", in: .remote(server.remote)) { $0.rules = [] }
        }
        #expect(server.patches.count == 1)
        _ = try await g.save(.dates, open: "a", in: .remote(server.remote)) { $0.daily.folder = "E" }
        #expect(server.patches.last == #"{"daily":{"x":1,"folder":"E","format":"YYYY-MM-DD"}}"#)
    }

    // MARK: The guards

    @Test("a save for a book that is no longer open is refused before anything is read or sent")
    func refusesAnotherBook() async throws {
        let server = FakeSettingsServer(#"{"timezone":"UTC"}"#)
        let read = BookDateSettings.from(json: try JV.parse(#"{"timezone":"UTC"}"#))
        var failed = BookFormGate()
        failed.begin("a")
        _ = failed.finish("a", nil)
        for (g, open) in [(gate(read), "b"), (gate(read), nil), (failed, "a"), (BookFormGate(), "a")] as [(BookFormGate, String?)] {
            await #expect(throws: BookSettingsFileError.otherBook) {
                try await g.save(.dates, open: open, in: .remote(server.remote)) { $0.timezone = "Europe/Lisbon" }
            }
        }
        #expect(server.reads == 0 && server.patches.isEmpty)
    }

    /// The app target is not part of these tests: read its sources.
    static func appSource(_ path: String) throws -> String {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: repo.appendingPathComponent("App/Sources/" + path), encoding: .utf8)
    }

    @Test("the three forms edit and save through BookFormGate", arguments: [
        ("CalendarSettingsView.swift", ".dates"), ("TaskStatusSettingsView.swift", ".statuses"), ("Shell/FolderRulesSettingsView.swift", ".folders"),
    ])
    func formsUseTheGate(_ file: String, _ part: String) throws {
        let s = try Self.appSource(file)
        #expect(s.contains("@State private var gate = BookFormGate()"))
        #expect(s.contains("private var loaded: Bool { gate.isReady(for: "))
        #expect(s.contains("gate.begin(") && s.contains(", read) else { return }"))
        #expect(s.contains("writeBookSettings(\(part), form: gate"))
        #expect(s.contains("guard loaded else { return }"))
        // While a save runs its fields cannot change under it.
        #expect(s.contains("!loaded || saving)"))
        #expect(s.contains("stale = e == .changed") && s.contains("settings.book.file.reload"))
        for other in ["writeLocal", "bookSettingsRemote", "FolderStyles.apply"] { #expect(!s.contains(other)) }
    }

    @Test("writeBookSettings saves through the gate, with the open book's id")
    func appSavesThroughTheGate() throws {
        let s = try Self.appSource("Shell/AppState+BookSettings.swift")
        #expect(s.contains("form.save(part, open: openBook?.id, in: place, origins: origins, edit)"))
        #expect(!s.contains("writeLocal"))
        let styles = try Self.appSource("Shell/AppState+FolderStyles.swift")
        #expect(styles.contains("writeFolderStyle(pick.edit,") && !styles.contains("pick.cleared"))
    }

    // MARK: Links, issues.seq

    @Test("a linked book.yaml stays a link, and the file it names is written")
    func symlink() throws {
        try withBook(nil) { root in
            let real = root.appendingPathComponent("shared.yaml")
            try Data(Self.full.utf8).write(to: real)
            let link = BookSettingsFile.url(root: root)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../shared.yaml")
            try BookDateSettings.writeLocal(root: root, .dates) { $0.daily.folder = "Hoje" }
            try FolderStyles.editLocal(root: root, .clear(path: "Projetos"))
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "../shared.yaml")
            #expect(try String(contentsOf: real, encoding: .utf8).contains("folder: \"Hoje\""))
            // A link to nothing is not an empty book.
            try FileManager.default.removeItem(at: real)
            #expect(throws: BookSettingsFileError.unreadable) { try BookDateSettings.writeLocal(root: root, .dates) { $0.timezone = "UTC" } }
        }
    }

    @Test("issues.seq only goes up, and never over a form lumi does not read")
    func seq() throws {
        #expect(try P2Local.bumpedSeq("issues:\n    prefix: L\n    seq: 3  # high mark\n", to: 5) == "issues:\n    prefix: L\n    seq: 5  # high mark\n")
        #expect(try P2Local.bumpedSeq("issues:\n  seq: 9\n", to: 5) == nil)
        #expect(try P2Local.bumpedSeq("rules: []\n", to: 5) == nil)
        #expect(try P2Local.bumpedSeq("issues:\n  prefix: L\n", to: 1) == "issues:\n  prefix: L\n  seq: 1\n")
        for y in ["issues: {prefix: L, seq: 3}\n", "issues:\n  seq: many\n", "issues: *shared\n"] {
            #expect(throws: BookSettingsFileError.unsupported("issues")) { try P2Local.bumpedSeq(y, to: 5) }
        }
    }
}

/// A settings endpoint in memory: merges a PATCH key by key, as the server does.
final class FakeSettingsServer: @unchecked Sendable {
    private let lock = NSLock()
    private var doc: JV
    private var _patches: [String] = []
    private var _reads = 0
    var patches: [String] { lock.withLock { _patches } }
    var reads: Int { lock.withLock { _reads } }

    init(_ json: String) { doc = try! JV.parse(json) }

    var remote: BookSettingsRemote {
        BookSettingsRemote(get: { self.lock.withLock { self._reads += 1; return self.doc.clone() } }, patch: { body in
            self.lock.withLock {
                self._patches.append(JSONText.stringify(body, indent: "").str)
                let next = self.doc.clone()
                for kv in body.obj { next.set(kv.k, kv.v) }
                self.doc = next
                return next.clone()
            }
        })
    }
}
